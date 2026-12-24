// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline's level meter (tonality-editor web/src/lib/modules/video/cut/LevelMeter.svelte; the owner, 2026-12-21):
// the whole timeline's sound as it plays, left and right, beside the timeline on the side away from the hand that holds
// the controls (Settings, Handedness), as tall as it: the clip mark beside the ruler, the bars beside the rows (the
// owner, 2026-12-23: "left of the timeline, not the video player"). Each bar is the sound's peak in dBFS, −60 at its foot to 0 at its head, in the
// warning colour over −6; a line holds its highest peak a moment, then falls; the mark over the bars lights where the
// sound reached full scale (it would distort in the export), until tapped. Under them, the higher held peak. The web
// reads its page's mix; the phone adds up its pieces' peaks at their levels (Cut's Meter.swift), read as the playhead
// moves (thirty times a second), nothing kept per frame but the two bars.

import Cut
import SwiftUI

struct LevelMeter: View {
    let model: VideoModel
    @State private var channels = [Meter.Channel(), Meter.Channel()]
    @State private var lastTime: Double?

    var body: some View {
        let clipped = channels.contains(where: \.clipped)
        let top = max(channels[0].held, channels[1].held)
        VStack(spacing: 4) {
            Button {
                for i in channels.indices { channels[i].clear() }
            } label: {
                Circle().fill(clipped ? Color.danger : Color.raised).frame(width: 10, height: 10)
                    .frame(width: 28, height: TimelineTracks.ruler).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(clipped ? "The sound clipped: tap to clear" : "The sound hasn’t clipped")
            .accessibilityIdentifier("video.meter.clip")
            HStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { i in bar(channels[i]) }
            }
            .overlay {
                GeometryReader { g in
                    ForEach(Meter.ticks, id: \.self) { tick in
                        Rectangle().fill(Color.line).frame(height: 1)
                            .offset(y: g.size.height * (1 - Meter.share(tick)))
                    }
                }
                .allowsHitTesting(false)
            }
            .accessibilityElement()
            .accessibilityLabel("Sound level")
            .accessibilityValue("Left \(Meter.words(channels[0].level)), right \(Meter.words(channels[1].level)) dBFS; peak \(Meter.words(top))\(clipped ? ", clipped" : "")")
            .accessibilityIdentifier("video.meter")
            Text(Meter.words(top)).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.fg2)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(height: 14)
                .accessibilityHidden(true)
        }
        .frame(width: 28)
        .frame(maxHeight: .infinity)
        .padding(.bottom, 4)
        .onChange(of: model.time) { _, t in read(t) }
        .onChange(of: model.playing) { _, playing in
            guard !playing else { return }
            // The bars come down once the sound stops; the held peak and the clip mark stay to be read.
            for i in channels.indices { channels[i].stop() }
            lastTime = nil
        }
    }

    private func bar(_ c: Meter.Channel) -> some View {
        GeometryReader { g in
            let h = g.size.height
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.raised)
                Rectangle().fill(Color.fg2).frame(height: h * Meter.share(min(c.level, Meter.hot)))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                if c.level > Meter.hot {
                    Rectangle().fill(Color.warning)
                        .frame(height: h * (Meter.share(c.level) - Meter.share(Meter.hot)))
                        .offset(y: -h * Meter.share(Meter.hot))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                if c.held.isFinite {
                    Rectangle().fill(c.held > Meter.hot ? Color.warning : Color.fg).frame(height: 2)
                        .offset(y: -h * Meter.share(c.held) + 1)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .clipShape(Capsule())
        }
        .frame(width: 6)
    }

    /// The stretch since the last read, while playing.
    private func read(_ t: Double) {
        guard model.playing else { return }
        let from = lastTime.flatMap { abs(t - $0) < 0.5 ? $0 : nil } ?? max(0, t - 1 / 30)
        lastTime = t
        let library = model.library
        // The Level slider's pieces where it is dragged, as they are heard.
        let p = Meter.peak(model.heardProject ?? model.project, from: from, to: t, edits: library.edits, peaks: { key in
            library.clip(key).flatMap { Waveforms.shared.sides(key, url: $0.url) }
        }, rate: Waveforms.rate)
        let now = Date.timeIntervalSinceReferenceDate
        channels[0].take(p.left, now: now)
        channels[1].take(p.right, now: now)
    }
}
