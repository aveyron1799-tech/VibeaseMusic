import Foundation

public struct ProjectSummary: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var updatedAt: Date
    public var bpm: Double

    public init(id: UUID, name: String, updatedAt: Date, bpm: Double) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.bpm = bpm
    }
}

enum ProjectStoreError: LocalizedError {
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return String(localized: "这个工程由较新版本创建（版本 \(version)），当前版本 \(SamplerProject.currentVersion) 无法打开")
        }
    }
}

/// Project files. Writes are atomic and strictly ordered.
public final class ProjectStore: @unchecked Sendable {
    public let directory: URL

    private let queue = DispatchQueue(label: "com.vibease.sampler.projects", qos: .utility)
    private let queueKey = DispatchSpecificKey<Bool>()
    private let lock = NSLock()
    private var pending: [UUID: SamplerProject] = [:]
    private var pendingOrder: [UUID] = []
    private var drainActive = false

    public init(root: URL) {
        directory = root.appendingPathComponent("Projects", isDirectory: true)
        queue.setSpecific(key: queueKey, value: true)
    }

    public func list() -> [ProjectSummary] {
        onQueue {
            self.flushPendingOnQueue()
            return self.readAllTolerant()
                .map { Self.summary(ProjectValidator.repair($0)) }
                .sorted(by: Self.summaryOrder)
        }
    }

    public func load(_ id: UUID) throws -> SamplerProject {
        try onQueueThrowing {
            self.flushPendingOnQueue()
            let url = self.fileURL(id)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LibraryError.notFound
            }
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw LibraryError.storageFailed(StorageReason.readable(error))
            }
            if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
               probe.version > SamplerProject.currentVersion {
                throw ProjectStoreError.unsupportedVersion(probe.version)
            }
            let project: SamplerProject
            do {
                project = try JSONDecoder().decode(SamplerProject.self, from: data)
            } catch {
                throw LibraryError.storageFailed(String(localized: "工程文件无法读取或已损坏"))
            }
            if project.version > SamplerProject.currentVersion {
                throw ProjectStoreError.unsupportedVersion(project.version)
            }
            guard project.id == id else {
                throw LibraryError.storageFailed(String(localized: "工程文件标识不匹配"))
            }
            return ProjectValidator.repair(project)
        }
    }

    /// Returns immediately; later saves of the same project supersede queued ones.
    public func save(_ project: SamplerProject) {
        var schedule = false
        lock.lock()
        pending[project.id] = project
        if !pendingOrder.contains(project.id) {
            pendingOrder.append(project.id)
        }
        if !drainActive {
            drainActive = true
            schedule = true
        }
        lock.unlock()
        if schedule {
            queue.async { [weak self] in self?.drainPending() }
        }
    }

    public func delete(_ id: UUID) throws {
        try onQueueThrowing {
            self.flushPendingOnQueue(excluding: id)
            let url = self.fileURL(id)
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else {
                self.lock.lock()
                self.pending.removeValue(forKey: id)
                self.pendingOrder.removeAll { $0 == id }
                self.lock.unlock()
                throw LibraryError.notFound
            }
            do {
                try fm.removeItem(at: url)
            } catch {
                throw LibraryError.storageFailed(StorageReason.readable(error))
            }
            self.lock.lock()
            self.pending.removeValue(forKey: id)
            self.pendingOrder.removeAll { $0 == id }
            self.lock.unlock()
        }
    }

    public func projects(using assetIDs: Set<UUID>) -> [ProjectSummary] {
        guard !assetIDs.isEmpty else { return [] }
        return onQueue {
            self.flushPendingOnQueue()
            return self.readAllTolerant()
                .filter { project in
                    project.pads.contains { pad in
                        guard let id = pad.assetID else { return false }
                        return assetIDs.contains(id)
                    }
                }
                .map(Self.summary)
                .sorted(by: Self.summaryOrder)
        }
    }

    public func flush() {
        onQueue {
            self.flushPendingOnQueue()
        }
    }

    // MARK: - Queue and storage

    private func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    private func onQueueThrowing<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    private func takePendingIfAny(excluding excludedID: UUID? = nil) -> [(UUID, SamplerProject)]? {
        lock.lock()
        defer { lock.unlock() }
        let keys = pendingOrder.filter { $0 != excludedID }
        if keys.isEmpty {
            if pending.isEmpty { drainActive = false }
            return nil
        }
        var batch: [(UUID, SamplerProject)] = []
        batch.reserveCapacity(keys.count)
        for id in keys {
            if let project = pending.removeValue(forKey: id) {
                batch.append((id, project))
            }
        }
        pendingOrder.removeAll { $0 != excludedID }
        if pending.isEmpty { drainActive = false }
        return batch
    }

    private func requeueFailed(_ failed: [(UUID, SamplerProject)]) {
        guard !failed.isEmpty else { return }
        lock.lock()
        for (id, project) in failed where pending[id] == nil {
            pending[id] = project
            if !pendingOrder.contains(id) {
                pendingOrder.append(id)
            }
        }
        lock.unlock()
    }

    private func drainPending() {
        var failed: [(UUID, SamplerProject)] = []
        while let batch = takePendingIfAny() {
            for (id, project) in batch {
                do {
                    try write(project)
                } catch {
                    failed.append((id, project))
                }
            }
        }
        requeueFailed(failed)
    }

    private func flushPendingOnQueue(excluding excludedID: UUID? = nil) {
        var failed: [(UUID, SamplerProject)] = []
        while let batch = takePendingIfAny(excluding: excludedID) {
            for (id, project) in batch {
                do {
                    try write(project)
                } catch {
                    failed.append((id, project))
                }
            }
        }
        requeueFailed(failed)
    }

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private func write(_ project: SamplerProject) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(project)
        try data.write(to: fileURL(project.id), options: .atomic)
    }

    private func readAllTolerant() -> [SamplerProject] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var projects: [SamplerProject] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let fileID = UUID(uuidString: stem),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url),
                  let project = try? JSONDecoder().decode(SamplerProject.self, from: data),
                  project.id == fileID else {
                continue
            }
            projects.append(project)
        }
        return projects
    }

    private static func summary(_ project: SamplerProject) -> ProjectSummary {
        ProjectSummary(id: project.id, name: project.name, updatedAt: project.updatedAt, bpm: project.bpm)
    }

    private static func summaryOrder(_ lhs: ProjectSummary, _ rhs: ProjectSummary) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.name != rhs.name { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

private struct VersionProbe: Decodable {
    var version: Int
}

enum ProjectValidator {
    static func repair(_ original: SamplerProject) -> SamplerProject {
        var project = original
        project.version = SamplerProject.currentVersion
        project.bpm = clamp(project.bpm.isFinite ? project.bpm : 90,
                            SamplerConstants.bpmRange.lowerBound, SamplerConstants.bpmRange.upperBound)
        project.swing = clamp(project.swing, SamplerConstants.swingRange.lowerBound,
                              SamplerConstants.swingRange.upperBound)

        project.master.gainDb = clamp(project.master.gainDb, -60, 6)
        project.master.delayBeats = clamp(project.master.delayBeats, 0.25, 4)
        project.master.delayFeedback = clamp(project.master.delayFeedback, 0, 0.95)
        project.master.delayTone = clamp(project.master.delayTone, 0, 1)
        project.master.reverbSize = clamp(project.master.reverbSize, 0, 1)
        project.master.reverbDamping = clamp(project.master.reverbDamping, 0, 1)
        project.master.compressor = clamp(project.master.compressor, 0, 1)
        project.master.djFilter = clamp(project.master.djFilter, -1, 1)

        if project.pads.count > SamplerConstants.padCount {
            project.pads = Array(project.pads.prefix(SamplerConstants.padCount))
        }
        while project.pads.count < SamplerConstants.padCount {
            let index = project.pads.count
            project.pads.append(PadSettings(colorIndex: (index % 16) / 2))
        }
        for index in project.pads.indices {
            var pad = project.pads[index]
            pad.colorIndex = clamp(pad.colorIndex, 0, 7)
            pad.startFrame = max(pad.startFrame, 0)
            pad.endFrame = max(pad.endFrame, pad.startFrame)
            pad.gainDb = clamp(pad.gainDb, -60, 6)
            pad.pan = clamp(pad.pan, -1, 1)
            pad.semitones = clamp(pad.semitones, -24, 24)
            pad.cents = clamp(pad.cents, -100, 100)
            pad.attackMs = clamp(pad.attackMs, 0, 2000)
            pad.releaseMs = clamp(pad.releaseMs, 0, 4000)
            pad.cutoffHz = clamp(pad.cutoffHz, 20, 20_000)
            pad.resonance = clamp(pad.resonance, 0, 1)
            pad.drive = clamp(pad.drive, 0, 1)
            pad.crush = clamp(pad.crush, 0, 1)
            pad.delaySend = clamp(pad.delaySend, 0, 1)
            pad.reverbSend = clamp(pad.reverbSend, 0, 1)
            pad.velocitySensitivity = clamp(pad.velocitySensitivity, 0, 1)
            pad.chokeGroup = clamp(pad.chokeGroup, 0, 8)
            project.pads[index] = pad
        }

        if project.patterns.isEmpty {
            project.patterns = [Pattern(name: "A1")]
        } else if project.patterns.count > SamplerConstants.maxPatterns {
            project.patterns = Array(project.patterns.prefix(SamplerConstants.maxPatterns))
        }
        for patternIndex in project.patterns.indices {
            var pattern = project.patterns[patternIndex]
            pattern.colorIndex = clamp(pattern.colorIndex, 0, 7)
            pattern.bars = normalizedBars(pattern.bars)
            let length = pattern.lengthTicks
            for eventIndex in pattern.events.indices {
                var event = pattern.events[eventIndex]
                event.pad = clamp(event.pad, 0, SamplerConstants.padCount - 1)
                event.tick = clamp(event.tick, 0, max(length - 1, 0))
                event.duration = clamp(event.duration, 1, length)
                event.velocity = clamp(event.velocity, 0, 1)
                event.semitones = clamp(event.semitones, -24, 24)
                event.probability = clamp(event.probability, 0, 1)
                event.ratchet = clamp(event.ratchet, 1, 8)
                pattern.events[eventIndex] = event
            }
            project.patterns[patternIndex] = pattern
        }

        let patternIDs = Set(project.patterns.map(\.id))
        project.arrangement = project.arrangement.compactMap { section in
            guard patternIDs.contains(section.patternID) else { return nil }
            var repaired = section
            repaired.repeats = clamp(repaired.repeats, 1, 64)
            repaired.mutedPads = Set(repaired.mutedPads.filter { (0..<SamplerConstants.padCount).contains($0) })
            return repaired
        }
        return project
    }

    private static func normalizedBars(_ bars: Int) -> Int {
        switch bars {
        case ..<2: return 1
        case 2..<4: return 2
        case 4..<8: return 4
        default: return 8
        }
    }
}
