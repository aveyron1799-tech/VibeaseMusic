import Foundation

/// Audio ready to be decoded. `fileURL` belongs to the session, which deletes it when
/// `isTemporary` is set.
public struct FetchedSong: Sendable {
    public var source: SourceInfo
    public var fileURL: URL
    public var isTemporary: Bool
    public var artworkData: Data?

    public init(source: SourceInfo, fileURL: URL, isTemporary: Bool, artworkData: Data?) {
        self.source = source
        self.fileURL = fileURL
        self.isTemporary = isTemporary
        self.artworkData = artworkData
    }
}

/// The host app's player, seen from the sampler.
@MainActor
public protocol SongSourceProviding: AnyObject {
    /// The song in the player, playing or paused.
    var currentSong: SourceInfo? { get }
    var playbackPosition: TimeInterval { get }
    /// Downloads the same rendition the player uses.
    func fetchCurrentSong(progress: @escaping @Sendable (Double?) -> Void) async throws -> FetchedSong
    func pausePlayback()
}

public enum SongSourceError: LocalizedError {
    case nothingPlaying
    case unavailable
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .nothingPlaying: return String(localized: "播放器里还没有歌曲")
        case .unavailable: return String(localized: "这首歌暂时无法获取音频")
        case .downloadFailed(let reason): return String(localized: "下载歌曲失败：\(reason)")
        }
    }
}
