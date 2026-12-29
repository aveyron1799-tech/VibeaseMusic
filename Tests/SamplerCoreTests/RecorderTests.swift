import AVFoundation
import Foundation
import Testing
@testable import SamplerCore

private func feed(_ samples: [Float], to processor: CaptureProcessor) {
    samples.withUnsafeBufferPointer { pointer in
        processor.processMono(pointer.baseAddress!, frameCount: pointer.count)
    }
}

@Test func armedCaptureIncludesExactlyFiftyMillisecondsOfPreRoll() throws {
    let sampleRate = 48_000.0
    let preRollFrames = 2_400
    let triggerOffset = 100
    let processor = CaptureProcessor(sampleRate: sampleRate, maximumDuration: 2, preRollSeconds: 0.05)
    processor.arm(takeID: 7, thresholdDb: -20)

    let historyCount = 4_800
    var history = [Float](repeating: 0, count: historyCount)
    for index in 0..<historyCount {
        history[index] = -0.03 - Float(index) * 2e-6
    }
    feed(history, to: processor)
    #expect(processor.appliedTake == 7)
    #expect(processor.phase == .armed)
    #expect(processor.capturedFrameCount == 0)

    var attack = [Float](repeating: 0.01, count: 1_024)
    for index in triggerOffset..<attack.count {
        attack[index] = index == triggerOffset ? 0.75 : 0.2
    }
    feed(attack, to: processor)

    #expect(processor.phase == .recording)
    #expect(!processor.isLimitReached)
    let expectedCount = preRollFrames + attack.count - triggerOffset
    #expect(processor.capturedFrames(for: 7) == expectedCount)
    #expect(processor.capturedDuration == Double(expectedCount) / sampleRate)

    let captured = processor.copyCapturedSamples()
    #expect(captured.count == expectedCount)
    let fromHistory = preRollFrames - triggerOffset
    let historyStart = historyCount - fromHistory
    for offset in 0..<fromHistory {
        #expect(captured[offset] == history[historyStart + offset])
    }
    for offset in 0..<triggerOffset {
        #expect(captured[fromHistory + offset] == attack[offset])
    }
    #expect(captured[preRollFrames] == 0.75)
    #expect(captured[preRollFrames + 1] == 0.2)
    #expect(captured.last == attack.last)

    let buffer = try #require(processor.makeSampleBuffer())
    #expect(buffer.frameCount == expectedCount)
    #expect(buffer.sampleRate == sampleRate)
    #expect(buffer.channelCount == 1)
    #expect(buffer.left[preRollFrames] == 0.75)
}

@Test func immediateCaptureStopsAtMaximumDuration() {
    let sampleRate = 1_000.0
    let processor = CaptureProcessor(sampleRate: sampleRate, maximumDuration: 0.5, preRollSeconds: 0.05)
    processor.recordImmediately(takeID: 3)

    let first: [Float] = (0..<200).map { Float($0) / 1_000 }
    feed(first, to: processor)
    #expect(processor.appliedTake == 3)
    #expect(processor.capturedFrameCount == 200)
    #expect(!processor.isLimitReached)
    #expect(processor.meter.livePeaks() == [first.max()!])

    let second: [Float] = (0..<500).map { Float($0 + 500) / 1_000 }
    feed(second, to: processor)
    #expect(processor.capturedFrameCount == 500)
    #expect(processor.isLimitReached)
    #expect(processor.capturedDuration == 0.5)

    let captured = processor.copyCapturedSamples()
    #expect(captured.count == 500)
    #expect(captured[0] == first[0])
    #expect(captured[199] == first[199])
    #expect(captured[200] == second[0])
    #expect(captured[499] == second[299])

    feed([1, 1, 1], to: processor)
    #expect(processor.capturedFrameCount == 500)
    #expect(processor.copyCapturedSamples().last == second[299])
}

@Test func preRollNeverExceedsTakeCapacity() {
    let processor = CaptureProcessor(sampleRate: 1_000, maximumDuration: 0.005, preRollSeconds: 0.05)
    processor.arm(takeID: 9, thresholdDb: -20)
    let quiet: [Float] = (0..<100).map { -0.05 - Float($0) * 0.0001 }
    feed(quiet, to: processor)

    var block = [Float](repeating: 0, count: 20)
    for index in 0..<10 {
        block[index] = -0.08 - Float(index) * 0.001
    }
    block[10] = 0.9
    feed(block, to: processor)

    #expect(processor.isLimitReached)
    #expect(processor.capturedFrames(for: 9) == 5)
    #expect(processor.copyCapturedSamples() == Array(block[5..<10]))
}

@Test func haltPreservesTheTakeAndANewTakeClearsIt() {
    let processor = CaptureProcessor(sampleRate: 1_000, maximumDuration: 2, preRollSeconds: 0.01)
    processor.arm(takeID: 1, thresholdDb: -6)
    feed([Float](repeating: 0, count: 100), to: processor)
    #expect(processor.phase == .armed)
    #expect(processor.capturedFrameCount == 0)

    var hit = [Float](repeating: 0.2, count: 10)
    hit[0] = 0.9
    feed(hit, to: processor)
    #expect(processor.phase == .recording)
    #expect(processor.capturedFrames(for: 1) == 20)
    let firstTake = processor.copyCapturedSamples()
    #expect(firstTake.prefix(10).allSatisfy { $0 == 0 })
    #expect(firstTake[10] == 0.9)

    processor.halt()
    feed([Float](repeating: 1, count: 50), to: processor)
    #expect(processor.phase == .monitoring)
    #expect(processor.capturedFrameCount == 20)
    #expect(processor.copyCapturedSamples() == firstTake)

    processor.recordImmediately(takeID: 2)
    let next: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5]
    feed(next, to: processor)
    #expect(processor.appliedTake == 2)
    #expect(processor.capturedFrames(for: 1) == 0)
    #expect(processor.capturedFrames(for: 2) == next.count)
    #expect(processor.copyCapturedSamples() == next)
}

@Test func captureDownmixesDeinterleavedInterleavedAndMonoBuffers() throws {
    let stereoFormat = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false
    ))
    let stereo = try #require(AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: 4))
    stereo.frameLength = 4
    let stereoData = try #require(stereo.floatChannelData)
    let left: [Float] = [1, 0.5, -1, 0.25]
    let right: [Float] = [0, 0.5, 1, 0.75]
    for index in 0..<4 {
        stereoData[0][index] = left[index]
        stereoData[1][index] = right[index]
    }
    let deinterleaved = CaptureProcessor(sampleRate: 48_000, maximumDuration: 1)
    deinterleaved.recordImmediately(takeID: 1)
    deinterleaved.process(stereo)
    #expect(deinterleaved.copyCapturedSamples() == [0.5, 0.5, 0, 0.5])

    let interleavedFormat = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true
    ))
    let interleaved = try #require(AVAudioPCMBuffer(pcmFormat: interleavedFormat, frameCapacity: 4))
    interleaved.frameLength = 4
    let interleavedData = try #require(interleaved.floatChannelData)
    let packed: [Float] = [1, -1, 0.5, 0.5, -0.5, 0.25, 0, 1]
    for index in 0..<packed.count {
        interleavedData[0][index] = packed[index]
    }
    let packedProcessor = CaptureProcessor(sampleRate: 48_000, maximumDuration: 1)
    packedProcessor.recordImmediately(takeID: 1)
    packedProcessor.process(interleaved)
    #expect(packedProcessor.copyCapturedSamples() == [0, 0.5, -0.125, 0.5])

    let monoFormat = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false
    ))
    let mono = try #require(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 3))
    mono.frameLength = 3
    let monoData = try #require(mono.floatChannelData)
    monoData[0][0] = 0.1
    monoData[0][1] = -0.2
    monoData[0][2] = 0.3
    let monoProcessor = CaptureProcessor(sampleRate: 48_000, maximumDuration: 1)
    monoProcessor.recordImmediately(takeID: 1)
    monoProcessor.process(mono)
    #expect(monoProcessor.copyCapturedSamples() == [0.1, -0.2, 0.3])

    // 4-channel interface with mic on channel 0 must not be attenuated by unused channels 2..3.
    let quadLayout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4))
    let quadFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: quadLayout
    )
    let quad = try #require(AVAudioPCMBuffer(pcmFormat: quadFormat, frameCapacity: 2))
    quad.frameLength = 2
    let quadData = try #require(quad.floatChannelData)
    quadData[0][0] = 0.8; quadData[0][1] = 0.4
    quadData[1][0] = 0.0; quadData[1][1] = 0.0
    quadData[2][0] = 0.0; quadData[2][1] = 0.0
    quadData[3][0] = 0.0; quadData[3][1] = 0.0
    let quadProcessor = CaptureProcessor(sampleRate: 48_000, maximumDuration: 1)
    quadProcessor.recordImmediately(takeID: 1)
    quadProcessor.process(quad)
    #expect(quadProcessor.copyCapturedSamples() == [0.4, 0.2])
}

@Test func recorderMeterTracksPeaksWrapsAndResets() {
    let meter = RecorderMeter()
    #expect(meter.peak == 0)
    #expect(meter.livePeaks().isEmpty)

    meter.update(peak: 0.4, appendPeak: false)
    #expect(meter.peak == 0.4)
    #expect(meter.livePeaks().isEmpty)

    meter.update(peak: 0.25, appendPeak: true)
    meter.update(peak: 0.75, appendPeak: true)
    meter.update(peak: 1.5, appendPeak: true)
    #expect(meter.peak == 1.5)
    #expect(meter.livePeaks() == [0.25, 0.75, 1])

    meter.resetPeak()
    #expect(meter.peak == 0)
    #expect(meter.livePeaks() == [0.25, 0.75, 1])

    meter.reset()
    #expect(meter.peak == 0)
    #expect(meter.livePeaks().isEmpty)

    for index in 0..<(RecorderMeter.capacity + 44) {
        meter.update(peak: Float(index) / 300, appendPeak: true)
    }
    let peaks = meter.livePeaks()
    #expect(peaks.count == RecorderMeter.capacity)
    #expect(peaks.first == Float(44) / 300)
    #expect(peaks.last == Float(RecorderMeter.capacity + 43) / 300)
}

@Test @MainActor func micRecorderStaysIdleWithoutOpeningTheMicrophone() async {
    let recorder = MicRecorder()
    #expect(recorder.state == .idle)
    #expect(recorder.devices.isEmpty)
    #expect(recorder.selectedDeviceID == nil)
    #expect(recorder.elapsed == 0)
    #expect(recorder.inputPeak == 0)
    #expect(recorder.livePeaks().isEmpty)
    #expect(MicRecorder.maximumDuration == 300)
    #expect(CaptureProcessor.defaultMaximumDuration == MicRecorder.maximumDuration)
    #expect(recorder.thresholdDb == -36)

    #expect(throws: MicRecorderError.self) {
        try recorder.start(waitForSignal: false)
    }
    #expect(throws: MicRecorderError.self) {
        try recorder.start(waitForSignal: true)
    }
    #expect(await recorder.finish() == nil)
    recorder.cancel()
    recorder.stopMonitoring()
    #expect(recorder.state == .idle)
    #expect(recorder.inputPeak == 0)
    #expect(recorder.livePeaks().isEmpty)

    #expect(MicRecorderError.permissionDenied.errorDescription?.contains("麦克风权限") == true)
    #expect(MicRecorderError.noInput.errorDescription?.contains("录音设备") == true)
    #expect(MicRecorderError.failed("测试").errorDescription?.contains("测试") == true)
}
