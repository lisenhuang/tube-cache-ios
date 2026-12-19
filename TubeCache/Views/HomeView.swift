import SwiftUI

struct HomeView: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                composer
                if let error = model.error { Notice(issue: error) { model.error = nil } }
                if model.fetching {
                    HStack(spacing: 14) {
                        ProgressView()
                        Text("Finding available formats…").font(.callout)
                        Spacer()
                        Button("Cancel") { model.resetPreview() }
                    }.panel()
                } else if let preview = model.preview {
                    previewCard(preview.info)
                    if let saved = model.saved {
                        success(saved)
                    } else {
                        formats(preview)
                        if let stage = model.stage {
                            progress(stage)
                        } else {
                            Button { model.download() } label: {
                                Label("Download", systemImage: "arrow.down.to.line")
                                    .bold().frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(model.choice == nil || model.loadingLibrary)
                        }
                    }
                } else if model.error == nil {
                    instructions
                }
                if model.queued != nil {
                    Label("Your shared link will open after this download.", systemImage: "clock")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 620)
            .padding().frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.fetching)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("TubeCache")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Library", systemImage: "rectangle.stack.fill") { model.page = .library }
                    .labelStyle(.iconOnly)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Save for later", systemImage: "arrow.down.circle.fill")
                .font(.title3.bold()).foregroundStyle(.tint)
            HStack {
                TextField("Video link or ID", text: Binding(get: { model.input }, set: {
                    model.resetPreview()
                    model.input = $0
                }))
                .accessibilityLabel("Video link or video ID")
                .focused($focused).textInputAutocapitalization(.never)
                .autocorrectionDisabled().keyboardType(.URL).submitLabel(.go)
                .onSubmit { model.fetch() }
                if !model.input.isEmpty {
                    Button("Clear link", systemImage: "xmark.circle.fill") {
                        model.resetPreview()
                        model.input = ""
                    }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(14).background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 13))
            ViewThatFits(in: .horizontal) {
                HStack { paste; Spacer(); fetch }
                VStack(alignment: .leading) { paste; fetch }
            }
        }
        .disabled(model.busy).panel()
    }

    private var paste: some View {
        PasteButton(payloadType: String.self) { values in
            guard let text = values.first else { return }
            model.resetPreview()
            model.input = text
            focused = false
        }.accessibilityLabel("Paste from Clipboard")
    }

    private var fetch: some View {
        Button {
            focused = false
            model.fetch()
        } label: {
            Label("Fetch", systemImage: "arrow.right").fontWeight(.semibold).padding(.horizontal, 8)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .disabled(model.fetching || model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("From the Share sheet", systemImage: "square.and.arrow.up")
                .font(.headline)
            Text("Share a public video to TubeCache, then open the app to choose audio or video.")
                .font(.subheadline).foregroundStyle(.secondary)
            Divider()
            Label("Stored on this device", systemImage: "internaldrive")
                .font(.headline)
            Text("Play saved media offline in Library. Only download content you have the right to save.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.top, 10)
    }

    private func previewCard(_ info: VideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Cover(url: info.artwork).aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    Text(Display.time(info.duration)).font(.caption.bold().monospacedDigit())
                        .padding(6).foregroundStyle(.white).background(.black.opacity(0.76), in: Capsule()).padding(8)
                }
                .clipShape(.rect(cornerRadius: 16))
            Text(info.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(info.author).font(.subheadline).foregroundStyle(.secondary)
            if info.start > 0 {
                Label("Playback starts at \(Display.time(info.start))", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.panel()
    }

    private func formats(_ preview: Preview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Format").font(.headline).padding(.bottom, 8)
            ForEach(preview.choices) { choice in
                let active = model.selected == choice.id
                Button {
                    model.selected = choice.id
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: choice.height == nil ? "waveform" : "film")
                            .frame(width: 24).foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(choice.label).fontWeight(.semibold)
                            Text(detail(choice)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: active ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    }.padding(.vertical, 12).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                if choice.id != preview.choices.last?.id { Divider() }
            }
        }.panel().disabled(model.busy)
    }

    private func detail(_ choice: FormatChoice) -> String {
        let format = choice.height == nil ? "AAC · M4A" : (choice.audio == nil ? "MP4" : "MP4 · Merge")
        return format + (choice.bytes.map { " · ≈ " + Display.size($0) } ?? " · Size unknown")
    }

    private func progress(_ stage: TransferStage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(model.paused ? "Paused" : stage.title).font(.headline)
                Spacer()
                Text(model.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            ProgressView(value: model.fraction).accessibilityLabel(stage.title)
            HStack {
                if stage.canPause {
                    Button(model.paused ? "Resume" : "Pause", systemImage: model.paused ? "play.fill" : "pause.fill") {
                        model.pauseOrResume()
                    }
                }
                Spacer()
                Button("Cancel", role: .destructive) { model.cancel() }
            }.buttonStyle(.bordered)
        }.panel()
    }

    private func success(_ item: Recording) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Saved to Library", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            Button { model.playback.play(item) } label: {
                Label("Play \(item.quality)", systemImage: "play.fill").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
            Button("Save another format") { model.saved = nil }
        }.panel()
    }
}
