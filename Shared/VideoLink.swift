import Foundation

struct VideoLink: Hashable, Sendable {
    let id: String
    let start: Int

    static let shortHost = ["youtu", "be"].joined(separator: ".")
    static let webHost = ["youtube", "com"].joined(separator: ".")
    static let embedHost = ["youtube-nocookie", "com"].joined(separator: ".")

    var canonical: String {
        "https://\(Self.shortHost)/" + id + (start > 0 ? "?t=\(start)" : "")
    }

    var handoff: URL? {
        var parts = URLComponents()
        parts.scheme = "tubecache"
        parts.host = "add"
        parts.queryItems = [URLQueryItem(name: "url", value: canonical)]
        return parts.url
    }

    init?(handoff url: URL) {
        guard url.scheme?.lowercased() == "tubecache", url.host == "add",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value else { return nil }
        self.init(raw)
    }

    init?(_ text: String) {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.valid(raw) {
            id = raw
            start = 0
            return
        }
        let punctuation = CharacterSet(charactersIn: "<>()[]{}.,!\"'“”")
        for word in raw.split(whereSeparator: { $0.isWhitespace }) {
            let token = String(word).trimmingCharacters(in: punctuation)
            let link = token.contains("://") ? token : "https://" + token
            guard let parts = URLComponents(string: link),
                  ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  let host = parts.host?.lowercased() else { continue }
            let path = parts.path.split(separator: "/").map(String.init)
            let query = parts.queryItems ?? []
            var candidate: String?
            if [Self.shortHost, "www.\(Self.shortHost)"].contains(host), path.count == 1 {
                candidate = path[0]
            } else if [Self.webHost, "www.\(Self.webHost)", "music.\(Self.webHost)", "m.\(Self.webHost)",
                       "www.\(Self.embedHost)", Self.embedHost].contains(host) {
                if path == ["watch"] {
                    candidate = query.first { $0.name == "v" }?.value
                } else if path.count == 2, ["shorts", "live", "embed"].contains(path[0]) {
                    candidate = path[1]
                }
            }
            guard let candidate, Self.valid(candidate) else { continue }
            id = candidate
            let stamp = query.first { ["t", "start", "time_continue"].contains($0.name) }?.value
            start = Self.seconds(stamp ?? parts.fragment ?? "")
            return
        }
        return nil
    }

    private static func valid(_ value: String) -> Bool {
        value.utf8.count == 11 && value.range(of: "^[a-zA-Z0-9_-]{11}$", options: .regularExpression) != nil
    }

    private static func seconds(_ value: String) -> Int {
        let raw = value.hasPrefix("t=") ? String(value.dropFirst(2)) : value
        guard raw.count <= 20 else { return 0 }
        if let n = Int(raw), (0...604800).contains(n) { return n }
        guard let match = raw.wholeMatch(of: /(?:(\d{1,3})h)?(?:(\d{1,4})m)?(?:(\d{1,6})s)?/) else { return 0 }
        let h = match.1.flatMap { Int($0) } ?? 0
        let m = match.2.flatMap { Int($0) } ?? 0
        let s = match.3.flatMap { Int($0) } ?? 0
        let total = h * 3600 + m * 60 + s
        return total <= 604800 ? total : 0
    }
}

// Only a canonical link crosses processes. An atomic rename prevents reading a partial URL.
enum SharedInbox {
    static let group = "group.com.lisenhuang.tubecache"

    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("PendingLink.txt")
    }

    static func save(_ link: VideoLink) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        try Data(link.canonical.utf8).write(to: file, options: .atomic)
    }

    static func take() -> VideoLink? {
        guard let file else { return nil }
        let claimed = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: file, to: claimed)
            defer { try? FileManager.default.removeItem(at: claimed) }
            return VideoLink(try String(contentsOf: claimed, encoding: .utf8))
        } catch { return nil }
    }
}
