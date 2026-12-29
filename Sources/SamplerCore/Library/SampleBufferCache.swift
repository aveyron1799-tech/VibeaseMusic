import Foundation

/// Coalesced decoder cache with a strict byte budget and least-recently-used eviction.
final class SampleBufferCache: @unchecked Sendable {
    static let defaultByteLimit = 512 * 1024 * 1024

    private struct Entry {
        let buffer: SampleBuffer
        let bytes: Int
        var tick: UInt64
    }

    private final class Inflight {
        let context: InflightContext
        let task: Task<SampleBuffer, Error>
        let generation: UInt64
        var waiters = 0
        var invalidated = false

        init(context: InflightContext, task: Task<SampleBuffer, Error>, generation: UInt64) {
            self.context = context
            self.task = task
            self.generation = generation
        }
    }

    private final class InflightContext: @unchecked Sendable {}

    private final class ResultBox: @unchecked Sendable {
        var result: Result<SampleBuffer, Error>?
    }

    private let lock = NSLock()
    private let byteLimit: Int
    private var entries: [UUID: Entry] = [:]
    private var totalBytes = 0
    private var accessCounter: UInt64 = 0
    private var inflight: [UUID: Inflight] = [:]
    private var generations: [UUID: UInt64] = [:]

    private enum Lookup {
        case hit(SampleBuffer)
        case flight(Inflight)
    }

    init(byteLimit: Int = SampleBufferCache.defaultByteLimit) {
        self.byteLimit = max(byteLimit, 0)
    }

    static func byteCount(of buffer: SampleBuffer) -> Int {
        buffer.frameCount * (buffer.channelCount >= 2 ? 2 : 1) * MemoryLayout<Float>.size
    }

    func buffer(for id: UUID, load: @escaping @Sendable () throws -> SampleBuffer) async throws -> SampleBuffer {
        try Task.checkCancellation()
        switch beginLookup(for: id, load: load) {
        case .hit(let buffer):
            return buffer
        case .flight(let flight):
            return try await withTaskCancellationHandler {
                do {
                    let buffer = try await flight.task.value
                    releaseWaiter(id: id, flight: flight, cancelled: false)
                    if isInvalidated(flight) { throw LibraryError.notFound }
                    return buffer
                } catch is CancellationError {
                    let wasInvalidated = isInvalidated(flight)
                    releaseWaiter(id: id, flight: flight, cancelled: false)
                    if wasInvalidated { throw LibraryError.notFound }
                    throw CancellationError()
                } catch {
                    releaseWaiter(id: id, flight: flight, cancelled: false)
                    throw error
                }
            } onCancel: {
                self.releaseWaiter(id: id, flight: flight, cancelled: true)
            }
        }
    }

    /// Synchronous lookup/decode used by blocking export, always called off the main actor.
    func syncBuffer(for id: UUID, load: @escaping @Sendable () throws -> SampleBuffer) throws -> SampleBuffer {
        switch beginLookup(for: id, load: load) {
        case .hit(let buffer):
            return buffer
        case .flight(let flight):
            let box = ResultBox()
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                box.result = await flight.task.result
                semaphore.signal()
            }
            semaphore.wait()
            releaseWaiter(id: id, flight: flight, cancelled: false)
            if isInvalidated(flight) { throw LibraryError.notFound }
            return try box.result!.get()
        }
    }

    func cachedBuffer(for id: UUID) -> SampleBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.buffer
    }

    var cachedByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalBytes
    }

    var cachedIDs: Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        return Set(entries.keys)
    }

    func remove(_ id: UUID) {
        lock.lock()
        generations[id, default: 0] &+= 1
        if let entry = entries.removeValue(forKey: id) {
            totalBytes -= entry.bytes
        }
        if let flight = inflight.removeValue(forKey: id) {
            flight.invalidated = true
            flight.task.cancel()
        }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        var tokens = Set(generations.keys)
        tokens.formUnion(entries.keys)
        tokens.formUnion(inflight.keys)
        for id in tokens {
            generations[id, default: 0] &+= 1
        }
        entries.removeAll()
        totalBytes = 0
        for flight in inflight.values {
            flight.invalidated = true
            flight.task.cancel()
        }
        inflight.removeAll()
        lock.unlock()
    }

    private func isInvalidated(_ flight: Inflight) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return flight.invalidated
    }

    private func releaseWaiter(id: UUID, flight: Inflight, cancelled: Bool) {
        lock.lock()
        if flight.waiters > 0 {
            flight.waiters -= 1
        }
        if cancelled, flight.waiters == 0, inflight[id]?.context === flight.context {
            inflight.removeValue(forKey: id)
            flight.task.cancel()
        }
        lock.unlock()
    }

    private func finishInflight(id: UUID, context: InflightContext,
                                generation: UInt64, buffer: SampleBuffer) {
        lock.lock()
        let isStillActive = inflight[id]?.context === context
        if isStillActive {
            inflight.removeValue(forKey: id)
        }
        if isStillActive, generations[id] ?? 0 == generation, !Task.isCancelled {
            insertLocked(buffer, for: id)
        }
        lock.unlock()
    }

    private func clearInflight(id: UUID, context: InflightContext) {
        lock.lock()
        if inflight[id]?.context === context {
            inflight.removeValue(forKey: id)
        }
        lock.unlock()
    }

    private func beginLookup(for id: UUID, load: @escaping @Sendable () throws -> SampleBuffer) -> Lookup {
        lock.lock()
        defer { lock.unlock() }
        if var entry = entries[id] {
            accessCounter &+= 1
            entry.tick = accessCounter
            entries[id] = entry
            return .hit(entry.buffer)
        }
        if let existing = inflight[id] {
            existing.waiters += 1
            return .flight(existing)
        }
        let generation = generations[id] ?? 0
        let context = InflightContext()
        let task = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                let buffer = try load()
                try Task.checkCancellation()
                self.finishInflight(id: id, context: context, generation: generation, buffer: buffer)
                return buffer
            } catch {
                self.clearInflight(id: id, context: context)
                throw error
            }
        }
        let flight = Inflight(context: context, task: task, generation: generation)
        flight.waiters = 1
        inflight[id] = flight
        return .flight(flight)
    }

    private func insertLocked(_ buffer: SampleBuffer, for id: UUID) {
        let bytes = Self.byteCount(of: buffer)
        if let old = entries.removeValue(forKey: id) {
            totalBytes -= old.bytes
        }
        guard bytes <= byteLimit else { return }
        accessCounter &+= 1
        entries[id] = Entry(buffer: buffer, bytes: bytes, tick: accessCounter)
        totalBytes += bytes

        let protected = Set(inflight.keys).union([id])
        while totalBytes > byteLimit {
            let candidate = entries
                .filter { !protected.contains($0.key) }
                .min { lhs, rhs in
                    if lhs.value.tick != rhs.value.tick { return lhs.value.tick < rhs.value.tick }
                    return lhs.key.uuidString < rhs.key.uuidString
                }
            guard let candidate else { break }
            entries.removeValue(forKey: candidate.key)
            totalBytes -= candidate.value.bytes
        }
    }
}
