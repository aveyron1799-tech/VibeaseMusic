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
        let expected = Int(file.length)
        guard expected > 0, let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw AudioFileError.empty
        }
        let channels = min(Int(format.channelCount), 2)
        return try SampleBuffer(frameCount: expected, sampleRate: format.sampleRate, channelCount: channels) { l, r in
            var written = 0
            while written < expected {
                try Task.checkCancellation()
                try file.read(into: chunk, frameCount: min(65_536, AVAudioFrameCount(expected - written)))
                let count = Int(chunk.frameLength)
                guard count > 0, let data = chunk.floatChannelData else { break }
                l.advanced(by: written).update(from: data[0], count: count)
                if channels == 2 { r.advanced(by: written).update(from: data[1], count: count) }
                written += count
                progress?(Double(written) / Double(expected))
            }
        }
    }

    /// Writes 16 or 24 bit PCM WAV. The file appears at `url` only when complete.
    public static func writeWAV(_ buffer: SampleBuffer, range: Range<Int>? = nil, to url: URL,
                                bitDepth: Int = 24) throws {
        let range = (range ?? 0..<buffer.frameCount).clamped(to: 0..<buffer.frameCount)
        guard !range.isEmpty else { throw AudioFileError.empty }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? fm.removeItem(at: temporary) }
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: buffer.sampleRate,
                AVNumberOfChannelsKey: buffer.channelCount,
                AVLinearPCMBitDepthKey: bitDepth,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            let file = try AVAudioFile(forWriting: temporary, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536),
                  let data = chunk.floatChannelData else { throw AudioFileError.empty }
            var position = range.lowerBound
            while position < range.upperBound {
                let count = min(65_536, range.upperBound - position)
                data[0].update(from: buffer.left + position, count: count)
                if buffer.channelCount == 2 { data[1].update(from: buffer.right + position, count: count) }
                chunk.frameLength = AVAudioFrameCount(count)
                try file.write(from: chunk)
                position += count
            }
        }
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: url)
        }
    }
}
