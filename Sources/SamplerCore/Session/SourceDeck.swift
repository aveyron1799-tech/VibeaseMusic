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

    /// Frames on screen.
    public var visible: Range<Double> = 0..<1
    public internal(set) var selection: Range<Int>?
    public internal(set) var markers: [SliceMarker] = []
    /// Where audition starts when nothing is selected.
    public var cursor = 0
    public var snap: SnapMode = .transient
    public var isLooping = true
    /// While on, hitting a pad during audition drops a marker at the playhead.
    public var isLiveChop = false

    @ObservationIgnored private var history: [(Range<Int>?, [SliceMarker])] = []
    @ObservationIgnored private var future: [(Range<Int>?, [SliceMarker])] = []
    @ObservationIgnored private var lastEdit: (key: String, at: Date)?
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    @ObservationIgnored var onNewEdit: (() -> Void)?

    public init() {}

    public var frameCount: Int { buffer?.frameCount ?? 0 }
    public var sampleRate: Double { buffer?.sampleRate ?? 44_100 }
    public var isReady: Bool { phase == .ready && buffer != nil }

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

    private func record(_ key: String) {
        let now = Date()
        if let lastEdit, lastEdit.key == key, now.timeIntervalSince(lastEdit.at) < 0.8 {
            self.lastEdit = (key, now)
            return
        }
        lastEdit = (key, now)
        history.append((selection, markers))
        if history.count > 200 { history.removeFirst() }
        future.removeAll()
        canUndo = true
        canRedo = false
        onNewEdit?()
    }

    public func undo() {
        guard let previous = history.popLast() else { return }
        future.append((selection, markers))
        (selection, markers) = previous
        lastEdit = nil
        canUndo = !history.isEmpty
        canRedo = true
    }

    public func redo() {
        guard let next = future.popLast() else { return }
        history.append((selection, markers))
        (selection, markers) = next
        lastEdit = nil
        canUndo = true
        canRedo = !future.isEmpty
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
