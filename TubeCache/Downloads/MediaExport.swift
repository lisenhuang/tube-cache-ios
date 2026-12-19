import AVFoundation

enum MediaExport {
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
