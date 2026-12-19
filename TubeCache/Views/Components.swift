import SwiftUI

enum Display {
    static func time(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

extension View {
    func panel() -> some View {
        padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(.primary.opacity(0.055)))
    }
}

struct Cover: View {
    let url: URL?
    var audio = false
    @State private var image: UIImage?

    var body: some View {
        Rectangle().fill(
            LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .overlay {
            Image(systemName: audio ? "waveform" : "play.fill")
                .font(.title2).foregroundStyle(.white).accessibilityHidden(true)
        }
        .overlay {
            if let url, url.isFileURL {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            } else if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.2))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else if case .empty = phase { ProgressView().tint(.white) }
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url, url.isFileURL else { return }
            let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
            if !Task.isCancelled, let data { image = UIImage(data: data) }
        }
    }
}

struct Notice: View {
    let issue: TubeError
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(issue.localizedDescription).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", systemImage: "xmark.circle.fill", action: dismiss)
                .labelStyle(.iconOnly).foregroundStyle(.secondary)
        }
        .padding()
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 16))
    }
}
