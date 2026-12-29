import Foundation
import SamplerCore

/// Hands the player's current song to the sampler as a complete audio file.
@MainActor
final class PlayerSongSource: SongSourceProviding {
    private var player: PlayerService { .shared }

    var currentSong: SourceInfo? {
        player.currentTrack.map { describe($0, quality: player.servedQuality, isTrial: player.isTrial) }
    }

    var playbackPosition: TimeInterval { player.progress }

    func pausePlayback() {
        if player.isPlaying { player.pause() }
    }

    func fetchCurrentSong(progress: @escaping @Sendable (Double?) -> Void) async throws -> FetchedSong {
        guard let track = player.currentTrack else { throw SongSourceError.nothingPlaying }
        async let artwork = Self.artwork(for: track)

        // The player's own address first: same rendition, and it covers third-party sources.
        if let url = player.currentAudioURL {
            let source = describe(track, quality: player.servedQuality, isTrial: player.isTrial)
            do {
                let file = try await SongDownload.run(url, progress: progress)
                return FetchedSong(source: source, fileURL: file, isTemporary: true, artworkData: await artwork)
            } catch let error as CancellationError {
                throw error
            } catch {
                // Song links expire after a while; a song paused for an hour needs a fresh one.
                try Task.checkCancellation()
            }
        }
        let (url, quality, isTrial) = try await resolve(track)
        let file = try await SongDownload.run(url, progress: progress)
        return FetchedSong(source: describe(track, quality: quality, isTrial: isTrial),
                           fileURL: file, isTemporary: true, artworkData: await artwork)
    }

    private func resolve(_ track: Track) async throws -> (URL, String?, Bool) {
        let settings = SettingsManager.shared
        var data = try? await NeteaseAPI.songURL(ids: [track.id], level: settings.audioQuality.rawValue, forceRefresh: true).first
        if data?.url == nil, settings.audioQuality != .standard {
            data = try? await NeteaseAPI.songURL(ids: [track.id], level: AudioQuality.standard.rawValue, forceRefresh: true).first
        }
        try Task.checkCancellation()
        if data?.url == nil || data?.freeTrialInfo != nil, settings.enableUnblock,
           let unblocked = await UnblockService.resolve(track) {
            return (unblocked.url, nil, false)
        }
        guard let text = data?.url, let url = URL(string: text.replacingOccurrences(of: "http://", with: "https://")) else {
            throw SongSourceError.unavailable
        }
        return (url, data?.level, data?.freeTrialInfo != nil)
    }

    private func describe(_ track: Track, quality: String?, isTrial: Bool) -> SourceInfo {
        SourceInfo(kind: .song, trackID: track.id, title: track.name, artist: track.artistNames,
                   album: track.album.name, albumID: track.album.id, artworkURL: track.album.picUrl,
                   duration: track.duration, quality: quality, isTrial: isTrial)
    }

    private nonisolated static func artwork(for track: Track) async -> Data? {
        guard let url = track.album.picUrl?.resizedImageURL(1000),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

/// One file download with progress. The result carries an extension matching its real
/// contents, because third-party links often have none or a wrong one.
private final class SongDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?

    private init(progress: @escaping @Sendable (Double?) -> Void) { self.progress = progress }

    static func run(_ url: URL, progress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        let delegate = SongDownload(progress: progress)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.lock.withLock { delegate.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // `location` disappears when this method returns.
        result = Result {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status) else { throw SongSourceError.downloadFailed("HTTP \(status)") }
            let handle = try FileHandle(forReadingFrom: location)
            let head = try handle.read(upToCount: 12) ?? Data()
            try handle.close()
            guard let type = Self.fileExtension(for: head) else { throw SongSourceError.unavailable }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("sampler-\(UUID().uuidString).\(type)")
            try FileManager.default.moveItem(at: location, to: target)
            return target
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let waiting = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            defer { continuation = nil }
            return continuation
        }
        if let error {
            let isCancelled = (error as? URLError)?.code == .cancelled
            waiting?.resume(throwing: isCancelled ? CancellationError() : SongSourceError.downloadFailed(error.localizedDescription))
        } else {
            waiting?.resume(with: result ?? .failure(SongSourceError.unavailable))
        }
    }

    private static func fileExtension(for head: Data) -> String? {
        let bytes = [UInt8](head)
        guard bytes.count >= 12 else { return nil }
        if bytes.starts(with: Array("fLaC".utf8)) { return "flac" }
        if bytes.starts(with: Array("ID3".utf8)) { return "mp3" }
        if bytes.starts(with: Array("RIFF".utf8)) { return "wav" }
        if bytes[4..<8].elementsEqual("ftyp".utf8) { return "m4a" }
        if bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 { return "aac" }
        if bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 { return "mp3" }
        return nil
    }
}
