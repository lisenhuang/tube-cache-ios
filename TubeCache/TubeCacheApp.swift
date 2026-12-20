import SwiftUI

@main
@MainActor
struct TubeCacheApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    init() {
        // AsyncImage uses the shared URL loading system for public thumbnails.
        HTTPCookieStorage.shared.cookieAcceptPolicy = .never
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .task { await model.load() }
                .onChange(of: phase, initial: true) { _, phase in
                    if phase == .active { model.receive(SharedInbox.take()) }
                    if phase == .background { model.playback.saveProgress() }
                }
                .onOpenURL { url in
                    guard let link = VideoLink(handoff: url) else { return }
                    let pending = SharedInbox.take()
                    model.receive(pending ?? link)
                }
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var audio = model.playback
        TabView(selection: $model.page) {
            Tab("Home", systemImage: "arrow.down.circle", value: AppModel.Page.home) {
                tabContent(HomeView(model: model))
            }
            Tab("Library", systemImage: "rectangle.stack.fill", value: AppModel.Page.library) {
                tabContent(LibraryView(model: model))
            }
        }
        .sheet(isPresented: $audio.presented) {
            PlayerView(playback: audio).presentationDragIndicator(.visible)
        }
    }

    private func tabContent(_ content: some View) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                content
                MiniPlayer(playback: model.playback)
            }
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }
}
