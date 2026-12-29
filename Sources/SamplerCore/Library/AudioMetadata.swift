import AVFoundation
import Foundation

public enum AudioMetadata {
    /// Reads title, artist, album and cover embedded in a file. Missing fields keep `fallback`.
    public static func describe(_ url: URL, fallback: SourceInfo) async -> FetchedSong {
        var source = fallback
        var artwork: Data?
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration).seconds, duration.isFinite { source.duration = duration }
        for item in (try? await asset.load(.commonMetadata)) ?? [] {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle:
                if let text = try? await item.load(.stringValue), !text.isEmpty { source.title = text }
            case .commonKeyArtist:
                if let text = try? await item.load(.stringValue), !text.isEmpty { source.artist = text }
            case .commonKeyAlbumName:
                if let text = try? await item.load(.stringValue), !text.isEmpty { source.album = text }
            case .commonKeyArtwork:
                if let data = try? await item.load(.dataValue) { artwork = data }
            default:
                break
            }
        }
        return FetchedSong(source: source, fileURL: url, isTemporary: false, artworkData: artwork)
    }
}
