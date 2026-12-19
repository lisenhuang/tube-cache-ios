import AVKit
import SwiftUI

struct MiniPlayer: View {
    let playback: Playback

    var body: some View {
        if let item = playback.current {
            HStack(spacing: 8) {
                Button { playback.presented = true } label: {
                    HStack {
                        Cover(url: item.artwork, audio: item.isAudio).frame(width: 46, height: 46)
                            .clipShape(.rect(cornerRadius: 10))
                        VStack(alignment: .leading) {
                            Text(item.info.title).font(.subheadline.bold()).lineLimit(1)
                            Text(item.info.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.accessibilityHint("Opens Now Playing")
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                }.accessibilityLabel(playback.playing ? "Pause" : "Play")
                Button { playback.stop() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Stop and close")
            }
            .buttonStyle(.plain).padding(8).background(.thickMaterial, in: .rect(cornerRadius: 18))
            .padding(.horizontal, 12).padding(.bottom, 6)
        }
    }
}

struct PlayerView: View {
    @Bindable var playback: Playback
    @State private var scrub: Double?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let item = playback.current {
                    VStack(spacing: 24) {
                        if item.isAudio {
                            Cover(url: item.artwork, audio: true)
                                .aspectRatio(1, contentMode: .fit).frame(maxWidth: 340)
                                .clipShape(.rect(cornerRadius: 26))
                                .shadow(color: .black.opacity(0.18), radius: 15, y: 8)
                        } else {
                            VideoPlayer(player: playback.player)
                                .aspectRatio(16.0 / 9, contentMode: .fit)
                                .clipShape(.rect(cornerRadius: 16))
                        }
                        VStack(spacing: 6) {
                            Text(item.info.title).font(.title2.bold())
                            Text(item.info.author).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.center)
                        if let error = playback.error {
                            Notice(issue: error) { playback.error = nil }
                        }
                        if item.isAudio {
                            timeline
                            transport
                        }
                        rateMenu
                    }.frame(maxWidth: 680).padding(24).frame(maxWidth: .infinity)
                }
            }
            .background(LinearGradient(colors: [.accentColor.opacity(0.13), .clear],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle("Now Playing").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Minimize", systemImage: "chevron.down") { dismiss() }
                }
            }
        }
    }

    private var timeline: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { scrub ?? playback.position }, set: { scrub = $0 }),
                   in: 0...playback.duration) { editing in
                if !editing, let value = scrub {
                    playback.seek(value)
                    scrub = nil
                }
            }
            .accessibilityLabel("Playback position")
            .accessibilityValue(Display.time(Int(scrub ?? playback.position)))
            .accessibilityAdjustableAction { direction in
                playback.seek(playback.position + (direction == .increment ? 15 : -15))
            }
            HStack {
                Text(Display.time(Int(scrub ?? playback.position)))
                Spacer()
                Text(Display.time(Int(playback.duration)))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack(spacing: 26) {
            Button { playback.seek(playback.position - 15) } label: {
                Image(systemName: "gobackward.15").frame(width: 44, height: 44)
            }.accessibilityLabel("Back 15 seconds")
            Button { playback.toggle() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.white).frame(width: 74, height: 74).background(.tint, in: Circle())
            }.accessibilityLabel(playback.playing ? "Pause" : "Play")
            Button { playback.seek(playback.position + 15) } label: {
                Image(systemName: "goforward.15").frame(width: 44, height: 44)
            }.accessibilityLabel("Forward 15 seconds")
        }.font(.system(size: 28, weight: .medium)).buttonStyle(.plain)
    }

    private var rateMenu: some View {
        Menu {
            Picker("Playback speed", selection: Binding(get: { playback.speed }, set: { playback.setSpeed($0) })) {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                    Text(rate.formatted() + "×").tag(rate)
                }
            }
        } label: {
            Label(playback.speed.formatted() + "×", systemImage: "speedometer")
                .font(.headline.monospacedDigit()).padding(.horizontal)
        }
        .buttonStyle(.bordered).accessibilityLabel("Playback speed")
        .accessibilityValue(playback.speed.formatted() + " times")
    }
}
