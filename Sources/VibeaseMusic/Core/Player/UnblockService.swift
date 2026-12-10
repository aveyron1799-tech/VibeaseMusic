import CryptoKit
import Foundation
import os.log

/// Native reimplementation of UnblockNeteaseMusic's core providers.
/// When NetEase refuses to serve a track (no copyright / delisted / paid),
/// resolve an alternative stream from third-party sources.
///
/// Provider order mirrors UnblockNeteaseMusic/server:
/// 1. pyncmd — GD Studio API, resolves by the ORIGINAL NetEase id (best fidelity)
/// 2. kuwo   — fuzzy search + duration match (±5 s), then convert_url
/// 3. kugou  — fuzzy search + duration match, tracker URL
enum UnblockService {
    private static let log = Logger(subsystem: "com.vibease.music", category: "unblock")

    struct Resolved: Sendable {
        let url: URL
        let source: String
    }

    private struct CacheEntry {
        let resolved: Resolved
        let expiresAt: Date
    }

    private static let cacheLock = NSLock()
    private static var cache: [Int: CacheEntry] = [:]
    private static let maxCacheEntries = 200
    private static let cacheTTL: TimeInterval = 15 * 60

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    static func resolve(_ track: Track) async -> Resolved? {
        if let cached = cachedResolution(for: track.id) {
            return cached
        }
        if let url = await pyncmd(track) {
            let resolved = Resolved(url: url, source: "pyncmd")
            storeResolution(resolved, for: track.id)
            return resolved
        }
        // Race Kuwo and Kugou concurrently to cut worst-case fallback latency in half.
        let winner: Resolved? = await withTaskGroup(of: Resolved?.self) { group in
            group.addTask {
                guard let url = await kuwo(track) else { return nil }
                return Resolved(url: url, source: String(localized: "酷我音乐"))
            }
            group.addTask {
                guard let url = await kugou(track) else { return nil }
                return Resolved(url: url, source: String(localized: "酷狗音乐"))
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
        if let winner {
            storeResolution(winner, for: track.id)
        }
        return winner
    }

    static func invalidate(trackID: Int) {
        cacheLock.lock()
        cache.removeValue(forKey: trackID)
        cacheLock.unlock()
    }

    private static func cachedResolution(for trackID: Int) -> Resolved? {
        let now = Date()
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cache[trackID] else { return nil }
        guard now < entry.expiresAt else {
            cache.removeValue(forKey: trackID)
            return nil
        }
        return entry.resolved
    }

    private static func storeResolution(_ resolved: Resolved, for trackID: Int) {
        let now = Date()
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cache.count >= maxCacheEntries {
            cache = cache.filter { $0.value.expiresAt > now }
            if cache.count >= maxCacheEntries { cache.removeAll() }
        }
        cache[trackID] = CacheEntry(resolved: resolved, expiresAt: now.addingTimeInterval(cacheTTL))
    }

    /// `.urlQueryAllowed` keeps `&`, `=`, `+` and `?` literal, which split or
    /// corrupt a single query value such as "Simon & Garfunkel".
    private static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        return allowed
    }()

    private static func keyword(for track: Track) -> String {
        "\(track.name) \(track.artists.first?.name ?? "")"
            .trimmingCharacters(in: .whitespaces)
    }

    private static func encodedKeyword(for track: Track) -> String {
        keyword(for: track).addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? ""
    }

    /// UNM's `select`: first of the top 5 within ±5 s of the target duration, else the first.
    private static func selectMatch<T>(_ list: [T], durationMS: Int,
                                       duration: (T) -> Int) -> T? {
        if let match = list.prefix(5).first(where: {
            duration($0) > 0 && abs(duration($0) - durationMS) < 5000
        }) {
            return match
        }
        return list.first
    }

    private static func get(_ urlString: String, userAgent: String = "Mozilla/5.0", timeout: TimeInterval = 5) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false
        else { return nil }
        return data
    }

    // MARK: - pyncmd

    private static func pyncmd(_ track: Track) async -> URL? {
        let urlString = "https://music-api.gdstudio.xyz/api.php?types=url&source=netease&id=\(track.id)&br=320"
        guard let data = await get(urlString, timeout: 4),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let br = obj["br"] as? Int, br > 0,
              let urlValue = obj["url"] as? String,
              let url = URL(string: urlValue.replacingOccurrences(of: "http://", with: "https://"))
        else { return nil }
        return url
    }

    // MARK: - kuwo

    private static func kuwo(_ track: Track) async -> URL? {
        let query = encodedKeyword(for: track)
        let searchURL = "http://search.kuwo.cn/r.s?&correct=1&vipver=1&stype=comprehensive&encoding=utf8"
            + "&rformat=json&mobi=1&show_copyright_off=1&searchapi=6&all=\(query)"
        guard let data = await get(searchURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? [[String: Any]], content.count >= 2,
              let musicpage = content[1]["musicpage"] as? [String: Any],
              let abslist = musicpage["abslist"] as? [[String: Any]], !abslist.isEmpty
        else { return nil }

        struct KuwoSong {
            let rid: String
            let durationMS: Int
        }
        let songs: [KuwoSong] = abslist.compactMap { item in
            guard let musicrid = item["MUSICRID"] as? String,
                  let rid = musicrid.components(separatedBy: "_").last else { return nil }
            let duration = Int((item["DURATION"] as? String) ?? "") ?? (item["DURATION"] as? Int ?? 0)
            return KuwoSong(rid: rid, durationMS: duration * 1000)
        }
        guard let match = selectMatch(songs, durationMS: track.durationMS, duration: \.durationMS)
        else { return nil }

        let convertURL = "http://antiserver.kuwo.cn/anti.s?type=convert_url&format=mp3&response=url&rid=MUSIC_\(match.rid)"
        guard let body = await get(convertURL, userAgent: "okhttp/3.10.0"),
              let text = String(data: body, encoding: .utf8),
              let range = text.range(of: #"http[^\s$"]+"#, options: .regularExpression),
              let url = URL(string: String(text[range]))
        else { return nil }
        return url
    }

    // MARK: - kugou

    private static func kugou(_ track: Track) async -> URL? {
        let query = encodedKeyword(for: track)
        let searchURL = "http://mobilecdn.kugou.com/api/v3/search/song?format=json&keyword=\(query)&page=1&pagesize=10"
        guard let data = await get(searchURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = obj["data"] as? [String: Any],
              let info = dataObj["info"] as? [[String: Any]], !info.isEmpty
        else { return nil }

        struct KugouSong {
            let hash: String
            let albumID: String
            let durationMS: Int
        }
        let songs: [KugouSong] = info.compactMap { item in
            guard let hash = item["hash"] as? String else { return nil }
            let albumID = (item["album_id"] as? String) ?? String(item["album_id"] as? Int ?? 0)
            let duration = item["duration"] as? Int ?? 0
            return KugouSong(hash: hash, albumID: albumID, durationMS: duration * 1000)
        }
        guard let match = selectMatch(songs, durationMS: track.durationMS, duration: \.durationMS)
        else { return nil }

        let key = NeteaseCrypto.hexString(Insecure.MD5.hash(data: Data("\(match.hash)kgcloudv2".utf8)))
        let trackURL = "http://trackercdn.kugou.com/i/v2/?key=\(key)&hash=\(match.hash)"
            + "&appid=1005&pid=2&cmd=25&behavior=play&album_id=\(match.albumID)"
        guard let body = await get(trackURL),
              let obj2 = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let urls = obj2["url"] as? [String],
              let first = urls.first, let url = URL(string: first)
        else { return nil }
        return url
    }
}
