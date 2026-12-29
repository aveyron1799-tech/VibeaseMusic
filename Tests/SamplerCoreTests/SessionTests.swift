import Foundation
import SamplerDSP
import Testing
@testable import SamplerCore

@MainActor
struct SessionTests {
    private func makeAsset(slices: Int = 0, frames: Int = 48_000) -> (asset: SampleAsset, buffer: SampleBuffer) {
        let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { _, _ in }
        let markers = slices > 1 ? (1..<slices).map { SliceMarker(frame: frames * $0 / slices) } : []
        let asset = SampleAsset(name: "Loop", source: SourceInfo(kind: .song, trackID: 7, title: "Song"),
                                sampleRate: 48_000, channelCount: 1, frameCount: frames, startFrame: 0,
                                endFrame: frames, slices: markers, bpm: 90)
        return (asset, buffer)
    }

    private func makeSession(_ items: [(asset: SampleAsset, buffer: SampleBuffer)] = []) -> SamplerSession {
        SamplerSession(library: SampleLibrary(preview: items, covers: [:]))
    }

    @Test func coalescedEditsAreOneUndoStep() {
        let session = makeSession()
        session.setBPM(100)
        session.setBPM(110)
        session.setBPM(120)
        #expect(session.project.bpm == 120)
        session.undo()
        #expect(session.project.bpm == 90)
        session.redo()
        #expect(session.project.bpm == 120)
    }

    @Test func undoLatestWalksBackThroughBenchAndProject() {
        let session = makeSession()
        session.deck.setAudio(makeAsset().buffer, waveform: WaveformPyramid.empty)
        session.setBPM(100)
        session.deck.select(1000..<20_000)
        session.setSwing(0.6)
        session.undoLatest()
        #expect(session.project.swing == 0.5)
        #expect(session.deck.selection == 1000..<20_000)
        session.undoLatest()
        #expect(session.deck.selection == nil)
        #expect(session.project.bpm == 100)
        session.undoLatest()
        #expect(session.project.bpm == 90)
        session.redoLatest()
        session.redoLatest()
        #expect(session.project.bpm == 100)
        #expect(session.deck.selection == 1000..<20_000)
    }

    @Test func slicesFillConsecutivePadsAndStopAtTheLast() {
        let item = makeAsset(slices: 8)
        let session = makeSession([item])
        #expect(session.assignSlices(of: item.asset, startingAt: 60) == 4)
        #expect(session.project.pads[60].startFrame == 0)
        #expect(session.project.pads[60].endFrame == 6000)
        #expect(session.project.pads[63].startFrame == 18_000)
        #expect(session.project.pads[59].isEmpty)
    }

    @Test func paintingIsOneUndoStepAndTogglesBack() {
        let session = makeSession()
        for step in 0..<8 { session.setStep(pad: 0, step: step, on: true) }
        #expect(session.selectedPattern.events.count == 8)
        #expect(session.selectedPattern.events.map(\.tick) == (0..<8).map { $0 * 240 })
        session.undo()
        #expect(session.selectedPattern.events.isEmpty)
        #expect(session.toggleStep(pad: 3, step: 4))
        #expect(!session.toggleStep(pad: 3, step: 4))
        #expect(session.selectedPattern.events.isEmpty)
    }

    @Test func separateClicksAreSeparateUndoSteps() {
        let session = makeSession()
        session.setStep(pad: 0, step: 0, on: true)
        session.endGesture()
        session.setStep(pad: 0, step: 4, on: true)
        session.undo()
        #expect(session.selectedPattern.events.map(\.tick) == [0])
    }

    @Test func growingAPatternRepeatsItAndShrinkingTrims() {
        let session = makeSession()
        session.setStep(pad: 0, step: 4, on: true)
        session.setPatternBars(4)
        #expect(session.selectedPattern.events.map(\.tick).sorted() == [960, 4800, 8640, 12_480])
        #expect(Set(session.selectedPattern.events.map(\.id)).count == 4)
        session.setPatternBars(2)
        #expect(session.selectedPattern.events.count == 2)
    }

    @Test func removingAPatternAlsoLeavesTheArrangement() {
        let session = makeSession()
        let first = session.selectedPatternID
        session.addPattern(duplicating: first)
        let second = session.selectedPatternID
        #expect(second != first)
        session.edit { $0.arrangement = [SongSection(patternID: first), SongSection(patternID: second)] }
        session.removePattern(second)
        #expect(session.project.arrangement.map(\.patternID) == [first])
        #expect(session.selectedPatternID == first)
    }

    @Test func swappingPadsMovesTheirNotes() {
        let item = makeAsset()
        let session = makeSession([item])
        session.assign(item.asset, to: 0)
        session.setStep(pad: 0, step: 0, on: true)
        session.setStep(pad: 5, step: 2, on: true)
        session.swapPads(0, 5)
        #expect(session.project.pads[5].assetID == item.asset.id)
        #expect(session.project.pads[0].isEmpty)
        #expect(Set(session.selectedPattern.events.map { [$0.pad, $0.tick] }) == [[5, 0], [0, 480]])
    }

    @Test func stepWindowCatchesLateAndWrappedNotes() {
        var pattern = Pattern(name: "A1")
        pattern.events = [NoteEvent(pad: 0, tick: 250), NoteEvent(pad: 1, tick: 3800)]
        #expect(pattern.event(pad: 0, step: 1, grid: .sixteenth) != nil)
        // Closer to the next downbeat than to step 16.
        #expect(pattern.event(pad: 1, step: 0, grid: .sixteenth) != nil)
    }

    @Test func markersKeepTheirOrderAndDistance() {
        let deck = SourceDeck()
        deck.setAudio(makeAsset().buffer, waveform: WaveformPyramid.empty)
        deck.select(0..<48_000)
        deck.sliceEqually(4)
        #expect(deck.slices.map(\.count) == [12_000, 12_000, 12_000, 12_000])
        deck.moveMarker(deck.markers[0].id, to: 40_000)
        #expect(deck.markers[0].frame == 24_000 - deck.minimumSliceFrames)
        deck.undo()
        #expect(deck.markers.map(\.frame) == [12_000, 24_000, 36_000])
    }

    @Test func parametersSurviveARoundTrip() {
        let item = makeAsset()
        let session = makeSession([item])
        session.assign(item.asset, to: 0)
        for parameter in KnobParameter.allCases where parameter != .start && parameter != .end {
            for value in [0.0, 0.25, 0.5, 1.0] {
                parameter.setNormalized(value, in: session)
                let first = parameter.normalized(in: session)
                parameter.setNormalized(first, in: session)
                #expect(abs(parameter.normalized(in: session) - first) < 1e-6, "\(parameter) \(value)")
            }
        }
    }

    @Test func reopeningRestoresDeckBufferAfterDeactivate() {
        let buffer = SampleBuffer(frameCount: 4800, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<4800 { left[i] = 0.5 }
        }
        let session = makeSession()
        session.deck.setAudio(buffer, waveform: WaveformPyramid.empty)
        session.deck.phase = .ready
        session.engine.setDeckBuffer(buffer)
        session.deactivate()

        // Closing the sampler window calls deactivate() -> engine.stop(), which detaches the deck buffer.
        // Reopening runs activate() -> pushWholeProject(), which must re-attach deck.buffer.
        session.pushWholeProject()
        session.playDeck(0..<4800)

        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 512)
            }
        }
        let peak = left.map(abs).max() ?? 0
        #expect(peak > 0.25)
        #expect(session.engine.status().deckFrame >= 0)
    }
}
