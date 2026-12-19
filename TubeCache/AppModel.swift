import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    enum Page { case home, library }

    var page = Page.home
    var input = ""
    var preview: Preview?
    var selected: Int?
    var fetching = false
    var error: TubeError?
    var libraryError: TubeError?
    var recordings = [Recording]()
    var loadingLibrary = true
    var stage: TransferStage?
    var fraction = 0.0
    var paused = false
    var saved: Recording?
    var queued: VideoLink?
    let playback = Playback()

    @ObservationIgnored private let extractor = InnerTube()
    @ObservationIgnored private let library = Library()
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var control: TransferControl?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var requested: VideoLink?

    var choice: FormatChoice? { preview?.choices.first { $0.id == selected } }
    var busy: Bool { stage != nil }

    func load() async {
        guard loadingLibrary else { return }
        do { recordings = try await library.load() }
        catch { libraryError = .storage }
        loadingLibrary = false
    }

    func receive(_ link: VideoLink?) {
        guard let link else { return }
        page = .home
        playback.presented = false
        if requested == link && (fetching || busy) { return }
        if busy { queued = link; return }
        input = link.canonical
        fetch()
    }

    func resetPreview() {
        guard !busy else { return }
        lookup?.cancel()
        requested = nil
        fetching = false
        preview = nil
        selected = nil
        error = nil
        saved = nil
    }

    func fetch() {
        guard !busy else { return }
        resetPreview()
        guard let link = VideoLink(input) else { error = .invalidLink; return }
        input = link.canonical
        requested = link
        fetching = true
        lookup = Task {
            do {
                let result = try await extractor.fetch(link)
                try Task.checkCancellation()
                preview = result
                selected = result.preferred?.id
            } catch {
                if Task.isCancelled { return }
                self.error = .mapped(error)
            }
            fetching = false
        }
    }

    func download() {
        guard let preview, let choice, let link = requested, !busy, !loadingLibrary else { return }
        error = nil
        saved = nil
        stage = .downloading
        fraction = 0
        paused = false
        let transfer = TransferControl()
        control = transfer
        job = Task {
            var source = preview
            var format = choice
            var tried = Set<String>()
            do {
                while true {
                    try Task.checkCancellation()
                    let run = UUID()
                    generation = run
                    tried.insert(source.client)
                    do {
                        let item = try await library.save(source.info, choice: format, control: transfer) { [weak self] step, value in
                            Task { @MainActor [weak self] in
                                guard let self, self.generation == run, self.busy, value >= self.fraction else { return }
                                self.stage = step
                                self.fraction = value
                                if !step.canPause { self.paused = false }
                            }
                        }
                        recordings.insert(item, at: 0)
                        saved = item
                        break
                    } catch TubeError.expired {
                        try Task.checkCancellation()
                        generation = UUID()
                        paused = false
                        transfer.setPaused(false)
                        stage = .retrying
                        fraction = 0
                        guard let next = try? await extractor.fetch(link, excluding: tried, matching: choice),
                              let alternative = next.choices.first(where: { $0.height == choice.height })
                        else { throw TubeError.expired }
                        source = next
                        format = alternative
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = .mapped(error) }
            }
            stage = nil
            control = nil
            paused = false
            job = nil
            if let queued {
                self.queued = nil
                receive(queued)
            }
        }
    }

    func pauseOrResume() {
        guard stage?.canPause == true else { return }
        paused.toggle()
        control?.setPaused(paused)
    }

    func cancel() {
        job?.cancel()
        control?.setPaused(false)
    }

    func remove(_ item: Recording) {
        if playback.current?.id == item.id { playback.stop() }
        Task {
            do {
                try await library.delete(item)
                recordings.removeAll { $0.id == item.id }
                if saved?.id == item.id { saved = nil }
            } catch { libraryError = .storage }
        }
    }
}
