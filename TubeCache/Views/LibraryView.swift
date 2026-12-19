import SwiftUI

struct LibraryView: View {
    @Bindable var model: AppModel
    @State private var deleting: Recording?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        List {
            if let error = model.libraryError {
                Notice(issue: error) { model.libraryError = nil }
            }
            if model.loadingLibrary {
                ProgressView("Opening library…")
            } else if model.recordings.isEmpty {
                ContentUnavailableView {
                    Label("No downloads yet", systemImage: "rectangle.stack.badge.plus")
                } description: {
                    Text("Save audio or video to play it here, even when you’re offline.")
                } actions: {
                    Button("Add a link") { model.page = .home }.buttonStyle(.borderedProminent)
                }.listRowBackground(Color.clear)
            } else {
                Section {
                    LabeledContent {
                        Text(Display.size(model.recordings.reduce(Int64(0)) { $0 + $1.size }))
                            .fontWeight(.semibold).monospacedDigit()
                    } label: {
                        Label("Media storage", systemImage: "internaldrive.fill")
                    }
                }
                Section("Recently saved") {
                    ForEach(model.recordings) { item in
                        Button { model.playback.play(item) } label: {
                            row(item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Plays the download")
                        .swipeActions { deleteButton(item) }
                        .contextMenu {
                            Button("Play", systemImage: "play.fill") { model.playback.play(item) }
                            deleteButton(item)
                        }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            Button("Add link", systemImage: "plus") { model.page = .home }
        }
        .confirmationDialog("Delete download?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete", role: .destructive) { model.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("“\(item.info.title)” will be removed from this device.")
        }
    }

    private func deleteButton(_ item: Recording) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
    }

    private func row(_ item: Recording) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            Cover(url: item.artwork, audio: item.isAudio)
                .frame(width: 100, height: 70)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: item.isAudio ? "waveform" : "play.fill")
                        .font(.caption).padding(6).foregroundStyle(.white)
                        .background(.black.opacity(0.65), in: Circle()).padding(5)
                }
                .clipShape(.rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.info.title).font(.headline).lineLimit(textSize.isAccessibilitySize ? nil : 2)
                Text("\(item.quality) · \(Display.time(item.info.duration)) · \(Display.size(item.size))")
                    .font(.caption).foregroundStyle(.secondary)
                Text(item.date, style: .date).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 6).contentShape(Rectangle())
    }
}
