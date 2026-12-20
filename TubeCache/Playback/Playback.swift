import AVFoundation
import MediaPlayer
import Observation

@MainActor @Observable
final class Playback {
    let player = AVPlayer()
    private(set) var current: Recording?
    private(set) var position = 0.0
    private(set) var playing = false
    private(set) var speed: Float = 1
    var presented = false
    var error: TubeError?

    @ObservationIgnored private var clock: Any?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var commands = [(MPRemoteCommand, Any)]()
    @ObservationIgnored private var savedPosition = 0.0
    @ObservationIgnored private var pendingSeek: UUID?
    @ObservationIgnored private var sessionID = UUID()

    var duration: Double { max(1, Double(current?.info.duration ?? 0)) }

    func play(_ item: Recording) {
        if current?.id == item.id, error == nil {
            presented = true
            if !playing { resume() }
            return
        }
        stop()
        current = item
        presented = true
        let asset = AVPlayerItem(url: item.media)
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.replaceCurrentItem(with: asset)
        installObservers(for: asset)
        installCommands()
        savedPosition = item.resumePosition
        seek(savedPosition)
        resume()
    }

    func stop() {
        player.pause()
        saveProgress()
        sessionID = UUID()
        pendingSeek = nil
        if let clock { player.removeTimeObserver(clock) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        clock = nil
        endObserver = nil
        rateObservation = nil
        statusObservation = nil
        for (command, handle) in commands { command.removeTarget(handle) }
        commands.removeAll()
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if current != nil {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        presented = false
        current = nil
        playing = false
        position = 0
        error = nil
    }

    func toggle() {
        if playing { pause() } else { resume() }
    }

    private func pause() {
        player.pause()
        sync()
    }

    private func resume() {
        guard current != nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            if position >= duration - 0.1 { seek(0) }
            player.defaultRate = speed
            player.play()
            sync()
        } catch { self.error = .playback }
    }

    func setSpeed(_ rate: Float) {
        speed = rate
        player.defaultRate = rate
        if playing { player.rate = rate }
        publish()
    }

    func seek(_ seconds: Double) {
        guard current != nil, seconds.isFinite else { return }
        position = min(max(0, seconds), duration)
        let request = UUID()
        pendingSeek = request
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.pendingSeek == request { self?.pendingSeek = nil }
            }
        }
        saveProgress()
        publish()
    }

    func saveProgress() {
        updatePosition(forceSave: true)
    }

    private func updatePosition(forceSave: Bool) {
        guard let current else { return }
        let previous = position
        // During a seek the player's clock can still report the previous position.
        if pendingSeek == nil, player.currentItem?.status == .readyToPlay {
            let seconds = player.currentTime().seconds
            if seconds.isFinite { position = min(max(0, seconds), duration) }
        }
        let jumped = abs(position - previous) > 1
        if jumped { publish() }
        guard position != savedPosition,
              forceSave || !playing || jumped || abs(position - savedPosition) >= 5 else { return }
        current.savePosition(position)
        savedPosition = position
    }

    private func installObservers(for asset: AVPlayerItem) {
        let id = sessionID
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) {
            [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id else { return }
                self.updatePosition(forceSave: false)
            }
        }
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.sync() }
        }
        statusObservation = asset.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                if self?.player.currentItem?.status == .failed { self?.error = .playback }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: asset, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == id else { return }
                self.pause()
                self.seek(0)
                self.current?.clearPosition()
            }
        }
    }

    private func sync() {
        playing = player.rate != 0
        if playing { speed = player.rate } else { saveProgress() }
        publish()
    }

    private func publish() {
        guard let item = current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.info.title,
            MPMediaItemPropertyArtist: item.info.author,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
            MPNowPlayingInfoPropertyPlaybackRate: player.rate
        ]
    }

    private func installCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        bind(center.playCommand) { $0.resume() }
        bind(center.pauseCommand) { $0.pause() }
        bind(center.togglePlayPauseCommand) { $0.toggle() }
        bind(center.skipForwardCommand) { $0.seek($0.position + 15) }
        bind(center.skipBackwardCommand) { $0.seek($0.position - 15) }
        let change = center.changePlaybackPositionCommand
        change.isEnabled = true
        let handle = change.addTarget { @Sendable [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in self?.seek(position) }
            return .success
        }
        commands.append((change, handle))
    }

    private func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (Playback) -> Void) {
        command.isEnabled = true
        let handle = command.addTarget { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                if let self { action(self) }
            }
            return .success
        }
        commands.append((command, handle))
    }
}
