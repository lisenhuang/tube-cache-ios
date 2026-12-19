import AVFoundation

enum MediaExport {
    // YouTube DASH tracks can declare the full duration in mdhd despite having
    // no initial samples. AVFoundation adds the fragments to that duration.
    // Clear only the initial duration in the staged file, before opening it.
    static func normalizeDASHDuration(at url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        guard let header = try file.read(upToCount: 1024 * 1024),
              let field = dashDurationField(in: header),
              header[field].contains(where: { $0 != 0 }) else { return }
        try file.seek(toOffset: UInt64(field.lowerBound))
        try file.write(contentsOf: Data(count: field.count))
    }

    private static func dashDurationField(in header: Data) -> Range<Int>? {
        // Data slices retain file offsets. Skip unsupported or truncated boxes.
        func box(_ name: String, in bytes: Data) -> Data? {
            var rest = bytes
            while rest.count >= 8 {
                let size = rest.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                guard size >= 8, size <= rest.count else { return nil }
                if rest.dropFirst(4).prefix(4).elementsEqual(name.utf8) {
                    return rest.prefix(size).dropFirst(8)
                }
                rest = rest.dropFirst(size)
            }
            return nil
        }

        guard let type = box("ftyp", in: header), type.starts(with: "dash".utf8),
              let movie = box("moov", in: header), box("mvex", in: movie) != nil,
              box("moof", in: header) != nil,
              let track = box("trak", in: movie),
              box("trak", in: movie[track.endIndex...]) == nil,
              let media = box("mdia", in: track),
              let info = box("minf", in: media), let table = box("stbl", in: info),
              let timing = box("stts", in: table), timing.count == 8,
              timing.suffix(4).allSatisfy({ $0 == 0 }),
              let mdhd = box("mdhd", in: media) else { return nil }

        let start = mdhd.startIndex
        switch mdhd.first {
        case 0 where mdhd.count >= 24: return (start + 16)..<(start + 20)
        case 1 where mdhd.count >= 36: return (start + 24)..<(start + 32)
        default: return nil
        }
    }

    static func validate(_ url: URL, video: Bool, seconds: Int) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let playable = try await asset.load(.isPlayable)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard playable, !audio.isEmpty, duration.seconds.isFinite,
              abs(duration.seconds - Double(seconds)) < max(3, Double(seconds) * 0.02)
        else { throw TubeError.incomplete }
        if video {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard !tracks.isEmpty else { throw TubeError.incomplete }
        }
    }

    static func combine(video: URL, audio: URL, destination: URL,
                        report: @escaping ReportProgress) async throws {
        let movie = AVURLAsset(url: video)
        let sound = AVURLAsset(url: audio)
        guard let picture = try await movie.loadTracks(withMediaType: .video).first,
              let soundtrack = try await sound.loadTracks(withMediaType: .audio).first else {
            throw TubeError.merge
        }
        let pictureRange = try await picture.load(.timeRange)
        let soundRange = try await soundtrack.load(.timeRange)
        let duration = CMTimeMinimum(pictureRange.duration, soundRange.duration)
        let composition = AVMutableComposition()
        guard let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw TubeError.merge }
        try v.insertTimeRange(CMTimeRange(start: pictureRange.start, duration: duration), of: picture, at: .zero)
        try a.insertTimeRange(CMTimeRange(start: soundRange.start, duration: duration), of: soundtrack, at: .zero)
        v.preferredTransform = try await picture.load(.preferredTransform)
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw TubeError.merge }
        let updates = exporter.states(updateInterval: 0.2)
        let observer = Task {
            for await state in updates {
                if case .exporting(let progress) = state {
                    report(.merging, 0.85 + 0.14 * progress.fractionCompleted)
                }
            }
        }
        defer { observer.cancel() }
        try Task.checkCancellation()
        try await exporter.export(to: destination, as: .mp4)
    }
}
