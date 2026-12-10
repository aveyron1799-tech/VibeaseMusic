import Foundation

/// Thread-safe in-memory TTL cache with in-flight request coalescing.
final class APICache: @unchecked Sendable {
    static let shared = APICache()

    private struct Entry {
        let value: Any
        let expiresAt: Date
        let userScoped: Bool
        var lastAccessed: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var inflight: [String: Task<Any, Error>] = [:]
    private var inflightUserKeys: Set<String> = []
    private var userEpoch: UInt64 = 0
    private var globalEpoch: UInt64 = 0
    private var keyEpochs: [String: UInt64] = [:]
    private let maxEntries = 300

    private init() {}

    func get<T>(_ key: String) -> T? {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        return getLocked(key, now: now)
    }

    private func getLocked<T>(_ key: String, now: Date) -> T? {
        guard var entry = entries[key] else { return nil }
        guard now < entry.expiresAt else {
            entries.removeValue(forKey: key)
            return nil
        }
        entry.lastAccessed = now
        entries[key] = entry
        return entry.value as? T
    }

    func set<T>(_ value: T, forKey key: String, ttl: TimeInterval, userScoped: Bool = false) {
        guard ttl > 0 else { return }
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        if entries.count >= maxEntries, entries[key] == nil {
            evictExpiredAndOldestLocked(now: now)
        }
        entries[key] = Entry(
            value: value,
            expiresAt: now.addingTimeInterval(ttl),
            userScoped: userScoped,
            lastAccessed: now
        )
    }

    private enum LookupState<T> {
        case hit(T)
        case wait(task: Task<Any, Error>, isOwner: Bool, userEpoch: UInt64, globalEpoch: UInt64, keyEpoch: UInt64)
    }

    private func beginLookup<T>(
        key: String,
        userScoped: Bool,
        forceRefresh: Bool,
        fetch: @escaping @Sendable () async throws -> T
    ) -> LookupState<T> {
        lock.withLock {
            if !forceRefresh, let hit: T = getLocked(key, now: Date()) {
                return .hit(hit)
            }
            if forceRefresh {
                entries.removeValue(forKey: key)
                inflight.removeValue(forKey: key)
                inflightUserKeys.remove(key)
                keyEpochs[key] = (keyEpochs[key] ?? 0) &+ 1
            }
            let startUserEpoch = userEpoch
            let startGlobalEpoch = globalEpoch
            let startKeyEpoch = keyEpochs[key] ?? 0

            if !forceRefresh, let existing = inflight[key] {
                return .wait(task: existing, isOwner: false, userEpoch: startUserEpoch,
                             globalEpoch: startGlobalEpoch, keyEpoch: startKeyEpoch)
            }
            let created = Task<Any, Error> {
                try await fetch()
            }
            let isCoalescedOwner = !forceRefresh
            if isCoalescedOwner {
                inflight[key] = created
                if userScoped { inflightUserKeys.insert(key) }
            }
            return .wait(task: created, isOwner: isCoalescedOwner, userEpoch: startUserEpoch,
                         globalEpoch: startGlobalEpoch, keyEpoch: startKeyEpoch)
        }
    }

    private func lookupNonCoalesced<T>(
        key: String,
        forceRefresh: Bool
    ) -> (hit: T?, userEpoch: UInt64, globalEpoch: UInt64, keyEpoch: UInt64) {
        lock.withLock {
            if !forceRefresh, let hit: T = getLocked(key, now: Date()) {
                return (hit, userEpoch, globalEpoch, keyEpochs[key] ?? 0)
            }
            if forceRefresh {
                entries.removeValue(forKey: key)
                inflight.removeValue(forKey: key)
                inflightUserKeys.remove(key)
                keyEpochs[key] = (keyEpochs[key] ?? 0) &+ 1
            }
            return (nil, userEpoch, globalEpoch, keyEpochs[key] ?? 0)
        }
    }

    private func completeLookup<T>(
        value: T,
        key: String,
        ttl: TimeInterval,
        userScoped: Bool,
        allowCache: Bool,
        task: Task<Any, Error>,
        isOwner: Bool,
        startUserEpoch: UInt64,
        startGlobalEpoch: UInt64,
        startKeyEpoch: UInt64
    ) {
        lock.withLock {
            if isOwner, inflight[key] == task {
                inflight.removeValue(forKey: key)
                inflightUserKeys.remove(key)
            }
            storeLocked(
                value: value, key: key, ttl: ttl, userScoped: userScoped,
                allowCache: allowCache, startUserEpoch: startUserEpoch,
                startGlobalEpoch: startGlobalEpoch, startKeyEpoch: startKeyEpoch
            )
        }
    }

    private func storeIfEpochsMatch<T>(
        value: T,
        key: String,
        ttl: TimeInterval,
        userScoped: Bool,
        allowCache: Bool,
        startUserEpoch: UInt64,
        startGlobalEpoch: UInt64,
        startKeyEpoch: UInt64
    ) {
        lock.withLock {
            storeLocked(
                value: value, key: key, ttl: ttl, userScoped: userScoped,
                allowCache: allowCache, startUserEpoch: startUserEpoch,
                startGlobalEpoch: startGlobalEpoch, startKeyEpoch: startKeyEpoch
            )
        }
    }

    private func storeLocked<T>(
        value: T,
        key: String,
        ttl: TimeInterval,
        userScoped: Bool,
        allowCache: Bool,
        startUserEpoch: UInt64,
        startGlobalEpoch: UInt64,
        startKeyEpoch: UInt64
    ) {
        let epochsMatch = globalEpoch == startGlobalEpoch
            && (keyEpochs[key] ?? 0) == startKeyEpoch
            && (!userScoped || userEpoch == startUserEpoch)
        guard allowCache, epochsMatch, ttl > 0 else { return }
        let now = Date()
        if entries.count >= maxEntries, entries[key] == nil {
            evictExpiredAndOldestLocked(now: now)
        }
        entries[key] = Entry(
            value: value,
            expiresAt: now.addingTimeInterval(ttl),
            userScoped: userScoped,
            lastAccessed: now
        )
    }

    func cached<T>(
        _ key: String,
        ttl: TimeInterval,
        userScoped: Bool = false,
        forceRefresh: Bool = false,
        coalesce: Bool = true,
        shouldCache: (@Sendable (T) -> Bool)? = nil,
        fetch: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if !coalesce {
            let state: (hit: T?, userEpoch: UInt64, globalEpoch: UInt64, keyEpoch: UInt64) =
                lookupNonCoalesced(key: key, forceRefresh: forceRefresh)
            if let hit = state.hit { return hit }
            let value = try await fetch()
            let allowCache = shouldCache?(value) ?? true
            storeIfEpochsMatch(
                value: value, key: key, ttl: ttl, userScoped: userScoped,
                allowCache: allowCache, startUserEpoch: state.userEpoch,
                startGlobalEpoch: state.globalEpoch, startKeyEpoch: state.keyEpoch
            )
            return value
        }

        switch beginLookup(key: key, userScoped: userScoped, forceRefresh: forceRefresh, fetch: fetch) {
        case .hit(let value):
            return value
        case .wait(let task, let isOwner, let startUserEpoch, let startGlobalEpoch, let startKeyEpoch):
            do {
                let anyValue = try await task.value
                guard let typed = anyValue as? T else {
                    if isOwner { finishInflight(key: key, task: task) }
                    return try await fetch()
                }
                let allowCache = shouldCache?(typed) ?? true
                completeLookup(
                    value: typed, key: key, ttl: ttl, userScoped: userScoped,
                    allowCache: allowCache, task: task, isOwner: isOwner,
                    startUserEpoch: startUserEpoch, startGlobalEpoch: startGlobalEpoch, startKeyEpoch: startKeyEpoch
                )
                return typed
            } catch {
                if isOwner { finishInflight(key: key, task: task) }
                throw error
            }
        }
    }

    func invalidate(key: String) {
        lock.lock()
        entries.removeValue(forKey: key)
        inflight.removeValue(forKey: key)
        inflightUserKeys.remove(key)
        keyEpochs[key] = (keyEpochs[key] ?? 0) &+ 1
        lock.unlock()
    }

    func invalidate(prefix: String) {
        lock.lock()
        for k in entries.keys where k.hasPrefix(prefix) {
            entries.removeValue(forKey: k)
        }
        for k in inflight.keys where k.hasPrefix(prefix) {
            inflight.removeValue(forKey: k)
            inflightUserKeys.remove(k)
            keyEpochs[k] = (keyEpochs[k] ?? 0) &+ 1
        }
        for k in keyEpochs.keys where k.hasPrefix(prefix) {
            keyEpochs[k] = (keyEpochs[k] ?? 0) &+ 1
        }
        lock.unlock()
    }

    func invalidateUserScoped() {
        lock.lock()
        userEpoch &+= 1
        entries = entries.filter { !$0.value.userScoped }
        for k in inflightUserKeys {
            inflight.removeValue(forKey: k)
        }
        inflightUserKeys.removeAll()
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        userEpoch &+= 1
        globalEpoch &+= 1
        entries.removeAll()
        inflight.removeAll()
        inflightUserKeys.removeAll()
        keyEpochs.removeAll()
        lock.unlock()
    }

    private func finishInflight(key: String, task: Task<Any, Error>) {
        lock.lock()
        if inflight[key] == task {
            inflight.removeValue(forKey: key)
            inflightUserKeys.remove(key)
        }
        lock.unlock()
    }

    private func evictExpiredAndOldestLocked(now: Date) {
        entries = entries.filter { $0.value.expiresAt > now }
        while entries.count >= maxEntries {
            if let oldest = entries.min(by: { $0.value.lastAccessed < $1.value.lastAccessed })?.key {
                entries.removeValue(forKey: oldest)
            } else {
                break
            }
        }
    }
}
