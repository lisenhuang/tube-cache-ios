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
                NavigationStack { HomeView(model: model) }
                    .safeAreaInset(edge: .bottom) { MiniPlayer(playback: audio) }
            }
            Tab("Library", systemImage: "rectangle.stack.fill", value: AppModel.Page.library) {
                NavigationStack { LibraryView(model: model) }
                    .safeAreaInset(edge: .bottom) { MiniPlayer(playback: audio) }
            }
        }
        .sheet(isPresented: $audio.presented) {
            PlayerView(playback: audio).presentationDragIndicator(.visible)
        }
    }
}
