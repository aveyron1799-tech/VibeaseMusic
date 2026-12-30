import Foundation
import Observation

public enum SnapMode: String, CaseIterable, Codable, Sendable { case off, zeroCrossing, transient, beat }

/// The song or file currently on the bench: its audio, analysis, selection and slice markers.
@MainActor
@Observable
public final class SourceDeck {
    public enum Phase: Equatable {
        case empty
        /// 0...1, or `nil` when the size is unknown.
        case fetching(Double?)
        case analyzing
        case ready
        case failed(String)
    }

    public internal(set) var phase: Phase = .empty
    public internal(set) var source: SourceInfo?
    public internal(set) var artworkData: Data?
    @ObservationIgnored public internal(set) var buffer: SampleBuffer?
    @ObservationIgnored public internal(set) var waveform: WaveformPyramid?
    /// Bumped whenever `waveform` changes, so drawing code can key its cache on it.
    public internal(set) var waveformRevision = 0
    public internal(set) var onsets: [Onset] = []
    public internal(set) var tempo: TempoEstimate?
    public internal(set) var key: KeyEstimate?
    /// Set when the bench is editing a stored sample instead of a song.
    public internal(set) var editingAssetID: UUID?
    /// Cumulative offset (seconds) removed from the start of the original source via cropping.
    public internal(set) var cropOffsetSeconds: TimeInterval = 0
    /// Real-time varispeed pitch shift applied to deck auditioning (-24...24 st) and inherited by pads when sent.
    public internal(set) var pitchSemitones: Double = 0

    /// Frames on screen.
    public var visible: Range<Double> = 0..<1
    public internal(set) var selection: Range<Int>?
    public internal(set) var markers: [SliceMarker] = []
    /// Where audition starts when nothing is selected.
    public var cursor = 0
    public var snap: SnapMode = .transient
    public var isLooping = true
    /// While on, hitting a pad during audition drops a marker at the playhead.
    public var isLiveChop = false {
        didSet { if isLiveChop { isSlicePreviewMode = false } }
    }
    /// While on, pad keys (Z–4) preview slices 1–16 directly from the waveform deck.
    public var isSlicePreviewMode = false {
        didSet { if isSlicePreviewMode { isLiveChop = false } }
    }
    /// Most recently previewed / active slice index (0-based) for ← / → stepping and Space replay.
    public var previewedSliceIndex: Int?
    /// Explicit audition range remembered when a custom pad region is played on the deck.
    public var lastAuditionedRange: Range<Int>?

    struct Snapshot {
        var selection: Range<Int>?
        var markers: [SliceMarker]
        var buffer: SampleBuffer?
        var waveform: WaveformPyramid?
        var onsets: [Onset]
        var tempo: TempoEstimate?
        var editingAssetID: UUID?
        var cropOffsetSeconds: TimeInterval
        var pitchSemitones: Double
    }

    /// Complete restorable state of a deck source so the user can bounce between pads and
    /// historical songs without losing slices, selection, zoom viewport or undo history.
    struct WorkspaceState {
        var key: String
        var source: SourceInfo
        var artworkData: Data?
        var buffer: SampleBuffer
        var waveform: WaveformPyramid
        var onsets: [Onset]
        var tempo: TempoEstimate?
        var keyEstimate: KeyEstimate?
        var editingAssetID: UUID?
        var cropOffsetSeconds: TimeInterval
        var pitchSemitones: Double
        var visible: Range<Double>
        var selection: Range<Int>?
        var markers: [SliceMarker]
        var cursor: Int
        var snap: SnapMode
        var isLooping: Bool
        var previewedSliceIndex: Int?
        var lastAuditionedRange: Range<Int>?
        var history: [Snapshot]
        var future: [Snapshot]
        var lastUsedAt: Date

        var sliceCount: Int {
            let region = selection ?? 0..<buffer.frameCount
            return SliceMath.ranges(in: region, cutAt: markers.map(\.frame)).count
        }
    }

    /// Stable identity key for the audio source currently loaded on the deck.
    public var workspaceKey: String? {
        if let id = editingAssetID {
            return "asset:\(id.uuidString)"
        }
        guard let source else { return nil }
        if source.kind == .recorded {
            let ms = Int(((buffer?.duration ?? source.duration) * 1000).rounded())
            return "take:\(source.title):\(ms)"
        }
        return "source:\(source.sleeveKey)"
    }

    func captureWorkspace() -> WorkspaceState? {
        guard isReady, let source, let buffer, let waveform, let key = workspaceKey else { return nil }
        return WorkspaceState(
            key: key,
            source: source,
            artworkData: artworkData,
            buffer: buffer,
            waveform: waveform,
            onsets: onsets,
            tempo: tempo,
            keyEstimate: keyEstimateValue,
            editingAssetID: editingAssetID,
            cropOffsetSeconds: cropOffsetSeconds,
            pitchSemitones: pitchSemitones,
            visible: visible,
            selection: selection,
            markers: markers,
            cursor: cursor,
            snap: snap,
            isLooping: isLooping,
            previewedSliceIndex: previewedSliceIndex,
            lastAuditionedRange: lastAuditionedRange,
            history: history,
            future: future,
            lastUsedAt: Date()
        )
    }

    private var keyEstimateValue: KeyEstimate? { key }

    func restoreWorkspace(_ state: WorkspaceState) {
        source = state.source
        artworkData = state.artworkData
        buffer = state.buffer
        waveform = state.waveform
        waveformRevision += 1
        onsets = state.onsets
        tempo = state.tempo
        key = state.keyEstimate
        editingAssetID = state.editingAssetID
        cropOffsetSeconds = state.cropOffsetSeconds
        pitchSemitones = state.pitchSemitones
        selection = state.selection
        markers = state.markers
        cursor = min(max(state.cursor, 0), state.buffer.frameCount)
        snap = state.snap
        isLooping = state.isLooping
        isLiveChop = false
        isSlicePreviewMode = false
        previewedSliceIndex = state.previewedSliceIndex
        lastAuditionedRange = state.lastAuditionedRange
        history = state.history
        future = state.future
        canUndo = !history.isEmpty
        canRedo = !future.isEmpty
        lastEdit = nil
        visible = state.visible
        phase = .ready
        onAudioChanged?(state.buffer)
        onPitchChanged?(pitchSemitones)
    }

    @ObservationIgnored private var history: [Snapshot] = []
    @ObservationIgnored private var future: [Snapshot] = []
    @ObservationIgnored private var lastEdit: (key: String, at: Date)?
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    @ObservationIgnored var onNewEdit: (() -> Void)?
    @ObservationIgnored var onAudioChanged: ((SampleBuffer?) -> Void)?
    @ObservationIgnored var onPitchChanged: ((Double) -> Void)?

    public init() {}

    /// Musical key adjusted by the current deck pitch shift.
    public var transposedKey: KeyEstimate? {
        guard let key else { return nil }
        let shift = Int(pitchSemitones.rounded())
        guard shift != 0 else { return key }
        return KeyEstimate(key: key.key.transposed(by: shift), confidence: key.confidence)
    }

    /// Effective audition BPM taking the current varispeed pitch shift into account.
    public var effectiveBPM: Double? {
        guard let bpm = tempo?.bpm, bpm > 0 else { return nil }
        return pitchSemitones == 0 ? bpm : bpm * pow(2.0, pitchSemitones / 12.0)
    }

    public func setPitch(_ semitones: Double, recordUndo: Bool = true) {
        let clamped = min(max((semitones * 100).rounded() / 100, -24.0), 24.0)
        let normalized = abs(clamped) < 0.005 ? 0.0 : clamped
        guard abs(normalized - pitchSemitones) > 1e-6 else { return }
        if recordUndo { record("deck.pitch") }
        pitchSemitones = normalized
        onPitchChanged?(normalized)
    }

    public var frameCount: Int { buffer?.frameCount ?? 0 }
    public var sampleRate: Double { buffer?.sampleRate ?? 44_100 }
    public var isReady: Bool { phase == .ready && buffer != nil }
    public var canCrop: Bool {
        guard isReady, let selection else { return false }
        return selection.count >= minimumSliceFrames && selection != 0..<frameCount
    }

    /// The selection, or the whole source when nothing is selected.
    public var activeRegion: Range<Int> { selection ?? 0..<frameCount }
    public var slices: [Range<Int>] { SliceMath.ranges(in: activeRegion, cutAt: markers.map(\.frame)) }

    public func seconds(_ frame: Int) -> TimeInterval { Double(frame) / sampleRate }

    // MARK: Snapping

    public func snapped(_ frame: Int, tolerance: Int = .max) -> Int {
        let frame = min(max(frame, 0), frameCount)
        guard let buffer else { return frame }
        let candidate: Int
        switch snap {
        case .off:
            return frame
        case .zeroCrossing:
            return MusicAnalysis.zeroCrossing(near: frame, in: buffer)
        case .transient:
            guard let nearest = onsets.min(by: { abs($0.frame - frame) < abs($1.frame - frame) }) else { return frame }
            candidate = nearest.frame
        case .beat:
            guard let tempo, tempo.bpm > 0 else { return frame }
            let sixteenth = sampleRate * 60 / tempo.bpm / 4
            let steps = ((Double(frame) - tempo.firstBeatFrame) / sixteenth).rounded()
            candidate = Int((tempo.firstBeatFrame + steps * sixteenth).rounded())
        }
        guard abs(candidate - frame) <= tolerance else { return frame }
        return min(max(candidate, 0), frameCount)
    }

    // MARK: Editing

    private func captureSnapshot() -> Snapshot {
        Snapshot(
            selection: selection,
            markers: markers,
            buffer: buffer,
            waveform: waveform,
            onsets: onsets,
            tempo: tempo,
            editingAssetID: editingAssetID,
            cropOffsetSeconds: cropOffsetSeconds,
            pitchSemitones: pitchSemitones
        )
    }

    private func restore(_ snapshot: Snapshot) {
        let bufferChanged = buffer !== snapshot.buffer
        let pitchChanged = abs(pitchSemitones - snapshot.pitchSemitones) > 1e-6
        selection = snapshot.selection
        markers = snapshot.markers
        buffer = snapshot.buffer
        waveform = snapshot.waveform
        onsets = snapshot.onsets
        tempo = snapshot.tempo
        editingAssetID = snapshot.editingAssetID
        cropOffsetSeconds = snapshot.cropOffsetSeconds
        pitchSemitones = snapshot.pitchSemitones
        cursor = min(max(selection?.lowerBound ?? cursor, 0), frameCount)
        previewedSliceIndex = nil
        lastAuditionedRange = nil
        if bufferChanged {
            waveformRevision += 1
            visible = 0..<Double(max(frameCount, 1))
            onAudioChanged?(buffer)
        }
        if pitchChanged || bufferChanged {
            onPitchChanged?(pitchSemitones)
        }
    }

    private func record(_ key: String) {
        let now = Date()
        if let lastEdit, lastEdit.key == key, now.timeIntervalSince(lastEdit.at) < 0.8 {
            self.lastEdit = (key, now)
            return
        }
        lastEdit = (key, now)
        history.append(captureSnapshot())
        if history.count > 200 { history.removeFirst() }
        future.removeAll()
        canUndo = true
        canRedo = false
        onNewEdit?()
    }

    public func undo() {
        guard let previous = history.popLast() else { return }
        future.append(captureSnapshot())
        restore(previous)
        lastEdit = nil
        canUndo = !history.isEmpty
        canRedo = true
    }

    public func redo() {
        guard let next = future.popLast() else { return }
        history.append(captureSnapshot())
        restore(next)
        lastEdit = nil
        canUndo = true
        canRedo = !future.isEmpty
    }

    /// Clears any remembered slice audition focus so Space falls back to selection / cursor.
    public func clearAuditionFocus() {
        previewedSliceIndex = nil
        lastAuditionedRange = nil
    }

    /// Frames are used as given; callers snap while dragging.
    public func select(_ range: Range<Int>?) {
        let clamped = range?.clamped(to: 0..<max(frameCount, 0))
        let next = clamped.flatMap { $0.count >= minimumSliceFrames ? $0 : nil }
        if let clamped { cursor = clamped.lowerBound }
        guard next != selection else { return }
        record("select")
        selection = next
    }

    /// Closes the current undo step, so the next drag starts its own.
    public func endGesture() { lastEdit = nil }

    /// Selects `beats` quarter notes from the nearest beat at or before `frame`.
    public func selectBeats(_ beats: Int, from frame: Int) {
        guard let tempo, tempo.bpm > 0 else { return }
        let beat = sampleRate * 60 / tempo.bpm
        let index = ((Double(frame) - tempo.firstBeatFrame) / beat).rounded(.down)
        let start = max(Int((tempo.firstBeatFrame + index * beat).rounded()), 0)
        select(start..<min(start + Int((beat * Double(beats)).rounded()), frameCount))
    }

    public func addMarker(at frame: Int) {
        guard frame > 0, frame < frameCount,
              !markers.contains(where: { abs($0.frame - frame) < minimumSliceFrames }) else { return }
        record("marker.add.\(frame)")
        markers.append(SliceMarker(frame: frame))
        markers.sort { $0.frame < $1.frame }
    }

    public func moveMarker(_ id: UUID, to frame: Int) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        record("marker.move.\(id)")
        let lower = index > 0 ? markers[index - 1].frame + minimumSliceFrames : 1
        let upper = index + 1 < markers.count ? markers[index + 1].frame - minimumSliceFrames : frameCount - 1
        guard lower <= upper else { return }
        markers[index].frame = min(max(frame, lower), upper)
    }

    /// Moves the start boundary of the first slice (the lower bound of `activeRegion`),
    /// clamped to stay at least `minimumSliceFrames` before the first slice's end.
    public func moveFirstSliceStart(to frame: Int, upperLimit: Int? = nil, clearSelectionAtZero: Bool = false) {
        guard frameCount > 0 else { return }
        let region = activeRegion
        let sliceEnd = upperLimit ?? slices.first?.upperBound ?? region.upperBound
        let maxStart = min(sliceEnd, region.upperBound) - minimumSliceFrames
        guard maxStart >= 0 else { return }
        let clamped = min(max(frame, 0), maxStart)
        if clearSelectionAtZero, clamped == 0, region.upperBound == frameCount {
            cursor = 0
            guard selection != nil else { return }
            record("slice.start")
            selection = nil
            return
        }
        let next = clamped..<region.upperBound
        cursor = clamped
        guard next != selection else { return }
        record("slice.start")
        selection = next
    }

    /// Replaces the deck's audio with a cropped sub-buffer of `region`, rebasing markers,
    /// onsets, tempo phase and source offset while remaining undoable.
    public func applyCrop(buffer cropped: SampleBuffer, waveform: WaveformPyramid, region: Range<Int>) {
        guard cropped.frameCount > 0 else { return }
        record("crop.\(region.lowerBound).\(region.upperBound)")
        lastEdit = nil

        let shift = region.lowerBound
        self.buffer = cropped
        self.waveform = waveform
        waveformRevision += 1
        cropOffsetSeconds += Double(shift) / cropped.sampleRate
        editingAssetID = nil

        markers = markers
            .filter { $0.frame > region.lowerBound && $0.frame < region.upperBound }
            .map { SliceMarker(id: $0.id, frame: $0.frame - shift) }
            .sorted { $0.frame < $1.frame }
        onsets = onsets
            .filter { $0.frame >= region.lowerBound && $0.frame < region.upperBound }
            .map { Onset(frame: $0.frame - shift, strength: $0.strength) }
        if let existingTempo = tempo, existingTempo.bpm > 0 {
            let beatFrames = cropped.sampleRate * 60 / existingTempo.bpm
            var shiftedBeat = (existingTempo.firstBeatFrame - Double(shift))
                .truncatingRemainder(dividingBy: beatFrames)
            if shiftedBeat < 0 { shiftedBeat += beatFrames }
            tempo = TempoEstimate(bpm: existingTempo.bpm, confidence: existingTempo.confidence,
                                  firstBeatFrame: shiftedBeat)
        }
        selection = nil
        cursor = 0
        previewedSliceIndex = nil
        lastAuditionedRange = nil
        visible = 0..<Double(max(cropped.frameCount, 1))
        onAudioChanged?(cropped)
    }

    public func removeMarker(_ id: UUID) {
        guard markers.contains(where: { $0.id == id }) else { return }
        record("marker.remove.\(id)")
        markers.removeAll { $0.id == id }
    }

    public func clearMarkers() {
        guard !markers.isEmpty else { return }
        record("marker.clear")
        markers.removeAll()
    }

    /// Replaces markers inside the active region with onsets at least as strong as the
    /// sensitivity asks for (0 keeps only the strongest, 1 keeps all).
    public func sliceByTransients(sensitivity: Double) {
        let region = activeRegion
        let threshold = Float(pow(1 - min(max(sensitivity, 0), 1), 2))
        var frames: [Int] = []
        for onset in onsets where onset.strength >= threshold
            && onset.frame > region.lowerBound + minimumSliceFrames
            && onset.frame < region.upperBound - minimumSliceFrames {
            if let last = frames.last, onset.frame - last < minimumSliceFrames { continue }
            frames.append(onset.frame)
        }
        replaceMarkers(in: region, with: frames, key: "slice.transient")
    }

    public func sliceEqually(_ count: Int) {
        let region = activeRegion
        guard count > 1, region.count / count >= minimumSliceFrames else { return }
        let frames = (1..<count).map { region.lowerBound + Int((Double(region.count) * Double($0) / Double(count)).rounded()) }
        replaceMarkers(in: region, with: frames, key: "slice.equal")
    }

    private func replaceMarkers(in region: Range<Int>, with frames: [Int], key: String) {
        record(key)
        markers = (markers.filter { !region.contains($0.frame) } + frames.map { SliceMarker(frame: $0) })
            .sorted { $0.frame < $1.frame }
    }

    /// 10 ms. Shorter slices are clicks, not samples.
    public var minimumSliceFrames: Int { Int(sampleRate * 0.01) }

    // MARK: Loading

    func reset(source: SourceInfo?, phase: Phase) {
        self.phase = phase
        self.source = source
        artworkData = nil
        buffer = nil
        waveform = nil
        waveformRevision += 1
        onsets = []
        tempo = nil
        key = nil
        editingAssetID = nil
        cropOffsetSeconds = 0
        pitchSemitones = 0
        selection = nil
        markers = []
        cursor = 0
        visible = 0..<1
        history = []
        future = []
        canUndo = false
        canRedo = false
        lastEdit = nil
        isLiveChop = false
        isSlicePreviewMode = false
        previewedSliceIndex = nil
        lastAuditionedRange = nil
        onPitchChanged?(0)
    }

    func setAudio(_ buffer: SampleBuffer, waveform: WaveformPyramid) {
        self.buffer = buffer
        self.waveform = waveform
        waveformRevision += 1
        visible = 0..<Double(max(buffer.frameCount, 1))
    }

    func setMarkers(_ markers: [SliceMarker], selection: Range<Int>?) {
        self.markers = markers
        self.selection = selection
        cursor = selection?.lowerBound ?? 0
    }
}
