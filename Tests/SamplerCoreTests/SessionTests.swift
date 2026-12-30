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

    @Test func moveFirstSliceStartFineTunesWithoutAndWithSelection() {
        let deck = SourceDeck()
        deck.setAudio(makeAsset(frames: 48_000).buffer, waveform: WaveformPyramid.empty)
        deck.sliceEqually(4)
        #expect(deck.selection == nil)
        #expect(deck.slices == [0..<12_000, 12_000..<24_000, 24_000..<36_000, 36_000..<48_000])

        // Dragging Slice 1 right without a prior selection trims its start and keeps Slices 2..4 intact.
        deck.moveFirstSliceStart(to: 2_400, upperLimit: 12_000, clearSelectionAtZero: true)
        #expect(deck.selection == 2_400..<48_000)
        #expect(deck.cursor == 2_400)
        #expect(deck.slices == [2_400..<12_000, 12_000..<24_000, 24_000..<36_000, 36_000..<48_000])

        // Clamps safely before Slice 2 so Slice 1 never collapses or crosses over.
        deck.moveFirstSliceStart(to: 30_000, upperLimit: 12_000, clearSelectionAtZero: true)
        #expect(deck.slices[0] == (12_000 - deck.minimumSliceFrames)..<12_000)
        #expect(deck.slices[1] == 12_000..<24_000)

        // Dragging back to 0 during the same drag restores the clean unselected full-track state.
        deck.moveFirstSliceStart(to: 0, upperLimit: 12_000, clearSelectionAtZero: true)
        #expect(deck.selection == nil)
        #expect(deck.slices[0] == 0..<12_000)

        deck.endGesture()
        deck.moveFirstSliceStart(to: 3_000, upperLimit: 12_000, clearSelectionAtZero: true)
        deck.endGesture()
        deck.undo()
        #expect(deck.selection == nil)
        #expect(deck.slices[0] == 0..<12_000)

        // With an active sub-selection and a dimmed marker before it, dragging left past the dimmed
        // marker and back right must remain smooth when `upperLimit` is supplied.
        deck.select(14_000..<40_000)
        deck.endGesture()
        #expect(deck.slices == [14_000..<24_000, 24_000..<36_000, 36_000..<40_000])
        deck.moveFirstSliceStart(to: 8_000, upperLimit: 24_000, clearSelectionAtZero: false)
        #expect(deck.selection == 8_000..<40_000)
        deck.moveFirstSliceStart(to: 16_000, upperLimit: 24_000, clearSelectionAtZero: false)
        #expect(deck.selection == 16_000..<40_000)
        #expect(deck.slices == [16_000..<24_000, 24_000..<36_000, 36_000..<40_000])
    }

    @Test func chokeGroupHelpersAndSliceAssignment() {
        let item = makeAsset(slices: 4)
        let session = makeSession([item])
        #expect(session.nextUnusedChokeGroup() == 1)

        // Assigning slices with a choke group puts all placed pads in that group atomically.
        #expect(session.assignSlices(of: item.asset, startingAt: 0, chokeGroup: 2) == 4)
        #expect((0..<4).allSatisfy { session.project.pads[$0].chokeGroup == 2 })
        #expect(session.chokeGroupMembers(2) == [0, 1, 2, 3])
        #expect(session.nextUnusedChokeGroup() == 1)

        // Batch grouping by shared asset updates all sibling slices in one undo step.
        session.groupPadsSharingAsset(with: 0, group: 3)
        #expect((0..<4).allSatisfy { session.project.pads[$0].chokeGroup == 3 })
        session.undo()
        #expect((0..<4).allSatisfy { session.project.pads[$0].chokeGroup == 2 })

        // Bank-wide grouping only affects loaded pads by default, and clearChokeGroup resets them.
        session.setChokeGroupForBank(1, bank: 0, loadedOnly: true)
        #expect((0..<4).allSatisfy { session.project.pads[$0].chokeGroup == 1 })
        #expect(session.project.pads[4].chokeGroup == 0)
        session.clearChokeGroup(1)
        #expect(session.chokeGroupMembers(1).isEmpty)

        // Clamping guards out-of-range group values.
        session.setChokeGroup(99, for: 0)
        #expect(session.project.pads[0].chokeGroup == SamplerConstants.chokeGroupCount)
        session.setChokeGroup(-5, for: 0)
        #expect(session.project.pads[0].chokeGroup == 0)
    }

    @Test func chokeGroupStopsPreviousPadImmediatelyWhileKeepingOtherGroupsPlaying() async throws {
        func constantAsset(name: String, amplitude: Float) -> (asset: SampleAsset, buffer: SampleBuffer) {
            let frames = 24_000
            let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { left, _ in
                for i in 0..<frames { left[i] = amplitude }
            }
            let asset = SampleAsset(name: name, source: SourceInfo(kind: .imported, title: name),
                                    sampleRate: 48_000, channelCount: 1, frameCount: frames,
                                    startFrame: 0, endFrame: frames)
            return (asset, buffer)
        }

        let a = constantAsset(name: "A", amplitude: 0.4)
        let b = constantAsset(name: "B", amplitude: 0.4)
        let c = constantAsset(name: "C", amplitude: 0.4)
        let session = makeSession([a, b, c])
        session.assign(a.asset, to: 0)
        session.assign(b.asset, to: 1)
        session.assign(c.asset, to: 2)
        // Wait for async pad buffer reloads to push buffers to the engine.
        try await Task.sleep(for: .milliseconds(80))

        // Put pads 0 and 1 in choke group 1; put pad 2 in choke group 2.
        session.setChokeGroup(1, for: [0, 1])
        session.setChokeGroup(2, for: 2)

        func render(_ frames: Int) {
            var left = [Float](repeating: 0, count: frames)
            var right = [Float](repeating: 0, count: frames)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, UInt32(frames))
                }
            }
        }
        func playhead(_ pad: Int) -> Float {
            var status = session.engine.status()
            return withUnsafeBytes(of: &status.padPlayhead) { $0.bindMemory(to: Float.self)[pad] }
        }

        // Start pad 0 (group 1) and pad 2 (group 2): both sound together.
        session.hitPad(0)
        session.hitPad(2)
        render(512)
        #expect(playhead(0) >= 0)
        #expect(playhead(2) >= 0)

        // Trigger pad 1 (also group 1): pad 0 stops immediately, pad 1 starts, pad 2 keeps playing.
        session.hitPad(1)
        render(512)
        #expect(playhead(0) < 0)
        #expect(playhead(1) >= 0)
        #expect(playhead(2) >= 0)
    }

    @Test func cropDeckToSelectionRebasesStateAndSupportsUndoRedo() async {
        let frames = 96_000
        let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<frames { left[i] = Float(i) / Float(frames) }
        }
        let session = makeSession()
        session.deck.source = SourceInfo(kind: .song, trackID: 42, title: "Long Track")
        session.deck.setAudio(buffer, waveform: await WaveformPyramid.build(buffer))
        session.deck.phase = .ready
        session.deck.onsets = [Onset(frame: 12_000, strength: 0.8), Onset(frame: 36_000, strength: 0.9), Onset(frame: 84_000, strength: 0.7)]
        session.deck.tempo = TempoEstimate(bpm: 120, confidence: 1, firstBeatFrame: 24_000)
        session.deck.setMarkers([SliceMarker(frame: 12_000), SliceMarker(frame: 36_000), SliceMarker(frame: 48_000), SliceMarker(frame: 72_000)],
                                selection: 24_000..<72_000)

        #expect(session.deck.canCrop)
        let cropped = await session.cropDeckToSelection()
        #expect(cropped)
        #expect(session.deck.frameCount == 48_000)
        #expect(abs(session.deck.cropOffsetSeconds - 0.5) < 1e-6)
        #expect(session.deck.selection == nil)
        #expect(session.deck.markers.map(\.frame) == [12_000, 24_000])
        #expect(session.deck.onsets.map(\.frame) == [12_000])
        #expect(session.deck.tempo?.firstBeatFrame == 0)

        // Undo restores the full pre-crop buffer, markers, and zero offset.
        session.deck.undo()
        #expect(session.deck.frameCount == frames)
        #expect(abs(session.deck.cropOffsetSeconds) < 1e-6)
        #expect(session.deck.selection == 24_000..<72_000)
        #expect(session.deck.markers.map(\.frame) == [12_000, 36_000, 48_000, 72_000])

        // Redo reapplies the crop cleanly.
        session.deck.redo()
        #expect(session.deck.frameCount == 48_000)
        #expect(abs(session.deck.cropOffsetSeconds - 0.5) < 1e-6)
        #expect(session.deck.markers.map(\.frame) == [12_000, 24_000])
    }

    @Test func moveFirstSliceStartPersistsWithoutAutoReverting() {
        let deck = SourceDeck()
        deck.setAudio(makeAsset(frames: 48_000).buffer, waveform: WaveformPyramid.empty)
        deck.sliceEqually(4)

        deck.moveFirstSliceStart(to: 3_200, upperLimit: 12_000, clearSelectionAtZero: false)
        deck.endGesture()
        #expect(deck.selection == 3_200..<48_000)
        #expect(deck.slices[0] == 3_200..<12_000)

        // Moving the cursor later must not clear the start adjustment.
        deck.cursor = 20_000
        #expect(deck.selection == 3_200..<48_000)
        #expect(deck.slices[0] == 3_200..<12_000)

        // Dragging to 0 with clearSelectionAtZero: false keeps explicit range 0..<48_000.
        deck.moveFirstSliceStart(to: 0, upperLimit: 12_000, clearSelectionAtZero: false)
        #expect(deck.selection == 0..<48_000)
        #expect(deck.slices[0] == 0..<12_000)
    }

    @Test func contextAwarePrimaryPlayFollowsFocus() {
        let buffer = SampleBuffer(frameCount: 48_000, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<48_000 { left[i] = 0.25 }
        }
        let session = makeSession()
        session.deck.setAudio(buffer, waveform: WaveformPyramid.empty)
        session.deck.phase = .ready
        session.engine.setDeckBuffer(buffer)

        // Focus on deck -> Space starts deck audition instead of sequencer.
        session.playbackFocus = .deck
        session.togglePrimaryPlay()
        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 256)
            }
        }
        #expect(!session.isPlaying)
        #expect(session.engine.status().deckFrame >= 0)

        // Switching focus to sequencer -> Space starts sequencer and stops deck.
        session.stopDeck()
        session.playbackFocus = .sequencer
        session.togglePrimaryPlay()
        #expect(session.isPlaying)
        session.togglePrimaryPlay()
        #expect(!session.isPlaying)
    }

    @Test func deckRangeMapsPadSlicesAcrossOriginalAndCroppedDeck() async {
        let frames = 96_000
        let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<frames { left[i] = 0.2 }
        }
        let source = SourceInfo(kind: .song, trackID: 99, title: "Break")
        let other = makeAsset(slices: 2)
        let session = makeSession([other])
        session.deck.source = source
        session.deck.setAudio(buffer, waveform: await WaveformPyramid.build(buffer))
        session.deck.phase = .ready
        session.deck.setMarkers([SliceMarker(frame: 36_000)], selection: 24_000..<48_000)

        await session.sendSlicesToPads(startingAt: 0, chokeGroup: 1)
        // Pad 0 = 24_000..<36_000, Pad 1 = 36_000..<48_000 in the original deck.
        let r0 = session.deckRange(forPad: 0)
        let r1 = session.deckRange(forPad: 1)
        #expect(r0 != nil && abs(r0!.lowerBound - 24_000) < 2 && abs(r0!.upperBound - 36_000) < 2)
        #expect(r1 != nil && abs(r1!.lowerBound - 36_000) < 2 && abs(r1!.upperBound - 48_000) < 2)

        // Unrelated pad source returns nil.
        session.assign(other.asset, to: 10)
        #expect(session.deckRange(forPad: 10) == nil)

        // After cropping the deck to 24_000..<72_000, pad slices rebase cleanly by -24_000.
        session.deck.select(24_000..<72_000)
        _ = await session.cropDeckToSelection()
        let croppedR0 = session.deckRange(forPad: 0)
        let croppedR1 = session.deckRange(forPad: 1)
        #expect(croppedR0 != nil && abs(croppedR0!.lowerBound - 0) < 2 && abs(croppedR0!.upperBound - 12_000) < 2)
        #expect(croppedR1 != nil && abs(croppedR1!.lowerBound - 12_000) < 2 && abs(croppedR1!.upperBound - 24_000) < 2)
    }

    @Test func previewSliceAndAdjacentNavigation() {
        let buffer = SampleBuffer(frameCount: 48_000, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<48_000 { left[i] = 0.3 }
        }
        let session = makeSession()
        session.deck.setAudio(buffer, waveform: WaveformPyramid.empty)
        session.deck.phase = .ready
        session.engine.setDeckBuffer(buffer)
        session.deck.sliceEqually(4)

        #expect(session.previewSlice(at: 2))
        #expect(session.deck.previewedSliceIndex == 2)
        #expect(!session.previewSlice(at: 10))

        #expect(session.previewAdjacentSlice(delta: 1))
        #expect(session.deck.previewedSliceIndex == 3)
        #expect(session.previewAdjacentSlice(delta: 1))
        #expect(session.deck.previewedSliceIndex == 0)
        #expect(session.previewAdjacentSlice(delta: -1))
        #expect(session.deck.previewedSliceIndex == 3)
    }

    @Test func sequencerStartPositionClampsAndLocatesPlayback() {
        let session = makeSession()
        session.setPatternBars(2)
        session.setSequencerStart(tick: 4800)
        #expect(session.sequencerStartTick == 4800)

        // Starting playback locates the transport to sequencerStartTick.
        session.play()
        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 256)
            }
        }
        #expect(session.engine.status().tick >= 4799)
        session.stop()

        // Shrinking the pattern below sequencerStartTick resets it back into valid bounds.
        session.setPatternBars(1)
        #expect(session.sequencerStartTick == 0)

        // Clamping guards out-of-range inputs.
        session.setSequencerStart(tick: 999_999)
        #expect(session.sequencerStartTick == session.selectedPattern.lengthTicks - 1)
        session.setSequencerStart(tick: -200)
        #expect(session.sequencerStartTick == 0)
    }

    @Test func batchClearPadsAndBankAreSingleUndoSteps() {
        let item = makeAsset(slices: 4)
        let session = makeSession([item])
        session.assignSlices(of: item.asset, startingAt: 0)
        session.assign(item.asset, to: 16) // Bank B
        session.setStep(pad: 0, step: 0, on: true)
        session.setStep(pad: 1, step: 4, on: true)
        session.setStep(pad: 16, step: 2, on: true)
        session.endGesture()

        // Clearing bank A without notes keeps pattern events and leaves bank B intact.
        let bankAColors = (0..<16).map { session.project.pads[$0].colorIndex }
        session.clearBank(0, clearNotes: false)
        #expect((0..<16).allSatisfy { session.project.pads[$0].isEmpty })
        #expect((0..<16).map { session.project.pads[$0].colorIndex } == bankAColors)
        #expect(!session.project.pads[16].isEmpty)
        #expect(session.selectedPattern.events.count == 3)

        // Single undo restores all bank A pads.
        session.undo()
        #expect((0..<4).allSatisfy { !session.project.pads[$0].isEmpty })

        // Clearing bank A with notes removes bank A notes while keeping bank B notes.
        session.clearBank(0, clearNotes: true)
        #expect((0..<16).allSatisfy { session.project.pads[$0].isEmpty })
        #expect(session.selectedPattern.events.map(\.pad) == [16])
        session.undo()
        #expect(session.selectedPattern.events.count == 3)

        // Clearing all 4 banks + notes empties everything in one undoable step.
        session.clearAllPads(clearNotes: true)
        #expect(session.project.pads.allSatisfy { $0.isEmpty })
        #expect(session.selectedPattern.events.isEmpty)
        session.undo()
        #expect(!session.project.pads[0].isEmpty)
        #expect(!session.project.pads[16].isEmpty)
        #expect(session.selectedPattern.events.count == 3)
    }

    @Test func reversedPadPlayheadMovesBackwardFromEndToStart() async throws {
        let frames = 24_000
        let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<frames { left[i] = 0.4 }
        }
        let asset = SampleAsset(name: "Rev", source: SourceInfo(kind: .imported, title: "Rev"),
                                sampleRate: 48_000, channelCount: 1, frameCount: frames,
                                startFrame: 0, endFrame: frames)
        let session = makeSession([(asset, buffer)])
        session.assign(asset, to: 0)
        session.editPad(0) { $0.reverse = true }
        try await Task.sleep(for: .milliseconds(80))

        func renderAndReadPlayhead(_ count: Int) -> Float {
            var left = [Float](repeating: 0, count: count)
            var right = [Float](repeating: 0, count: count)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, UInt32(count))
                }
            }
            var status = session.engine.status()
            return withUnsafeBytes(of: &status.padPlayhead) { $0.bindMemory(to: Float.self)[0] }
        }

        session.hitPad(0)
        let p1 = renderAndReadPlayhead(1024)
        let p2 = renderAndReadPlayhead(4096)
        let p3 = renderAndReadPlayhead(4096)
        #expect(p1 > 0.85 && p1 <= 1.0)
        #expect(p2 < p1 && p3 < p2 && p3 > 0)
    }

    @Test func spaceReplaysLastPreviewedSliceAndTracksBoundaryEdits() {
        let frames = 48_000
        let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<frames { left[i] = 0.25 }
        }
        let session = makeSession()
        session.deck.setAudio(buffer, waveform: WaveformPyramid.empty)
        session.deck.phase = .ready
        session.engine.setDeckBuffer(buffer)
        session.deck.select(0..<48_000)
        session.deck.sliceEqually(4) // 0..<12k, 12k..<24k, 24k..<36k, 36k..<48k

        func render256() -> Double {
            var l = [Float](repeating: 0, count: 256)
            var r = [Float](repeating: 0, count: 256)
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    sd_render(session.engine.kernel, lp.baseAddress, rp.baseAddress, 256)
                }
            }
            return session.engine.status().deckFrame
        }

        // Preview slice 3 (index 2: 24_000..<36_000), stop, then press Space -> must replay slice 3, not slice 1!
        #expect(session.previewSlice(at: 2))
        _ = render256()
        session.stopDeck()
        _ = render256()

        session.playbackFocus = .deck
        session.togglePrimaryPlay()
        let frameAtReplay = render256()
        #expect(frameAtReplay >= 24_000 && frameAtReplay < 26_000)

        // Move slice 3's start marker earlier to 20_000 -> Space replays from 20_000!
        session.stopDeck()
        _ = render256()
        session.deck.moveMarker(session.deck.markers[1].id, to: 20_000)
        session.togglePrimaryPlay()
        let frameAfterMove = render256()
        #expect(frameAfterMove >= 20_000 && frameAfterMove < 22_000)

        // Clearing audition focus returns Space to selection start (0).
        session.stopDeck()
        _ = render256()
        session.deck.clearAuditionFocus()
        session.togglePrimaryPlay()
        let frameAfterClear = render256()
        #expect(frameAfterClear >= 0 && frameAfterClear < 1_000)
    }

    @Test func groupParameterSyncUpdatesMembersPreservingBoundariesAndConvergingToggles() {
        let item = makeAsset(slices: 4)
        let session = makeSession([item])
        session.assignSlices(of: item.asset, startingAt: 0, chokeGroup: 2)
        // Put an unrelated pad in group 0 to make sure it is untouched.
        session.assign(item.asset, to: 10)
        // Introduce mismatched reverse state on pad 1 before syncing.
        session.editPad(1, syncGroup: false) { $0.reverse = true }
        session.endGesture()
        session.selectPad(0)

        let origStarts = (0..<4).map { session.project.pads[$0].startFrame }
        let origEnds = (0..<4).map { session.project.pads[$0].endFrame }

        // Adjusting volume syncs across all 4 pads in group 2 without touching group 0 or slice bounds.
        KnobParameter.volume.setNormalized(0.25, in: session, syncGroup: true)
        session.endGesture()
        let expectedGain = session.project.pads[0].gainDb
        #expect((0..<4).allSatisfy { abs(session.project.pads[$0].gainDb - expectedGain) < 1e-6 })
        #expect(abs(session.project.pads[10].gainDb - 0) < 1e-6)
        #expect((0..<4).map { session.project.pads[$0].startFrame } == origStarts)
        #expect((0..<4).map { session.project.pads[$0].endFrame } == origEnds)

        // Single undo reverts all 4 pads together.
        session.undo()
        #expect((0..<4).allSatisfy { abs(session.project.pads[$0].gainDb - 0) < 1e-6 })

        // Adjusting start knob only changes selected pad even when syncGroup is true.
        KnobParameter.start.setNormalized(0.05, in: session, syncGroup: true)
        #expect(session.project.pads[0].startFrame != origStarts[0])
        #expect(session.project.pads[1].startFrame == origStarts[1])

        // Explicit target toggle converges mismatched members cleanly.
        let targetRev = !session.project.pads[0].reverse
        session.editPad(0, syncGroup: true) { $0.reverse = targetRev }
        #expect((0..<4).allSatisfy { session.project.pads[$0].reverse == targetRev })
        #expect(!session.project.pads[10].reverse)
    }

    @Test func deckBoundaryMoveSyncsAdjacentPadsAndUndoesAtomically() async {
        let frames = 96_000
        let buffer = SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<frames { left[i] = 0.2 }
        }
        let source = SourceInfo(kind: .song, trackID: 123, title: "LinkedLoop")
        let session = makeSession()
        session.deck.source = source
        session.deck.setAudio(buffer, waveform: await WaveformPyramid.build(buffer))
        session.deck.phase = .ready
        let marker = SliceMarker(frame: 36_000)
        session.deck.setMarkers([marker], selection: 24_000..<48_000)
        session.deck.endGesture()

        // Send slices 1 (24k..<36k) and 2 (36k..<48k) to pads 0 & 1 grouped.
        await session.sendSlicesToPads(startingAt: 0, chokeGroup: 2)
        let pad0InitialEnd = session.project.pads[0].endFrame
        let pad1InitialStart = session.project.pads[1].startFrame
        #expect(session.project.pads[0].chokeGroup == 2)
        #expect(session.project.pads[1].chokeGroup == 2)

        // Bindings at 36_000 must find Pad 0's end AND Pad 1's start.
        let bindings = session.linkedPadBoundaries(atDeckFrame: 36_000, kind: .sliceMarker)
        #expect(bindings.count == 2)
        #expect(bindings.contains(where: { $0.pad == 0 && $0.edge == .end }))
        #expect(bindings.contains(where: { $0.pad == 1 && $0.edge == .start }))

        // Move Slice 2's start earlier by 6_000 frames (36_000 -> 30_000).
        session.deck.moveMarker(marker.id, to: 30_000)
        let hitLimit = session.applyDeckBoundaryMove(bindings: bindings, toDeckFrame: 30_000, coalesceKey: marker.id.uuidString)
        session.deck.endGesture()
        session.endGesture()

        #expect(!hitLimit)
        #expect(session.deck.markers[0].frame == 30_000)
        #expect(session.project.pads[0].endFrame == pad0InitialEnd - 6_000)
        #expect(session.project.pads[1].startFrame == pad1InitialStart - 6_000)

        // Single undoLatest reverts BOTH deck marker AND both pads atomically!
        session.undoLatest()
        #expect(session.deck.markers[0].frame == 36_000)
        #expect(session.project.pads[0].endFrame == pad0InitialEnd)
        #expect(session.project.pads[1].startFrame == pad1InitialStart)

        // Single redoLatest reapplies BOTH atomically!
        session.redoLatest()
        #expect(session.deck.markers[0].frame == 30_000)
        #expect(session.project.pads[0].endFrame == pad0InitialEnd - 6_000)
        #expect(session.project.pads[1].startFrame == pad1InitialStart - 6_000)
    }

    @Test func padFocusSwitchesDeckSourceAndHistoryRestoresPriorWorkflow() async throws {
        let songFrames = 96_000
        let songBuffer = SampleBuffer(frameCount: songFrames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<songFrames { left[i] = 0.2 }
        }
        let kickItem = makeAsset(slices: 0, frames: 24_000)
        let session = makeSession([kickItem])
        session.assign(kickItem.asset, to: 0) // Pad A1 = Kick (distinct source)

        // Load Song A on deck with a custom selection, 3 markers, and zoomed viewport.
        let songSource = SourceInfo(kind: .song, trackID: 555, title: "Song A")
        session.deck.source = songSource
        session.deck.setAudio(songBuffer, waveform: await WaveformPyramid.build(songBuffer))
        session.deck.phase = .ready
        session.deck.setMarkers([SliceMarker(frame: 30_000), SliceMarker(frame: 42_000)], selection: 24_000..<60_000)
        session.deck.visible = 20_000..<64_000
        let songWorkspaceID = try #require(session.deck.workspaceKey)
        await session.sendSlicesToPads(startingAt: 8, chokeGroup: 2) // Pads A9..A11 = Song A slices

        // Clicking Pad A1 (different source) saves Song A workspace and switches deck to Kick.
        session.focusDeck(forPad: 0)
        for _ in 0..<200 where !session.deck.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.deck.editingAssetID == kickItem.asset.id)
        #expect(session.deckWorkspaceSummaries.contains(where: { $0.id == songWorkspaceID }))

        // Clicking Pad A9 (slice from Song A) restores the full Song A workspace in 0 ms!
        session.focusDeck(forPad: 8)
        #expect(session.deck.workspaceKey == songWorkspaceID)
        #expect(session.deck.editingAssetID == nil)
        #expect(session.deck.selection == 24_000..<60_000)
        #expect(session.deck.markers.map(\.frame) == [30_000, 42_000])
        #expect(session.deck.visible == 20_000..<64_000)

        // Switching back to Kick via source switcher restores Kick immediately too.
        let kickWorkspaceID = "asset:\(kickItem.asset.id.uuidString)"
        #expect(session.switchDeckWorkspace(id: kickWorkspaceID))
        #expect(session.deck.editingAssetID == kickItem.asset.id)

        // Switching back to Song A via source switcher restores all edits cleanly.
        #expect(session.switchDeckWorkspace(id: songWorkspaceID))
        #expect(session.deck.workspaceKey == songWorkspaceID)
        #expect(session.deck.markers.map(\.frame) == [30_000, 42_000])
    }

    @Test func directPadEdgeDragEditsStandaloneAndLinkedSlicesOnDeck() async throws {
        // 1. Standalone single-shot pad on deck: dragging its start & end handles edits pad directly.
        let kick = makeAsset(slices: 0, frames: 24_000)
        let session = makeSession([kick])
        session.assign(kick.asset, to: 0)
        session.selectPad(0)
        session.focusDeck(forPad: 0)
        for _ in 0..<200 where !session.deck.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }

        let startDrag = try #require(session.beginPadDeckEdgeDrag(pad: 0, edge: .start, anchorDeckFrame: 0))
        #expect(startDrag.linkedMarkerID == nil)
        #expect(!session.updatePadDeckEdgeDrag(startDrag, toDeckFrame: 4_000))
        session.endGesture()
        #expect(session.project.pads[0].startFrame == 4_000)

        let endDrag = try #require(session.beginPadDeckEdgeDrag(pad: 0, edge: .end, anchorDeckFrame: 24_000))
        #expect(!session.updatePadDeckEdgeDrag(endDrag, toDeckFrame: 18_000))
        session.endGesture()
        #expect(session.project.pads[0].endFrame == 18_000)

        // Single undo reverts end trim without disturbing unrelated deck state.
        session.undoLatest()
        #expect(session.project.pads[0].endFrame == 24_000)
        #expect(session.project.pads[0].startFrame == 4_000)

        // 2. Shared multi-slice pad on song deck: dragging Pad 1's end handle moves shared marker + Pad 2's start!
        let songSession = makeSession()
        let songFrames = 96_000
        let songBuffer = SampleBuffer(frameCount: songFrames, sampleRate: 48_000, channelCount: 1) { left, _ in
            for i in 0..<songFrames { left[i] = 0.25 }
        }
        songSession.deck.source = SourceInfo(kind: .song, trackID: 777, title: "Chops")
        songSession.deck.setAudio(songBuffer, waveform: await WaveformPyramid.build(songBuffer))
        songSession.deck.phase = .ready
        let sharedMarker = SliceMarker(frame: 36_000)
        songSession.deck.setMarkers([sharedMarker], selection: 24_000..<48_000)
        songSession.deck.endGesture()
        await songSession.sendSlicesToPads(startingAt: 8, chokeGroup: 2) // Pad 8 = 24k..36k, Pad 9 = 36k..48k

        let p8EndBefore = songSession.project.pads[8].endFrame
        let p9StartBefore = songSession.project.pads[9].startFrame

        let linkedDrag = try #require(songSession.beginPadDeckEdgeDrag(pad: 8, edge: .end, anchorDeckFrame: 36_000))
        #expect(linkedDrag.linkedMarkerID == sharedMarker.id)
        #expect(!songSession.updatePadDeckEdgeDrag(linkedDrag, toDeckFrame: 32_000))
        songSession.deck.endGesture()
        songSession.endGesture()

        #expect(songSession.deck.markers[0].frame == 32_000)
        #expect(songSession.project.pads[8].endFrame == p8EndBefore - 4_000)
        #expect(songSession.project.pads[9].startFrame == p9StartBefore - 4_000)

        // Single undoLatest atomically restores marker + Pad 8 end + Pad 9 start.
        songSession.undoLatest()
        #expect(songSession.deck.markers[0].frame == 36_000)
        #expect(songSession.project.pads[8].endFrame == p8EndBefore)
        #expect(songSession.project.pads[9].startFrame == p9StartBefore)
    }

    @Test func deckPitchTransposesAudioKeyWorkspaceAndPads() async throws {
        // Generate a clean 440 Hz sine wave on the waveform deck.
        let sampleRate = 48_000.0
        let frames = 48_000
        let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
            for i in 0..<frames {
                left[i] = sinf(Float(2.0 * Double.pi * 440.0 * Double(i) / sampleRate)) * 0.5
            }
        }
        let session = makeSession()
        session.deck.source = SourceInfo(kind: .song, trackID: 888, title: "Tone")
        session.deck.setAudio(buffer, waveform: await WaveformPyramid.build(buffer))
        session.deck.phase = .ready
        session.deck.key = KeyEstimate(key: MusicalKey(tonic: 0, isMinor: false), confidence: 0.9) // C major
        session.deck.tempo = TempoEstimate(bpm: 100, confidence: 1, firstBeatFrame: 0)
        session.engine.setDeckBuffer(buffer)

        func measureDeckFrequency(pitch: Double) -> Double {
            session.setDeckPitch(pitch, syncEditingPad: false)
            session.playDeck(0..<frames, loop: true)
            // Warm up past de-click & pitch smoothing ramp.
            var warmL = [Float](repeating: 0, count: 2048)
            var warmR = [Float](repeating: 0, count: 2048)
            warmL.withUnsafeMutableBufferPointer { l in
                warmR.withUnsafeMutableBufferPointer { r in
                    sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 2048)
                }
            }
            let n = 8192
            var outL = [Float](repeating: 0, count: n)
            var outR = [Float](repeating: 0, count: n)
            outL.withUnsafeMutableBufferPointer { l in
                outR.withUnsafeMutableBufferPointer { r in
                    sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, UInt32(n))
                }
            }
            session.stopDeck()
            var crossings = 0
            for i in 1..<n where outL[i - 1] <= 0 && outL[i] > 0 {
                crossings += 1
            }
            return Double(crossings) * sampleRate / Double(n)
        }

        let freqNormal = measureDeckFrequency(pitch: 0)
        let freqOctaveUp = measureDeckFrequency(pitch: 12)
        let freqOctaveDown = measureDeckFrequency(pitch: -12)
        #expect(abs(freqNormal - 440) < 15)
        #expect(abs(freqOctaveUp - 880) < 25)
        #expect(abs(freqOctaveDown - 220) < 15)

        // Transposed key and effective BPM reflect pitch shift accurately.
        session.setDeckPitch(2.3, syncEditingPad: false) // +2 st, +30 cents
        #expect(session.deck.transposedKey?.key.name == "D")
        #expect(session.deck.effectiveBPM != nil && abs(session.deck.effectiveBPM! - 100 * pow(2.0, 2.3 / 12.0)) < 0.01)

        // Sending slices to pads carries over both semitones and fractional cents.
        session.deck.sliceEqually(2)
        await session.sendSlicesToPads(startingAt: 0, chokeGroup: 1)
        #expect(session.project.pads[0].semitones == 2)
        #expect(session.project.pads[0].cents == 30)
        #expect(session.project.pads[1].semitones == 2)
        #expect(session.project.pads[1].cents == 30)

        // Workspace history preserves pitch when switching away and back.
        let toneKey = try #require(session.deck.workspaceKey)
        let other = makeAsset(slices: 0, frames: 12_000)
        let session2 = makeSession([other])
        session2.assign(other.asset, to: 4)
        session2.deck.source = SourceInfo(kind: .song, trackID: 889, title: "SongP")
        session2.deck.setAudio(buffer, waveform: await WaveformPyramid.build(buffer))
        session2.deck.phase = .ready
        session2.setDeckPitch(-5, syncEditingPad: false)
        let songPKey = try #require(session2.deck.workspaceKey)
        session2.focusDeck(forPad: 4)
        for _ in 0..<200 where !session2.deck.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session2.deck.pitchSemitones == 0)
        #expect(session2.switchDeckWorkspace(id: songPKey))
        #expect(session2.deck.pitchSemitones == -5)
        _ = toneKey
    }

    @Test func pianoRollOneShotMelodicEditingAutoPolyphonyAndDSPChordPlayback() async throws {
        // One-Shot sine pad at 48 kHz (1 second long so all 3 chord voices stay active during render).
        let sampleRate = 48_000.0
        let frames = 48_000
        let toneBuffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
            for i in 0..<frames {
                left[i] = sinf(Float(2.0 * Double.pi * 261.63 * Double(i) / sampleRate)) * 0.4
            }
        }
        let asset = SampleAsset(
            name: "OneShotSynth",
            source: SourceInfo(kind: .imported, title: "OneShotSynth"),
            sampleRate: sampleRate,
            channelCount: 1,
            frameCount: frames,
            startFrame: 0,
            endFrame: frames
        )
        let session = makeSession([(asset, toneBuffer)])
        session.pushWholeProject()
        session.assign(asset, to: 0)
        session.selectPad(0)
        // Wait for async reloadPad(0) to finish loading toneBuffer & params into the DSP kernel.
        var outL = [Float](repeating: 0, count: 1024)
        var outR = [Float](repeating: 0, count: 1024)
        for _ in 0..<200 {
            session.hitPad(0)
            outL.withUnsafeMutableBufferPointer { l in
                outR.withUnsafeMutableBufferPointer { r in
                    sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 256)
                }
            }
            if session.engine.status().activeVoices >= 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        session.engine.allNotesOff()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }
        #expect(session.project.pads[0].playMode == PlayMode.oneShot)
        #expect(session.project.pads[0].mono == true)
        #expect(session.project.pads[0].chokeGroup == 0)

        // Single note keeps mono untouched.
        let rootID = try #require(session.addPianoNote(pad: 0, tick: 0, semitones: 0, duration: 960, velocity: 0.9))
        session.endGesture()
        #expect(session.project.pads[0].mono == true)

        // Adding overlapping E3 (+4) & G3 (+7) forms a triad and auto-enables polyphony.
        let thirdID = try #require(session.addPianoNote(pad: 0, tick: 0, semitones: 4, duration: 960, velocity: 0.8))
        session.endGesture()
        #expect(session.project.pads[0].mono == false)
        let fifthID = try #require(session.addPianoNote(pad: 0, tick: 0, semitones: 7, duration: 960, velocity: 0.85))
        session.endGesture()
        #expect(session.selectedPattern.events.filter { $0.pad == 0 }.count == 3)

        // Play the pattern from tick 0: all 3 chord voices must sound simultaneously on the One-Shot pad!
        session.play()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }
        let polyVoices = session.engine.status().activeVoices
        #expect(polyVoices >= 3)
        session.stop()
        session.engine.allNotesOff()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }

        // Switching back to mono forces a single voice even when 3 notes sit on tick 0.
        session.setPadMono(true, for: 0)
        session.play()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }
        let monoVoices = session.engine.status().activeVoices
        #expect(monoVoices == 1)
        session.stop()
        session.engine.allNotesOff()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }

        // Even when a pad belongs to a choke group, polyphonic mode still plays chords on itself
        // while triggering a different pad in the same group still chokes it cleanly!
        session.assign(asset, to: 1)
        for _ in 0..<200 {
            session.hitPad(1)
            outL.withUnsafeMutableBufferPointer { l in
                outR.withUnsafeMutableBufferPointer { r in
                    sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 256)
                }
            }
            if session.engine.status().activeVoices >= 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        session.engine.allNotesOff()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }
        session.setChokeGroup(2, for: 0)
        session.setChokeGroup(2, for: 1)
        session.setPadMono(false, for: 0)
        session.play()
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }
        #expect(session.engine.status().activeVoices >= 3)
        session.hitPad(1)
        outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                sd_render(session.engine.kernel, l.baseAddress, r.baseAddress, 1024)
            }
        }
        // Pad 1 choked all 3 voices of Pad 0 in group 2, leaving only Pad 1 active.
        #expect(session.engine.status().activeVoices == 1)
        session.stop()

        // Draw + live resize coalesces into ONE undo step.
        let leadID = try #require(session.addPianoNote(pad: 0, tick: 960, semitones: 12, duration: 240, velocity: 0.85))
        session.resizePianoNote(leadID, duration: 720)
        session.endGesture()
        let leadDurBeforeUndo = session.selectedPattern.events.first(where: { $0.id == leadID })?.duration
        #expect(leadDurBeforeUndo == 720)
        session.undo()
        let leadAfterUndo = session.selectedPattern.events.contains(where: { $0.id == leadID })
        #expect(!leadAfterUndo)
        session.redo()
        let leadDurAfterRedo = session.selectedPattern.events.first(where: { $0.id == leadID })?.duration
        #expect(leadDurAfterRedo == 720)

        // Move, transpose, and remove note cleanly.
        session.movePianoNote(leadID, toTick: 1440, semitones: 14)
        session.endGesture()
        let moved = try #require(session.selectedPattern.events.first(where: { $0.id == leadID }))
        #expect(moved.tick == 1440)
        #expect(moved.semitones == 14)

        session.transposePadNotes(pad: 0, delta: -2)
        let pitches = Set(session.selectedPattern.events.filter { $0.pad == 0 }.map { Int($0.semitones.rounded()) })
        #expect(pitches == [-2, 2, 5, 12])

        session.removePianoNote(rootID)
        session.removePianoNote(thirdID)
        session.removePianoNote(fifthID)
        #expect(session.selectedPattern.events.filter { $0.pad == 0 }.map(\.id) == [leadID])
    }
}
