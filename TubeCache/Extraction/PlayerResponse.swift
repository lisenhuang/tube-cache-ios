import Foundation

enum TubeError: LocalizedError, Equatable, Sendable {
    case invalidLink, restricted, unavailable, live, protectedMedia, challenge, noFormats
    case malformed, expired, incomplete, merge, storage, playback, network
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidLink: "Paste a video link or an 11-character video ID."
        case .restricted: "This video requires sign-in, age verification, membership or a device check. Try another public video."
        case .unavailable: "This video is unavailable. Check the link or try another video."
        case .live: "Live streams can’t be saved. Try again when a replay is available."
        case .protectedMedia: "This video uses protected media and can’t be downloaded."
        case .challenge: "The player requires a verification step this version can’t handle. Try another video."
        case .noFormats: "No compatible MP4 or AAC streams were offered. Try another video."
        case .malformed: "The video service returned an unexpected response. Try fetching again."
        case .expired: "The media link expired or access was denied. Fetch the video again."
        case .incomplete: "The transfer was incomplete. Retry on a stable connection."
        case .merge: "Audio and video couldn’t be combined. Try a lower quality."
        case .storage: "Can’t access the library. Check available storage and try again."
        case .playback: "This file couldn’t be played. Try downloading it again."
        case .network: "Couldn’t connect. Check your connection and retry."
        case .http(429): "Too many requests. Wait a few minutes before trying again."
        case .http(let code): "The video service returned HTTP \(code). Try again later."
        }
    }

    static func mapped(_ error: Error) -> Self {
        if let known = error as? Self { return known }
        if error is URLError { return .network }
        if error is CocoaError { return .storage }
        return .malformed
    }
}

struct VideoInfo: Codable, Sendable {
    let id: String
    let title: String
    let author: String
    let duration: Int
    let start: Int

    var artwork: URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = ["i", "ytimg", "com"].joined(separator: ".")
        parts.path = "/vi/\(id)/hqdefault.jpg"
        return parts.url
    }
}

struct Stream: Sendable {
    let itag: Int
    let url: URL
    let userAgent: String
    let length: Int64?
    let estimate: Int64?
    let bitrate: Int
    let isDefault: Bool
}

struct FormatChoice: Identifiable, Sendable {
    let height: Int?
    let primary: Stream
    let audio: Stream?

    var id: Int { primary.itag }
    var label: String { height.map { "\($0)p" } ?? "Audio only" }
    var bytes: Int64? {
        guard let first = primary.estimate else { return nil }
        guard let audio else { return first }
        return audio.estimate.map { first + $0 }
    }
}

struct Preview: Sendable {
    let info: VideoInfo
    let choices: [FormatChoice]
    let client: String

    var preferred: FormatChoice? {
        choices.first { $0.primary.itag == 18 } ?? choices.first { $0.primary.itag == 22 }
            ?? choices.first { $0.height != nil } ?? choices.first
    }
}

struct PlayerResponse: Decodable, Sendable {
    struct Status: Decodable, Sendable {
        let status: String
        let reason: String?
    }

    struct Details: Decodable, Sendable {
        let videoId: String?
        let title: String
        let author: String?
        let lengthSeconds: String?
        let isLive: Bool?
        let isPrivate: Bool?
    }

    struct Streams: Decodable, Sendable {
        let formats: [Format]?
        let adaptiveFormats: [Format]?
        let serverAbrStreamingUrl: String?
        let licenseInfos: [License]?

        var sabrOnly: Bool {
            serverAbrStreamingUrl != nil && !((formats ?? []) + (adaptiveFormats ?? [])).contains { format in
                [format.url, format.signatureCipher, format.cipher].contains { $0?.isEmpty == false }
            }
        }
    }

    struct License: Decodable, Sendable {}
    struct Track: Decodable, Sendable { let audioIsDefault: Bool? }

    struct Format: Decodable, Sendable {
        let itag: Int
        let url: String?
        let signatureCipher: String?
        let cipher: String?
        let mimeType: String?
        let height: Int?
        let bitrate: Int?
        let contentLength: String?
        let drmFamilies: [String]?
        let drmTrackType: String?
        let licenseInfos: [License]?
        let audioTrack: Track?

        var protected: Bool {
            drmTrackType != nil || drmFamilies?.isEmpty == false || licenseInfos?.isEmpty == false
        }
    }

    let playabilityStatus: Status
    let videoDetails: Details?
    let streamingData: Streams?

    var hasPlayerChallenges: Bool {
        guard let data = streamingData else { return false }
        return ((data.formats ?? []) + (data.adaptiveFormats ?? [])).contains { item in
            if item.signatureCipher != nil || item.cipher != nil { return true }
            guard let url = item.url else { return false }
            return URLComponents(string: url)?.queryItems?.contains { $0.name == "n" } == true
        }
    }

    func validate() throws {
        switch playabilityStatus.status {
        case "OK": break
        case "LOGIN_REQUIRED", "AGE_CHECK_REQUIRED", "CONTENT_CHECK_REQUIRED": throw TubeError.restricted
        case "LIVE_STREAM_OFFLINE": throw TubeError.live
        default:
            let reason = playabilityStatus.reason?.lowercased() ?? ""
            if ["private", "members", "sign in", "age-restricted"].contains(where: { reason.contains($0) }) {
                throw TubeError.restricted
            }
            throw TubeError.unavailable
        }
        if videoDetails?.isPrivate == true { throw TubeError.restricted }
        if videoDetails?.isLive == true { throw TubeError.live }
        if streamingData?.licenseInfos?.isEmpty == false { throw TubeError.protectedMedia }
    }

    func preview(link: VideoLink, client: String, agent: String, solver: PlayerTransforms? = nil) throws -> Preview {
        try validate()
        guard let data = streamingData, !data.sabrOnly else { throw TubeError.noFormats }
        guard let details = videoDetails, details.videoId == nil || details.videoId == link.id,
              let duration = details.lengthSeconds.flatMap({ Int($0) }), (1...604800).contains(duration)
        else { throw TubeError.malformed }
        var challenged = false
        var protected = false
        var audio: Stream?
        var videos: [Int: FormatChoice] = [:]

        func stream(_ item: Format) -> Stream? {
            if item.protected { protected = true; return nil }
            guard let url = PlayerTransforms.resolve(item, using: solver) else {
                if item.signatureCipher != nil || item.cipher != nil || item.url != nil { challenged = true }
                return nil
            }
            let length = item.contentLength.flatMap { Int64($0) }.flatMap {
                (1...1_000_000_000_000).contains($0) ? $0 : nil
            }
            let rate = min(max(item.bitrate ?? 0, 0), 1_000_000_000)
            let estimate = length ?? (rate > 0 ? Int64(rate) * Int64(duration) / 8 : nil)
            return Stream(itag: item.itag, url: url, userAgent: agent, length: length,
                          estimate: estimate, bitrate: rate, isDefault: item.audioTrack?.audioIsDefault == true)
        }

        func score(_ stream: Stream) -> (Int, Int, Int) {
            ([18, 22, 140].contains(stream.itag) ? 1 : 0, stream.isDefault ? 1 : 0, stream.bitrate)
        }

        let adaptive = data.adaptiveFormats ?? []
        for item in adaptive {
            guard let mime = item.mimeType, mime.hasPrefix("audio/mp4"), mime.contains("mp4a"),
                  let candidate = stream(item) else { continue }
            if audio.map({ score(candidate) > score($0) }) ?? true { audio = candidate }
        }

        for (formats, separate) in [(data.formats ?? [], false), (adaptive, true)] {
            for item in formats {
                guard let mime = item.mimeType, mime.hasPrefix("video/mp4"), mime.contains("avc1"),
                      let height = item.height, height > 0, let candidate = stream(item),
                      !separate || audio != nil else { continue }
                if let prior = videos[height] {
                    if prior.audio == nil && separate { continue }
                    if score(prior.primary) >= score(candidate) { continue }
                }
                videos[height] = FormatChoice(height: height, primary: candidate, audio: separate ? audio : nil)
            }
        }
        var choices = videos.keys.sorted().compactMap { videos[$0] }
        if let audio { choices.insert(FormatChoice(height: nil, primary: audio, audio: nil), at: 0) }
        if choices.isEmpty {
            if protected { throw TubeError.protectedMedia }
            if challenged { throw TubeError.challenge }
            throw TubeError.noFormats
        }
        let info = VideoInfo(id: link.id, title: details.title, author: details.author ?? "Unknown channel",
                             duration: duration, start: link.start < duration ? link.start : 0)
        return Preview(info: info, choices: choices, client: client)
    }
}
