import Foundation

struct Recording: Codable, Identifiable, Sendable {
    let id: UUID
    let info: VideoInfo
    let height: Int?
    let size: Int64
    let date: Date

    var isAudio: Bool { height == nil }
    var quality: String { height.map { "\($0)p" } ?? "Audio" }
    var folder: URL { Library.root.appendingPathComponent(id.uuidString, isDirectory: true) }
    var media: URL { folder.appendingPathComponent(isAudio ? "audio.m4a" : "video.mp4") }
    var artwork: URL { folder.appendingPathComponent("cover.jpg") }

    private var positionKey: String { "playback.position.\(id.uuidString)" }

    var resumePosition: Double {
        guard let seconds = UserDefaults.standard.object(forKey: positionKey) as? Double,
              seconds >= 0, seconds < Double(info.duration) else { return Double(info.start) }
        return seconds
    }

    func savePosition(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if seconds >= Double(info.duration) {
            clearPosition()
        } else {
            UserDefaults.standard.set(seconds, forKey: positionKey)
        }
    }

    func clearPosition() {
        UserDefaults.standard.removeObject(forKey: positionKey)
    }
}

actor Library {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("Downloads", isDirectory: true)
    private let files = FileManager.default
    private let session = Network.session()

    private func prepare() throws {
        var root = Self.root
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    func load() throws -> [Recording] {
        try prepare()
        let folders = try files.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)
        var items = [Recording]()
        for folder in folders {
            if folder.lastPathComponent.hasPrefix(".partial-") {
                try? files.removeItem(at: folder)
                continue
            }
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let json = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
                  let item = try? JSONDecoder().decode(Recording.self, from: json), item.id == id,
                  files.fileExists(atPath: item.media.path) else { continue }
            items.append(item)
        }
        return items.sorted { $0.date > $1.date }
    }

    func delete(_ item: Recording) throws {
        try files.removeItem(at: item.folder)
        item.clearPosition()
    }

    func save(_ info: VideoInfo, choice: FormatChoice, control: TransferControl,
              report: @escaping ReportProgress) async throws -> Recording {
        try prepare()
        let id = UUID()
        let staging = Self.root.appendingPathComponent(".partial-" + id.uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let audio = staging.appendingPathComponent("audio.m4a")
        let video = staging.appendingPathComponent("video.mp4")
        let result = choice.height == nil ? audio : video
        let primary = choice.audio == nil ? result : staging.appendingPathComponent("picture.mp4")
        let firstShare = choice.audio == nil ? 0.99 : 0.70
        report(.downloading, 0)
        try await Transfer.write(choice.primary, to: primary, session: session, control: control) {
            report(.downloading, firstShare * $0)
        }
        try MediaExport.normalizeDASHDuration(at: primary)
        if let track = choice.audio {
            report(.audio, firstShare)
            try await Transfer.write(track, to: audio, session: session, control: control) {
                report(.audio, firstShare + 0.15 * $0)
            }
            try MediaExport.normalizeDASHDuration(at: audio)
            report(.merging, 0.85)
            do {
                try await MediaExport.combine(video: primary, audio: audio, destination: video, report: report)
            } catch { throw TubeError.merge }
            try files.removeItem(at: primary)
            try files.removeItem(at: audio)
        }
        report(.saving, 0.99)
        do {
            try await MediaExport.validate(result, video: choice.height != nil, seconds: info.duration)
        } catch { throw TubeError.incomplete }
        try Task.checkCancellation()
        if let url = info.artwork,
           let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 5)),
           response.mimeType == "image/jpeg", data.count < 2_000_000 {
            try? data.write(to: staging.appendingPathComponent("cover.jpg"))
        }
        let item = Recording(id: id, info: info, height: choice.height, size: try result.byteCount, date: Date())
        try JSONEncoder().encode(item).write(to: staging.appendingPathComponent("info.json"), options: .atomic)
        try Task.checkCancellation()
        try files.moveItem(at: staging, to: item.folder)
        return item
    }
}
