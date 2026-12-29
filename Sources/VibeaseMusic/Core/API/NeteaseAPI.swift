import Foundation

/// Typed NetEase Cloud Music API surface, mapped to real weapi/eapi endpoints.
enum NeteaseAPI {
    private static var client: NeteaseClient { .shared }

    private static func weapi<T: Decodable>(
        _ type: T.Type, _ path: String, _ payload: [String: Any] = [:]
    ) async throws -> T {
        let data = try await client.weapi(path, payload)
        return try client.decoded(T.self, from: data)
    }

    private static func eapi<T: Decodable>(
        _ type: T.Type, _ path: String, _ payload: [String: Any] = [:]
    ) async throws -> T {
        let data = try await client.eapi(path, payload)
        return try client.decoded(T.self, from: data)
    }

    struct CodeOnly: Decodable {
        let code: Int
    }

    // MARK: - Auth

    struct QRKeyResponse: Decodable {
        let code: Int
        let unikey: String
    }

    static func qrKey() async throws -> String {
        try await weapi(QRKeyResponse.self, "/login/qrcode/unikey", ["type": 1]).unikey
    }

    static func qrLoginURL(unikey: String) -> String {
        "https://music.163.com/login?codekey=\(unikey)"
    }

    struct QRCheckResponse: Decodable {
        let code: Int
        let message: String?
        let nickname: String?
        let avatarUrl: String?
    }

    /// Codes: 800 expired · 801 waiting · 802 scanned · 803 success.
    /// On 803 the auth cookies arrive via Set-Cookie and are absorbed by the client.
    static func qrCheck(unikey: String) async throws -> QRCheckResponse {
        let data = try await client.weapi("/login/qrcode/client/login", ["key": unikey, "type": 1])
        return try JSONDecoder().decode(QRCheckResponse.self, from: data)
    }

    static func logout() async {
        _ = try? await client.weapi("/logout")
        client.clearAuthCookies()
    }

    static func refreshLogin() async {
        _ = try? await client.weapi("/login/token/refresh")
    }

    struct AccountResponse: Decodable {
        let code: Int
        let profile: UserProfile?
    }

    static func userAccount() async throws -> UserProfile? {
        try await weapi(AccountResponse.self, "/w/nuser/account/get").profile
    }

    // MARK: - User library

    struct UserPlaylistsResponse: Decodable {
        let playlist: [PlaylistSummary]
        let more: Bool?
    }

    static func userPlaylists(uid: Int, limit: Int = 2000, offset: Int = 0) async throws -> [PlaylistSummary] {
        try await APICache.shared.cached("userPlaylists:\(uid):\(limit):\(offset)", ttl: 90, userScoped: true) {
            try await weapi(UserPlaylistsResponse.self, "/user/playlist",
                            ["uid": uid, "limit": limit, "offset": offset, "includeVideo": true]).playlist
        }
    }

    struct LikelistResponse: Decodable {
        let ids: [Int]
    }

    static func likedTrackIDs(uid: Int) async throws -> [Int] {
        try await weapi(LikelistResponse.self, "/song/like/get", ["uid": uid]).ids
    }

    /// Through the eapi as the desktop client, as mygo-cloudmusic likes a
    /// song: the web API answers "当前环境异常，已取消喜欢" to a client its
    /// risk control does not recognize, and the heart goes back.
    static func likeTrack(id: Int, like: Bool) async throws {
        _ = try await eapi(CodeOnly.self, "/radio/like",
                           ["alg": "itembased", "trackId": String(id), "like": like ? "true" : "false", "time": "3"])
        APICache.shared.invalidate(prefix: "playlist:")
    }

    struct SublistResponse<Item: Decodable>: Decodable {
        let data: [Item]
        let count: Int?
        let hasMore: Bool?
    }

    static func likedAlbums(limit: Int = 500, offset: Int = 0) async throws -> [AlbumSummary] {
        try await weapi(SublistResponse<AlbumSummary>.self, "/album/sublist",
                        ["limit": limit, "offset": offset, "total": true]).data
    }

    static func likedArtists(limit: Int = 500, offset: Int = 0) async throws -> [ArtistSummary] {
        try await weapi(SublistResponse<ArtistSummary>.self, "/artist/sublist",
                        ["limit": limit, "offset": offset, "total": true]).data
    }

    struct PlayRecordResponse: Decodable {
        let weekData: [PlayRecordItem]?
        let allData: [PlayRecordItem]?
    }

    static func playRecords(uid: Int, week: Bool) async throws -> [PlayRecordItem] {
        let resp = try await weapi(PlayRecordResponse.self, "/v1/play/record",
                                   ["uid": uid, "type": week ? 1 : 0])
        return (week ? resp.weekData : resp.allData) ?? []
    }

    struct CloudResponse: Decodable {
        let data: [CloudSongItem]?
        let hasMore: Bool?
        /// Bytes; served as a number or a numeric string depending on account age.
        let size: Int64?
        let maxSize: Int64?

        private enum CodingKeys: String, CodingKey {
            case data, hasMore, size, maxSize
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            data = try? c.decode([CloudSongItem].self, forKey: .data)
            hasMore = try? c.decode(Bool.self, forKey: .hasMore)
            size = (try? c.decode(Int64.self, forKey: .size))
                ?? (try? c.decode(String.self, forKey: .size)).flatMap(Int64.init)
            maxSize = (try? c.decode(Int64.self, forKey: .maxSize))
                ?? (try? c.decode(String.self, forKey: .maxSize)).flatMap(Int64.init)
        }
    }

    static func cloudSongs(limit: Int = 1000, offset: Int = 0) async throws -> CloudResponse {
        try await weapi(CloudResponse.self, "/v1/cloud/get", ["limit": limit, "offset": offset])
    }

    static func cloudDelete(id: Int) async throws {
        _ = try await weapi(CodeOnly.self, "/cloud/del", ["songIds": "[\(id)]"])
    }

    static func scrobble(trackID: Int, sourceID: Int, seconds: Int) async {
        let log: [[String: Any]] = [[
            "action": "play",
            "json": [
                "download": 0, "end": "playend", "id": trackID,
                "sourceId": String(sourceID), "time": seconds,
                "type": "song", "wifi": 0, "source": "list",
            ],
        ]]
        guard let data = try? JSONSerialization.data(withJSONObject: log),
              let logs = String(data: data, encoding: .utf8) else { return }
        _ = try? await client.weapi("/feedback/weblog", ["logs": logs])
    }

    // MARK: - Playlists

    struct PersonalizedResponse: Decodable {
        let result: [PlaylistSummary]
    }

    static func personalizedPlaylists(limit: Int = 30) async throws -> [PlaylistSummary] {
        try await APICache.shared.cached("personalizedPlaylists:\(limit)", ttl: 180) {
            try await weapi(PersonalizedResponse.self, "/personalized/playlist",
                            ["limit": limit, "total": true, "n": 1000]).result
        }
    }

    struct RecommendResourceResponse: Decodable {
        let recommend: [PlaylistSummary]
    }

    /// Logged-in daily recommended playlists.
    static func recommendResource() async throws -> [PlaylistSummary] {
        try await APICache.shared.cached("recommendResource", ttl: 180, userScoped: true) {
            try await weapi(RecommendResourceResponse.self, "/v1/discovery/recommend/resource").recommend
        }
    }

    struct RecommendSongsResponse: Decodable {
        struct Body: Decodable {
            let dailySongs: [Track]?
        }

        // New accounts with no listening history get `"data": null`.
        let data: Body?
    }

    static func dailyRecommendSongs() async throws -> [Track] {
        try await APICache.shared.cached("dailyRecommendSongs", ttl: 180, userScoped: true) {
            let resp = try await weapi(RecommendSongsResponse.self, "/v3/discovery/recommend/songs")
            return resp.data?.dailySongs ?? []
        }
    }

    struct PlaylistDetailResponse: Decodable {
        let playlist: PlaylistDetail
        let privileges: [TrackPrivilege]?
    }

    static func playlistDetail(id: Int) async throws -> PlaylistDetailResponse {
        try await APICache.shared.cached("playlist:\(id)", ttl: 90, userScoped: true) {
            try await weapi(PlaylistDetailResponse.self, "/v6/playlist/detail",
                            ["id": id, "n": 100_000, "s": 8])
        }
    }

    struct PlaylistBrief: Decodable {
        struct Body: Decodable {
            let id: Int
            let name: String?
            let coverImgUrl: String?
        }

        let playlist: Body
    }

    /// Lightweight name + cover fetch (used for the personalized radar playlists,
    /// whose title/artwork are generated per account).
    static func playlistBrief(id: Int) async throws -> PlaylistBrief.Body {
        try await APICache.shared.cached("playlistBrief:\(id)", ttl: 300, userScoped: true) {
            try await weapi(PlaylistBrief.self, "/v6/playlist/detail", ["id": id, "n": 1, "s": 0]).playlist
        }
    }

    struct SongDetailResponse: Decodable {
        let songs: [Track]
        let privileges: [TrackPrivilege]?
    }

    static func songDetails(ids: [Int]) async throws -> SongDetailResponse {
        guard !ids.isEmpty else { return SongDetailResponse(songs: [], privileges: []) }
        let key = "songDetails:" + ids.map(String.init).joined(separator: ",")
        return try await APICache.shared.cached(key, ttl: 300) {
            let c = "[" + ids.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
            return try await weapi(SongDetailResponse.self, "/v3/song/detail", ["c": c])
        }
    }

    struct TopPlaylistResponse: Decodable {
        let playlists: [PlaylistSummary]
        let total: Int?
        let more: Bool?
    }

    static func topPlaylists(category: String, order: String = "hot",
                             limit: Int = 50, offset: Int = 0) async throws -> TopPlaylistResponse {
        let key = "topPlaylists:\(category):\(order):\(limit):\(offset)"
        return try await APICache.shared.cached(key, ttl: 180) {
            try await weapi(TopPlaylistResponse.self, "/playlist/list",
                            ["cat": category, "order": order, "limit": limit, "offset": offset, "total": true])
        }
    }

    struct HighQualityResponse: Decodable {
        let playlists: [PlaylistSummary]
        let lasttime: Int?
        let more: Bool?
    }

    static func highQualityPlaylists(category: String = "全部", limit: Int = 50,
                                     before: Int = 0) async throws -> HighQualityResponse {
        let key = "highQuality:\(category):\(limit):\(before)"
        return try await APICache.shared.cached(key, ttl: 180) {
            try await weapi(HighQualityResponse.self, "/playlist/highquality/list",
                            ["cat": category, "limit": limit, "lasttime": before, "total": true])
        }
    }

    struct ToplistResponse: Decodable {
        let list: [ToplistItem]
    }

    static func toplists() async throws -> [ToplistItem] {
        try await APICache.shared.cached("toplists", ttl: 300) {
            try await eapi(ToplistResponse.self, "/toplist").list
        }
    }

    struct PlaylistCreateResponse: Decodable {
        let code: Int
        let id: Int?
    }

    @discardableResult
    static func createPlaylist(name: String, isPrivate: Bool) async throws -> Int? {
        let id = try await weapi(PlaylistCreateResponse.self, "/playlist/create",
                                 ["name": name, "privacy": isPrivate ? 10 : 0, "type": "NORMAL"]).id
        APICache.shared.invalidate(prefix: "userPlaylists:")
        return id
    }

    static func deletePlaylist(id: Int) async throws {
        _ = try await weapi(CodeOnly.self, "/playlist/remove", ["ids": "[\(id)]"])
        APICache.shared.invalidate(key: "playlist:\(id)")
        APICache.shared.invalidate(prefix: "userPlaylists:")
    }

    static func subscribePlaylist(id: Int, subscribe: Bool) async throws {
        _ = try await weapi(CodeOnly.self, "/playlist/\(subscribe ? "subscribe" : "unsubscribe")", ["id": id])
        APICache.shared.invalidate(key: "playlist:\(id)")
        APICache.shared.invalidate(prefix: "userPlaylists:")
    }

    struct ManipulateResponse: Decodable {
        let code: Int?
    }

    static func playlistTracks(op: String, playlistID: Int, trackIDs: [Int]) async throws {
        let ids = "[" + trackIDs.map(String.init).joined(separator: ",") + "]"
        let data = try await client.weapi("/playlist/manipulate/tracks",
                                          ["op": op, "pid": playlistID, "trackIds": ids, "imme": "true"])
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let code = obj["code"] as? Int, code != 200 {
            // 512: already-in-playlist quirk — retry with doubled ids like the reference impl
            if code == 512, op == "add" {
                let doubled = "[" + (trackIDs + trackIDs).map(String.init).joined(separator: ",") + "]"
                _ = try await client.weapi("/playlist/manipulate/tracks",
                                           ["op": op, "pid": playlistID, "trackIds": doubled, "imme": "true"])
                APICache.shared.invalidate(key: "playlist:\(playlistID)")
                APICache.shared.invalidate(prefix: "userPlaylists:")
                return
            }
            throw NeteaseAPIError.business(code: code, message: obj["message"] as? String)
        }
        APICache.shared.invalidate(key: "playlist:\(playlistID)")
        APICache.shared.invalidate(prefix: "userPlaylists:")
    }

    struct IntelligenceResponse: Decodable {
        struct Item: Decodable {
            let songInfo: Track?
            let id: Int?
        }

        let data: [Item]?
    }

    /// 心动模式 — generates a heartbeat-mode queue from a seed song in a playlist.
    static func intelligenceList(songID: Int, playlistID: Int) async throws -> [Track] {
        let resp = try await weapi(IntelligenceResponse.self, "/playmode/intelligence/list",
                                   ["songId": songID, "type": "fromPlayOne",
                                    "playlistId": playlistID, "startMusicId": songID, "count": 1])
        return (resp.data ?? []).compactMap(\.songInfo)
    }

    // MARK: - Tracks

    struct SongURLResponse: Decodable {
        let data: [SongURLData]
    }

    private static func songURLFallbackQualities(for level: String) -> [String] {
        switch level {
        case "hires", "lossless":
            return [level, "exhigh", "standard"]
        case "exhigh", "higher":
            return [level, "standard"]
        default:
            return [level]
        }
    }

    static func songURL(ids: [Int], level: String, forceRefresh: Bool = false) async throws -> [SongURLData] {
        let idString = "[" + ids.map(String.init).joined(separator: ",") + "]"
        var fallback: [SongURLData]?
        var lastError: Error?

        for candidate in songURLFallbackQualities(for: level) {
            let key = ids.count == 1
                ? "songURL:\(ids[0]):\(candidate)"
                : "songURL:batch:\(idString):\(candidate)"
            do {
                let items = try await APICache.shared.cached(
                    key,
                    ttl: 600,
                    userScoped: true,
                    forceRefresh: forceRefresh,
                    shouldCache: { items in items.contains(where: \.hasPlayableURL) }
                ) {
                    // Use weapi first (serves authenticated VIP/Hi-Res streams reliably
                    // without device-fingerprint risk control), falling back to eapi if needed.
                    var payload: [String: Any] = ["ids": idString, "level": candidate, "encodeType": "flac"]
                    if candidate == "sky" { payload["immerseType"] = "c51" }
                    do {
                        return try await weapi(SongURLResponse.self, "/song/enhance/player/url/v1", payload).data
                    } catch {
                        return try await eapi(SongURLResponse.self, "/song/enhance/player/url/v1", payload).data
                    }
                }
                if items.contains(where: { $0.hasPlayableURL && $0.freeTrialInfo == nil }) {
                    return items
                }
                if fallback == nil || (!(fallback?.contains(where: \.hasPlayableURL) ?? false) && items.contains(where: \.hasPlayableURL)) {
                    fallback = items
                }
                // A 404 / -110 response means the track is unavailable at every quality tier;
                // stop immediately instead of issuing extra fallback requests.
                if !items.isEmpty && items.allSatisfy({ !$0.hasPlayableURL && ($0.code == 404 || $0.code == -110) }) {
                    break
                }
            } catch {
                lastError = error
            }
        }
        if let fallback { return fallback }
        if let lastError { throw lastError }
        return []
    }

    static func invalidateSongURLCache(id: Int) {
        APICache.shared.invalidate(prefix: "songURL:\(id):")
    }

    static func lyric(id: Int) async throws -> LyricResponse {
        try await APICache.shared.cached("lyric:\(id)", ttl: 3600) {
            try await weapi(LyricResponse.self, "/song/lyric",
                            ["id": id, "lv": -1, "kv": -1, "tv": -1, "rv": -1])
        }
    }

    struct FMResponse: Decodable {
        let data: [Track]?
    }

    static func personalFM() async throws -> [Track] {
        try await weapi(FMResponse.self, "/v1/radio/get").data ?? []
    }

    static func fmTrash(id: Int) async throws {
        _ = try await weapi(CodeOnly.self, "/radio/trash/add?alg=RT&songId=\(id)&time=25",
                            ["songId": id])
    }

    struct SimiSongResponse: Decodable {
        let songs: [Track]
    }

    static func similarSongs(id: Int, limit: Int = 30) async throws -> [Track] {
        try await weapi(SimiSongResponse.self, "/v1/discovery/simiSong",
                        ["songid": id, "limit": limit, "offset": 0]).songs
    }

    // MARK: - Albums

    static func album(id: Int) async throws -> AlbumDetailResponse {
        try await APICache.shared.cached("album:\(id)", ttl: 300) {
            try await weapi(AlbumDetailResponse.self, "/v1/album/\(id)")
        }
    }

    struct NewAlbumsResponse: Decodable {
        let albums: [AlbumSummary]
    }

    static func newAlbums(area: String = "ALL", limit: Int = 30, offset: Int = 0) async throws -> [AlbumSummary] {
        try await APICache.shared.cached("newAlbums:\(area):\(limit):\(offset)", ttl: 180) {
            try await weapi(NewAlbumsResponse.self, "/album/new",
                            ["area": area, "limit": limit, "offset": offset, "total": true]).albums
        }
    }

    struct AlbumDynamicResponse: Decodable {
        let isSub: Bool?
        let subCount: Int?
    }

    static func albumDynamic(id: Int) async throws -> AlbumDynamicResponse {
        try await eapi(AlbumDynamicResponse.self, "/album/detail/dynamic", ["id": id])
    }

    static func subscribeAlbum(id: Int, subscribe: Bool) async throws {
        _ = try await weapi(CodeOnly.self, "/album/\(subscribe ? "sub" : "unsub")", ["id": id])
        APICache.shared.invalidate(key: "album:\(id)")
    }

    // MARK: - Artists

    struct ArtistResponse: Decodable {
        let artist: ArtistSummary
        let hotSongs: [Track]
    }

    static func artist(id: Int) async throws -> ArtistResponse {
        try await APICache.shared.cached("artist:\(id)", ttl: 300, userScoped: true) {
            try await weapi(ArtistResponse.self, "/v1/artist/\(id)")
        }
    }

    struct ArtistAlbumsResponse: Decodable {
        let hotAlbums: [AlbumSummary]
        let more: Bool?
    }

    static func artistAlbums(id: Int, limit: Int = 100, offset: Int = 0) async throws -> ArtistAlbumsResponse {
        try await APICache.shared.cached("artistAlbums:\(id):\(limit):\(offset)", ttl: 300) {
            try await weapi(ArtistAlbumsResponse.self, "/artist/albums/\(id)",
                            ["limit": limit, "offset": offset, "total": true])
        }
    }

    static func subscribeArtist(id: Int, subscribe: Bool) async throws {
        _ = try await weapi(CodeOnly.self, "/artist/\(subscribe ? "sub" : "unsub")",
                            ["artistId": id, "artistIds": "[\(id)]"])
        APICache.shared.invalidate(key: "artist:\(id)")
    }

    struct ToplistArtistResponse: Decodable {
        struct Body: Decodable {
            let artists: [ArtistSummary]
        }

        let list: Body
    }

    static func topArtists(limit: Int = 100) async throws -> [ArtistSummary] {
        try await APICache.shared.cached("topArtists:\(limit)", ttl: 300) {
            try await weapi(ToplistArtistResponse.self, "/toplist/artist",
                            ["type": 1, "limit": limit, "offset": 0, "total": true]).list.artists
        }
    }

    struct SimiArtistResponse: Decodable {
        let artists: [ArtistSummary]
    }

    static func similarArtists(id: Int) async throws -> [ArtistSummary] {
        try await APICache.shared.cached("similarArtists:\(id)", ttl: 300, userScoped: true) {
            try await weapi(SimiArtistResponse.self, "/discovery/simiArtist", ["artistid": id]).artists
        }
    }

    // MARK: - Search

    enum SearchType: Int {
        case songs = 1
        case albums = 10
        case artists = 100
        case playlists = 1000
    }

    struct SearchResult: Decodable {
        let songs: [Track]?
        let albums: [AlbumSummary]?
        let artists: [ArtistSummary]?
        let playlists: [PlaylistSummary]?
        let songCount: Int?
        let albumCount: Int?
        let artistCount: Int?
        let playlistCount: Int?
    }

    struct SearchResponse: Decodable {
        let result: SearchResult?
    }

    static func search(_ keywords: String, type: SearchType,
                       limit: Int = 30, offset: Int = 0) async throws -> SearchResult {
        let key = "search:\(type.rawValue):\(limit):\(offset):\(keywords)"
        return try await APICache.shared.cached(key, ttl: 120) {
            let resp = try await eapi(SearchResponse.self, "/cloudsearch/pc",
                                      ["s": keywords, "type": type.rawValue,
                                       "limit": limit, "offset": offset, "total": true])
            return resp.result ?? SearchResult(songs: nil, albums: nil, artists: nil, playlists: nil,
                                               songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
        }
    }

    struct SearchSuggestResponse: Decodable {
        struct Body: Decodable {
            let songs: [Track]?
            let artists: [ArtistSummary]?
            let albums: [AlbumSummary]?
            let playlists: [PlaylistSummary]?
        }

        let result: Body?
    }

    static func searchSuggest(_ keywords: String) async throws -> SearchSuggestResponse.Body? {
        try await APICache.shared.cached("searchSuggest:\(keywords)", ttl: 120, coalesce: false) {
            try await weapi(SearchSuggestResponse.self, "/search/suggest/web", ["s": keywords]).result
        }
    }

    struct SearchDefaultResponse: Decodable {
        struct Body: Decodable {
            let showKeyword: String?
            let realkeyword: String?
        }

        let data: Body?
    }

    static func searchDefaultKeyword() async throws -> String? {
        try await APICache.shared.cached("searchDefaultKeyword", ttl: 600) {
            try await eapi(SearchDefaultResponse.self, "/search/defaultkeyword/get").data?.showKeyword
        }
    }

    static func invalidateAccountCache() {
        APICache.shared.invalidateUserScoped()
    }

    static func clearCache() {
        APICache.shared.clearAll()
    }

    // MARK: - Personalized extras

    struct PersonalizedNewsongResponse: Decodable {
        struct Item: Decodable {
            let id: Int
            let name: String?
            let song: Track?
        }

        let result: [Item]
    }

    static func personalizedNewSongs(limit: Int = 10) async throws -> [Track] {
        let resp = try await weapi(PersonalizedNewsongResponse.self, "/personalized/newsong",
                                   ["type": "recommend", "limit": limit, "areaId": 0])
        return resp.result.compactMap(\.song)
    }
}
