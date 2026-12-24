// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline or a take watched full screen (the owner, 2026-12-23: "a way to watch full screen and have play controls
// in that mode"; docs/VIDEO-EDITOR.md, "Full screen"). The page's own player (`VideoModel.player`), so the same
// composition plays, graded, from the same playhead, and the page is where it was left on coming back. The picture in
// the timeline's shape on black, turning with the phone. Over it: leave (the collapse sign, or a swipe down), Play or
// Pause, and a scrubber between the playhead's time and the length. While it plays the controls go after a few
// seconds and a tap brings them back; a tap while they show hides them. With VoiceOver on they stay. The web's
// timeline page has no full screen yet (docs/PEER.md, P-54).

import Cut
import SwiftUI

struct FullScreenPlayer: View {
    let model: VideoModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var controls = true
    @State private var hiding: Task<Void, Never>?
    /// A scrub under way: whether it was playing when the scrub began, to play on after it.
    @State private var scrubbing: Bool?
    /// How far the picture has been pulled down, to leave.
    @State private var pull: CGFloat = 0

    /// Seconds the controls stay while it plays.
    static let linger: Double = 3

    private var aspect: CGFloat { CGFloat(max(model.project.width, 1)) / CGFloat(max(model.project.height, 1)) }
    private var length: Double { max(model.project.length, 0.01) }

    var body: some View {
        // The picture over the whole screen, the island's and the home bar's edges too; the controls within them.
        ZStack {
            Color.black
            PlayerLayerView(player: model.player)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: pull)
                .contentShape(Rectangle())
                .onTapGesture {
                    if controls && !voiceOver { hiding?.cancel(); withAnimation(.easeOut(duration: 0.2)) { controls = false } }
                    else { show() }
                }
                .gesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { v in pull = max(0, v.translation.height) }
                        .onEnded { v in
                            if v.translation.height > 120 || v.predictedEndTranslation.height > 320 { dismiss() }
                            else { withAnimation(.spring(duration: 0.25)) { pull = 0 } }
                        })
                .accessibilityElement()
                .accessibilityLabel(model.take ? "The clip's picture" : "The timeline's picture")
                .accessibilityValue("\(model.playing ? "Playing" : "Paused") at \(VideoModel.time(model.time))")
                .accessibilityIdentifier("fullscreen.picture")
        }
        .ignoresSafeArea()
        .overlay {
            if controls {
                overlay.transition(.opacity)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .keepsScreenOn("full screen playing", while: model.playing)
        .onAppear { show() }
        .onDisappear { hiding?.cancel() }
        .onChange(of: model.playing) { _, playing in
            if playing { show() } else { hiding?.cancel(); withAnimation { controls = true } }
        }
    }

    private var overlay: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: Metrics.control, height: Metrics.control)
                }
                .buttonStyle(ControlButtonStyle(tone: .overPhoto))
                .accessibilityLabel("Leave full screen")
                .accessibilityIdentifier("fullscreen.close")
                Spacer()
            }
            Spacer()
            Button { model.togglePlay(); show() } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    .font(.title)
                    .frame(width: 64, height: 64)
            }
            .buttonStyle(ControlButtonStyle(tone: .overPhoto))
            .disabled(model.project.length == 0)
            .accessibilityLabel(model.playing ? "Pause" : "Play")
            .accessibilityIdentifier("fullscreen.play")
            Spacer()
            HStack(spacing: 10) {
                Text(VideoModel.time(model.time))
                    .accessibilityIdentifier("fullscreen.time")
                Slider(value: Binding(get: { min(model.time, length) }, set: { model.scrub(to: $0) }), in: 0...length) { editing in
                    if editing {
                        scrubbing = model.playing
                        hiding?.cancel()
                    } else {
                        let wasPlaying = scrubbing == true
                        scrubbing = nil
                        if wasPlaying && !model.playing { model.togglePlay() }
                        show()
                    }
                }
                .tint(Color.pick)
                .accessibilityLabel("Playhead")
                .accessibilityValue("\(VideoModel.time(model.time)) of \(VideoModel.time(model.project.length))")
                .accessibilityIdentifier("fullscreen.scrubber")
                Text(VideoModel.time(model.project.length))
                    .accessibilityIdentifier("fullscreen.length")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.fg)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
        .padding(16)
        .offset(y: pull)
    }

    /// The controls shown, and gone again a few seconds into the playing (never with VoiceOver, nor mid-scrub).
    private func show() {
        hiding?.cancel()
        // At once, not faded in: a tap that follows lands on them, not on the picture under them.
        controls = true
        guard model.playing, !voiceOver, scrubbing == nil else { return }
        hiding = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.linger))
            guard !Task.isCancelled, model.playing, scrubbing == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { controls = false }
        }
    }
}
