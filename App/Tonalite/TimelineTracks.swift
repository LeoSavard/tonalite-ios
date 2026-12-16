// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline of a timeline's page (VideoEditor.swift), as the owner asked for it (2026-12-16); the web editor's
// timeline page (tonality-editor web/src/routes/videos/timelines) lists its storyline and has no such tracks yet.
//
// - Time runs left to right under a playhead fixed in the middle: scrolling the timeline scrubs the picture, playing
//   scrolls it; a pinch zooms. The storyline is the first row; each clip's sound separated from its picture
//   (`Project.sounds`) goes in the rows under it, overlapping sounds stacked (`Project.soundLanes`). The rows show two
//   and a part of a third; more scroll up and down within the timeline, which the screen around it never does.
// - A tap chooses a clip or a sound: its outline turns yellow, with a bracket at each end. Dragging a bracket shortens
//   or lengthens it (a storyline clip's in or out, the clips after it following; a sound's start or end). Holding a
//   bracket still for a moment makes it fine: a tenth as far for the same move, with a tap felt.
// - Holding a clip lifts it to move: a storyline clip drops into its new place among the others, a sound anywhere in
//   time (to the playhead when near it).
// - A clip's title is the film's sign, then a settings sign where its own edit was changed (ClipEdit), then its name.

import AVFoundation
import Cut
import SwiftUI

struct TimelineTracks: View {
    let model: VideoModel
    @State private var library = VideoLibrary.shared
    /// Points a second, once pinched; until then the timeline fits (`pps`).
    @State private var zoomed: CGFloat?
    @State private var zoomFrom: CGFloat?
    /// The timeline's width on screen.
    @State private var width: CGFloat = 0
    @State private var position = ScrollPosition(edge: .leading)
    /// The person is scrolling the timeline (or it is still gliding): its place sets the playhead.
    @State private var scrolling = false
    @State private var trim: Trim?
    @State private var fine = false
    @State private var still: Task<Void, Never>?
    @State private var moving: Move?

    /// Points a second: as pinched, else the whole timeline in the half of the width right of the playhead at its
    /// start, so a timeline opens whole and stays whole as clips are added, until a pinch says otherwise.
    private var pps: CGFloat {
        if let zoomed { return zoomed }
        let length = max(model.project.length, 1)
        return min(max((width / 2 - 24) / CGFloat(length), 4), 120)
    }

    static let lane: CGFloat = 56
    static let gap: CGFloat = 6
    static let ruler: CGFloat = 16
    static let bracket: CGFloat = 16
    /// The rows in view: two and a part of a third (the owner's words).
    static let height: CGFloat = ruler + gap + 2.3 * (lane + gap)

    typealias Target = VideoModel.Selection

    /// A bracket being dragged.
    struct Trim {
        let target: Target
        /// The start's bracket, else the end's.
        let start: Bool
        /// The value when the drag began, seconds.
        let base: Double
        /// Where fine began: the drag's distance then, and the value.
        var fineFrom: (dx: CGFloat, value: Double)?
        var lastDX: CGFloat = 0
    }

    /// A clip or a sound held and being moved.
    struct Move: Equatable {
        let target: Target
        var dx: CGFloat
    }

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2
            ZStack(alignment: .top) {
                ScrollView([.horizontal, .vertical]) {
                    content
                        .padding(.horizontal, half)
                        .frame(minHeight: geo.size.height, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .onTapGesture { model.selection = nil }
                }
                .scrollPosition($position)
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                    // The person's scroll moves the playhead; the playhead's own move (playing) scrolls back here.
                    guard scrolling, abs(x - CGFloat(model.time) * pps) > 0.5 else { return }
                    model.scrub(to: Double(x / pps))
                }
                .onScrollPhaseChange { _, phase in
                    scrolling = phase == .interacting || phase == .decelerating
                }

                // The playhead.
                Rectangle().fill(Color.fg).frame(width: 2).frame(maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                if let trim { trimLabel(trim) }
                if model.project.items.isEmpty {
                    Text("Add a video with +: from your clips, Photos or Files.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let from = zoomFrom ?? pps
                        zoomFrom = from
                        zoomed = min(max(from * value.magnification, 4), 400)
                        position.scrollTo(x: CGFloat(model.time) * pps)
                    }
                    .onEnded { _ in zoomFrom = nil })
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Color.strip, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .onChange(of: model.time) { _, t in
            if !scrolling { position.scrollTo(x: CGFloat(t) * pps) }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: fine) { _, now in now }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
        .accessibilityIdentifier("video.timeline")
    }

    // MARK: The rows

    private var content: some View {
        let p = model.project
        let lanes = p.soundLanes
        let rows = (lanes.max() ?? -1) + 1
        let width = CGFloat(max(p.length, 1)) * pps
        return VStack(alignment: .leading, spacing: Self.gap) {
            ruler(width: width)
            ZStack(alignment: .topLeading) {
                let starts = p.starts
                ForEach(Array(p.items.enumerated()), id: \.element.id) { i, it in
                    itemBlock(i, it, x: CGFloat(starts[i]) * pps)
                }
            }
            .frame(width: width, height: Self.lane, alignment: .topLeading)
            ForEach(0..<rows, id: \.self) { row in
                ZStack(alignment: .topLeading) {
                    ForEach(Array(p.sounds.enumerated()), id: \.element.id) { j, s in
                        if lanes[j] == row { soundBlock(j, s) }
                    }
                }
                .frame(width: width, height: Self.lane, alignment: .topLeading)
            }
        }
    }

    /// Seconds marked along the top, at a step that keeps the marks apart.
    private func ruler(width: CGFloat) -> some View {
        let steps: [Double] = [0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { $0 * Double(pps) >= 56 } ?? 600
        let count = Int(Double(width / pps) / step) + 1
        return ZStack(alignment: .topLeading) {
            ForEach(0..<count, id: \.self) { n in
                let t = Double(n) * step
                HStack(spacing: 3) {
                    Rectangle().fill(Color.line).frame(width: 1, height: Self.ruler)
                    Text(Self.mark(t)).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.muted)
                }
                .offset(x: CGFloat(t) * pps)
            }
        }
        .frame(width: width, height: Self.ruler, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private static func mark(_ t: Double) -> String {
        t < 60 && t != t.rounded() ? String(format: "%.2g s", t) : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }

    // MARK: Blocks

    private func itemBlock(_ i: Int, _ it: Project.Item, x: CGFloat) -> some View {
        let target = Target.item(i)
        let w = max(CGFloat(it.duration) * pps, 6)
        let clip = library.clip(it.key)
        let edited = !library.edit(it.key).isEmpty
        let notOnServer = TimelineSync.shared.missing(in: model.project.id).contains(it.key)
        return block(target, width: w, x: x) {
            ZStack(alignment: .topLeading) {
                Color.raised
                if let clip {
                    ClipThumbnail(clip: clip)
                        .frame(width: min(w, Self.lane * 16 / 9), height: Self.lane)
                        .clipped()
                        .opacity(0.85)
                        .accessibilityHidden(true)
                }
                title(icon: "film", edited: edited, muted: it.soundApart, name: clip?.name ?? Self.elsewhere(it.from))
                if notOnServer && clip != nil {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.warning)
                        .padding(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
        }
        .accessibilityLabel("Clip \(i + 1), \(clip?.name ?? Self.elsewhere(it.from)), \(VideoModel.time(it.duration))"
                            + (edited ? ", its own settings changed" : "") + (it.soundApart ? ", its sound separated" : "")
                            + (notOnServer && clip != nil ? ", not on your server yet" : ""))
        .accessibilityIdentifier("video.item.\(i)")
        .accessibilityAction(named: "Start a tenth of a second later") { nudge(target, start: true, by: 0.1) }
        .accessibilityAction(named: "Start a tenth of a second earlier") { nudge(target, start: true, by: -0.1) }
        .accessibilityAction(named: "End a tenth of a second later") { nudge(target, start: false, by: 0.1) }
        .accessibilityAction(named: "End a tenth of a second earlier") { nudge(target, start: false, by: -0.1) }
        .accessibilityAction(named: "Move earlier") { model.moveItem(i, to: i - 1) }
        .accessibilityAction(named: "Move later") { model.moveItem(i, to: i + 1) }
    }

    private func soundBlock(_ j: Int, _ s: Project.Sound) -> some View {
        let target = Target.sound(j)
        let w = max(CGFloat(s.duration) * pps, 6)
        let clip = library.clip(s.key)
        let edited = !library.edit(s.key).isEmpty
        return block(target, width: w, x: CGFloat(s.atS) * pps) {
            ZStack(alignment: .topLeading) {
                Color.raised.opacity(0.7)
                Image(systemName: "waveform")
                    .resizable(resizingMode: .tile)
                    .foregroundStyle(Color.line)
                    .frame(height: Self.lane - 18)
                    .offset(y: 16)
                    .clipped()
                title(icon: "waveform", edited: edited, muted: false, name: clip?.name ?? Self.elsewhere(s.from))
            }
        }
        .accessibilityLabel("Sound of \(clip?.name ?? "a clip"), from \(VideoModel.time(s.atS)), \(VideoModel.time(s.duration))")
        .accessibilityIdentifier("video.sound.\(j)")
        .accessibilityAction(named: "Start a tenth of a second later") { nudge(target, start: true, by: 0.1) }
        .accessibilityAction(named: "Start a tenth of a second earlier") { nudge(target, start: true, by: -0.1) }
        .accessibilityAction(named: "End a tenth of a second later") { nudge(target, start: false, by: 0.1) }
        .accessibilityAction(named: "End a tenth of a second earlier") { nudge(target, start: false, by: -0.1) }
        .accessibilityAction(named: "Move a second later") { model.moveSound(j, to: s.atS + 1) }
        .accessibilityAction(named: "Move a second earlier") { model.moveSound(j, to: s.atS - 1) }
    }

    /// A clip this iPhone can't play, by where it is: "On Léo's iPhone: take-01" (the clip's `from`).
    static func elsewhere(_ from: Project.Source?) -> String {
        guard let from else { return "A clip not on this iPhone" }
        return "On \(from.device): \(from.name)"
    }

    /// The film's (or sound's) sign, the settings sign where the clip's own edit was changed, and the name.
    private func title(icon: String, edited: Bool, muted: Bool, name: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            if edited { Image(systemName: "slider.horizontal.3") }
            if muted { Image(systemName: "speaker.slash") }
            Text(name).lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color.fg)
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .padding(3)
    }

    /// A clip or sound on its row: chosen by a tap, moved by holding it, trimmed by its brackets once chosen.
    private func block<Content: View>(_ target: Target, width: CGFloat, x: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        let chosen = model.selection == target
        let lifted = moving?.target == target
        return content()
            .frame(width: width, height: Self.lane)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(chosen ? Color.trim : Color.line.opacity(0.6), lineWidth: chosen ? 3 : 1)
            }
            // Outside its ends, so a short clip stays in view between them.
            .overlay(alignment: .leading) {
                if chosen { bracket(target, start: true).alignmentGuide(.leading) { _ in Self.bracket - 3 } }
            }
            .overlay(alignment: .trailing) {
                if chosen { bracket(target, start: false).alignmentGuide(.trailing) { d in d.width - (Self.bracket - 3) } }
            }
            .scaleEffect(lifted ? 1.04 : 1)
            .shadow(color: .black.opacity(lifted ? 0.6 : 0), radius: 8, y: 4)
            .offset(x: lifted ? moving?.dx ?? 0 : 0)
            .zIndex(lifted ? 1 : 0)
            .onTapGesture { model.selection = target }
            .gesture(
                LongPressGesture(minimumDuration: 0.35)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case .second(true, let drag) = value else { return }
                        if moving == nil { model.selection = target; model.player.pause() }
                        moving = Move(target: target, dx: drag?.translation.width ?? 0)
                    }
                    .onEnded { value in
                        if case .second(true, let drag) = value { drop(target, dx: drag?.translation.width ?? 0) }
                        moving = nil
                    })
            .sensoryFeedback(.selection, trigger: lifted) { _, now in now }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selection = target }
            // Placed by its row's alignment, not drawn aside: VoiceOver and the crawl find it where it is.
            .alignmentGuide(.leading) { _ in -x }
    }

    /// A chosen block's bracket: drag it to trim; hold it still a moment for fine.
    private func bracket(_ target: Target, start: Bool) -> some View {
        ZStack {
            UnevenRoundedRectangle(
                topLeadingRadius: start ? 6 : 0, bottomLeadingRadius: start ? 6 : 0,
                bottomTrailingRadius: start ? 0 : 6, topTrailingRadius: start ? 0 : 6, style: .continuous)
                .fill(Color.trim)
            Image(systemName: start ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color.black)
        }
        .frame(width: Self.bracket, height: Self.lane)
        .contentShape(Rectangle().inset(by: -10))
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in dragBracket(target, start: start, dx: value.translation.width) }
                .onEnded { _ in endBracket() })
        .accessibilityLabel(start ? "Start" : "End")
        .accessibilityIdentifier(start ? "video.handle.start" : "video.handle.end")
    }

    // MARK: Trimming

    /// The value a bracket sets: a storyline clip's in or out, a sound's start or end on the timeline.
    private func value(_ target: Target, start: Bool) -> Double {
        let p = model.project
        switch target {
        case .item(let i): return p.items.indices.contains(i) ? (start ? p.items[i].inS : p.items[i].outS) : 0
        case .sound(let j): return p.sounds.indices.contains(j) ? (start ? p.sounds[j].atS : p.sounds[j].endS) : 0
        }
    }

    private func set(_ target: Target, start: Bool, to v: Double) {
        switch target {
        case .item(let i): start ? model.trimItem(i, inS: v) : model.trimItem(i, outS: v)
        case .sound(let j): start ? model.trimSound(j, start: v) : model.trimSound(j, end: v)
        }
    }

    private func dragBracket(_ target: Target, start: Bool, dx: CGFloat) {
        if trim == nil {
            model.player.pause()
            trim = Trim(target: target, start: start, base: value(target, start: start))
            fine = false
            waitForStill()
        }
        guard var t = trim else { return }
        if abs(dx - t.lastDX) > 1.5 {
            t.lastDX = dx
            if !fine { waitForStill() }
        }
        let v = t.fineFrom.map { $0.value + Double(dx - $0.dx) / Double(pps) / 10 } ?? t.base + Double(dx) / Double(pps)
        set(target, start: start, to: v)
        trim = t
    }

    /// Fine once the bracket has been held still for a moment.
    private func waitForStill() {
        still?.cancel()
        still = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, var t = trim, !fine else { return }
            t.fineFrom = (t.lastDX, value(t.target, start: t.start))
            trim = t
            fine = true
        }
    }

    private func endBracket() {
        still?.cancel()
        trim = nil
        fine = false
        model.committed()
    }

    /// A tenth of a second at a time, for VoiceOver.
    private func nudge(_ target: Target, start: Bool, by seconds: Double) {
        set(target, start: start, to: value(target, start: start) + seconds)
        model.committed()
    }

    /// What the bracket dragged sets, over the timeline.
    private func trimLabel(_ t: Trim) -> some View {
        let v = value(t.target, start: t.start)
        let what: String = switch t.target {
        case .item: t.start ? "In" : "Out"
        case .sound: t.start ? "Starts at" : "Ends at"
        }
        return Text("\(what) \(VideoModel.time(v))" + (fine ? " · fine" : ""))
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(Color.black)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.trim, in: Capsule())
            .padding(.top, 2)
            .allowsHitTesting(false)
            .accessibilityIdentifier("video.trim")
    }

    // MARK: Moving

    /// A held block let go: a storyline clip into the place its middle reached among the others; a sound at its new
    /// time, to the playhead when within a few points of it.
    private func drop(_ target: Target, dx: CGFloat) {
        let p = model.project
        switch target {
        case .item(let i):
            guard p.items.indices.contains(i) else { return }
            let starts = p.starts
            let middle = starts[i] + p.items[i].duration / 2 + Double(dx / pps)
            let place = p.items.indices.filter { $0 != i && starts[$0] + p.items[$0].duration / 2 < middle }.count
            if place != i { model.moveItem(i, to: place) }
        case .sound(let j):
            guard p.sounds.indices.contains(j) else { return }
            var at = p.sounds[j].atS + Double(dx / pps)
            if abs(at - model.time) * Double(pps) < 10 { at = model.time }
            model.moveSound(j, to: at)
        }
    }
}
