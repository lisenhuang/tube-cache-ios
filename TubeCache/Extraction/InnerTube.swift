import Foundation

enum Network {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }
}

// Clients.json mirrors INNERTUBE_CLIENTS (including web_safari as WEB) and _video.py:
// https://github.com/yt-dlp/yt-dlp/blob/master/yt_dlp/extractor/youtube/_base.py
// https://github.com/yt-dlp/yt-dlp/blob/master/yt_dlp/extractor/youtube/_video.py
// Removed profiles 85, 21 and 26 come from the same older release, which flags them REQUIRE_AUTH:
// https://github.com/yt-dlp/yt-dlp/blob/2025.01.26/yt_dlp/extractor/youtube.py
struct Profiles: Decodable, Sendable {
    struct Client: Codable, Sendable {
        let id: String
        let clientName: String
        let clientVersion: String
        let userAgent: String?
        let deviceMake: String?
        let deviceModel: String?
        let osName: String?
        let osVersion: String?
        let androidSdkVersion: Int?
        let player: String?
        let variant: String?
        let embedded: Bool?

        var key: String { variant ?? clientName }
    }

    private let hostLabels: [String]
    private let endpointPath: String
    private let watchPath: String
    private let iframePath: String
    private let playerBasePath: String
    private var origin: String { "https://" + hostLabels.joined(separator: ".") }
    var watch: String { origin + watchPath }
    var iframe: String { origin + iframePath }
    var playerBase: String { origin + playerBasePath }
    let headers: [String: String]
    let players: [String: String]
    let embedUrl: String
    let clients: [Client]

    // Legacy TV embedded doesn't specify a UA. Use WEB for HTTP only.
    var webAgent: String { clients.first { $0.clientName == "WEB" }?.userAgent ?? "" }

    static func load() throws -> Profiles {
        guard let file = Bundle.main.url(forResource: "Clients", withExtension: "json") else {
            throw TubeError.malformed
        }
        let profiles = try JSONDecoder().decode(Profiles.self, from: Data(contentsOf: file))
        guard !profiles.webAgent.isEmpty else { throw TubeError.malformed }
        return profiles
    }

    func request(for id: String, client: Client, visitorData: String? = nil,
                 timestamp: Int? = nil) throws -> URLRequest {
        let encoded = try JSONEncoder().encode(client)
        guard var fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw TubeError.malformed
        }
        for key in ["id", "player", "variant", "embedded"] { fields.removeValue(forKey: key) }
        fields["hl"] = "en"
        fields["gl"] = "US"
        if let visitorData { fields["visitorData"] = visitorData }
        var context: [String: Any] = ["client": fields]
        if client.embedded == true { context["thirdParty"] = ["embedUrl": embedUrl] }
        var playback: [String: Any] = ["html5Preference": "HTML5_PREF_WANTS"]
        if client.player != nil, let timestamp { playback["signatureTimestamp"] = timestamp }
        let body: [String: Any] = [
            "context": context, "videoId": id, "contentCheckOk": true, "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": playback]
        ]
        guard let endpoint = URL(string: origin + endpointPath) else { throw TubeError.malformed }
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.allHTTPHeaderFields = headers
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(client.userAgent ?? webAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        request.httpBody = try JSONSerialization.data(withJSONObject: body,
                                                      options: [.sortedKeys, .withoutEscapingSlashes])
        return request
    }
}

struct WatchConfig: Sendable {
    let visitor: String?
    let timestamp: Int?
    let playerID: String?

    init(_ page: String) {
        // Decode JSON escapes (e.g. \u003d) before using the value in an HTTP header.
        let pattern = #""(?:VISITOR_DATA|visitorData)"\s*:\s*("(?:[^"\\]|\\.){1,4096}")"#
        if let raw = Self.capture(pattern, page),
           let value = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)),
           value.utf8.allSatisfy({ (33...126).contains($0) }) {
            visitor = value
        } else {
            visitor = nil
        }
        timestamp = Self.signatureTimestamp(page)
        playerID = Self.playerVersion(page)
    }

    static func signatureTimestamp(_ source: String) -> Int? {
        capture(#"\b(?:STS|signatureTimestamp|sts)["']?\s*:\s*["']?([0-9]{5,8})\b"#, source).flatMap(Int.init)
    }

    static func playerVersion(_ source: String) -> String? {
        capture(#"/player/([a-zA-Z0-9_-]{6,32})/"#, source.replacingOccurrences(of: "\\/", with: "/"))
    }

    private static func capture(_ pattern: String, _ source: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(match.range(at: 1), in: source) else { return nil }
        return String(source[range])
    }
}

actor InnerTube {
    private struct Script {
        let source: String
        let timestamp: Int?
    }

    private let session: URLSession
    private var watch: WatchConfig?
    private var expires = Date.distantPast
    private var playerID: String?
    private var scripts = [String: Script]()

    init(session: URLSession = Network.session()) {
        self.session = session
    }

    // Try native visionOS / Producer first, then Samsung TV (yt-dlp's other anonymous default).
    // VR may list URLs that return 403. The legacy TV embed and Music profiles usually need login.
    func fetch(_ link: VideoLink, excluding: Set<String> = [], matching: FormatChoice? = nil) async throws -> Preview {
        let profiles = try Profiles.load()
        if watch?.visitor == nil || Date() >= expires {
            let page = try await text(profiles.watch + link.id, profiles)
            watch = WatchConfig(page)
            playerID = watch?.playerID
            expires = Date().addingTimeInterval(1800)
            scripts.removeAll()
        }
        var deferred = [(PlayerResponse, Profiles.Client)]()
        var errors = [TubeError]()
        var partial: Preview?
        func acceptable(_ preview: Preview) -> Bool {
            if let matching { return preview.choices.contains { $0.height == matching.height } }
            let audio = preview.choices.contains { $0.height == nil }
            let video = preview.choices.contains { $0.height != nil }
            if audio && video { return true }
            if partial == nil { partial = preview }
            return false
        }

        for client in profiles.clients where !excluding.contains(client.key) {
            try Task.checkCancellation()
            var timestamp: Int?
            if let variant = client.player {
                // Standard TV requires the TCL player's own STS, unlike Samsung TV.
                if variant == "main" { timestamp = watch?.timestamp }
                if timestamp == nil {
                    timestamp = try await script(variant, profiles).timestamp
                }
            }
            do {
                let request = try profiles.request(for: link.id, client: client, visitorData: watch?.visitor,
                                                   timestamp: timestamp)
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw TubeError.network }
                guard http.statusCode == 200 else { throw TubeError.http(http.statusCode) }
                let parsed = try JSONDecoder().decode(PlayerResponse.self, from: data)
                do {
                    let preview = try parsed.preview(link: link, client: client.key, agent: client.userAgent ?? profiles.webAgent)
                    if acceptable(preview) { return preview }
                } catch TubeError.challenge {
                    errors.append(.challenge)
                }
                if parsed.hasPlayerChallenges { deferred.append((parsed, client)) }
            } catch {
                try Task.checkCancellation()
                let issue = TubeError.mapped(error)
                if issue == .http(429) { throw issue }
                errors.append(issue)
            }
        }
        var solvers = [String: PlayerTransforms]()
        for (parsed, client) in deferred {
            try Task.checkCancellation()
            let variant = client.player ?? "main"
            if solvers[variant] == nil {
                let source = try await script(variant, profiles).source
                guard !source.isEmpty else { continue }
                solvers[variant] = PlayerTransforms(script: source)
            }
            if let preview = try? parsed.preview(link: link, client: client.key,
                                                agent: client.userAgent ?? profiles.webAgent, solver: solvers[variant]),
               acceptable(preview) { return preview }
        }
        try Task.checkCancellation()
        if let partial { return partial }
        for issue in [TubeError.live, .protectedMedia, .challenge, .restricted, .unavailable, .noFormats] {
            if errors.contains(issue) { throw issue }
        }
        throw errors.first ?? .noFormats
    }

    private func script(_ variant: String, _ profiles: Profiles) async throws -> Script {
        if let cached = scripts[variant] { return cached }
        if playerID == nil {
            let iframe = try await text(profiles.iframe, profiles)
            playerID = WatchConfig.playerVersion(iframe) ?? ""
        }
        guard let version = playerID, !version.isEmpty, let path = profiles.players[variant] else {
            return Script(source: "", timestamp: nil)
        }
        let source = try await text(profiles.playerBase + version + "/" + path, profiles)
        let script = Script(source: source, timestamp: WatchConfig.signatureTimestamp(source))
        scripts[variant] = script
        return script
    }

    // Bootstrap is optional. A missing watch page or script mustn't block direct media.
    private func text(_ address: String, _ profiles: Profiles) async throws -> String {
        guard let url = URL(string: address) else { return "" }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.allHTTPHeaderFields = ["User-Agent": profiles.webAgent, "Accept": "*/*", "Accept-Encoding": "identity"]
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 429 { throw TubeError.http(429) }
            guard status == 200, data.count <= 8_000_000 else { return "" }
            return String(decoding: data, as: UTF8.self)
        } catch let error as TubeError {
            throw error
        } catch {
            try Task.checkCancellation()
            return ""
        }
    }
}
