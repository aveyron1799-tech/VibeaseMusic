import Foundation
import os.log

enum NeteaseAPIError: LocalizedError {
    case http(Int)
    case business(code: Int, message: String?)
    case needLogin
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .http(let status): return String(localized: "网络错误 (\(status))")
        case .business(let code, let message): return message ?? String(localized: "接口错误 (\(code))")
        case .needLogin: return String(localized: "需要登录")
        case .decoding: return String(localized: "数据加载失败，请稍后重试")
        }
    }
}

/// Transport layer for NetEase Cloud Music. Owns the cookie jar and performs
/// weapi / eapi encrypted requests.
final class NeteaseClient: @unchecked Sendable {
    static let shared = NeteaseClient()

    private static let log = Logger(subsystem: "com.vibease.music", category: "api")
    private static let decoder = JSONDecoder()
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

    // The desktop client the eapi requests speak as. Keeping the User-Agent aligned
    // with the Windows PC eapi header avoids NetEase's -460 risk-control rejection.
    private static let eapiAppVersion = "3.1.17.204416"
    private static let eapiUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36 Chrome/91.0.4472.164 NeteaseMusicDesktop/\(eapiAppVersion)"
    private static let eapiOSVersion = "Microsoft-Windows-10-Professional-build-19045-64bit"
    private static let eapiChannel = "netease"

    private static let applicationSupportDirectory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VibeaseMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support
    }()

    /// The device ID the eapi header carries, made once and kept beside the
    /// cookies: NetEase trusts a device it has seen before, and a constant
    /// every install shares looks like no device at all. It is no secret, so
    /// it stays out of the keychain.
    static let deviceID: String = loadDeviceID(in: applicationSupportDirectory)

    static func loadDeviceID(in directory: URL?) -> String {
        let url = directory?.appendingPathComponent("device-id")
        if let url, let data = try? Data(contentsOf: url),
           let stored = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           stored.count == 52, stored.allSatisfy(\.isHexDigit) {
            return stored
        }
        let hex = Array("0123456789ABCDEF")
        let id = String((0..<52).map { _ in hex.randomElement()! })
        if let url {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(id.utf8).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return id
    }

    private let session: URLSession
    private let cookieLock = NSLock()
    private var cookies: [String: String] = [:]
    private let cookieFileURL: URL
    private let cookieWriter = DispatchQueue(label: "com.vibease.music.cookie-writer")

    private init() {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)

        cookieFileURL = Self.applicationSupportDirectory.appendingPathComponent("cookies.json")
        if let data = try? Data(contentsOf: cookieFileURL),
           let stored = try? JSONDecoder().decode([String: String].self, from: data) {
            cookies = stored
        }
    }

    // MARK: - Cookies

    var isLoggedIn: Bool { cookie(named: "MUSIC_U") != nil }

    func cookie(named name: String) -> String? {
        cookieLock.lock(); defer { cookieLock.unlock() }
        return cookies[name]
    }

    func setCookies(_ new: [String: String]) {
        cookieLock.lock()
        for (k, v) in new { cookies[k] = v }
        persist(cookies)
        cookieLock.unlock()
    }

    /// Ingests a `;;`-joined raw cookie string as returned by the QR login check.
    func ingestCookieString(_ raw: String) {
        var parsed: [String: String] = [:]
        for cookie in raw.components(separatedBy: ";;") {
            guard let pair = cookie.components(separatedBy: ";").first,
                  let eq = pair.firstIndex(of: "=") else { continue }
            let name = pair[..<eq].trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { continue }
            parsed[name] = value
        }
        setCookies(parsed)
    }

    func clearAuthCookies() {
        cookieLock.lock()
        cookies.removeValue(forKey: "MUSIC_U")
        cookies.removeValue(forKey: "__csrf")
        persist(cookies)
        cookieLock.unlock()
    }

    func flushPendingCookieWrites() {
        cookieWriter.sync {}
    }

    /// Must be called while holding `cookieLock`: enqueueing under the lock keeps
    /// file writes in the same order as the in-memory mutations.
    private func persist(_ snapshot: [String: String]) {
        let url = cookieFileURL
        cookieWriter.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func cookieHeader(extra: [String: String]) -> String {
        cookieLock.lock()
        var all = cookies
        cookieLock.unlock()
        for (k, v) in extra where all[k] == nil { all[k] = v }
        return all.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    private func absorbSetCookies(from response: HTTPURLResponse, url: URL) {
        guard let fields = response.allHeaderFields as? [String: String] else { return }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        guard !parsed.isEmpty else { return }
        var new: [String: String] = [:]
        for c in parsed where !c.value.isEmpty && c.value != "\"\"" {
            new[c.name] = c.value
        }
        if !new.isEmpty { setCookies(new) }
    }

    // MARK: - Requests

    /// POST to `https://music.163.com/weapi<path>` with weapi encryption.
    func weapi(_ path: String, _ payload: [String: Any] = [:]) async throws -> Data {
        var body = payload
        body["csrf_token"] = cookie(named: "__csrf") ?? ""
        let json = try JSONSerialization.data(withJSONObject: body)
        let form = NeteaseCrypto.weapi(payload: json)

        var fullPath = path
        if let csrf = cookie(named: "__csrf"), !csrf.isEmpty {
            fullPath += (fullPath.contains("?") ? "&" : "?") + "csrf_token=\(csrf)"
        }
        let url = URL(string: "https://music.163.com/weapi\(fullPath)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(cookieHeader(extra: ["os": "pc", "appver": "3.1.17"]), forHTTPHeaderField: "Cookie")
        request.httpBody = Self.encodeForm(form)
        return try await perform(request)
    }

    /// POST to `https://interface.music.163.com/eapi<path>` with eapi encryption.
    /// The digest is computed over the corresponding `/api<path>` path.
    /// Sent as the desktop client from this install's device, header and
    /// cookie alike, as mygo-cloudmusic sends it: NetEase's risk control
    /// refuses some writes from a client it does not recognize.
    func eapi(_ path: String, _ payload: [String: Any] = [:]) async throws -> Data {
        let apiPath = "/api" + path
        var body = payload
        let now = Date().timeIntervalSince1970
        var header: [String: String] = [
            "osver": Self.eapiOSVersion,
            "deviceId": Self.deviceID,
            "os": "pc",
            "appver": Self.eapiAppVersion,
            "versioncode": "140",
            "mobilename": "",
            "buildver": String(Int(now)),
            "resolution": "1920x1080",
            "channel": Self.eapiChannel,
            "requestId": String(format: "%lld_%04d", Int64(now * 1000), Int(now * 1_000_000) % 1000),
            "__csrf": cookie(named: "__csrf") ?? "",
        ]
        if let musicU = cookie(named: "MUSIC_U") { header["MUSIC_U"] = musicU }
        if let nmtid = cookie(named: "NMTID") { header["NMTID"] = nmtid }
        body["header"] = header
        body["e_r"] = false
        let json = try JSONSerialization.data(withJSONObject: body)
        let form = NeteaseCrypto.eapi(apiPath: apiPath, payload: json)

        let url = URL(string: "https://interface.music.163.com/eapi\(path)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Self.eapiUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(cookieHeader(extra: header), forHTTPHeaderField: "Cookie")
        request.httpBody = Self.encodeForm(form)
        return try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NeteaseAPIError.http(-1) }
        absorbSetCookies(from: http, url: request.url!)
        guard (200..<300).contains(http.statusCode) else {
            Self.log.error("HTTP \(http.statusCode) for \(request.url?.path ?? "?")")
            throw NeteaseAPIError.http(http.statusCode)
        }
        return data
    }

    private struct ResponseEnvelope<Payload: Decodable>: Decodable {
        let code: Int?
        let message: String?
        let msg: String?
        let payload: Payload?

        private enum CodingKeys: String, CodingKey {
            case code, message, msg
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            code = try? c.decode(Int.self, forKey: .code)
            message = try? c.decode(String.self, forKey: .message)
            msg = try? c.decode(String.self, forKey: .msg)
            if let code, code != 200 {
                payload = nil
            } else {
                payload = try Payload(from: decoder)
            }
        }
    }

    /// Performs a single-pass decode, surfacing business-level errors without double-parsing.
    func decoded<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            let envelope = try Self.decoder.decode(ResponseEnvelope<T>.self, from: data)
            if let code = envelope.code, code != 200 {
                if code == 301 { throw NeteaseAPIError.needLogin }
                throw NeteaseAPIError.business(code: code, message: envelope.message ?? envelope.msg)
            }
            guard let payload = envelope.payload else {
                throw NeteaseAPIError.decoding("Missing payload for \(String(describing: T.self))")
            }
            return payload
        } catch let apiError as NeteaseAPIError {
            throw apiError
        } catch {
            Self.log.error("Decoding \(String(describing: T.self)) failed: \(error)")
            throw NeteaseAPIError.decoding(String(describing: error))
        }
    }

    private static func encodeForm(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = fields.map { key, value in
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(key)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }
}
