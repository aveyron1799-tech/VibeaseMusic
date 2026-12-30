import Foundation
import Observation
import os

public enum SamplerPage: String, CaseIterable, Sendable { case workbench, arrange, crate }

public enum SequencerViewMode: String, CaseIterable, Sendable { case steps, pianoRoll }

public enum PlaybackFocus: Sendable { case deck, sequencer }

public enum RecordQuantize: Int, CaseIterable, Codable, Sendable { case off = 0, eighth = 480, sixteenth = 240, triplet = 160, thirtySecond = 120 }

public struct SamplerNotice: Identifiable, Equatable, Sendable {
    public enum Tone: Sendable { case info, success, failure }
    public let id = UUID()
    public var tone: Tone
    public var message: String
}

/// Summary of an audio source in this project's deck editing history, shown in the source switcher.
public struct DeckWorkspaceSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let sliceCount: Int
    public let duration: TimeInterval
    public let isCurrent: Bool
    public let assetID: UUID?
    public let kind: SourceInfo.Kind
    public let padBadges: [String]
}

/// The document and every action on it. Views read state from here and call methods; they
/// never talk to the engine except to poll `engine.status()` for meters and playheads.
@MainActor
@Observable
public final class SamplerSession {
    @ObservationIgnored public let engine: SamplerEngine
    public let library: SampleLibrary
    public let midi: MIDIController
    public let recorder: MicRecorder
    public let deck = SourceDeck()
    @ObservationIgnored public weak var songProvider: SongSourceProviding?
    @ObservationIgnored public let store: ProjectStore

    // MARK: Document

    public private(set) var project: SamplerProject
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    @ObservationIgnored private var history: [SamplerProject] = []
    @ObservationIgnored private var future: [SamplerProject] = []
    @ObservationIgnored private var lastEdit: (key: String, at: Date)?
    /// Which editor each undo step belongs to, so ⌘Z walks back through both in order.
    private enum EditScope { case project, deck, linked }
    @ObservationIgnored private var editOrder: [EditScope] = []
    @ObservationIgnored private var undoneOrder: [EditScope] = []
    @ObservationIgnored private var mergeNextProjectEditWithDeck = false

    // MARK: Interface state

    public var page: SamplerPage = .workbench {
        didSet {
            if page != oldValue {
                if page == .arrange { playbackFocus = .sequencer }
                updateRouting()
                syncSongMode()
            }
        }
    }
    /// Determines whether Space starts the waveform deck or the step sequencer when both are stopped.
    public var playbackFocus: PlaybackFocus = .sequencer
    /// Pattern-relative start tick used by the step sequencer ruler locator.
    public private(set) var sequencerStartTick = 0
    public private(set) var selectedPad = 0
    public var bank: Int { selectedPad / SamplerConstants.padsPerBank }
    public private(set) var selectedPatternID: UUID
    public var grid: StepGrid = .sixteenth
    /// Switches the sequencer between the 16-pad drum grid and the melodic piano roll for `selectedPad`.
    public var sequencerMode: SequencerViewMode = .steps
    /// When enabled in piano roll mode, computer keys A–K / W–U play `selectedPad` chromatically (Z/X shift octave).
    public var isPianoKeyboardInputOn = false
    /// Octave shift (-2...2) for computer-keyboard melodic input (0 = C3...C4).
    public var pianoOctaveOffset = 0
    /// Page of eight parameters shown on screen and on the MPK knobs.
    public var knobPage: KnobPage = .sample
    public var recordQuantize: RecordQuantize = .sixteenth
    public private(set) var isPlaying = false
    public private(set) var isRecording = false
    public private(set) var isDeckPlaying = false
    /// Slot waiting for the next bar, for the blinking pattern tab.
    public private(set) var queuedPatternID: UUID?
    public var isMetronomeOn = false { didSet { engine.setMetronome(isMetronomeOn) } }
    public var countInBeats = 4
    public var notice: SamplerNotice?
    public private(set) var engineError: String?
    /// Pads whose sample is missing on disk.
    public private(set) var missingPads: Set<Int> = []
    /// Bumped whenever the deck's saved workspace history changes, so the source switcher updates.
    public private(set) var deckHistoryRevision = 0
    /// Bumped when clicking a pad asks the waveform canvas to reveal that pad's slice immediately.
    public private(set) var deckRevealRevision = 0

    // MARK: Transient plumbing

    public typealias HitHandler = (PadHit) -> Void
    @ObservationIgnored private var hitHandlers: [UUID: HitHandler] = [:]
    @ObservationIgnored private var deckWorkspaces: [String: SourceDeck.WorkspaceState] = [:]
    @ObservationIgnored private var padSources: [Int: PadRenderSource] = [:]
    @ObservationIgnored private var padGeneration = Array(repeating: 0, count: SamplerConstants.padCount)
    @ObservationIgnored private var padTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var armTicks: [UUID: Double] = [:]
    @ObservationIgnored private var heldNotes: [HeldKey: (event: UUID, patternID: UUID, start: Double)] = [:]
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var deckTask: Task<Void, Never>?
    @ObservationIgnored private var deckRequest = 0
    @ObservationIgnored private var pump: Timer?
    @ObservationIgnored private var pumpInterval: TimeInterval = 0
    @ObservationIgnored private var isSessionActive = false
    @ObservationIgnored private var isWindowVisible = true
    @ObservationIgnored private var idlePumpTicks = 0
    @ObservationIgnored private let pumpWakePending = OSAllocatedUnfairLock(initialState: false)
    private struct HeldKey: Hashable { var pad: Int; var semitones: Double }

    /// What the CoreMIDI thread needs to start a voice without waiting for the main thread.
    private struct LiveRouting: Sendable {
        var padOffset = 0
        var keyPad = 0
        var enabled = false
        var isCratePage = false
        // Where each held control started its voice. Changing bank or pad while holding
        // must still release the original one.
        var heldPads = [Int](repeating: -1, count: SamplerConstants.padsPerBank)
        var heldKeys = [Int](repeating: -1, count: 128)
    }
    @ObservationIgnored private let routing = OSAllocatedUnfairLock(initialState: LiveRouting())

    public init(library: SampleLibrary, engine: SamplerEngine? = nil, midi: MIDIController? = nil,
                recorder: MicRecorder? = nil, project: SamplerProject? = nil) {
        self.library = library
        self.engine = engine ?? SamplerEngine()
        self.midi = midi ?? MIDIController()
        self.recorder = recorder ?? MicRecorder()
        store = ProjectStore(root: library.root)
        let project = project ?? SamplerProject(name: String(localized: "未命名工程"))
        self.project = project
        selectedPatternID = project.patterns[0].id
        deck.onNewEdit = { [weak self] in self?.noteEdit(.deck) }
        deck.onAudioChanged = { [weak self] buffer in
            self?.stopDeck()
            self?.engine.setDeckBuffer(buffer)
        }
        deck.onPitchChanged = { [weak self] semitones in
            self?.engine.setDeckPitch(semitones: semitones)
        }
        library.onAssetsChanged = { [weak self] ids in
            self?.refreshPads(referencing: ids)
        }
        let wakeFlag = pumpWakePending
        self.engine.onActivity = { [weak self] in
            let shouldDispatch = wakeFlag.withLock { pending -> Bool in
                if pending { return false }
                pending = true
                return true
            }
            guard shouldDispatch else { return }
            DispatchQueue.main.async { [weak self] in
                wakeFlag.withLock { $0 = false }
                self?.wakePump()
            }
        }
        connectMIDI()
    }

    /// Reloads any pad whose assigned sample was deleted, restored, or modified.
    public func refreshPads(referencing assetIDs: Set<UUID>) {
        guard !assetIDs.isEmpty else { return }
        for pad in project.pads.indices {
            if let id = project.pads[pad].assetID, assetIDs.contains(id) {
                reloadPad(pad)
            }
        }
    }

    // MARK: - Lifecycle

    /// Opens audio, MIDI and the library. Call when the sampler window appears.
    public func activate() async {
        isSessionActive = true
        if !library.isLoaded {
            await library.load()
            await library.installFactoryKitsIfNeeded()
            restoreLastProject()
        }
        startEngine()
        midi.start()
        routing.withLock { $0.enabled = true }
        pushWholeProject()
        wakePump()
    }

    /// Silences everything and releases devices. Call when the window closes.
    public func deactivate() {
        isSessionActive = false
        routing.withLock { $0.enabled = false }
        stop()
        stopDeck()
        engine.allNotesOff()
        midi.stop()
        recorder.stopMonitoring()
        stopPump()
        engine.stop()
        saveNow()
    }

    /// Call when the sampler window becomes visible, hidden, miniaturized, or occluded.
    public func setWindowVisible(_ visible: Bool) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        if !visible {
            suspendIdleEngineIfPossible()
        }
        if pump != nil {
            ensurePumpCadence()
        } else if visible && (isPlaying || isDeckPlaying) {
            wakePump()
        }
    }

    /// Call when the sampler window becomes hidden, miniaturized, or occluded.
    public func suspendIdleEngineIfPossible() {
        guard isSessionActive, !isPlaying, !isDeckPlaying else { return }
        _ = engine.enterStandbyIfIdle()
    }

    private var desiredPumpInterval: TimeInterval {
        if isRecording || deck.isLiveChop { return 1.0 / 60.0 }
        if !isWindowVisible { return 0.25 }
        return 1.0 / 30.0
    }

    private func ensurePumpCadence() {
        guard isSessionActive else { return }
        let target = desiredPumpInterval
        if pump != nil, abs(pumpInterval - target) < 0.001 { return }
        pump?.invalidate()
        let timer = Timer(timeInterval: target, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pumpEngine() }
        }
        timer.tolerance = target >= 0.2 ? 0.05 : min(target * 0.25, 0.006)
        RunLoop.main.add(timer, forMode: .common)
        pump = timer
        pumpInterval = target
    }

    private func wakePump() {
        guard isSessionActive else { return }
        idlePumpTicks = 0
        ensurePumpCadence()
    }

    private func stopPump() {
        pump?.invalidate()
        pump = nil
        pumpInterval = 0
        idlePumpTicks = 0
    }

    public func startEngine() {
        do {
            try engine.start()
            engineError = nil
        } catch {
            engineError = error.localizedDescription
        }
    }

    public func post(_ tone: SamplerNotice.Tone, _ message: String) {
        notice = SamplerNotice(tone: tone, message: message)
    }

    // MARK: - Editing

    /// Every document change goes through here. Edits sharing a `coalesce` key within 0.8 s
    /// become one undo step.
    public func edit(coalesce key: String? = nil, _ change: (inout SamplerProject) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        let now = Date()
        let merges = key != nil && lastEdit?.key == key && now.timeIntervalSince(lastEdit?.at ?? .distantPast) < 0.8
        if !merges {
            history.append(project)
            if history.count > 200 { history.removeFirst() }
            noteEdit(.project)
        }
        future.removeAll()
        lastEdit = key.map { ($0, now) }
        next.updatedAt = now
        apply(next)
    }

    public func undo() {
        guard let previous = history.popLast() else { return }
        future.append(project)
        lastEdit = nil
        apply(previous)
    }

    public func redo() {
        guard let next = future.popLast() else { return }
        history.append(project)
        lastEdit = nil
        apply(next)
    }

    private func noteEdit(_ scope: EditScope) {
        if scope == .project, mergeNextProjectEditWithDeck, editOrder.last == .deck {
            editOrder[editOrder.count - 1] = .linked
            mergeNextProjectEditWithDeck = false
            undoneOrder.removeAll()
            return
        }
        mergeNextProjectEditWithDeck = false
        editOrder.append(scope)
        if editOrder.count > 400 { editOrder.removeFirst() }
        undoneOrder.removeAll()
    }

    /// Closes the current undo step. Call when a stroke or drag ends, so the next one starts
    /// its own step even if it follows at once.
    public func endGesture() {
        lastEdit = nil
        mergeNextProjectEditWithDeck = false
    }

    public var canUndoAny: Bool { canUndo || deck.canUndo }
    public var canRedoAny: Bool { canRedo || deck.canRedo }

    /// Undoes the most recent change, whether it was made on the bench or in the project.
    public func undoLatest() {
        while let scope = editOrder.popLast() {
            switch scope {
            case .linked:
                guard deck.canUndo || canUndo else { continue }
                if deck.canUndo { deck.undo() }
                if canUndo { undo() }
                undoneOrder.append(.linked)
                return
            case .deck:
                guard deck.canUndo else { continue }
                deck.undo()
                undoneOrder.append(.deck)
                return
            case .project:
                guard canUndo else { continue }
                undo()
                undoneOrder.append(.project)
                return
            }
        }
        if canUndo { undo() } else if deck.canUndo { deck.undo() }
    }

    public func redoLatest() {
        while let scope = undoneOrder.popLast() {
            switch scope {
            case .linked:
                guard deck.canRedo || canRedo else { continue }
                if deck.canRedo { deck.redo() }
                if canRedo { redo() }
                editOrder.append(.linked)
                return
            case .deck:
                guard deck.canRedo else { continue }
                deck.redo()
                editOrder.append(.deck)
                return
            case .project:
                guard canRedo else { continue }
                redo()
                editOrder.append(.project)
                return
            }
        }
        if canRedo { redo() } else if deck.canRedo { deck.redo() }
    }

    private func apply(_ next: SamplerProject) {
        let old = project
        project = next
        canUndo = !history.isEmpty
        canRedo = !future.isEmpty
        if next.patternIndex(selectedPatternID) == nil {
            let oldIndex = old.patternIndex(selectedPatternID) ?? 0
            selectedPatternID = next.patterns[min(oldIndex, next.patterns.count - 1)].id
        }
        clampSequencerStartTick()
        pushChanges(from: old)
        scheduleAutosave()
    }

    // MARK: - Engine sync

    func pushWholeProject() {
        engine.setTempo(project.bpm)
        engine.setSwing(project.swing)
        engine.setMaster(KernelMapping.master(project.master))
        engine.setMetronome(isMetronomeOn)
        for slot in 0..<SamplerConstants.maxPatterns {
            engine.setPattern(project.patterns.indices.contains(slot) ? project.patterns[slot] : nil, slot: slot)
        }
        engine.setSections(KernelMapping.sections(project))
        if let slot = project.patternIndex(selectedPatternID) { engine.selectPattern(slot: slot, immediately: true) }
        for pad in project.pads.indices { reloadPad(pad) }
        engine.setDeckBuffer(deck.buffer)
        engine.setDeckPitch(semitones: deck.pitchSemitones)
        syncSongMode()
        updateRouting()
    }

    private func pushChanges(from old: SamplerProject) {
        if old.bpm != project.bpm { engine.setTempo(project.bpm) }
        if old.swing != project.swing { engine.setSwing(project.swing) }
        if old.master != project.master { engine.setMaster(KernelMapping.master(project.master)) }
        let slots = max(old.patterns.count, project.patterns.count)
        for slot in 0..<slots {
            let before = old.patterns.indices.contains(slot) ? old.patterns[slot] : nil
            let after = project.patterns.indices.contains(slot) ? project.patterns[slot] : nil
            if before != after { engine.setPattern(after, slot: slot, armTicks: armTicks) }
        }
        if old.arrangement != project.arrangement || old.patterns.map(\.id) != project.patterns.map(\.id) {
            engine.setSections(KernelMapping.sections(project))
            if let slot = project.patternIndex(selectedPatternID) {
                engine.selectPattern(slot: slot, immediately: !isPlaying)
            }
        }
        for pad in project.pads.indices {
            let before = old.pads[pad], after = project.pads[pad]
            let tempoMatters = after.stretch == .tempoSync && old.bpm != project.bpm
            guard before != after || tempoMatters else { continue }
            if needsReload(before, after) || tempoMatters {
                reloadPad(pad)
            } else {
                refreshParams(pad)
            }
        }
    }

    private func needsReload(_ a: PadSettings, _ b: PadSettings) -> Bool {
        if a.assetID != b.assetID || a.stretch != b.stretch { return true }
        guard b.stretch == .tempoSync else { return false }
        return a.startFrame != b.startFrame || a.endFrame != b.endFrame
            || a.semitones != b.semitones || a.cents != b.cents
    }

    private func refreshParams(_ pad: Int) {
        let settings = project.pads[pad]
        guard var source = padSources[pad] else { return }
        let params = settings.stretch == .tempoSync && source.isStretched
            ? KernelMapping.params(settings, region: 0..<source.buffer.frameCount, includesTune: false)
            : KernelMapping.params(settings)
        source.params = SDPadParamsBox(params)
        padSources[pad] = source
        engine.setParams(params, pad: pad)
    }

    private func reloadPad(_ pad: Int) {
        padGeneration[pad] += 1
        let generation = padGeneration[pad]
        padTasks[pad]?.cancel()
        let settings = project.pads[pad]
        guard let assetID = settings.assetID else {
            padSources[pad] = nil
            missingPads.remove(pad)
            engine.setBuffer(nil, pad: pad)
            return
        }
        let bpm = project.bpm
        padTasks[pad] = Task { [weak self] in
            guard let self else { return }
            do {
                let original = try await library.buffer(for: assetID)
                var buffer = original
                var isStretched = false
                if settings.stretch == .tempoSync, let sourceBPM = library.asset(assetID)?.bpm, sourceBPM > 0 {
                    // Knob drags land here at display rate; only the settled value is rendered.
                    try await Task.sleep(for: .milliseconds(60))
                    buffer = try await Task.detached(priority: .userInitiated) {
                        try await TimeStretcher.render(original, range: settings.startFrame..<max(settings.endFrame, settings.startFrame + 1),
                                                       ratio: sourceBPM / bpm,
                                                       semitones: settings.semitones + settings.cents / 100)
                    }.value
                    isStretched = true
                }
                guard !Task.isCancelled, generation == padGeneration[pad] else { return }
                let name = padName(pad)
                padSources[pad] = PadRenderSource(buffer: buffer, params: SDPadParamsBox(SDPadParams()),
                                                  name: name, isStretched: isStretched)
                missingPads.remove(pad)
                refreshParams(pad)
                engine.setBuffer(buffer, pad: pad)
            } catch is CancellationError {
            } catch {
                guard generation == padGeneration[pad] else { return }
                padSources[pad] = nil
                missingPads.insert(pad)
                engine.setBuffer(nil, pad: pad)
            }
        }
    }

    private func syncSongMode() {
        let songMode = page == .arrange && !project.arrangement.isEmpty
        engine.setSongMode(songMode)
    }

    public var isSongMode: Bool { page == .arrange && !project.arrangement.isEmpty }

    // MARK: - Engine events

    public func onHit(_ handler: @escaping HitHandler) -> UUID {
        let id = UUID()
        hitHandlers[id] = handler
        return id
    }

    public func removeHitHandler(_ id: UUID) { hitHandlers[id] = nil }

    private func pumpEngine() {
        let hits = engine.drainHits()
        for hit in hits {
            for handler in hitHandlers.values { handler(hit) }
            guard hit.source != .sequencer else { continue }
            if !hit.isRelease {
                syncDeckAuditionFocus(forPad: hit.pad)
                if deck.isLiveChop, let frame = hit.deckFrame {
                    deck.addMarker(at: deck.snapped(Int(frame), tolerance: Int(deck.sampleRate * 0.03)))
                }
            }
            record(hit)
        }
        let status = engine.status()
        if isPlaying != status.playing, status.countInBeatsLeft == 0 {
            if isPlaying, status.songFinished { stop() }
        }
        let deckRunning = status.deckFrame >= 0
        if isDeckPlaying != deckRunning { isDeckPlaying = deckRunning }
        let queued = status.queuedPatternSlot >= 0 && Int(status.queuedPatternSlot) < project.patterns.count
            ? project.patterns[Int(status.queuedPatternSlot)].id : nil
        if queuedPatternID != queued { queuedPatternID = queued }

        let busy = !hits.isEmpty || isPlaying || isDeckPlaying || status.playing
            || status.deckFrame >= 0 || status.activeVoices > 0 || status.countInBeatsLeft > 0
            || status.masterPeakL > 1e-4 || status.masterPeakR > 1e-4
            || !engine.isKernelIdle
        if busy {
            idlePumpTicks = 0
            ensurePumpCadence()
        } else {
            idlePumpTicks += 1
            let idleThreshold = max(2, Int((0.3 / max(pumpInterval, 0.016)).rounded()))
            if idlePumpTicks >= idleThreshold {
                stopPump()
                engine.scheduleStandbyCheck(after: midi.activeDevice != nil ? 4.0 : 0.8)
            }
        }
    }

    private func record(_ hit: PadHit) {
        guard isRecording, hit.transportPlaying, let slot = hit.patternSlot,
              project.patterns.indices.contains(slot) else { return }
        let pattern = project.patterns[slot]
        let held = HeldKey(pad: hit.pad, semitones: hit.semitones)
        if hit.isRelease {
            guard let open = heldNotes.removeValue(forKey: held) else { return }
            let length = max(Int(hit.absoluteTick - open.start), 30)
            edit(coalesce: "record") { project in
                guard let p = project.patternIndex(open.patternID),
                      let e = project.patterns[p].events.firstIndex(where: { $0.id == open.event }) else { return }
                project.patterns[p].events[e].duration = min(length, project.patterns[p].lengthTicks)
            }
            return
        }
        var tick = hit.tick
        if recordQuantize != .off {
            let step = Double(recordQuantize.rawValue)
            tick = (tick / step).rounded() * step
        }
        let event = NoteEvent(pad: hit.pad, tick: Int(tick) % pattern.lengthTicks,
                              velocity: hit.velocity, semitones: hit.semitones)
        // Quantising can move the note later than now; without this it would sound twice.
        armTicks[event.id] = hit.absoluteTick + Double(pattern.lengthTicks) / 2
        heldNotes[held] = (event.id, pattern.id, hit.absoluteTick)
        edit(coalesce: "record") { project in
            project.patterns[slot].events.removeAll {
                $0.pad == event.pad && $0.tick == event.tick && $0.semitones == event.semitones
            }
            project.patterns[slot].events.append(event)
        }
    }

    // MARK: - Transport

    /// Context-aware Space toggle: stops whichever engine is running, or starts the focused editor.
    public func togglePrimaryPlay() {
        if isPlaying {
            stop()
        } else if isDeckPlaying {
            stopDeck()
        } else if page == .workbench, deck.isReady, playbackFocus == .deck {
            playDeck()
        } else {
            play()
        }
    }

    public func togglePlay() { isPlaying ? stop() : play() }

    public func play() {
        playbackFocus = .sequencer
        stopDeck()
        songProvider?.pausePlayback()
        armTicks.removeAll()
        syncSongMode()
        if !isSongMode, sequencerStartTick > 0 {
            let clamped = min(sequencerStartTick, max(selectedPattern.lengthTicks - 1, 0))
            engine.locate(tick: Double(clamped))
        }
        engine.play(countInBeats: isRecording ? countInBeats : 0)
        isPlaying = true
    }

    public func stop() {
        guard isPlaying || isRecording else { return }
        engine.stopTransport()
        isPlaying = false
        isRecording = false
        heldNotes.removeAll()
        armTicks.removeAll()
        lastEdit = nil
    }

    /// Immediately silences sequencer, waveform deck, and any ringing pad voices.
    public func stopAllAudio() {
        stop()
        stopDeck()
        engine.allNotesOff()
    }

    /// Sets the step sequencer's start/playback tick position and immediately locates the engine.
    public func setSequencerStart(tick: Int) {
        let maxTick = max(selectedPattern.lengthTicks - 1, 0)
        let clamped = min(max(tick, 0), maxTick)
        sequencerStartTick = clamped
        playbackFocus = .sequencer
        engine.locate(tick: Double(clamped))
    }

    private func clampSequencerStartTick() {
        let length = selectedPattern.lengthTicks
        if sequencerStartTick >= length {
            sequencerStartTick = 0
        }
    }

    /// Starts recording with a count-in, or punches in and out while running.
    public func toggleRecord() {
        guard !isSongMode else {
            post(.info, String(localized: "编排模式下不能录入，请先回到工作台"))
            return
        }
        if isRecording {
            isRecording = false
            heldNotes.removeAll()
            lastEdit = nil
        } else {
            isRecording = true
            lastEdit = nil
            if !isPlaying { play() }
        }
    }

    public func setBPM(_ bpm: Double) {
        let range = SamplerConstants.bpmRange
        edit(coalesce: "bpm") { $0.bpm = min(max((bpm * 10).rounded() / 10, range.lowerBound), range.upperBound) }
    }

    public func setSwing(_ swing: Double) {
        let range = SamplerConstants.swingRange
        edit(coalesce: "swing") { $0.swing = min(max(swing, range.lowerBound), range.upperBound) }
    }

    // MARK: - Pads

    public func padName(_ pad: Int) -> String {
        let settings = project.pads[pad]
        if let label = settings.label, !label.isEmpty { return label }
        if let id = settings.assetID, let asset = library.asset(id) { return asset.name }
        return "\(SamplerConstants.bankNames[pad / 16])\(pad % 16 + 1)"
    }

    public var hasSolo: Bool { project.pads.contains(where: \.solo) }

    public func selectPad(_ pad: Int) {
        guard project.pads.indices.contains(pad) else { return }
        selectedPad = pad
        updateRouting()
    }

    public func selectBank(_ bank: Int) {
        guard (0..<SamplerConstants.bankCount).contains(bank) else { return }
        selectPad(bank * SamplerConstants.padsPerBank + selectedPad % SamplerConstants.padsPerBank)
    }

    /// Plays a pad from the mouse or computer keyboard.
    public func hitPad(_ pad: Int, velocity: Double = 0.85, semitones: Double = 0) {
        syncDeckAuditionFocus(forPad: pad)
        engine.trigger(pad: pad, velocity: velocity, semitones: semitones, source: .ui)
    }

    public func releasePad(_ pad: Int, semitones: Double = 0) {
        engine.release(pad: pad, semitones: semitones, source: .ui)
    }

    public func editPad(_ pad: Int, coalesce key: String? = nil, syncGroup: Bool = false,
                        _ change: (inout PadSettings) -> Void) {
        guard project.pads.indices.contains(pad) else { return }
        let group = project.pads[pad].chokeGroup
        if syncGroup, group > 0 {
            let targets = project.pads.indices.filter { project.pads[$0].chokeGroup == group }
            edit(coalesce: key.map { "group.\(group).\($0)" }) { project in
                for target in targets {
                    change(&project.pads[target])
                }
            }
        } else {
            edit(coalesce: key.map { "pad.\(pad).\($0)" }) { change(&$0.pads[pad]) }
        }
    }

    /// Puts a stored sample on one pad. Sound settings are kept, the region is reset.
    public func assign(_ asset: SampleAsset, to pad: Int, slice: Range<Int>? = nil) {
        let region = slice ?? asset.startFrame..<asset.endFrame
        editPad(pad) { settings in
            settings.assetID = asset.id
            settings.label = nil
            settings.startFrame = region.lowerBound
            settings.endFrame = region.upperBound
        }
        library.markUsed(asset.id)
    }

    /// Spreads a sample's slices over consecutive pads. Returns how many were placed.
    /// Pass `chokeGroup` (1...`chokeGroupCount`, or 0 to ungroup) to assign all placed pads together.
    /// Pass `pitchSemitones` to carry over the waveform deck's current pitch shift onto the placed pads.
    @discardableResult
    public func assignSlices(of asset: SampleAsset, startingAt pad: Int,
                             chokeGroup: Int? = nil, pitchSemitones: Double? = nil) -> Int {
        let ranges = asset.sliceRanges.prefix(SamplerConstants.padCount - pad)
        let clampedGroup = chokeGroup.map { min(max($0, 0), SamplerConstants.chokeGroupCount) }
        let splitPitch: (semitones: Double, cents: Double)? = pitchSemitones.map { raw in
            let clamped = min(max(raw, -24.0), 24.0)
            let whole = clamped.rounded()
            let cents = ((clamped - whole) * 100).rounded()
            return (whole, cents)
        }
        edit { project in
            for (offset, range) in ranges.enumerated() {
                let target = pad + offset
                project.pads[target].assetID = asset.id
                project.pads[target].label = asset.slices.isEmpty ? nil : "\(asset.name) \(offset + 1)"
                project.pads[target].startFrame = range.lowerBound
                project.pads[target].endFrame = range.upperBound
                if let clampedGroup {
                    project.pads[target].chokeGroup = clampedGroup
                }
                if let splitPitch {
                    project.pads[target].semitones = splitPitch.semitones
                    project.pads[target].cents = splitPitch.cents
                }
            }
        }
        library.markUsed(asset.id)
        return ranges.count
    }

    // MARK: Choke groups

    public func setChokeGroup(_ group: Int, for pad: Int) {
        guard project.pads.indices.contains(pad) else { return }
        let clamped = min(max(group, 0), SamplerConstants.chokeGroupCount)
        editPad(pad) { $0.chokeGroup = clamped }
    }

    public func setChokeGroup(_ group: Int, for pads: [Int]) {
        let clamped = min(max(group, 0), SamplerConstants.chokeGroupCount)
        let targets = pads.filter { project.pads.indices.contains($0) }
        guard !targets.isEmpty else { return }
        edit { project in
            for pad in targets {
                project.pads[pad].chokeGroup = clamped
            }
        }
    }

    public func setChokeGroupForBank(_ group: Int, bank: Int, loadedOnly: Bool = true) {
        guard (0..<SamplerConstants.bankCount).contains(bank) else { return }
        let start = bank * SamplerConstants.padsPerBank
        let end = start + SamplerConstants.padsPerBank
        let targets = (start..<end).filter { !loadedOnly || !project.pads[$0].isEmpty }
        setChokeGroup(group, for: targets)
    }

    @discardableResult
    public func groupPadsSharingAsset(with pad: Int, group: Int? = nil) -> Int {
        guard project.pads.indices.contains(pad), let assetID = project.pads[pad].assetID else { return 0 }
        let matching = project.pads.indices.filter { project.pads[$0].assetID == assetID }
        guard !matching.isEmpty else { return 0 }
        let current = project.pads[pad].chokeGroup
        let resolved = min(max(group ?? (current > 0 ? current : nextUnusedChokeGroup()), 0), SamplerConstants.chokeGroupCount)
        setChokeGroup(resolved, for: matching)
        return resolved
    }

    public func clearChokeGroup(_ group: Int) {
        guard group > 0 else { return }
        let members = chokeGroupMembers(group)
        setChokeGroup(0, for: members)
    }

    public func chokeGroupMembers(_ group: Int) -> [Int] {
        guard group > 0 else { return [] }
        return project.pads.indices.filter { project.pads[$0].chokeGroup == group }
    }

    public func nextUnusedChokeGroup() -> Int {
        let used = Set(project.pads.map(\.chokeGroup))
        for group in 1...SamplerConstants.chokeGroupCount where !used.contains(group) {
            return group
        }
        return 1
    }

    /// Loads a factory kit's voices, choke groups included, onto a bank.
    public func loadKit(_ assets: [SampleAsset], bank: Int, chokeGroups: [UUID: Int] = [:]) {
        edit { project in
            for (offset, asset) in assets.prefix(SamplerConstants.padsPerBank).enumerated() {
                let pad = bank * SamplerConstants.padsPerBank + offset
                var settings = PadSettings(colorIndex: offset / 2)
                settings.assetID = asset.id
                settings.startFrame = asset.startFrame
                settings.endFrame = asset.endFrame
                settings.chokeGroup = chokeGroups[asset.id] ?? 0
                project.pads[pad] = settings
            }
        }
    }

    public func clearPad(_ pad: Int) {
        guard project.pads.indices.contains(pad) else { return }
        edit { $0.pads[pad] = PadSettings(colorIndex: $0.pads[pad].colorIndex) }
    }

    /// Clears multiple pads in a single undoable step, optionally removing their pattern notes too.
    public func clearPads(_ pads: [Int], clearNotes: Bool = false) {
        let targets = Set(pads.filter { project.pads.indices.contains($0) })
        guard !targets.isEmpty else { return }
        edit { project in
            for pad in targets {
                project.pads[pad] = PadSettings(colorIndex: project.pads[pad].colorIndex)
            }
            if clearNotes {
                for p in project.patterns.indices {
                    project.patterns[p].events.removeAll { targets.contains($0.pad) }
                }
            }
        }
    }

    public func clearBank(_ bank: Int, clearNotes: Bool = false) {
        guard (0..<SamplerConstants.bankCount).contains(bank) else { return }
        let start = bank * SamplerConstants.padsPerBank
        clearPads(Array(start..<(start + SamplerConstants.padsPerBank)), clearNotes: clearNotes)
    }

    public func clearAllPads(clearNotes: Bool = false) {
        clearPads(Array(0..<SamplerConstants.padCount), clearNotes: clearNotes)
    }

    public func swapPads(_ a: Int, _ b: Int) {
        guard a != b else { return }
        edit { project in
            project.pads.swapAt(a, b)
            for p in project.patterns.indices {
                for e in project.patterns[p].events.indices {
                    let pad = project.patterns[p].events[e].pad
                    if pad == a { project.patterns[p].events[e].pad = b }
                    else if pad == b { project.patterns[p].events[e].pad = a }
                }
            }
        }
    }

    public func copyPad(_ source: Int, to target: Int) {
        guard source != target else { return }
        edit { $0.pads[target] = $0.pads[source] }
    }

    // MARK: - Patterns

    public var selectedPattern: Pattern {
        project.patterns[project.patternIndex(selectedPatternID) ?? 0]
    }

    /// Switches at the next bar while playing, at once otherwise.
    public func selectPattern(_ id: UUID) {
        guard let slot = project.patternIndex(id) else { return }
        selectedPatternID = id
        clampSequencerStartTick()
        playbackFocus = .sequencer
        engine.selectPattern(slot: slot, immediately: !isPlaying)
    }

    public func editPattern(coalesce key: String? = nil, _ change: (inout Pattern) -> Void) {
        let id = selectedPatternID
        edit(coalesce: key.map { "pattern.\(id).\($0)" }) { project in
            guard let index = project.patternIndex(id) else { return }
            change(&project.patterns[index])
        }
    }

    /// Turns a grid cell on or off. Returns the new state so a drag can paint it onward.
    @discardableResult
    public func toggleStep(pad: Int, step: Int, velocity: Double = 0.8) -> Bool {
        let isOn = selectedPattern.event(pad: pad, step: step, grid: grid) != nil
        setStep(pad: pad, step: step, on: !isOn, velocity: velocity)
        return !isOn
    }

    public func setStep(pad: Int, step: Int, on: Bool, velocity: Double = 0.8) {
        playbackFocus = .sequencer
        let grid = grid
        editPattern(coalesce: "paint") { pattern in
            let existing = pattern.events.filter { $0.pad == pad && pattern.step(of: $0, grid: grid) == step }
            if on, existing.isEmpty {
                pattern.events.append(NoteEvent(pad: pad, tick: step * grid.ticks, duration: grid.ticks, velocity: velocity))
            } else if !on {
                let ids = Set(existing.map(\.id))
                pattern.events.removeAll { ids.contains($0.id) }
            }
        }
    }

    public func editEvent(_ id: UUID, coalesce key: String? = nil, _ change: (inout NoteEvent) -> Void) {
        editPattern(coalesce: key.map { "\(id).\($0)" }) { pattern in
            guard let index = pattern.events.firstIndex(where: { $0.id == id }) else { return }
            change(&pattern.events[index])
            pattern.events[index].tick = min(max(pattern.events[index].tick, 0), pattern.lengthTicks - 1)
        }
    }

    // MARK: - Piano Roll Editing

    /// Toggles monophonic vs polyphonic voice playback for a pad (polyphony enables piano-roll chords).
    public func setPadMono(_ mono: Bool, for pad: Int, syncGroup: Bool = false) {
        guard project.pads.indices.contains(pad) else { return }
        editPad(pad, syncGroup: syncGroup) { $0.mono = mono }
    }

    /// Inserts a melodic note in the selected pattern for `pad`. Automatically enables polyphony
    /// when adding a simultaneous chord note on an ungrouped monophonic pad.
    @discardableResult
    public func addPianoNote(pad: Int, tick: Int, semitones: Double,
                             duration: Int? = nil, velocity: Double = 0.8) -> UUID? {
        guard project.pads.indices.contains(pad) else { return nil }
        playbackFocus = .sequencer
        let length = selectedPattern.lengthTicks
        let clampedTick = min(max(tick, 0), max(length - 1, 0))
        let clampedSemi = min(max(semitones.rounded(), -24), 24)
        let dur = min(max(duration ?? grid.ticks, 30), max(length, 30))
        let vel = min(max(velocity, 0.05), 1.0)
        let note = NoteEvent(pad: pad, tick: clampedTick, duration: dur, velocity: vel, semitones: clampedSemi)
        let id = selectedPatternID

        var autoEnabledPoly = false
        edit(coalesce: "pattern.\(id).\(note.id).piano.resize") { project in
            guard let pIdx = project.patternIndex(id) else { return }
            let existing = project.patterns[pIdx].events.filter { $0.pad == pad }
            let overlapsAnotherPitch = existing.contains { other in
                abs(other.semitones - clampedSemi) >= 0.5
                    && other.tick < clampedTick + dur
                    && clampedTick < other.tick + max(other.duration, 30)
            }
            if overlapsAnotherPitch, project.pads[pad].mono {
                project.pads[pad].mono = false
                autoEnabledPoly = true
            }
            // Replace exact duplicate at same tick + pitch so clicks never stack invisible notes.
            project.patterns[pIdx].events.removeAll {
                $0.pad == pad && abs($0.tick - clampedTick) < 15 && abs($0.semitones - clampedSemi) < 0.5
            }
            project.patterns[pIdx].events.append(note)
        }
        if autoEnabledPoly {
            post(.info, String(localized: "检测到和弦，已自动将当前打击垫切换为复音模式"))
        }
        return note.id
    }

    /// Moves a piano-roll note to a new tick and pitch (coalesced during drag).
    public func movePianoNote(_ eventID: UUID, toTick tick: Int, semitones: Double) {
        playbackFocus = .sequencer
        let clampedSemi = min(max(semitones.rounded(), -24), 24)
        editEvent(eventID, coalesce: "piano.move") { event in
            event.tick = tick
            event.semitones = clampedSemi
        }
    }

    /// Resizes a piano-roll note's duration in ticks (coalesced during drag).
    public func resizePianoNote(_ eventID: UUID, duration: Int) {
        playbackFocus = .sequencer
        let maxDur = max(selectedPattern.lengthTicks, 30)
        let clamped = min(max(duration, 30), maxDur)
        editEvent(eventID, coalesce: "piano.resize") { event in
            event.duration = clamped
        }
    }

    /// Deletes a single piano-roll note by ID.
    public func removePianoNote(_ eventID: UUID) {
        playbackFocus = .sequencer
        editPattern { pattern in
            pattern.events.removeAll { $0.id == eventID }
        }
    }

    /// Transposes all notes of `pad` in the current pattern by `delta` semitones.
    public func transposePadNotes(pad: Int, delta: Int) {
        guard delta != 0 else { return }
        playbackFocus = .sequencer
        editPattern { pattern in
            for idx in pattern.events.indices where pattern.events[idx].pad == pad {
                pattern.events[idx].semitones = min(max(pattern.events[idx].semitones + Double(delta), -24), 24)
            }
        }
    }

    public func addPattern(duplicating source: UUID? = nil) {
        guard project.patterns.count < SamplerConstants.maxPatterns else {
            post(.info, String(localized: "最多 \(SamplerConstants.maxPatterns) 个节奏型"))
            return
        }
        let original = source.flatMap { id in project.patterns.first { $0.id == id } }
        var used = Set(project.patterns.map(\.name))
        var name = ""
        outer: for letter in "ABCDEFGH" {
            for number in 1...4 {
                name = "\(letter)\(number)"
                if used.insert(name).inserted { break outer }
            }
        }
        var pattern = Pattern(name: name, colorIndex: project.patterns.count % 8, bars: original?.bars ?? 1)
        pattern.events = (original?.events ?? []).map { event in
            var copy = event
            copy.id = UUID()
            return copy
        }
        edit { $0.patterns.append(pattern) }
        selectPattern(pattern.id)
    }

    public func removePattern(_ id: UUID) {
        guard project.patterns.count > 1 else { return }
        edit { project in
            project.patterns.removeAll { $0.id == id }
            project.arrangement.removeAll { $0.patternID == id }
        }
    }

    /// Growing repeats the existing material; shrinking keeps later bars out of the way
    /// only through undo, so it drops them.
    public func setPatternBars(_ bars: Int) {
        guard [1, 2, 4, 8].contains(bars) else { return }
        editPattern { pattern in
            let oldLength = pattern.lengthTicks
            let source = pattern.events
            pattern.bars = bars
            if pattern.lengthTicks > oldLength, !source.isEmpty {
                for repeatIndex in 1..<(pattern.lengthTicks / oldLength) {
                    pattern.events += source.map { event in
                        var copy = event
                        copy.id = UUID()
                        copy.tick += repeatIndex * oldLength
                        return copy
                    }
                }
            } else {
                let length = pattern.lengthTicks
                pattern.events.removeAll { $0.tick >= length }
            }
        }
    }

    public func clearPattern(pad: Int? = nil) {
        editPattern { pattern in
            if let pad { pattern.events.removeAll { $0.pad == pad } } else { pattern.events.removeAll() }
        }
    }

    public func quantizePattern(to grid: StepGrid, strength: Double = 1) {
        editPattern { pattern in
            let length = pattern.lengthTicks
            for index in pattern.events.indices {
                let tick = Double(pattern.events[index].tick)
                let target = (tick / Double(grid.ticks)).rounded() * Double(grid.ticks)
                pattern.events[index].tick = Int((tick + (target - tick) * strength).rounded()) % length
            }
        }
    }

    // MARK: - Source deck & workspace history

    /// Saves the current ready deck (audio, waveform, slices, selection, zoom, undo stack)
    /// into this project's workspace history so switching sources never loses editing progress.
    public func saveCurrentDeckWorkspace() {
        guard let state = deck.captureWorkspace() else { return }
        deckWorkspaces[state.key] = state
        pruneDeckWorkspaces(keepingKey: state.key)
        upsertDeckBookmark(from: state)
        deckHistoryRevision += 1
    }

    private func pruneDeckWorkspaces(keepingKey activeKey: String) {
        // Keep up to 5 long full-song buffers (>15 s) and up to 24 total workspaces in RAM.
        let longKeys = deckWorkspaces.values
            .filter { $0.buffer.duration > 15 && $0.key != activeKey }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }
        if longKeys.count > 4 {
            for old in longKeys.dropFirst(4) {
                deckWorkspaces.removeValue(forKey: old.key)
            }
        }
        if deckWorkspaces.count > 24 {
            let removable = deckWorkspaces.values
                .filter { $0.key != activeKey }
                .sorted { $0.lastUsedAt > $1.lastUsedAt }
            for old in removable.dropFirst(23) {
                deckWorkspaces.removeValue(forKey: old.key)
            }
        }
    }

    private func upsertDeckBookmark(from state: SourceDeck.WorkspaceState) {
        // Persist bookmarks for library-backed assets without polluting project undo history.
        guard let assetID = state.editingAssetID else { return }
        let subtitle = state.source.artist.isEmpty ? state.source.album : state.source.artist
        let bookmark = DeckBookmark(
            id: state.key,
            assetID: assetID,
            title: state.source.title,
            subtitle: subtitle,
            selectionLower: state.selection?.lowerBound,
            selectionUpper: state.selection?.upperBound,
            markers: state.markers,
            cursor: state.cursor,
            visibleLower: state.visible.lowerBound,
            visibleUpper: state.visible.upperBound,
            pitchSemitones: state.pitchSemitones,
            lastUsedAt: state.lastUsedAt
        )
        if let idx = project.deckBookmarks.firstIndex(where: { $0.id == bookmark.id }) {
            project.deckBookmarks[idx] = bookmark
        } else {
            project.deckBookmarks.insert(bookmark, at: 0)
            if project.deckBookmarks.count > 32 {
                project.deckBookmarks.removeLast()
            }
        }
        scheduleAutosave()
    }

    private func padBadges(forAssetID assetID: UUID?, sleeveKey: String?) -> [String] {
        var badges: [String] = []
        for pad in project.pads.indices {
            guard let id = project.pads[pad].assetID else { continue }
            let matches: Bool
            if let assetID, id == assetID {
                matches = true
            } else if let sleeveKey, let asset = library.asset(id), asset.source.sleeveKey == sleeveKey {
                matches = true
            } else {
                matches = false
            }
            if matches {
                badges.append("\(SamplerConstants.bankNames[pad / SamplerConstants.padsPerBank])\(pad % SamplerConstants.padsPerBank + 1)")
            }
        }
        return badges
    }

    /// Ordered summaries of all historical audio sources edited on the waveform deck in this project.
    public var deckWorkspaceSummaries: [DeckWorkspaceSummary] {
        _ = deckHistoryRevision
        let currentKey = deck.isReady ? deck.workspaceKey : nil
        var items: [(summary: DeckWorkspaceSummary, date: Date)] = []
        var seen = Set<String>()

        if let current = deck.captureWorkspace() {
            seen.insert(current.key)
            let subtitle = current.source.artist.isEmpty ? current.source.album : current.source.artist
            let summary = DeckWorkspaceSummary(
                id: current.key,
                title: current.source.title,
                subtitle: subtitle,
                sliceCount: current.sliceCount,
                duration: current.buffer.duration,
                isCurrent: true,
                assetID: current.editingAssetID,
                kind: current.source.kind,
                padBadges: padBadges(forAssetID: current.editingAssetID, sleeveKey: current.source.sleeveKey)
            )
            items.append((summary, Date.distantFuture))
        }

        for state in deckWorkspaces.values where seen.insert(state.key).inserted {
            let subtitle = state.source.artist.isEmpty ? state.source.album : state.source.artist
            let summary = DeckWorkspaceSummary(
                id: state.key,
                title: state.source.title,
                subtitle: subtitle,
                sliceCount: state.sliceCount,
                duration: state.buffer.duration,
                isCurrent: state.key == currentKey,
                assetID: state.editingAssetID,
                kind: state.source.kind,
                padBadges: padBadges(forAssetID: state.editingAssetID, sleeveKey: state.source.sleeveKey)
            )
            items.append((summary, state.lastUsedAt))
        }

        for bookmark in project.deckBookmarks where seen.insert(bookmark.id).inserted {
            guard let assetID = bookmark.assetID, let asset = library.asset(assetID) else { continue }
            let region = bookmark.selection ?? asset.startFrame..<asset.endFrame
            let sliceCount = SliceMath.ranges(in: region, cutAt: bookmark.markers.map(\.frame)).count
            let summary = DeckWorkspaceSummary(
                id: bookmark.id,
                title: bookmark.title,
                subtitle: bookmark.subtitle,
                sliceCount: sliceCount,
                duration: Double(asset.frameCount) / max(asset.sampleRate, 1),
                isCurrent: bookmark.id == currentKey,
                assetID: assetID,
                kind: asset.source.kind,
                padBadges: padBadges(forAssetID: assetID, sleeveKey: asset.source.sleeveKey)
            )
            items.append((summary, bookmark.lastUsedAt))
        }

        return items.sorted { $0.date > $1.date }.map(\.summary)
    }

    /// Project pad assets that haven't been opened on the deck yet, grouped by unique asset.
    public var unvisitedProjectPadAssets: [(asset: SampleAsset, padBadges: [String])] {
        let summaries = deckWorkspaceSummaries
        let knownAssetIDs = Set(summaries.compactMap(\.assetID))
        let knownSleeves = Set(
            ([deck.source?.sleeveKey].compactMap { $0 })
            + deckWorkspaces.values.map { $0.source.sleeveKey }
        )
        var order: [UUID] = []
        var padsByAsset: [UUID: [String]] = [:]
        for pad in project.pads.indices {
            guard let id = project.pads[pad].assetID,
                  !knownAssetIDs.contains(id),
                  let asset = library.asset(id),
                  !knownSleeves.contains(asset.source.sleeveKey) else { continue }
            if padsByAsset[id] == nil { order.append(id) }
            padsByAsset[id, default: []].append(
                "\(SamplerConstants.bankNames[pad / SamplerConstants.padsPerBank])\(pad % SamplerConstants.padsPerBank + 1)"
            )
        }
        return order.compactMap { id in
            guard let asset = library.asset(id) else { return nil }
            return (asset, padsByAsset[id] ?? [])
        }
    }

    /// Switches the waveform deck to a previously edited source in this project, restoring its
    /// exact slices, selection, zoom viewport and undo history.
    @discardableResult
    public func switchDeckWorkspace(id: String) -> Bool {
        if deck.isReady, deck.workspaceKey == id { return true }
        saveCurrentDeckWorkspace()

        if var cached = deckWorkspaces[id] {
            deckTask?.cancel()
            deckRequest += 1
            stopDeck()
            cached.lastUsedAt = Date()
            deckWorkspaces[id] = cached
            deck.restoreWorkspace(cached)
            deckHistoryRevision += 1
            deckRevealRevision += 1
            return true
        }
        if let bookmark = project.deckBookmarks.first(where: { $0.id == id }),
           let assetID = bookmark.assetID,
           let asset = library.asset(assetID) {
            openInDeck(asset, preserveFocus: true)
            return true
        }
        return false
    }

    /// Immediately aligns the waveform deck with a clicked pad's audio source:
    /// stays in place if already same-source, restores an existing full-source/asset workspace in 0 ms
    /// if present in history, or opens the pad's asset into the deck while saving the previous source.
    public func focusDeck(forPad pad: Int) {
        guard project.pads.indices.contains(pad),
              let assetID = project.pads[pad].assetID,
              let asset = library.asset(assetID) else { return }

        // 1. Current deck already contains this pad's audio source: keep working in place.
        if deckRange(forPad: pad) != nil {
            syncDeckAuditionFocus(forPad: pad)
            deckRevealRevision += 1
            return
        }

        // 2. Look for a saved workspace in memory covering this pad (preferring the full source over a shorter clip).
        let matchingWorkspaces = deckWorkspaces.values
            .filter { workspaceCovers(workspace: $0, pad: pad, asset: asset) }
            .sorted { lhs, rhs in
                let lhsFull = lhs.editingAssetID == nil
                let rhsFull = rhs.editingAssetID == nil
                if lhsFull != rhsFull { return lhsFull }
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
        if var best = matchingWorkspaces.first {
            saveCurrentDeckWorkspace()
            deckTask?.cancel()
            deckRequest += 1
            stopDeck()
            best.lastUsedAt = Date()
            deckWorkspaces[best.key] = best
            deck.restoreWorkspace(best)
            syncDeckAuditionFocus(forPad: pad)
            deckHistoryRevision += 1
            deckRevealRevision += 1
            return
        }

        // 3. First time viewing this pad's sample on the deck: save current source & open the pad's asset.
        openInDeck(asset, focusPad: pad, preserveFocus: true)
    }

    private func workspaceCovers(workspace: SourceDeck.WorkspaceState, pad: Int, asset: SampleAsset) -> Bool {
        let settings = project.pads[pad]
        guard asset.sampleRate > 0, settings.endFrame > settings.startFrame else { return false }
        let total = Double(workspace.buffer.frameCount)
        guard total > 0 else { return false }
        let rate = workspace.buffer.sampleRate
        let rawStart: Double
        let rawEnd: Double
        if workspace.editingAssetID == asset.id {
            let shift = workspace.cropOffsetSeconds * rate
            let ratio = rate / asset.sampleRate
            rawStart = Double(settings.startFrame) * ratio - shift
            rawEnd = Double(settings.endFrame) * ratio - shift
        } else if workspace.source.sleeveKey == asset.source.sleeveKey {
            let startSec = asset.sourceOffset + Double(settings.startFrame - asset.startFrame) / asset.sampleRate
            let durSec = Double(settings.endFrame - settings.startFrame) / asset.sampleRate
            rawStart = (startSec - workspace.cropOffsetSeconds) * rate
            rawEnd = rawStart + durSec * rate
        } else {
            return false
        }
        return rawEnd > 0 && rawStart < total && (min(rawEnd, total) - max(rawStart, 0)) >= 1
    }

    public func loadCurrentSong() {
        guard let provider = songProvider, let song = provider.currentSong else {
            post(.info, SongSourceError.nothingPlaying.localizedDescription)
            return
        }
        saveCurrentDeckWorkspace()
        let position = provider.playbackPosition
        beginDeckLoad(source: song) { progress in
            try await provider.fetchCurrentSong(progress: progress)
        } finish: { deck in
            let start = min(Int(position * deck.sampleRate), max(deck.frameCount - 1, 0))
            deck.cursor = start
        }
    }

    public func loadFile(_ url: URL) {
        saveCurrentDeckWorkspace()
        let source = SourceInfo(kind: .imported, title: url.deletingPathExtension().lastPathComponent,
                                originalFileName: url.lastPathComponent)
        beginDeckLoad(source: source) { _ in
            await AudioMetadata.describe(url, fallback: source)
        } finish: { _ in }
    }

    /// Puts a stored sample on the bench to change its boundaries or slices.
    public func openInDeck(_ asset: SampleAsset, focusPad: Int? = nil, preserveFocus: Bool = false) {
        saveCurrentDeckWorkspace()
        if !preserveFocus { playbackFocus = .deck }
        let existingBookmark = project.deckBookmarks.first(where: { $0.assetID == asset.id })
        let coverURL = library.coverURL(for: asset.source)
        deckTask?.cancel()
        deckRequest += 1
        let request = deckRequest
        stopDeck()
        deck.reset(source: asset.source, phase: .analyzing)
        deckTask = Task { [weak self] in
            guard let self else { return }
            do {
                let artwork = await Task.detached(priority: .utility) {
                    coverURL.flatMap { try? Data(contentsOf: $0) }
                }.value
                let buffer = try await library.buffer(for: asset.id)
                guard request == deckRequest, !Task.isCancelled else { return }
                deck.artworkData = artwork
                await analyze(buffer, request: request) { deck in
                    deck.editingAssetID = asset.id
                    if let bookmark = existingBookmark {
                        deck.setMarkers(bookmark.markers, selection: bookmark.selection)
                        deck.cursor = min(max(bookmark.cursor, 0), buffer.frameCount)
                        if let vis = bookmark.visible { deck.visible = vis }
                        deck.setPitch(bookmark.pitchSemitones, recordUndo: false)
                    } else {
                        let initialSelection: Range<Int>? = asset.slices.isEmpty && asset.startFrame == 0 && asset.endFrame == asset.frameCount
                            ? nil
                            : asset.startFrame..<asset.endFrame
                        deck.setMarkers(asset.slices, selection: initialSelection)
                    }
                    if let focusPad, self.project.pads.indices.contains(focusPad) {
                        let ps = self.project.pads[focusPad]
                        deck.setPitch(ps.semitones + ps.cents / 100.0, recordUndo: false)
                    }
                    if let bpm = asset.bpm {
                        deck.tempo = TempoEstimate(bpm: bpm, confidence: 1, firstBeatFrame: Double(asset.startFrame))
                    }
                }
                guard request == deckRequest, !Task.isCancelled else { return }
                if let focusPad {
                    syncDeckAuditionFocus(forPad: focusPad)
                    deckRevealRevision += 1
                }
                saveCurrentDeckWorkspace()
            } catch is CancellationError {
            } catch {
                guard request == deckRequest else { return }
                deck.phase = .failed(error.localizedDescription)
            }
        }
    }

    public func loadTake(_ take: SampleBuffer, title: String) {
        saveCurrentDeckWorkspace()
        playbackFocus = .deck
        let source = SourceInfo(kind: .recorded, title: title, duration: take.duration)
        deckTask?.cancel()
        deckRequest += 1
        let request = deckRequest
        stopDeck()
        deck.reset(source: source, phase: .analyzing)
        deckTask = Task { [weak self] in await self?.analyze(take, request: request) { _ in } }
    }

    private func beginDeckLoad(source: SourceInfo,
                               fetch: @escaping (@escaping @Sendable (Double?) -> Void) async throws -> FetchedSong,
                               finish: @escaping (SourceDeck) -> Void) {
        playbackFocus = .deck
        deckTask?.cancel()
        deckRequest += 1
        let request = deckRequest
        stopDeck()
        deck.reset(source: source, phase: .fetching(nil))
        let report: @Sendable (Double?) -> Void = { [weak self] value in
            Task { @MainActor in self?.deckProgressed(value, request: request) }
        }
        deckTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fetched = try await fetch(report)
                defer { if fetched.isTemporary { try? FileManager.default.removeItem(at: fetched.fileURL) } }
                guard request == deckRequest else { return }
                deck.source = fetched.source
                deck.artworkData = fetched.artworkData
                deck.phase = .analyzing
                let decoder = Task.detached(priority: .userInitiated) { try AudioFiles.decode(fetched.fileURL) }
                let buffer = try await withTaskCancellationHandler { try await decoder.value } onCancel: { decoder.cancel() }
                await analyze(buffer, request: request, finish: finish)
            } catch is CancellationError {
            } catch {
                guard request == deckRequest else { return }
                deck.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func deckProgressed(_ value: Double?, request: Int) {
        guard request == deckRequest, case .fetching = deck.phase else { return }
        deck.phase = .fetching(value)
    }

    private func analyze(_ buffer: SampleBuffer, request: Int, finish: @escaping (SourceDeck) -> Void) async {
        let waveform = await Task.detached(priority: .userInitiated) { await WaveformPyramid.build(buffer) }.value
        guard request == deckRequest, !Task.isCancelled else { return }
        deck.setAudio(buffer, waveform: waveform)
        engine.setDeckBuffer(buffer)
        finish(deck)
        // Usable from here on; tempo, key and onsets fill in as they arrive.
        deck.phase = .ready
        saveCurrentDeckWorkspace()
        let onsets = await Task.detached(priority: .userInitiated) { await MusicAnalysis.onsets(buffer) }.value
        guard request == deckRequest, !Task.isCancelled else { return }
        deck.onsets = onsets
        async let tempo = Task.detached(priority: .utility) { await MusicAnalysis.tempo(buffer, onsets: onsets) }.value
        async let key = Task.detached(priority: .utility) { await MusicAnalysis.key(buffer) }.value
        let (foundTempo, foundKey) = await (tempo, key)
        guard request == deckRequest, !Task.isCancelled else { return }
        if deck.tempo == nil { deck.tempo = foundTempo }
        deck.key = foundKey
        saveCurrentDeckWorkspace()
    }

    public func setDeckBPM(_ bpm: Double) {
        deck.tempo = TempoEstimate(bpm: bpm, confidence: 1,
                                   firstBeatFrame: deck.tempo?.firstBeatFrame ?? Double(deck.cursor))
    }

    /// Sets the waveform deck's real-time pitch shift (-24...24 st). When editing a pad's own
    /// standalone sample on the deck, also keeps that pad (and its group) in sync.
    public func setDeckPitch(_ semitones: Double, syncEditingPad: Bool = true) {
        guard deck.isReady else { return }
        playbackFocus = .deck
        deck.setPitch(semitones)
        if syncEditingPad,
           let editID = deck.editingAssetID,
           project.pads.indices.contains(selectedPad),
           project.pads[selectedPad].assetID == editID {
            let clamped = deck.pitchSemitones
            let whole = clamped.rounded()
            let cents = ((clamped - whole) * 100).rounded()
            mergeNextProjectEditWithDeck = true
            editPad(selectedPad, coalesce: "deck.pitch", syncGroup: true) { pad in
                pad.semitones = whole
                pad.cents = cents
            }
        }
    }

    public func toggleDeck() { isDeckPlaying ? stopDeck() : playDeck() }

    /// Auditions the explicit range, the last previewed slice, the selection, or from the cursor.
    public func playDeck(_ range: Range<Int>? = nil, loop: Bool? = nil) {
        guard deck.isReady else { return }
        playbackFocus = .deck
        songProvider?.pausePlayback()
        let activeSliceRange: Range<Int>? = {
            if let idx = deck.previewedSliceIndex, deck.slices.indices.contains(idx) {
                return deck.slices[idx]
            }
            if let custom = deck.lastAuditionedRange,
               custom.lowerBound >= 0, custom.upperBound <= deck.frameCount, custom.count > 0 {
                return custom
            }
            return nil
        }()
        let target = range
            ?? activeSliceRange
            ?? deck.selection
            ?? min(deck.cursor, max(deck.frameCount - 1, 0))..<deck.frameCount
        let hasBoundedTarget = range != nil || activeSliceRange != nil || deck.selection != nil
        let shouldLoop = loop ?? (deck.isLooping && hasBoundedTarget)
        engine.playDeck(target, loop: shouldLoop)
    }

    /// Previews a single slice (0-based index) directly from the waveform deck and arms it for Space replay.
    @discardableResult
    public func previewSlice(at index: Int) -> Bool {
        guard deck.isReady else { return false }
        let slices = deck.slices
        guard slices.indices.contains(index) else { return false }
        deck.previewedSliceIndex = index
        deck.lastAuditionedRange = nil
        deck.cursor = slices[index].lowerBound
        playDeck(slices[index], loop: false)
        return true
    }

    /// Remembers the deck slice corresponding to a manually triggered same-source pad so Space replays it.
    private func syncDeckAuditionFocus(forPad pad: Int) {
        guard let range = deckRange(forPad: pad) else { return }
        let lo = Int(range.lowerBound.rounded())
        let hi = Int(range.upperBound.rounded())
        guard hi > lo else { return }
        let slices = deck.slices
        let tol = max(Int(deck.sampleRate * 0.012), 128)
        if let exact = slices.firstIndex(where: { abs($0.lowerBound - lo) <= tol && abs($0.upperBound - hi) <= tol }) {
            deck.previewedSliceIndex = exact
            deck.lastAuditionedRange = nil
        } else {
            let mid = (lo + hi) / 2
            if slices.count > 1, let containing = slices.firstIndex(where: { $0.contains(mid) }) {
                deck.previewedSliceIndex = containing
                deck.lastAuditionedRange = nil
            } else {
                deck.previewedSliceIndex = nil
                deck.lastAuditionedRange = lo..<hi
            }
        }
    }

    /// A pad boundary linked to a slice boundary on the waveform deck.
    public struct LinkedPadBoundary: Equatable, Sendable {
        public enum Edge: Equatable, Sendable { case start, end }
        public let pad: Int
        public let assetID: UUID
        public let edge: Edge
    }

    public enum DeckBoundaryKind: Sendable { case sliceMarker, regionStart, regionEnd }

    /// Finds all pads sharing the current waveform deck's source whose start or end aligns with `deckFrame`.
    public func linkedPadBoundaries(atDeckFrame deckFrame: Int, kind: DeckBoundaryKind) -> [LinkedPadBoundary] {
        guard deck.isReady, deck.frameCount > 0 else { return [] }
        let tolerance = max(deck.sampleRate * 0.008, 128)
        var results: [LinkedPadBoundary] = []
        for pad in project.pads.indices {
            guard let assetID = project.pads[pad].assetID,
                  let range = deckRange(forPad: pad) else { continue }
            let target = Double(deckFrame)
            let matchesStart = abs(range.lowerBound - target) <= tolerance
            let matchesEnd = abs(range.upperBound - target) <= tolerance
            switch kind {
            case .sliceMarker:
                if matchesEnd {
                    results.append(LinkedPadBoundary(pad: pad, assetID: assetID, edge: .end))
                }
                if matchesStart {
                    results.append(LinkedPadBoundary(pad: pad, assetID: assetID, edge: .start))
                }
            case .regionStart:
                if matchesStart {
                    results.append(LinkedPadBoundary(pad: pad, assetID: assetID, edge: .start))
                }
            case .regionEnd:
                if matchesEnd {
                    results.append(LinkedPadBoundary(pad: pad, assetID: assetID, edge: .end))
                }
            }
        }
        return results
    }

    /// Drag session for directly adjusting a selected pad's start or end edge on the waveform deck.
    public struct PadDeckEdgeDrag: Sendable {
        public enum Edge: Equatable, Sendable { case start, end }
        public let pad: Int
        public let assetID: UUID
        public let edge: Edge
        public let linkedMarkerID: UUID?
        public let linksRegionStart: Bool
        public let linksRegionEnd: Bool
        public let linkedPads: [LinkedPadBoundary]
        public let firstSliceUpperLimit: Int?
    }

    /// Captures how a selected pad's start or end boundary connects to the current waveform deck
    /// (either aligned with a shared slice marker / selection edge, or trimming this pad directly).
    public func beginPadDeckEdgeDrag(pad: Int, edge: PadDeckEdgeDrag.Edge, anchorDeckFrame: Int) -> PadDeckEdgeDrag? {
        guard deck.isReady, project.pads.indices.contains(pad),
              let assetID = project.pads[pad].assetID,
              deckRange(forPad: pad) != nil else { return nil }

        let tol = max(Int(deck.sampleRate * 0.008), 128)
        let selfBinding = LinkedPadBoundary(pad: pad, assetID: assetID, edge: edge == .start ? .start : .end)

        // 1. Check if this edge sits on a shared slice marker on the waveform deck.
        if let marker = deck.markers.min(by: { abs($0.frame - anchorDeckFrame) < abs($1.frame - anchorDeckFrame) }),
           abs(marker.frame - anchorDeckFrame) <= tol {
            var bindings = linkedPadBoundaries(atDeckFrame: marker.frame, kind: .sliceMarker)
            if !bindings.contains(selfBinding) { bindings.append(selfBinding) }
            return PadDeckEdgeDrag(
                pad: pad, assetID: assetID, edge: edge,
                linkedMarkerID: marker.id,
                linksRegionStart: false, linksRegionEnd: false,
                linkedPads: bindings, firstSliceUpperLimit: nil
            )
        }

        // 2. Check if this edge aligns with the deck's active selection start/end (when sliced or selected).
        let region = deck.activeRegion
        if edge == .start, (deck.selection != nil || deck.slices.count > 1),
           abs(region.lowerBound - anchorDeckFrame) <= tol {
            var bindings = linkedPadBoundaries(atDeckFrame: region.lowerBound, kind: .regionStart)
            if !bindings.contains(selfBinding) { bindings.append(selfBinding) }
            return PadDeckEdgeDrag(
                pad: pad, assetID: assetID, edge: edge,
                linkedMarkerID: nil,
                linksRegionStart: true, linksRegionEnd: false,
                linkedPads: bindings,
                firstSliceUpperLimit: deck.slices.first?.upperBound ?? region.upperBound
            )
        }
        if edge == .end, deck.selection != nil,
           abs(region.upperBound - anchorDeckFrame) <= tol {
            var bindings = linkedPadBoundaries(atDeckFrame: region.upperBound, kind: .regionEnd)
            if !bindings.contains(selfBinding) { bindings.append(selfBinding) }
            return PadDeckEdgeDrag(
                pad: pad, assetID: assetID, edge: edge,
                linkedMarkerID: nil,
                linksRegionStart: false, linksRegionEnd: true,
                linkedPads: bindings, firstSliceUpperLimit: nil
            )
        }

        // 3. Standalone pad edge (e.g., single-shot drum or manually trimmed chop): edit this pad directly.
        return PadDeckEdgeDrag(
            pad: pad, assetID: assetID, edge: edge,
            linkedMarkerID: nil,
            linksRegionStart: false, linksRegionEnd: false,
            linkedPads: [selfBinding], firstSliceUpperLimit: nil
        )
    }

    /// Updates a pad start/end drag on the waveform deck, moving any linked deck marker/sibling pad
    /// in sync or directly trimming the standalone pad. Returns `true` if the stored handle limit was hit.
    @discardableResult
    public func updatePadDeckEdgeDrag(_ drag: PadDeckEdgeDrag, toDeckFrame targetFrame: Int) -> Bool {
        guard deck.isReady else { return false }
        let hitLimit: Bool
        if let markerID = drag.linkedMarkerID {
            deck.moveMarker(markerID, to: targetFrame)
            let moved = deck.markers.first(where: { $0.id == markerID })?.frame ?? targetFrame
            hitLimit = applyDeckBoundaryMove(
                bindings: drag.linkedPads,
                toDeckFrame: moved,
                coalesceKey: "pad.edge.\(markerID.uuidString)",
                linkWithDeck: true
            )
        } else if drag.linksRegionStart {
            deck.moveFirstSliceStart(to: targetFrame, upperLimit: drag.firstSliceUpperLimit, clearSelectionAtZero: false)
            hitLimit = applyDeckBoundaryMove(
                bindings: drag.linkedPads,
                toDeckFrame: deck.activeRegion.lowerBound,
                coalesceKey: "pad.edge.regionStart",
                linkWithDeck: true
            )
            deckSelectionChanged()
        } else if drag.linksRegionEnd {
            let lower = deck.activeRegion.lowerBound
            let clamped = min(max(targetFrame, lower + deck.minimumSliceFrames), deck.frameCount)
            deck.select(lower..<clamped)
            hitLimit = applyDeckBoundaryMove(
                bindings: drag.linkedPads,
                toDeckFrame: deck.activeRegion.upperBound,
                coalesceKey: "pad.edge.regionEnd",
                linkWithDeck: true
            )
            deckSelectionChanged()
        } else {
            hitLimit = applyDeckBoundaryMove(
                bindings: drag.linkedPads,
                toDeckFrame: targetFrame,
                coalesceKey: "pad.\(drag.pad).\(drag.edge == .start ? "start" : "end")",
                linkWithDeck: false
            )
        }
        // Keep Spacebar replay locked onto the pad's updated region.
        if let updatedRange = deckRange(forPad: drag.pad) {
            let lo = Int(updatedRange.lowerBound.rounded())
            let hi = Int(updatedRange.upperBound.rounded())
            if hi > lo, deck.previewedSliceIndex == nil {
                deck.lastAuditionedRange = lo..<hi
                deck.cursor = lo
            }
        }
        return hitLimit
    }

    /// Applies a moved waveform deck boundary frame to all linked pads in one undo step (optionally paired with the deck edit).
    /// Returns `true` if any pad hit its stored sample handle limit (3 s outside original saved region).
    @discardableResult
    public func applyDeckBoundaryMove(bindings: [LinkedPadBoundary], toDeckFrame newDeckFrame: Int,
                                      coalesceKey: String, linkWithDeck: Bool = true) -> Bool {
        guard !bindings.isEmpty, deck.isReady else { return false }
        var hitHandleLimit = false
        let deckRate = deck.sampleRate
        let cropOffset = deck.cropOffsetSeconds
        let editingID = deck.editingAssetID
        let newDeckSec = cropOffset + Double(newDeckFrame) / deckRate

        var updates: [(pad: Int, edge: LinkedPadBoundary.Edge, frame: Int, maxFrame: Int, gap: Int)] = []
        for binding in bindings {
            guard project.pads.indices.contains(binding.pad),
                  project.pads[binding.pad].assetID == binding.assetID,
                  let asset = library.asset(binding.assetID), asset.sampleRate > 0 else { continue }
            let rawAssetFrame: Int
            if editingID == asset.id {
                let absDeckFrames = Double(newDeckFrame) + cropOffset * deckRate
                rawAssetFrame = Int((absDeckFrames * (asset.sampleRate / deckRate)).rounded())
            } else {
                rawAssetFrame = asset.startFrame + Int(((newDeckSec - asset.sourceOffset) * asset.sampleRate).rounded())
            }
            if rawAssetFrame < 0 || rawAssetFrame > asset.frameCount {
                hitHandleLimit = true
            }
            let gap = max(Int(asset.sampleRate * 0.005), 1)
            updates.append((binding.pad, binding.edge, rawAssetFrame, asset.frameCount, gap))
        }
        guard !updates.isEmpty else { return false }

        if linkWithDeck {
            mergeNextProjectEditWithDeck = true
        }
        edit(coalesce: "deck.boundary.\(coalesceKey)") { project in
            for item in updates {
                var settings = project.pads[item.pad]
                switch item.edge {
                case .start:
                    let maxStart = max(settings.endFrame - item.gap, 0)
                    settings.startFrame = min(max(item.frame, 0), maxStart)
                case .end:
                    let minEnd = min(settings.startFrame + item.gap, item.maxFrame)
                    settings.endFrame = min(max(item.frame, minEnd), item.maxFrame)
                }
                project.pads[item.pad] = settings
            }
        }
        return hitHandleLimit
    }

    /// Steps to and previews the previous (`delta < 0`) or next (`delta > 0`) slice on the deck.
    @discardableResult
    public func previewAdjacentSlice(delta: Int) -> Bool {
        guard deck.isReady else { return false }
        let slices = deck.slices
        guard !slices.isEmpty else { return false }
        let nextIndex: Int
        if let current = deck.previewedSliceIndex, slices.indices.contains(current) {
            nextIndex = (current + delta + slices.count) % slices.count
        } else {
            nextIndex = delta >= 0 ? 0 : slices.count - 1
        }
        return previewSlice(at: nextIndex)
    }

    /// Crops the waveform deck audio down to the current selection (undoable via `deck.undo()`).
    @discardableResult
    public func cropDeckToSelection() async -> Bool {
        guard deck.canCrop, let buffer = deck.buffer, let region = deck.selection else { return false }
        playbackFocus = .deck
        stopDeck()
        let cropped = buffer.slice(region)
        let waveform = await Task.detached(priority: .userInitiated) {
            await WaveformPyramid.build(cropped)
        }.value
        guard deck.buffer === buffer, deck.selection == region else { return false }
        deck.applyCrop(buffer: cropped, waveform: waveform, region: region)
        post(.success, String(localized: "已裁剪至 \(String(format: "%.2f", cropped.duration)) 秒（⌘Z 可撤销）"))
        return true
    }

    /// Maps a pad's active region into the current waveform deck's frame coordinates when
    /// the pad plays a slice from the same audio source currently loaded on the deck.
    public func deckRange(forPad pad: Int) -> Range<Double>? {
        guard deck.isReady, deck.frameCount > 0, project.pads.indices.contains(pad) else { return nil }
        let settings = project.pads[pad]
        guard let assetID = settings.assetID, let asset = library.asset(assetID),
              asset.sampleRate > 0, settings.endFrame > settings.startFrame else { return nil }

        let total = Double(deck.frameCount)
        let rawStart: Double
        let rawEnd: Double
        if deck.editingAssetID == asset.id {
            let shift = deck.cropOffsetSeconds * deck.sampleRate
            let ratio = deck.sampleRate / asset.sampleRate
            rawStart = Double(settings.startFrame) * ratio - shift
            rawEnd = Double(settings.endFrame) * ratio - shift
        } else if let deckSource = deck.source, asset.source.sleeveKey == deckSource.sleeveKey {
            let startSec = asset.sourceOffset + Double(settings.startFrame - asset.startFrame) / asset.sampleRate
            let durationSec = Double(settings.endFrame - settings.startFrame) / asset.sampleRate
            rawStart = (startSec - deck.cropOffsetSeconds) * deck.sampleRate
            rawEnd = rawStart + durationSec * deck.sampleRate
        } else {
            return nil
        }

        guard rawEnd > 0, rawStart < total else { return nil }
        let clampedStart = min(max(rawStart, 0), total)
        let clampedEnd = min(max(rawEnd, clampedStart), total)
        guard clampedEnd - clampedStart >= 1 else { return nil }
        return clampedStart..<clampedEnd
    }

    public func stopDeck() { engine.stopDeck() }

    /// Keeps a running audition in step while the selection is dragged.
    public func deckSelectionChanged() {
        guard isDeckPlaying, let selection = deck.selection else { return }
        engine.setDeckRange(selection, loop: deck.isLooping)
    }

    public var suggestedSampleName: String {
        guard let source = deck.source else { return String(localized: "采样") }
        let existing = library.assets.filter { $0.source.sleeveKey == source.sleeveKey }.count
        return "\(source.title) \(existing + 1)"
    }

    /// Stores the active region with its markers. Re-saves in place when editing a sample.
    @discardableResult
    public func saveSample(name: String? = nil, tags: [String]? = nil) async -> SampleAsset? {
        guard let buffer = deck.buffer, let source = deck.source else { return nil }
        let region = deck.activeRegion
        let markers = deck.markers.filter { $0.frame > region.lowerBound && $0.frame < region.upperBound }
        if let id = deck.editingAssetID, let waveform = deck.waveform {
            let bpm = deck.tempo?.bpm
            library.update(id) { asset in
                asset.sourceOffset += Double(region.lowerBound - asset.startFrame) / asset.sampleRate
                asset.startFrame = region.lowerBound
                asset.endFrame = region.upperBound
                asset.slices = markers
                asset.bpm = bpm ?? asset.bpm
                asset.overview = waveform.overview(in: region, count: 96)
                if let name { asset.name = name }
                if let tags { asset.tags = tags }
            }
            post(.success, String(localized: "已更新采样"))
            return library.asset(id)
        }
        do {
            let absoluteOffset = deck.cropOffsetSeconds + Double(region.lowerBound) / buffer.sampleRate
            let asset = try await library.add(SampleDraft(
                name: name ?? suggestedSampleName, source: source, buffer: buffer, region: region,
                slices: markers, bpm: deck.tempo?.bpm, key: deck.key?.key, tags: tags ?? [],
                artworkData: deck.artworkData, sourceOffset: absoluteOffset))
            post(.success, String(localized: "已存入唱片箱：\(asset.name)"))
            return asset
        } catch {
            post(.failure, error.localizedDescription)
            return nil
        }
    }

    /// Saves the active region and lays its slices out from `pad`.
    public func sendSlicesToPads(startingAt pad: Int? = nil, chokeGroup: Int? = nil) async {
        guard let asset = await saveSample() else { return }
        let start = pad ?? bank * SamplerConstants.padsPerBank
        let pitch: Double? = deck.pitchSemitones != 0 ? deck.pitchSemitones : nil
        let count = assignSlices(of: asset, startingAt: start, chokeGroup: chokeGroup, pitchSemitones: pitch)
        deck.isSlicePreviewMode = false
        saveCurrentDeckWorkspace()
        if asset.sliceRanges.count > count {
            post(.info, String(localized: "打击垫只放得下前 \(count) 个切片"))
        } else if let chokeGroup, chokeGroup > 0 {
            post(.success, String(localized: "已分组到打击垫（组 \(chokeGroup)，发声互斥且参数同步）"))
        } else {
            post(.success, String(localized: "已不分组铺到打击垫（各垫独立发声）"))
        }
    }

    // MARK: - Import

    /// Files dropped on a pad: stored in the library, then placed from that pad on.
    public func importFiles(_ urls: [URL], toPad pad: Int? = nil) async {
        let report = await library.importFiles(urls)
        if let pad {
            for (offset, asset) in report.added.enumerated() where pad + offset < SamplerConstants.padCount {
                assign(asset, to: pad + offset)
            }
        }
        if let failure = report.failures.first {
            post(.failure, report.failures.count == 1
                 ? String(localized: "\(failure.name) 导入失败：\(failure.reason)")
                 : String(localized: "\(report.failures.count) 个文件导入失败"))
        } else if !report.added.isEmpty {
            post(.success, String(localized: "已导入 \(report.added.count) 个采样"))
        }
    }

    // MARK: - Export

    public func export(_ request: ExportRequest, to directory: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        while true {
            let pending = Array(padTasks.values)
            let snapshotGenerations = padGeneration
            for task in pending { await task.value }
            if padGeneration == snapshotGenerations { break }
        }
        var sources = padSources
        for pad in sources.keys { sources[pad]?.name = padName(pad) }
        let project = project
        let pads = sources
        let worker = Task.detached(priority: .userInitiated) {
            try await ProjectExporter.export(project, pads: pads, request: request, to: directory, progress: progress)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: - Projects

    private static let lastProjectKey = "sampler.lastProjectID"

    private func restoreLastProject() {
        guard let text = UserDefaults.standard.string(forKey: Self.lastProjectKey), let id = UUID(uuidString: text),
              let saved = try? store.load(id) else {
            applyStarterKit()
            return
        }
        adopt(saved)
    }

    private func applyStarterKit() {
        let factory = library.assets.filter { $0.source.kind == .factory }
        guard project.pads.allSatisfy(\.isEmpty), let first = factory.map(\.source.album).sorted().first else { return }
        let kit = factory.filter { $0.source.album == first }.sorted { $0.sourceOffset < $1.sourceOffset }
        let chokeGroups = Dictionary(uniqueKeysWithValues: kit.compactMap { asset -> (UUID, Int)? in
            let slot = Int(asset.sourceOffset.rounded())
            let group = DrumDSP.chokeGroup(pad: slot)
            return group > 0 ? (asset.id, group) : nil
        })
        loadKit(kit, bank: 0, chokeGroups: chokeGroups)
        history.removeAll()
        canUndo = false
    }

    private func adopt(_ next: SamplerProject) {
        stop()
        project = next
        deckWorkspaces.removeAll()
        deckHistoryRevision += 1
        history.removeAll()
        future.removeAll()
        canUndo = false
        canRedo = false
        lastEdit = nil
        selectedPatternID = next.patterns[0].id
        sequencerStartTick = 0
        selectedPad = 0
        UserDefaults.standard.set(next.id.uuidString, forKey: Self.lastProjectKey)
        pushWholeProject()
    }

    public func newProject() {
        saveNow()
        adopt(SamplerProject(name: String(localized: "未命名工程")))
        applyStarterKit()
    }

    public func openProject(_ id: UUID) {
        saveNow()
        do { adopt(try store.load(id)) } catch { post(.failure, error.localizedDescription) }
    }

    public func renameProject(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit { $0.name = trimmed }
    }

    public func duplicateProject() {
        saveNow()
        var copy = project
        copy.id = UUID()
        copy.name = String(localized: "\(project.name) 副本")
        copy.createdAt = Date()
        adopt(copy)
        saveNow()
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    public func saveNow() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard library.isLoaded else { return }
        store.save(project)
        UserDefaults.standard.set(project.id.uuidString, forKey: Self.lastProjectKey)
    }

    /// Blocks until everything is on disk. Call before the app quits.
    public func flush() {
        saveNow()
        store.flush()
        library.flush()
    }

    // MARK: - MIDI

    private func updateRouting() {
        let offset = bank * SamplerConstants.padsPerBank
        let keyPad = selectedPad
        let crateActive = page == .crate
        routing.withLock {
            $0.padOffset = offset
            $0.keyPad = keyPad
            $0.isCratePage = crateActive
        }
    }

    private func connectMIDI() {
        let routing = routing
        let engine = engine
        midi.realtimeHandler = { event in
            guard routing.withLock({ $0.enabled }) else { return }
            switch event {
            case .padDown(let index, let velocity):
                let pad = routing.withLock { live -> Int in
                    guard !live.isCratePage, live.heldPads.indices.contains(index) else { return -1 }
                    live.heldPads[index] = live.padOffset + index
                    return live.heldPads[index]
                }
                if pad >= 0 { engine.trigger(pad: pad, velocity: velocity, source: .midi) }
            case .padUp(let index):
                let pad = routing.withLock { live -> Int in
                    guard live.heldPads.indices.contains(index) else { return -1 }
                    defer { live.heldPads[index] = -1 }
                    return live.heldPads[index]
                }
                if pad >= 0 { engine.release(pad: pad, source: .midi) }
            case .keyDown(let note, let velocity):
                let pad = routing.withLock { live -> Int in
                    guard live.heldKeys.indices.contains(note) else { return -1 }
                    live.heldKeys[note] = live.keyPad
                    return live.keyPad
                }
                if pad >= 0 { engine.trigger(pad: pad, velocity: velocity, semitones: Double(note - 60), source: .midi) }
            case .keyUp(let note):
                let pad = routing.withLock { live -> Int in
                    guard live.heldKeys.indices.contains(note) else { return -1 }
                    defer { live.heldKeys[note] = -1 }
                    return live.heldKeys[note]
                }
                if pad >= 0 { engine.release(pad: pad, semitones: Double(note - 60), source: .midi) }
            case .joystickX(let value):
                engine.setBend(semitones: value * 2)
            case .disconnected:
                let (padsToRelease, keysToRelease) = routing.withLock { live -> ([Int], [(Int, Int)]) in
                    var pads: [Int] = []
                    for i in live.heldPads.indices where live.heldPads[i] >= 0 {
                        pads.append(live.heldPads[i])
                        live.heldPads[i] = -1
                    }
                    var keys: [(Int, Int)] = []
                    for note in live.heldKeys.indices where live.heldKeys[note] >= 0 {
                        keys.append((live.heldKeys[note], note))
                        live.heldKeys[note] = -1
                    }
                    return (pads, keys)
                }
                for pad in padsToRelease { engine.release(pad: pad, source: .midi) }
                for (pad, note) in keysToRelease {
                    engine.release(pad: pad, semitones: Double(note - 60), source: .midi)
                }
                engine.setBend(semitones: 0)
            default:
                break
            }
        }
        midi.onEvent = { [weak self] event in self?.handleMIDI(event) }
    }

    /// Set by the crate while it is on screen, so knobs and pads browse records there.
    @ObservationIgnored public var crateControl: ((MIDIControlEvent) -> Bool)?
    @ObservationIgnored private var crateControlToken: UUID?

    /// Registers a crate MIDI handler and returns an ownership token so overlapping page
    /// transitions cannot clear a newer view's handler.
    @discardableResult
    public func registerCrateControl(_ handler: @escaping (MIDIControlEvent) -> Bool) -> UUID {
        let token = UUID()
        crateControlToken = token
        crateControl = handler
        return token
    }

    public func unregisterCrateControl(_ token: UUID) {
        guard crateControlToken == token else { return }
        crateControlToken = nil
        crateControl = nil
    }

    /// Fires for every message from the controller, knobs and joystick included.
    @ObservationIgnored public var onMIDIActivity: (() -> Void)?

    private func handleMIDI(_ event: MIDIControlEvent) {
        if event != .disconnected { onMIDIActivity?() }
        if page == .crate, crateControl?(event) == true { return }
        switch event {
        case .padDown(let index, _):
            selectPad(bank * SamplerConstants.padsPerBank + index)
        case .knob(let index, let value, let delta):
            turnKnob(index, value: value, delta: delta)
        case .joystickY(let value):
            // A performance gesture that springs back, so it stays out of the document and undo.
            var master = project.master
            master.djFilter = min(max(master.djFilter + value, -1), 1)
            engine.setMaster(KernelMapping.master(master))
        case .disconnected:
            engine.setBend(semitones: 0)
            engine.setMaster(KernelMapping.master(project.master))
        default:
            break
        }
    }

    /// Endless encoders report absolute positions that know nothing about on-screen changes.
    /// The move is scaled by the distance left on each side, so values never jump and both
    /// reach their limits together.
    private func turnKnob(_ index: Int, value: Double, delta: Double) {
        guard let parameter = knobPage.parameters[safe: index], delta != 0 else {
            return
        }
        let current = parameter.normalized(in: self)
        let previous = value - delta
        let next: Double
        if delta > 0 {
            next = previous >= 1 ? 1 : current + (1 - current) * delta / (1 - previous)
        } else {
            next = previous <= 0 ? 0 : current + current * delta / previous
        }
        parameter.setNormalized(min(max(next, 0), 1), in: self)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
