import Foundation
import Testing
@testable import SamplerCore

private func makeProjectTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SamplerProjectTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite
struct ProjectStoreTests {
    @Test
    func saveFlushListLoadAndRepair() throws {
        let root = try makeProjectTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_100_000)
        let usedAssetID = UUID()

        var older = SamplerProject(name: "旧工程", bpm: 900)
        older.createdAt = olderDate
        older.updatedAt = olderDate
        older.swing = 9
        older.pads[3].assetID = usedAssetID
        older.pads[4].startFrame = -100
        older.pads[4].endFrame = -50
        older.pads[4].gainDb = 99
        older.pads[4].pan = -4
        older.pads[4].semitones = 80
        older.pads[4].cents = -300
        older.pads[4].attackMs = -10
        older.pads[4].releaseMs = 99_999
        older.pads[4].cutoffHz = 5
        older.pads[4].resonance = 4
        older.pads[4].drive = -1
        older.pads[4].crush = 2
        older.pads[4].delaySend = -1
        older.pads[4].reverbSend = 2
        older.pads[4].velocitySensitivity = -1
        older.pads[4].chokeGroup = 42
        older.pads[4].colorIndex = 99
        for _ in 0..<8 { older.pads.append(PadSettings(colorIndex: 3)) }

        older.master.gainDb = 40
        older.master.delayBeats = 10
        older.master.delayFeedback = 5
        older.master.delayTone = -2
        older.master.reverbSize = 3
        older.master.reverbDamping = -1
        older.master.compressor = 2
        older.master.djFilter = 9

        var patterns: [Pattern] = []
        for index in 0..<36 {
            var pattern = Pattern(name: "P\(index)", colorIndex: 99, bars: index == 0 ? 5 : 8)
            if index == 0 {
                pattern.events = [
                    NoteEvent(pad: 99, tick: -20, duration: 0, velocity: 3,
                              semitones: 100, probability: 2, ratchet: 0),
                    NoteEvent(pad: -3, tick: 999_999, duration: 999_999, velocity: -1,
                              semitones: -100, probability: -1, ratchet: 99),
                ]
            }
            patterns.append(pattern)
        }
        older.patterns = patterns

        let keptPatternID = patterns[1].id
        let repeatPatternID = patterns[2].id
        let droppedPatternID = UUID()
        older.arrangement = [
            SongSection(patternID: keptPatternID, repeats: 0, mutedPads: [-1, 0, 64, 7]),
            SongSection(patternID: repeatPatternID, repeats: 200, mutedPads: [1, 99]),
            SongSection(patternID: droppedPatternID, repeats: 200, mutedPads: [1]),
        ]
        store.save(older)

        var newer = SamplerProject(name: "新工程", bpm: 120)
        newer.createdAt = newerDate
        newer.updatedAt = newerDate
        store.save(newer)

        let brokenURL = root.appendingPathComponent("Projects/broken.json")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Projects", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("{not json".utf8).write(to: brokenURL)
        try Data("ignored".utf8).write(
            to: root.appendingPathComponent("Projects/notes.txt")
        )

        store.flush()

        let projectsDirectory = root.appendingPathComponent("Projects", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: projectsDirectory.path)
        #expect(!files.contains { $0.contains(".tmp") })
        #expect(files.contains { $0 == "\(older.id.uuidString).json" })
        #expect(files.contains { $0 == "\(newer.id.uuidString).json" })

        let listed = store.list()
        #expect(listed.map(\.id) == [newer.id, older.id])
        #expect(listed.map(\.name) == ["新工程", "旧工程"])
        #expect(listed.first?.bpm == 120)

        let loaded = try store.load(older.id)
        #expect(loaded.pads.count == SamplerConstants.padCount)
        #expect(loaded.patterns.count == SamplerConstants.maxPatterns)
        #expect(loaded.patterns[0].bars == 4)
        #expect(loaded.patterns[0].events.count == 2)
        #expect(loaded.patterns[0].events[0].pad == 63)
        #expect(loaded.patterns[0].events[0].tick == 0)
        #expect(loaded.patterns[0].events[0].duration == 1)
        #expect(loaded.patterns[0].events[0].velocity == 1)
        #expect(loaded.patterns[0].events[0].semitones == 24)
        #expect(loaded.patterns[0].events[0].probability == 1)
        #expect(loaded.patterns[0].events[0].ratchet == 1)
        #expect(loaded.patterns[0].events[1].pad == 0)
        #expect(loaded.patterns[0].events[1].tick == loaded.patterns[0].lengthTicks - 1)
        #expect(loaded.patterns[0].events[1].duration == loaded.patterns[0].lengthTicks)
        #expect(loaded.patterns[0].events[1].semitones == -24)
        #expect(loaded.patterns[0].events[1].probability == 0)
        #expect(loaded.patterns[0].events[1].ratchet == 8)
        #expect(loaded.patterns[0].colorIndex == 7)
        #expect(loaded.arrangement.count == 2)
        #expect(loaded.arrangement[0].patternID == keptPatternID)
        #expect(loaded.arrangement[0].repeats == 1)
        #expect(loaded.arrangement[0].mutedPads == [0, 7])
        #expect(loaded.arrangement[1].patternID == repeatPatternID)
        #expect(loaded.arrangement[1].repeats == 64)
        #expect(loaded.arrangement[1].mutedPads == [1])

        #expect(loaded.bpm == SamplerConstants.bpmRange.upperBound)
        #expect(loaded.swing == SamplerConstants.swingRange.upperBound)
        #expect(loaded.master.gainDb == 6)
        #expect(loaded.master.delayBeats == 4)
        #expect(loaded.master.delayFeedback == 0.95)
        #expect(loaded.master.delayTone == 0)
        #expect(loaded.master.reverbSize == 1)
        #expect(loaded.master.reverbDamping == 0)
        #expect(loaded.master.compressor == 1)
        #expect(loaded.master.djFilter == 1)

        let pad = loaded.pads[4]
        #expect(pad.startFrame == 0)
        #expect(pad.endFrame == 0)
        #expect(pad.gainDb == 6)
        #expect(pad.pan == -1)
        #expect(pad.semitones == 24)
        #expect(pad.cents == -100)
        #expect(pad.attackMs == 0)
        #expect(pad.releaseMs == 4_000)
        #expect(pad.cutoffHz == 20)
        #expect(pad.resonance == 1)
        #expect(pad.drive == 0)
        #expect(pad.crush == 1)
        #expect(pad.delaySend == 0)
        #expect(pad.reverbSend == 1)
        #expect(pad.velocitySensitivity == 0)
        #expect(pad.chokeGroup == 8)
        #expect(pad.colorIndex == 7)

        #expect(loaded.pads.map(\.colorIndex).allSatisfy { (0...7).contains($0) })

        let users = store.projects(using: [usedAssetID])
        #expect(users.map(\.id) == [older.id])
        #expect(store.projects(using: [UUID()]).isEmpty)
        #expect(store.projects(using: []).isEmpty)
    }

    @Test
    func loadRepairsEmptyProjectAndRejectsNewerVersion() throws {
        let root = try makeProjectTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        var empty = SamplerProject(name: "空工程")
        empty.pads = []
        empty.patterns = []
        store.save(empty)
        store.flush()

        let repaired = try store.load(empty.id)
        #expect(repaired.pads.count == SamplerConstants.padCount)
        #expect(repaired.patterns.count == 1)
        #expect(repaired.patterns[0].name == "A1")
        #expect(repaired.pads.allSatisfy { $0.assetID == nil })

        var future = SamplerProject(name: "未来工程")
        future.version = SamplerProject.currentVersion + 5
        let projectsDirectory = root.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
        let futureURL = projectsDirectory.appendingPathComponent("\(future.id.uuidString).json")
        let futureData = try JSONEncoder().encode(future)
        try futureData.write(to: futureURL, options: .atomic)

        do {
            _ = try store.load(future.id)
            Issue.record("newer project version should throw")
        } catch ProjectStoreError.unsupportedVersion(let version) {
            #expect(version == future.version)
            let message = (ProjectStoreError.unsupportedVersion(version) as LocalizedError)
                .errorDescription ?? ""
            #expect(message.contains("\(future.version)"))
        } catch {
            Issue.record("unexpected error \(error)")
        }

        let untouched = try JSONDecoder().decode(SamplerProject.self, from: Data(contentsOf: futureURL))
        #expect(untouched.version == future.version)

        do {
            _ = try store.load(UUID())
            Issue.record("missing project should throw")
        } catch LibraryError.notFound {
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test
    func savesCoalesceAndFlushWaitsForFinalState() throws {
        let root = try makeProjectTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)

        var project = SamplerProject(name: "版本 0")
        for step in 1..<100 {
            project.name = "版本 \(step)"
            project.updatedAt = Date(timeIntervalSince1970: 1_700_000_000 + Double(step))
            store.save(project)
        }
        store.flush()

        let loaded = try store.load(project.id)
        #expect(loaded.name == "版本 99")
        let listed = store.list()
        #expect(listed.count == 1)
        #expect(listed.first?.name == "版本 99")

        let second = SamplerProject(name: "第二工程")
        store.save(project)
        store.save(second)
        store.flush()
        let directory = root.appendingPathComponent("Projects", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files.filter { $0.hasSuffix(".json") }.count == 2)
        #expect(!files.contains { $0.hasSuffix(".tmp") || $0.contains(".dat") })

        var concurrentProjects: [SamplerProject] = []
        for index in 0..<16 {
            var item = SamplerProject(name: "并发 \(index)")
            item.updatedAt = Date(timeIntervalSince1970: 1_700_200_000 + Double(index))
            concurrentProjects.append(item)
        }
        DispatchQueue.concurrentPerform(iterations: concurrentProjects.count) { index in
            store.save(concurrentProjects[index])
        }
        store.flush()
        let all = store.list()
        #expect(all.count == 18)
        #expect(Set(all.map(\.name)).isSuperset(of: Set(concurrentProjects.map(\.name))))
        for item in concurrentProjects {
            #expect(try store.load(item.id).name == item.name)
        }

        try store.delete(second.id)
        #expect(store.list().count == 17)
        #expect(!store.list().contains { $0.id == second.id })
        do {
            _ = try store.load(second.id)
            Issue.record("deleted project should be missing")
        } catch LibraryError.notFound {
        } catch {
            Issue.record("unexpected error \(error)")
        }
        do {
            try store.delete(second.id)
            Issue.record("deleting missing project should throw")
        } catch LibraryError.notFound {
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test
    func writeFailureRetriesOnFlushAndMismatchedFileIDIsRejected() throws {
        let root = try makeProjectTempDirectory()
        defer {
            let projectsDir = root.appendingPathComponent("Projects", isDirectory: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: projectsDir.path)
            try? FileManager.default.removeItem(at: root)
        }
        let projectsDir = root.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        let store = ProjectStore(root: root)

        let project = SamplerProject(name: "待重试工程", bpm: 900)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: projectsDir.path)
        store.save(project)
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: projectsDir.appendingPathComponent("\(project.id.uuidString).json").path))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: projectsDir.path)
        store.flush()
        let listed = store.list()
        #expect(listed.count == 1)
        #expect(listed.first?.bpm == SamplerConstants.bpmRange.upperBound)

        // Copy project JSON under a different UUID filename: list() skips it and load(otherID) rejects it.
        let spoofID = UUID()
        let srcURL = projectsDir.appendingPathComponent("\(project.id.uuidString).json")
        let dstURL = projectsDir.appendingPathComponent("\(spoofID.uuidString).json")
        try FileManager.default.copyItem(at: srcURL, to: dstURL)
        #expect(store.list().map(\.id) == [project.id])
        do {
            _ = try store.load(spoofID)
            Issue.record("mismatched file UUID should throw")
        } catch LibraryError.storageFailed {
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }
}
