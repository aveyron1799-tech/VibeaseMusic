import Accelerate
import AVFoundation
import Foundation

public enum AudioFileError: LocalizedError {
    case unreadable(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): return String(localized: "无法读取音频文件：\(name)")
        case .empty: return String(localized: "音频文件是空的")
        }
    }
}

public enum AudioFiles {
    public static let importableExtensions: Set<String> = [
        "wav", "wave", "aif", "aiff", "aifc", "caf", "mp3", "m4a", "aac", "mp4", "flac",
    ]

    public static func canImport(_ url: URL) -> Bool {
        importableExtensions.contains(url.pathExtension.lowercased())
    }

    /// Decodes a whole file to float at its native rate. Channels beyond stereo are dropped.
    /// Blocking; call off the main thread.
    public static func decode(_ url: URL, progress: ((Double) -> Void)? = nil) throws -> SampleBuffer {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw AudioFileError.unreadable(url.lastPathComponent)
        }
        let format = file.processingFormat
        let expected = max(Int(file.length), 0)
        guard format.sampleRate.isFinite, format.sampleRate > 0,
              format.channelCount > 0,
              let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw AudioFileError.empty
        }
        let channels = min(Int(format.channelCount), 2)
        var leftSamples: [Float] = []
        var rightSamples: [Float] = []
        if expected > 0 {
            leftSamples.reserveCapacity(expected)
            if channels == 2 { rightSamples.reserveCapacity(expected) }
        }
        while true {
            try Task.checkCancellation()
            chunk.frameLength = 0
            do {
                try file.read(into: chunk, frameCount: 65_536)
            } catch {
                // AVAudioFile throws at EOF on some compressed streams after returning final frames.
                if !leftSamples.isEmpty { break }
                throw AudioFileError.unreadable(url.lastPathComponent)
            }
            let count = Int(chunk.frameLength)
            guard count > 0, let data = chunk.floatChannelData else { break }
            leftSamples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: count))
            if channels == 2 {
                rightSamples.append(contentsOf: UnsafeBufferPointer(start: data[1], count: count))
            }
            if expected > 0 {
                progress?(min(1, Double(leftSamples.count) / Double(expected)))
            }
        }
        let totalFrames = leftSamples.count
        guard totalFrames > 0 else { throw AudioFileError.empty }
        progress?(1)
        return SampleBuffer(frameCount: totalFrames, sampleRate: format.sampleRate, channelCount: channels) { l, r in
            leftSamples.withUnsafeBufferPointer { l.update(from: $0.baseAddress!, count: totalFrames) }
            if channels == 2 {
                rightSamples.withUnsafeBufferPointer { r.update(from: $0.baseAddress!, count: totalFrames) }
            }
        }
    }

    /// Writes 16 or 24 bit PCM WAV. The file appears at `url` only when complete.
    public static func writeWAV(_ buffer: SampleBuffer, range: Range<Int>? = nil, to url: URL,
                                bitDepth: Int = 24) throws {
        let range = (range ?? 0..<buffer.frameCount).clamped(to: 0..<buffer.frameCount)
        guard !range.isEmpty else { throw AudioFileError.empty }
        try PCMWAV.write(buffer, range: range, to: url, bitDepth: bitDepth)
    }
}

enum PCMWAV {
    static func write(_ buffer: SampleBuffer, range: Range<Int>, to url: URL,
                      bitDepth: Int) throws {
        guard bitDepth == 16 || bitDepth == 24 else {
            throw AudioFileError.unreadable("\(bitDepth) bit")
        }
        guard !range.isEmpty, buffer.sampleRate.isFinite, buffer.sampleRate > 0 else { throw AudioFileError.empty }
        let channels = buffer.channelCount
        let bytesPerSample = bitDepth / 8
        let blockAlign = channels * bytesPerSample
        let rawByteRate = (buffer.sampleRate * Double(blockAlign)).rounded()
        let (dataSize, overflow) = range.count.multipliedReportingOverflow(by: blockAlign)
        guard !overflow, dataSize <= Int(UInt32.max - 36),
              rawByteRate.isFinite, rawByteRate > 0, rawByteRate <= Double(UInt32.max) else {
            throw AudioFileError.unreadable(url.lastPathComponent)
        }
        let byteRate = UInt32(rawByteRate)
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? fileManager.removeItem(at: temporary) }

        var fileError: Error?
        fileManager.createFile(atPath: temporary.path, contents: nil)
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: header(
                sampleRate: UInt32(buffer.sampleRate.rounded()),
                channels: UInt16(channels), bitDepth: UInt16(bitDepth),
                blockAlign: UInt16(blockAlign), byteRate: byteRate, dataSize: UInt32(dataSize)
            ))

            let chunkFrames = 16_384
            let scale: Float = bitDepth == 16 ? 32_767 : 8_388_607
            var leftChunk = [Float](repeating: 0, count: chunkFrames)
            var rightChunk = [Float](repeating: 0, count: chunkFrames)
            var quantizedL = [Int32](repeating: 0, count: chunkFrames)
            var quantizedR = [Int32](repeating: 0, count: chunkFrames)
            var byteBuffer = [UInt8](repeating: 0, count: chunkFrames * blockAlign)
            var position = range.lowerBound
            while position < range.upperBound {
                try Task.checkCancellation()
                let count = min(chunkFrames, range.upperBound - position)
                leftChunk.withUnsafeMutableBufferPointer { destination in
                    let dst = destination.baseAddress!
                    let src = buffer.left + position
                    for i in 0..<count {
                        let s = src[i]
                        dst[i] = s.isFinite ? s : 0
                    }
                }
                if channels == 2 {
                    rightChunk.withUnsafeMutableBufferPointer { destination in
                        let dst = destination.baseAddress!
                        let src = buffer.right + position
                        for i in 0..<count {
                            let s = src[i]
                            dst[i] = s.isFinite ? s : 0
                        }
                    }
                }
                var lower: Float = -1
                var upper: Float = 1
                var gain = scale
                quantizedL.withUnsafeMutableBufferPointer { quantized in
                    leftChunk.withUnsafeMutableBufferPointer { pointer in
                        vDSP_vclip(pointer.baseAddress!, 1, &lower, &upper,
                                   pointer.baseAddress!, 1, vDSP_Length(count))
                        vDSP_vsmul(pointer.baseAddress!, 1, &gain,
                                   pointer.baseAddress!, 1, vDSP_Length(count))
                        vDSP_vfix32(pointer.baseAddress!, 1, quantized.baseAddress!, 1, vDSP_Length(count))
                    }
                }
                if channels == 2 {
                    quantizedR.withUnsafeMutableBufferPointer { quantized in
                        rightChunk.withUnsafeMutableBufferPointer { pointer in
                            vDSP_vclip(pointer.baseAddress!, 1, &lower, &upper,
                                       pointer.baseAddress!, 1, vDSP_Length(count))
                            vDSP_vsmul(pointer.baseAddress!, 1, &gain,
                                       pointer.baseAddress!, 1, vDSP_Length(count))
                            vDSP_vfix32(pointer.baseAddress!, 1, quantized.baseAddress!, 1, vDSP_Length(count))
                        }
                    }
                }

                let chunkByteCount = count * blockAlign
                byteBuffer.withUnsafeMutableBufferPointer { output in
                    var destination = output.baseAddress!
                    if channels == 2 {
                        for index in 0..<count {
                            let left = quantizedL[index]
                            let right = quantizedR[index]
                            if bitDepth == 16 {
                                destination[0] = UInt8(truncatingIfNeeded: left)
                                destination[1] = UInt8(truncatingIfNeeded: left >> 8)
                                destination[2] = UInt8(truncatingIfNeeded: right)
                                destination[3] = UInt8(truncatingIfNeeded: right >> 8)
                            } else {
                                destination[0] = UInt8(truncatingIfNeeded: left)
                                destination[1] = UInt8(truncatingIfNeeded: left >> 8)
                                destination[2] = UInt8(truncatingIfNeeded: left >> 16)
                                destination[3] = UInt8(truncatingIfNeeded: right)
                                destination[4] = UInt8(truncatingIfNeeded: right >> 8)
                                destination[5] = UInt8(truncatingIfNeeded: right >> 16)
                            }
                            destination = destination.advanced(by: blockAlign)
                        }
                    } else {
                        for index in 0..<count {
                            let value = quantizedL[index]
                            if bitDepth == 16 {
                                destination[0] = UInt8(truncatingIfNeeded: value)
                                destination[1] = UInt8(truncatingIfNeeded: value >> 8)
                            } else {
                                destination[0] = UInt8(truncatingIfNeeded: value)
                                destination[1] = UInt8(truncatingIfNeeded: value >> 8)
                                destination[2] = UInt8(truncatingIfNeeded: value >> 16)
                            }
                            destination = destination.advanced(by: bytesPerSample)
                        }
                    }
                }
                try byteBuffer.withUnsafeBufferPointer { raw in
                    try handle.write(contentsOf: UnsafeRawBufferPointer(start: raw.baseAddress!, count: chunkByteCount))
                }
                position += count
            }
        } catch {
            fileError = error
        }
        if let fileError { throw fileError }
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
    }

    private static func header(sampleRate: UInt32, channels: UInt16, bitDepth: UInt16,
                               blockAlign: UInt16, byteRate: UInt32, dataSize: UInt32) -> Data {
        var data = Data()
        data.reserveCapacity(44)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize, to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16), to: &data)
        append(UInt16(1), to: &data)
        append(channels, to: &data)
        append(sampleRate, to: &data)
        append(byteRate, to: &data)
        append(blockAlign, to: &data)
        append(bitDepth, to: &data)
        data.append(contentsOf: Array("data".utf8))
        append(dataSize, to: &data)
        return data
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
