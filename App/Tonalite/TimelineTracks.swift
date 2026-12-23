// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline of a timeline's page (VideoEditor.swift), as the owner asked for it (2026-12-16); the web editor's
// timeline page (tonality-editor web/src/routes/videos/timelines) lists its storyline and has no such tracks yet.
//
// - Time runs left to right under a playhead fixed in the middle: scrolling the timeline scrubs the picture, playing
//   scrolls it; a pinch zooms. A drag scrolls across (time) or up and down (rows), never both at once: the rows are a
//   vertical scroll around a horizontal one (the owner, 2026-12-16: "it should scroll left/right or up/down, but not
//   at the same time"), with the seconds marked on a ruler pinned above them.
// - The storyline is the first row; where the rows leave room, each clip's sound is drawn under its picture, as a
//   waveform, without being separated (the owner, 2026-12-16). A clip's sound separated from its picture
//   (`Project.sounds`) goes in the rows under it, overlapping sounds stacked (`Project.soundLanes`). The rows show two
//   and a part of a third; more scroll up and down within the timeline, which the screen around it never does.
// - A tap chooses a clip or a sound: its outline turns yellow, with a bracket at each end. Dragging a bracket shortens
//   or lengthens it (a storyline clip's in or out, the clips after it following; a sound's start or end), the picture
//   showing the frame at that edge. Holding the bracket still for a moment zooms the timeline in about the edge, so
//   each frame is a few points wide, with a tap felt; the zoom goes back half a second after the bracket is let go.
//   Scrubbing works the same way: held still mid-scrub, the timeline zooms in about the playhead (the owner,
//   2026-12-16: "Scrubbing works the same way").
// - Holding a clip lifts it to move: a storyline clip drops into its new place among the others, a sound anywhere in
//   time (to the playhead when near it).
// - A clip's title is the film's sign, then a settings sign where its own edit was changed (ClipEdit), then its name.
// - Overlays (videos and pictures over the storyline, Cut/Overlay.swift) sit on lanes above it, the highest lane at the
//   top; held, one moves in time and from lane to lane (the owner, 2026-12-16: free lanes).
// - Holding a blank space and dragging draws a box: it chooses every clip, overlay and sound it covers, the timeline
//   scrolling when it reaches an end (the owner, 2026-12-16). Those chosen are removed together, and move together
//   when one of them is held.
// - Every video's sound is drawn, whatever its row (the owner, 2026-12-21; the web's abfb684): a storyline clip's under
//   its picture where there is room, else along its foot, as a lane clip's is; a sound apart fills its block.
// - A take's page (ClipEditor.swift) shows the same strip for its clip alone, one clip tall (`VideoModel.take`): it
//   scrubs, plays and zooms as a timeline's does, and nothing on it is chosen, trimmed or moved (the owner, 2026-12-21:
//   "one player for a take and a timeline").

import AVFoundation
import ImageIO
import Cut
import SwiftUI

struct TimelineTracks: View {
    let model: VideoModel
    @State private var library = VideoLibrary.shared
    /// Points a second, once pinched; until then the timeline fits (`pps`).
    @State private var zoomed: CGFloat?
    /// The zoom while a bracket or a scrub is held still: a few points a frame, gone half a second after letting go.
    @State private var fineZoom: CGFloat?
    @State private var unzoom: Task<Void, Never>?
    /// The time under the playhead's line: the playhead's own, except while a trim's fine zoom holds an edge in place.
    @State private var view: Double = 0
    /// How far the rows are scrolled up, in points.
    @State private var rows: CGFloat = 0
    /// A drag across the timeline (it scrubs) or up and down (it scrolls the rows), one or the other.
    @State private var pan: Pan?
    /// The timeline gliding on after a flick across.
    @State private var glide: Task<Void, Never>?
    /// A scrub held still: fine once it has been a moment.
    @State private var scrubStill: Task<Void, Never>?
    @State private var zoomFrom: CGFloat?
    /// The timeline's width and the rows' height on screen.
    @State private var width: CGFloat = 0
    @State private var rowsHeight: CGFloat = 0
    /// The person is moving the timeline (or it is still gliding): its place sets the playhead.
    @State private var scrolling = false
    /// Where the timeline is on the screen, for a piece carried from the waiting area.
    @State private var onScreen: CGRect = .zero

    /// The rows' points left of what is in view: where the playhead's time is, less half the width.
    private var offset: CGFloat { CGFloat(view) * pps }
    /// The same, on whole pixels of the screen, for drawing: while the timeline plays it moves a fraction of a pixel a
    /// frame, and the waveform's bars, smoothed anew at each fraction, shimmered (the owner, 2026-12-19).
    private var drawnOffset: CGFloat { (offset * displayScale).rounded() / displayScale }
    @Environment(\.displayScale) private var displayScale
    @State private var trim: Trim?
    @State private var still: Task<Void, Never>?
    @State private var moving: Move?
    /// A drag begun on a bracket that went up or down: a move, not a trim; and where one that went sideways began.
    @State private var bracketMove = false
    @State private var bracketFrom: CGFloat?
    @State private var bracketHold: Task<Void, Never>?
    /// The box being drawn, in the rows' own points (the padding included).
    @State private var box: (start: CGPoint, end: CGPoint)?
    /// -1 or 1 while the box's corner is at an end of the timeline, scrolling it; 0 otherwise.
    @State private var boxEdge: CGFloat = 0
    @State private var boxScroll: Task<Void, Never>?

    /// Points a second: as pinched, else the whole timeline in the half of the width right of the playhead at its
    /// start, so a timeline opens whole and stays whole as clips are added, until a pinch says otherwise.
    private var pps: CGFloat {
        if let fineZoom { return fineZoom }
        if let zoomed { return zoomed }
        let length = max(model.project.length, 1)
        return min(max((width / 2 - 24) / CGFloat(length), 4), 120)
    }

    static let lane: CGFloat = 56
    /// The sound drawn under a storyline clip's picture.
    static let strip: CGFloat = 24
    static let gap: CGFloat = 6
    static let ruler: CGFloat = 18
    nonisolated static let bracket: CGFloat = 16
    /// The rows in view: two and a part of a third (the owner's words).
    static let height: CGFloat = ruler + gap + 2.3 * (lane + gap)
    /// A take's strip: the ruler and its one clip, its sound under it.
    static let takeHeight: CGFloat = ruler + 8 + lane + strip

    /// A take's own page: shown, scrubbed and zoomed, never edited.
    private var take: Bool { model.take }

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

    /// A drag of the timeline: which way it goes (by its first few points), and where it began.
    struct Pan {
        /// Where the touch began: another start is another drag, should this one have ended without saying so.
        var start: CGPoint = .zero
        let across: Bool
        let view: Double
        let rows: CGFloat
        /// A clip held, a bracket or a box took this touch: the timeline stays put.
        var ignored = false
        /// The drag's distance across when `view` was taken (a fine zoom begun mid-drag), and its latest.
        var from: CGFloat = 0
        var last: CGFloat = 0
    }

    /// A clip, an overlay or a sound held and being moved (an overlay up and down too).
    struct Move: Equatable {
        let target: Target
        var dx: CGFloat
        var dy: CGFloat = 0
    }

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2
            let rowsHigh = max(0, geo.size.height - Self.ruler)
            ZStack(alignment: .top) {
                // The timeline's own pan, not scroll views (the owner, 2026-12-16: nested scroll views lost the drag, so
                // the playhead wouldn't move): a drag across scrubs, up and down scrolls the rows, never both at once.
                // The ruler moves across with time and stays above the rows. Moved by negative padding, which moves
                // the layout itself (not offset, which moves only the drawing): each clip's element is where it is
                // drawn, for VoiceOver and the crawl. (Alignment guides here moved nothing on the screen, 2026-12-16.)
                VStack(alignment: .leading, spacing: 0) {
                    ruler(width: CGFloat(max(model.project.length, 1)) * pps)
                        .padding(.horizontal, half)
                        .fixedSize()
                        .padding(.leading, -drawnOffset)
                        .frame(width: geo.size.width, height: Self.ruler, alignment: .topLeading)
                        .clipped()
                    content
                            .padding(.horizontal, half)
                            .padding(.vertical, 4)
                            .frame(minHeight: rowsHigh + rows, alignment: .topLeading)
                            // A tap off the clips lets the chosen one go; held and dragged, it draws a box. On a layer
                            // behind them, so the clips' own elements keep their frames for VoiceOver and the crawl.
                            .background {
                                Color.clear.contentShape(Rectangle())
                                    .onTapGesture {
                                        model.selection = nil
                                        model.chosen = []
                                    }
                                    .gesture(boxGesture(half: half), including: take ? .none : .all)
                                    .accessibilityHidden(true)
                            }
                            .overlay(alignment: .topLeading) { beforeStart(half: half) }
                            .overlay(alignment: .topLeading) { wires(half: half) }
                            .overlay(alignment: .topLeading) { boxView }
                            .overlay(alignment: .topLeading) { dropMark(half: half) }
                            .fixedSize()
                            .padding(.leading, -drawnOffset)
                            .padding(.top, -rows)
                            .frame(width: geo.size.width, height: rowsHigh, alignment: .topLeading)
                            .clipped()
                }
                // The playhead.
                Rectangle().fill(Color.fg).frame(width: 2).frame(maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    // A faded clip just cut: the bubble points at the cut, which is under the playhead (the owner,
                    // 2026-12-18). On an iPhone a popover is a sheet unless told to stay a popover.
                    .popover(isPresented: Binding(get: { model.cutAsked != nil }, set: { if !$0 { model.answerCut(.none) } }),
                             attachmentAnchor: .point(.top), arrowEdge: .bottom) {
                        CutFadeBubble { model.answerCut($0) }
                            .presentationCompactAdaptation(.popover)
                    }
                if let trim { trimLabel(trim) }
                if model.project.length == 0 {
                    Text("Add a video with +: from your clips, Photos or Files.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(panGesture)
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let from = zoomFrom ?? pps
                        zoomFrom = from
                        fineZoom = nil
                        zoomed = min(max(from * value.magnification, 4), 400)
                    }
                    .onEnded { _ in zoomFrom = nil })
            .onAppear {
                rowsHeight = rowsHigh
                view = model.time
                showStoryline()
            }
            .onChange(of: rowsHigh) { _, h in rowsHeight = h }
        }
        .frame(height: take ? Self.takeHeight : Self.height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onScreen = $0 }
        // A piece from the waiting area let go: placed where it was let go, if that was on the timeline.
        .onChange(of: model.carrying) { _, c in
            guard let c, c.ended else { return }
            switch spot(for: c.point, half: width / 2) {
            case .storyline(let index)?: model.placeInStoryline(c.id, at: index)
            case .lane(let lane, let time)?: model.placeOver(c.id, at: time, lane: lane)
            case nil: break
            }
            model.carrying = nil
        }
        .background(Color.strip, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        // The playhead's own move (playing, a seek from elsewhere) moves the timeline, unless the person is.
        .onChange(of: model.time) { _, t in
            if !scrolling, trim == nil, fineZoom == nil { view = t }
        }
        .onChange(of: model.project.overlayLanes) { _, _ in withAnimation { showStoryline() } }
        .sensoryFeedback(.impact(weight: .medium), trigger: fineZoom != nil) { _, now in now }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(take ? "The clip's timeline" : "Timeline")
        .accessibilityIdentifier(take ? "clip.timeline" : "video.timeline")
        .accessibilityScrollAction { edge in
            switch edge {
            case .leading: scrubBy(-Double(width / 2 / pps))
            case .trailing: scrubBy(Double(width / 2 / pps))
            case .top: rows = max(0, rows - Self.lane)
            case .bottom: rows = min(maxRows, rows + Self.lane)
            }
        }
    }

    // MARK: Moving the timeline

    /// The rows' whole height, padding included.
    /// The rows' height without the room above them.
    private var rowsOnly: CGFloat {
        let soundRows = (model.project.soundLanes.max() ?? -1) + 1
        return 8 + CGFloat(model.project.overlayLanes + model.project.lanesBelow + soundRows) * (Self.lane + Self.gap) + storyline
    }

    /// Room above the rows where they don't fill the timeline: the storyline in the middle, a space above it and
    /// below it to drop a clip on a new lane over it or under it (the owner, 2026-12-17).
    private var topPad: CGFloat { max(0, ((rowsHeight - rowsOnly) / 2).rounded()) }

    private var contentHeight: CGFloat { rowsOnly + topPad }

    private var maxRows: CGFloat { max(0, contentHeight - rowsHeight) }

    /// The storyline in view, in the middle where there are rows above and below it.
    private func showStoryline() {
        let top = rowTops.storyline
        rows = min(max(0, top - (rowsHeight - storyline) / 2), maxRows)
    }

    private func scrubBy(_ seconds: Double) {
        view = min(max(view + seconds, 0), model.project.length)
        model.scrub(to: view)
    }

    /// Across: the playhead follows the finger, and glides on after a flick; up and down: the rows. A clip held, a
    /// bracket dragged or a box drawn keeps the touch.
    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in
                if pan == nil || pan?.start != v.startLocation {
                    glide?.cancel()
                    unzoom?.cancel()
                    pan = Pan(start: v.startLocation, across: abs(v.translation.width) >= abs(v.translation.height), view: view,
                              rows: rows, ignored: moving != nil || trim != nil || box != nil)
                    if pan?.across == true && pan?.ignored == false {
                        scrolling = true
                        model.player.pause()
                    }
                }
                guard var p = pan, !p.ignored else { return }
                p.last = v.translation.width
                pan = p
                if p.across {
                    let t = min(max(p.view - Double((v.translation.width - p.from) / pps), 0), model.project.length)
                    if abs(t - view) * Double(pps) > 0.5 {
                        view = t
                        model.scrub(to: t)
                        waitForScrubStill()
                    }
                } else {
                    rows = min(max(p.rows - v.translation.height, 0), maxRows)
                }
            }
            .onEnded { v in
                guard let p = pan else { return }
                pan = nil
                guard !p.ignored, p.across else { return }
                // A flick glides on, slowing; a scrub held still at the end doesn't.
                let speed = -v.velocity.width
                if abs(speed) > 150 && fineZoom == nil {
                    glideOn(speed)
                } else {
                    endScrub()
                }
            }
    }

    /// The timeline gliding on at `speed` points a second, slowing to a stop, the playhead following.
    private func glideOn(_ speed: CGFloat) {
        glide?.cancel()
        glide = Task {
            var v = speed
            while !Task.isCancelled, abs(v) > 30 {
                let t = min(max(view + Double(v / pps) / 60, 0), model.project.length)
                guard t != view else { break }
                view = t
                model.scrub(to: t)
                v *= 0.93
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { endScrub() }
        }
    }

    private func endScrub() {
        scrolling = false
        scrubStill?.cancel()
        if fineZoom != nil, trim == nil { zoomBack() }
    }

    // MARK: Zooming in when held still

    /// The fine zoom: a few points a frame, and never less than six times the zoom it came from.
    private var fineScale: CGFloat {
        let fps = CGFloat(max(model.project.fps, 1))
        return min(max(pps * 6, fps * 4), 1200)
    }

    /// Zoomed in about the timeline's time `t`, which stays where it is on the screen.
    private func zoomIn(about t: Double) {
        let screen = CGFloat(t - view) * pps
        let to = fineScale
        unzoom?.cancel()
        fineZoom = to
        view = max(0, t - Double(screen / to))
    }

    /// Back to the zoom before, half a second after letting go, the playhead in the middle again.
    private func zoomBack() {
        unzoom?.cancel()
        unzoom = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, trim == nil, !scrolling else { return }
            fineZoom = nil
            view = model.time
        }
    }

    /// A scrub held still for a moment: fine, about the playhead.
    private func waitForScrubStill() {
        scrubStill?.cancel()
        guard fineZoom == nil else { return }
        scrubStill = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, scrolling, pan != nil, trim == nil, fineZoom == nil else { return }
            zoomIn(about: model.time)
            // The drag goes on from here at the new zoom.
            if let p = pan { pan = Pan(start: p.start, across: p.across, view: view, rows: p.rows, from: p.last, last: p.last) }
        }
    }

    // MARK: The rows

    /// The storyline has room for each clip's sound under its picture while there is at most one row of sounds apart.
    private var stripped: Bool { (model.project.soundLanes.max() ?? -1) + 1 <= 1 }
    private var storyline: CGFloat { Self.lane + (stripped ? Self.strip : 0) }

    private var content: some View {
        let p = model.project
        let lanes = p.soundLanes
        let rows = (lanes.max() ?? -1) + 1
        let width = CGFloat(max(p.length, 1)) * pps
        return VStack(alignment: .leading, spacing: Self.gap) {
            // The overlays' lanes, the highest at the top.
            ForEach((0..<p.overlayLanes).reversed(), id: \.self) { lane in
                ZStack(alignment: .topLeading) {
                    // The row's own start: a block placed by its time is placed from it (with nothing else in the row, a
                    // lone block was drawn at the start, 2026-12-17).
                    Color.clear.frame(width: width, height: 1).accessibilityHidden(true)
                    ForEach(Array(p.overlays.enumerated()), id: \.element.id) { k, o in
                        if o.lane == lane { overlayBlock(k, o) }
                    }
                }
                .frame(width: width, height: Self.lane, alignment: .topLeading)
            }
            ZStack(alignment: .topLeading) {
                // The row's own start: a block placed by its time is placed from it (with nothing else in the row, a
                // lone block was drawn at the start, 2026-12-17).
                Color.clear.frame(width: width, height: 1).accessibilityHidden(true)
                let starts = p.starts
                ForEach(Array(p.items.enumerated()), id: \.element.id) { i, it in
                    itemBlock(i, it, x: CGFloat(starts[i]) * pps)
                }
            }
            .frame(width: width, height: storyline, alignment: .topLeading)
            .id("storyline")
            // The lanes under the storyline, the nearest first.
            ForEach(0..<p.lanesBelow, id: \.self) { n in
                ZStack(alignment: .topLeading) {
                    // The row's own start: a block placed by its time is placed from it (with nothing else in the row, a
                    // lone block was drawn at the start, 2026-12-17).
                    Color.clear.frame(width: width, height: 1).accessibilityHidden(true)
                    ForEach(Array(p.overlays.enumerated()), id: \.element.id) { k, o in
                        if o.lane == -(n + 1) { overlayBlock(k, o) }
                    }
                }
                .frame(width: width, height: Self.lane, alignment: .topLeading)
            }
            ForEach(0..<rows, id: \.self) { row in
                ZStack(alignment: .topLeading) {
                    // The row's own start: a block placed by its time is placed from it (with nothing else in the row, a
                    // lone block was drawn at the start, 2026-12-17).
                    Color.clear.frame(width: width, height: 1).accessibilityHidden(true)
                    ForEach(Array(p.sounds.enumerated()), id: \.element.id) { j, s in
                        if lanes[j] == row { soundBlock(j, s) }
                    }
                }
                .frame(width: width, height: Self.lane, alignment: .topLeading)
            }
        }
        .padding(.top, topPad)
    }

    /// Seconds marked along the top, at a step that keeps the marks apart.
    private func ruler(width: CGFloat) -> some View {
        let steps: [Double] = [1.0 / 30, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { $0 * Double(pps) >= 56 } ?? 600
        let count = min(Int(Double(width / pps) / step) + 1, 4000)
        let scale = pps  // read here: the guide's closure runs off the main actor
        return ZStack(alignment: .topLeading) {
            ForEach(0..<count, id: \.self) { n in
                let t = Double(n) * step
                HStack(spacing: 3) {
                    Rectangle().fill(Color.line).frame(width: 1, height: Self.ruler - 4)
                    Text(Self.mark(t)).font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.muted)
                }
                .alignmentGuide(.leading) { _ in -CGFloat(t) * scale }
            }
        }
        .frame(width: width, height: Self.ruler, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private static func mark(_ t: Double) -> String {
        if t < 60 && t != t.rounded() { return String(format: t < 10 ? "%.2f s" : "%.1f s", t) }
        return String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }

    // MARK: Blocks

    private func itemBlock(_ i: Int, _ it: Project.Item, x: CGFloat) -> some View {
        let target = Target.item(i)
        let w = max(CGFloat(model.project.shown(it)) * pps, 6)
        let clip = it.kind == .video ? library.clip(it.key) : nil
        let picture = it.kind == .picture ? library.pictures[it.key] : nil
        let edited = it.kind == .video && !library.edit(it.key).isEmpty
        let notOnServer = TimelineSync.shared.missing(in: model.project.id).contains(it.key)
        let name = picture != nil ? library.pictureNames[it.key] ?? it.from?.name ?? "A picture"
            : clip?.name ?? Self.elsewhere(it.from)
        // Its sound along its foot where there is no room under it (two rows of sounds apart), as a lane clip's.
        let foot = !stripped && !it.soundApart && heard(clip)
        let tall = foot ? Self.lane - Self.strip : Self.lane
        return block(target, width: w, height: storyline, x: x) {
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    Color.raised
                    if let clip {
                        ClipThumbnail(clip: clip)
                            .frame(width: min(w, Self.lane * 16 / 9), height: tall)
                            .clipped()
                            .opacity(0.85)
                            .accessibilityHidden(true)
                    } else if let picture {
                        PictureThumbnail(url: picture)
                            .frame(width: min(w, Self.lane * 16 / 9), height: Self.lane)
                            .clipped().opacity(0.85)
                    }
                    title(icon: it.kind == .picture ? "photo" : "film", edited: edited, muted: it.soundApart,
                          name: name + (it.speed != 1 ? " · " + TimingRow.speed(it.speed) : ""))
                    if notOnServer && clip != nil {
                        Image(systemName: "arrow.up.circle")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.warning)
                            .padding(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                }
                .frame(height: tall)
                .clipped()
                // Its sound, under its picture where there is room (flat where it was separated), else along its foot.
                if stripped || foot {
                    waveform(clip, from: it.inS, to: it.outS, quiet: it.soundApart)
                        .frame(height: Self.strip)
                        .background(Color.strip.opacity(0.85))
                }
            }
        }
        .accessibilityLabel(itemLabel(i, it, clip: clip, edited: edited, notOnServer: notOnServer && clip != nil))
        .accessibilityValue(it.kind == .video && !it.soundApart && heard(clip) ? "Its sound drawn" : "")
        .accessibilityIdentifier("video.item.\(i)")
        // A take's strip trims and moves nothing.
        .accessibilityActions {
            if !take {
                Button("Start a tenth of a second later") { nudge(target, start: true, by: 0.1) }
                Button("Start a tenth of a second earlier") { nudge(target, start: true, by: -0.1) }
                Button("End a tenth of a second later") { nudge(target, start: false, by: 0.1) }
                Button("End a tenth of a second earlier") { nudge(target, start: false, by: -0.1) }
                Button("Move to a lane over the storyline") {
                    model.moveItemToLane(i, at: model.project.starts[i], lane: model.project.overlayLanes)
                }
                Button("Move to a lane under the storyline") {
                    model.moveItemToLane(i, at: model.project.starts[i], lane: -(model.project.lanesBelow + 1))
                }
                Button("Move earlier") { model.moveItem(i, to: i - 1) }
                Button("Move later") { model.moveItem(i, to: i + 1) }
            }
        }
    }

    /// What VoiceOver says of a storyline clip.
    private func itemLabel(_ i: Int, _ it: Project.Item, clip: Footage?, edited: Bool, notOnServer: Bool) -> String {
        let name = it.kind == .picture ? library.pictureNames[it.key] ?? "A picture" : clip?.name ?? Self.elsewhere(it.from)
        var parts = [it.kind == .picture ? "Picture \(i + 1)" : "Clip \(i + 1)", name, VideoModel.time(it.duration)]
        if it.speed != 1 { parts.append("at " + TimingRow.speed(it.speed)) }
        if it.fadeIn > 0 || it.fadeOut > 0 { parts.append("faded") }
        if edited { parts.append("its own settings changed") }
        if it.soundApart { parts.append("its sound separated") }
        if notOnServer { parts.append("not on your server yet") }
        return parts.joined(separator: ", ")
    }

    private func soundBlock(_ j: Int, _ s: Project.Sound) -> some View {
        let target = Target.sound(j)
        let w = max(CGFloat(s.duration) * pps, 6)
        let clip = library.clip(s.key)
        let edited = !library.edit(s.key).isEmpty
        return block(target, width: w, height: Self.lane, x: CGFloat(s.atS) * pps) {
            ZStack(alignment: .topLeading) {
                Color.raised.opacity(0.7)
                waveform(clip, from: s.inS, to: s.outS, quiet: false)
                    .padding(.top, 18)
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

    private func overlayBlock(_ k: Int, _ o: Project.Overlay) -> some View {
        let target = Target.overlay(k)
        let w = max(CGFloat(o.duration) * pps, 6)
        let clip = o.kind == .video ? library.clip(o.key) : nil
        let picture = o.kind == .picture ? library.pictures[o.key] : nil
        let name = o.kind == .title ? o.title?.name ?? "Title"
            : clip?.name ?? (picture != nil ? library.pictureNames[o.key] ?? o.from?.name ?? "A picture" : nil) ?? Self.elsewhere(o.from)
        let edited = o.kind == .video && !library.edit(o.key).isEmpty
        let icon: String = switch o.kind {
        case .video: "square.on.square"
        case .title: "textformat"
        case .picture: "photo"
        }
        let what: String = switch o.kind {
        case .video: "Overlay video"
        case .title: "Title"
        case .picture: "Overlay picture"
        }
        let opaque = (o.opacity < 1 ? ", \(Int((o.opacity * 100).rounded())) % opaque" : "")
            + (o.speed != 1 ? ", at \(TimingRow.speed(o.speed))" : "") + (o.soundApart ? ", its sound separated" : "")
        let where_ = o.lane >= 0 ? "lane \(o.lane + 1)" : "lane \(-o.lane) under the storyline"
        let spoken = "\(what) \(name), \(where_), from \(VideoModel.time(o.atS)), \(VideoModel.time(o.duration))" + opaque
        // A video heard from its lane draws its sound along its foot, the picture giving the room (the web's abfb684;
        // the owner, 2026-12-21: every clip's sound, whatever its lane).
        let foot = o.kind == .video && !o.soundApart && heard(clip)
        let tall: CGFloat = foot ? Self.lane - Self.strip : Self.lane
        let titled = name + (o.speed != 1 ? " · " + TimingRow.speed(o.speed) : "")
        let shown = block(target, width: w, height: Self.lane, x: CGFloat(o.atS) * pps) {
            ZStack(alignment: .topLeading) {
                Color.raised
                if let clip {
                    ClipThumbnail(clip: clip)
                        .frame(width: min(w, Self.lane * 16 / 9), height: tall)
                        .clipped().opacity(0.85)
                        .accessibilityHidden(true)
                } else if let picture {
                    PictureThumbnail(url: picture)
                        .frame(width: min(w, Self.lane * 16 / 9), height: Self.lane)
                        .clipped().opacity(0.85)
                } else if o.kind == .title {
                    Color.black.opacity(0.6)
                }
                if foot { footBand(clip, from: o.inS, to: o.outS) }
                title(icon: icon, edited: edited, muted: o.soundApart, name: titled)
            }
        }
        .accessibilityLabel(spoken)
        .accessibilityValue(foot ? "Its sound drawn" : "")
        return shown
        .accessibilityIdentifier("video.overlay.\(k)")
        .accessibilityAction(named: "Start a tenth of a second later") { nudge(target, start: true, by: 0.1) }
        .accessibilityAction(named: "Start a tenth of a second earlier") { nudge(target, start: true, by: -0.1) }
        .accessibilityAction(named: "End a tenth of a second later") { nudge(target, start: false, by: 0.1) }
        .accessibilityAction(named: "End a tenth of a second earlier") { nudge(target, start: false, by: -0.1) }
        .accessibilityAction(named: "Move a second later") { model.moveOverlay(k, to: o.atS + 1, lane: o.lane) }
        .accessibilityAction(named: "Move a second earlier") { model.moveOverlay(k, to: o.atS - 1, lane: o.lane) }
        .accessibilityAction(named: "Move up a lane") { model.moveOverlay(k, to: o.atS, lane: o.lane + 1) }
        .accessibilityAction(named: "Move down a lane") { model.moveOverlay(k, to: o.atS, lane: o.lane - 1) }
        .accessibilityAction(named: "Put in the storyline") {
            let p = model.project
            model.moveOverlayToStoryline(k, at: p.items.indices.filter { p.starts[$0] + p.items[$0].duration / 2 < o.atS }.count)
        }
    }

    /// A lane clip's sound, in a band along its foot.
    private func footBand(_ clip: Footage?, from start: Double, to end: Double) -> some View {
        waveform(clip, from: start, to: end, quiet: false)
            .frame(height: Self.strip)
            .background(Color.strip.opacity(0.85))
            .frame(maxHeight: .infinity, alignment: .bottom)
    }

    /// Whether the clip's film has sound, once its peaks are read (the web's `laneWave`): none yet, or none at all, and
    /// no band is drawn along a clip's foot.
    private func heard(_ clip: Footage?) -> Bool {
        guard let clip, let peaks = Waveforms.shared.peaks(clip.key, url: clip.url) else { return false }
        return !peaks.isEmpty
    }

    /// A clip's sound from `start` to `end` seconds of it, as its loudest sample in each fiftieth of a second
    /// (Waveforms), drawn about a middle line; a flat line where it is quiet or not read yet.
    private func waveform(_ clip: Footage?, from start: Double, to end: Double, quiet: Bool) -> some View {
        let peaks = quiet ? nil : clip.flatMap { Waveforms.shared.peaks($0.key, url: $0.url) }
        return Canvas { context, size in
            let mid = size.height / 2
            context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(Color.line))
            guard let peaks, !peaks.isEmpty, end > start else { return }
            let rate = Waveforms.rate
            var x: CGFloat = 0
            while x < size.width {
                let t = start + Double(x / size.width) * (end - start)
                let t2 = start + Double((x + 2) / size.width) * (end - start)
                let a = max(0, Int(t * rate)), b = min(peaks.count, max(a + 1, Int(t2 * rate)))
                let peak = a < b ? CGFloat(peaks[a..<b].max() ?? 0) : 0
                let h = max(1, peak * (size.height - 4))
                context.fill(Path(CGRect(x: x, y: mid - h / 2, width: 1.5, height: h)), with: .color(Color.fg2.opacity(0.8)))
                x += 2
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
    private func block<Content: View>(_ target: Target, width: CGFloat, height: CGFloat, x: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        let chosen = model.selection == target
        let boxed = model.chosen.contains(target)
        let group = moving.map { model.chosen.contains($0.target) } == true
        let lifted = moving?.target == target || (group && boxed)
        let moves: Bool = if case .sound = target { false } else { true }
        return content()
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(chosen || boxed ? Color.trim : Color.line.opacity(0.6), lineWidth: chosen ? 3 : boxed ? 2 : 1)
            }
            // Outside its ends, so a short clip stays in view between them.
            .overlay(alignment: .leading) {
                if chosen { bracket(target, start: true, height: height).alignmentGuide(.leading) { _ in Self.bracket - 3 } }
            }
            .overlay(alignment: .trailing) {
                if chosen { bracket(target, start: false, height: height).alignmentGuide(.trailing) { d in d.width - (Self.bracket - 3) } }
            }
            .scaleEffect(lifted ? 1.04 : 1)
            .shadow(color: .black.opacity(lifted ? 0.6 : 0), radius: 8, y: 4)
            .offset(x: lifted ? moving?.dx ?? 0 : 0, y: lifted && moves ? moving?.dy ?? 0 : 0)
            // Chosen, above its neighbours, so its brackets (outside its ends) can be taken over theirs.
            .zIndex(lifted ? 2 : chosen ? 1 : 0)
            .onTapGesture { if !take { model.selection = target } }
            .gesture(
                LongPressGesture(minimumDuration: 0.35)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                    .onChanged { value in
                        guard case .second(true, let drag) = value else { return }
                        if moving == nil {
                            // One of those the box chose moves them all; another lets them go.
                            if !boxed { model.selection = target }
                            model.player.pause()
                        }
                        moving = Move(target: target, dx: drag?.translation.width ?? 0, dy: drag?.translation.height ?? 0)
                    }
                    .onEnded { value in
                        if case .second(true, let drag) = value {
                            let dx = drag?.translation.width ?? 0, dy = drag?.translation.height ?? 0
                            if boxed && model.chosen.count > 1 {
                                model.moveChosen(by: Double(dx / pps), lanes: lanes(dy))
                            } else {
                                drop(target, dx: dx, dy: dy, at: drag?.location)
                            }
                        }
                        moving = nil
                    },
                // A take's strip moves nothing.
                including: take ? .none : .all)
            .sensoryFeedback(.selection, trigger: lifted) { _, now in now }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(take ? [] : chosen || boxed ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if !take { model.selection = target } }
            .accessibilityAction(named: boxed ? "Leave the chosen" : "Choose with the others") {
                if boxed { model.chosen.remove(target) } else {
                    var all = model.chosen
                    if let s = model.selection { all.insert(s) }
                    all.insert(target)
                    model.selection = nil
                    model.chosen = all
                }
            }
            // Placed by its row's alignment, not drawn aside: VoiceOver and the crawl find it where it is.
            .alignmentGuide(.leading) { _ in -x }
    }

    /// A chosen block's bracket: drag it to trim; hold it still a moment for fine.
    private func bracket(_ target: Target, start: Bool, height: CGFloat) -> some View {
        ZStack {
            UnevenRoundedRectangle(
                topLeadingRadius: start ? 6 : 0, bottomLeadingRadius: start ? 6 : 0,
                bottomTrailingRadius: start ? 0 : 6, topTrailingRadius: start ? 0 : 6, style: .continuous)
                .fill(Color.trim)
            Image(systemName: start ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color.black)
        }
        .frame(width: Self.bracket, height: height)
        // A little beyond the handle, not far: a drag begun on the clip itself scrubs (with iOS's own slop, ten
        // points beyond took drags a clip's width away, 2026-12-16).
        .contentShape(Rectangle().inset(by: -4))
        // iOS widens a small control's touch: on a short clip its brackets reach over most of it. A drag begun there
        // trims only when it goes sideways; up or down, it moves the clip (onto a lane, or back), as holding it does
        // (the owner, 2026-12-17: a sped-up, short clip couldn't be dragged onto a lane).
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let d = value.translation
                    if bracketMove {
                        moving = Move(target: target, dx: d.width, dy: d.height)
                        return
                    }
                    // Held still on it a moment: a trim (fine soon after), as before.
                    if trim == nil && bracketFrom == nil && bracketHold == nil {
                        bracketHold = Task {
                            try? await Task.sleep(for: .milliseconds(300))
                            guard !Task.isCancelled, trim == nil, bracketFrom == nil, !bracketMove else { return }
                            bracketFrom = 0
                            dragBracket(target, start: start, dx: 0)
                        }
                    }
                    // A trim that turns clearly up or down: the clip moved instead, its edge put back.
                    if let t = trim, let from = bracketFrom, abs(d.height) > 24, abs(d.height) > 2 * abs(d.width - from) {
                        set(t.target, start: t.start, to: t.base)
                        trim = nil
                        still?.cancel()
                        if case .item = t.target { model.endTrimPreview() }
                        bracketMove = true
                        moving = Move(target: target, dx: d.width, dy: d.height)
                        return
                    }
                    if trim == nil && bracketFrom == nil {
                        guard hypot(d.width, d.height) > 4 else { return }
                        bracketHold?.cancel()
                        if abs(d.height) > abs(d.width) {
                            bracketMove = true
                            model.player.pause()
                            moving = Move(target: target, dx: d.width, dy: d.height)
                            return
                        }
                        bracketFrom = d.width
                    }
                    dragBracket(target, start: start, dx: d.width - (bracketFrom ?? 0))
                }
                .onEnded { value in
                    bracketFrom = nil
                    bracketHold?.cancel()
                    bracketHold = nil
                    if bracketMove {
                        bracketMove = false
                        drop(target, dx: value.translation.width, dy: value.translation.height, at: value.location)
                        moving = nil
                        return
                    }
                    if trim != nil { endBracket() }
                })
        .accessibilityLabel(start ? "Start" : "End")
        .accessibilityIdentifier(start ? "video.handle.start" : "video.handle.end")
    }

    // MARK: Trimming

    /// A storyline picture's start bracket: a picture is cut from 0 whatever is trimmed (Cut's `Project.trim`), so the
    /// bracket sets its length, counted back from its end.
    private func pictureStart(_ target: Target, start: Bool) -> Int? {
        guard start, case .item(let i) = target, model.project.items[safe: i]?.kind == .picture else { return nil }
        return i
    }

    /// The value a bracket sets: a storyline clip's in or out, a sound's start or end on the timeline.
    private func value(_ target: Target, start: Bool) -> Double {
        let p = model.project
        if let i = pictureStart(target, start: start) { return -p.items[i].outS }
        switch target {
        case .item(let i): return p.items.indices.contains(i) ? (start ? p.items[i].inS : p.items[i].outS) : 0
        case .sound(let j): return p.sounds.indices.contains(j) ? (start ? p.sounds[j].atS : p.sounds[j].endS) : 0
        case .overlay(let k): return p.overlays.indices.contains(k) ? (start ? p.overlays[k].atS : p.overlays[k].endS) : 0
        }
    }

    private func set(_ target: Target, start: Bool, to v: Double) {
        if let i = pictureStart(target, start: start) { return model.trimItem(i, outS: -v) }
        switch target {
        case .item(let i): start ? model.trimItem(i, inS: v) : model.trimItem(i, outS: v)
        case .sound(let j): start ? model.trimSound(j, start: v) : model.trimSound(j, end: v)
        case .overlay(let k): start ? model.trimOverlay(k, start: v) : model.trimOverlay(k, end: v)
        }
    }

    private func dragBracket(_ target: Target, start: Bool, dx: CGFloat) {
        if trim == nil {
            model.player.pause()
            unzoom?.cancel()
            trim = Trim(target: target, start: start, base: value(target, start: start))
            // The picture shows the clip's frame at the edge being trimmed (the owner, 2026-12-16).
            if case .item(let i) = target { Task { await model.beginTrimPreview(i) } }
            waitForStill()
        }
        guard var t = trim else { return }
        if abs(dx - t.lastDX) > 1.5 {
            t.lastDX = dx
            if t.fineFrom == nil { waitForStill() }
        }
        // Zoomed in, a point is a fraction of a frame: the drag maps at the zoom it is held at. A storyline clip's in and
        // out are in its own seconds: its speed of them to a second of the timeline.
        var rate = 1.0
        if case .item(let i) = target { rate = model.project.items[safe: i]?.speed ?? 1 }
        let v = t.fineFrom.map { $0.value + Double(dx - $0.dx) / Double(pps) * rate } ?? t.base + Double(dx) / Double(pps) * rate
        set(target, start: start, to: v)
        trim = t
        showEdge(t)
    }

    /// The frame at the edge being trimmed, in the viewer: a clip's first frame for its start, its last for its end.
    private func showEdge(_ t: Trim) {
        // An overlay's edge: the playhead there, the picture showing it over what is under it.
        if case .overlay = t.target {
            let edge = edgeTime(t)
            model.scrub(to: t.start ? edge : max(0, edge - model.project.frame))
            return
        }
        guard case .item(let i) = t.target, model.project.items.indices.contains(i) else { return }
        let it = model.project.items[i]
        model.previewEdge(t.start ? it.inS : max(it.inS, it.outS - model.project.frame))
    }

    /// Where on the timeline the edge being trimmed is.
    private func edgeTime(_ t: Trim) -> Double {
        let p = model.project
        switch t.target {
        case .item(let i):
            guard p.items.indices.contains(i) else { return 0 }
            return p.starts[i] + (t.start ? 0 : p.items[i].duration)
        case .sound(let j):
            guard p.sounds.indices.contains(j) else { return 0 }
            return t.start ? p.sounds[j].atS : p.sounds[j].endS
        case .overlay(let k):
            guard p.overlays.indices.contains(k) else { return 0 }
            return t.start ? p.overlays[k].atS : p.overlays[k].endS
        }
    }

    /// Fine once the bracket has been held still for a moment: zoomed in about its edge.
    private func waitForStill() {
        still?.cancel()
        still = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, var t = trim, t.fineFrom == nil else { return }
            zoomIn(about: edgeTime(t))
            t.fineFrom = (t.lastDX, value(t.target, start: t.start))
            trim = t
        }
    }

    private func endBracket() {
        still?.cancel()
        let t = trim
        trim = nil
        if case .item? = t?.target { model.endTrimPreview() } else { model.committed() }
        if fineZoom != nil { zoomBack() }
    }

    /// A tenth of a second at a time, for VoiceOver.
    private func nudge(_ target: Target, start: Bool, by seconds: Double) {
        set(target, start: start, to: value(target, start: start) + seconds)
        model.committed()
    }

    /// What the bracket dragged sets, over the timeline.
    private func trimLabel(_ t: Trim) -> some View {
        var v = value(t.target, start: t.start)
        var what: String = switch t.target {
        case .item: t.start ? "In" : "Out"
        case .sound, .overlay: t.start ? "Starts at" : "Ends at"
        }
        // A picture's start bracket sets how long it shows.
        if pictureStart(t.target, start: t.start) != nil { (v, what) = (-v, "Shows for") }
        return Text("\(what) \(VideoModel.time(v))" + (fineZoom != nil ? " · fine" : ""))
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
    /// Lanes up for a drag down the screen of `dy`.
    private func lanes(_ dy: CGFloat) -> Int { -Int((dy / (Self.lane + Self.gap)).rounded()) }

    /// Let go where the finger is (`at`, on the screen): a storyline clip among the others, or onto a lane over or
    /// under the storyline; an overlay along its lane, onto another, or into the storyline (the owner, 2026-12-17:
    /// "more flexible in how it allows me to place clips around").
    private func drop(_ target: Target, dx: CGFloat, dy: CGFloat = 0, at point: CGPoint? = nil) {
        let p = model.project
        switch target {
        case .item(let i):
            guard p.items.indices.contains(i) else { return }
            let starts = p.starts
            if let point, case .lane(let lane, _)? = spot(for: point, half: width / 2, kind: p.items[i].kind) {
                return model.moveItemToLane(i, at: max(0, starts[i] + Double(dx / pps)), lane: lane)
            }
            let middle = starts[i] + p.items[i].duration / 2 + Double(dx / pps)
            let place = p.items.indices.filter { $0 != i && starts[$0] + p.items[$0].duration / 2 < middle }.count
            if place != i { model.moveItem(i, to: place) }
        case .sound(let j):
            guard p.sounds.indices.contains(j) else { return }
            var at = p.sounds[j].atS + Double(dx / pps)
            if abs(at - model.time) * Double(pps) < 10 { at = model.time }
            model.moveSound(j, to: at)
        case .overlay(let k):
            guard p.overlays.indices.contains(k) else { return }
            var at = p.overlays[k].atS + Double(dx / pps)
            if abs(at - model.time) * Double(pps) < 10 { at = model.time }
            switch point.flatMap({ spot(for: $0, half: width / 2, kind: p.overlays[k].kind) }) {
            case .storyline(let index)?: model.moveOverlayToStoryline(k, at: index)
            case .lane(let lane, _)?: model.moveOverlay(k, to: at, lane: lane)
            case nil: model.moveOverlay(k, to: at, lane: p.overlays[k].lane + lanes(dy))
            }
        }
    }

    // MARK: The box (the owner, 2026-12-16: "hold a blank space and drag")

    /// Each row's top in the rows' own points: the overlays' lanes by lane, the storyline, the sounds' rows.
    private var rowTops: (overlays: [Int: CGFloat], storyline: CGFloat, sounds: [CGFloat]) {
        var y: CGFloat = 4 + topPad
        var overlays: [Int: CGFloat] = [:]
        for lane in (0..<model.project.overlayLanes).reversed() {
            overlays[lane] = y
            y += Self.lane + Self.gap
        }
        let story = y
        y += storyline + Self.gap
        for n in 0..<model.project.lanesBelow {
            overlays[-(n + 1)] = y
            y += Self.lane + Self.gap
        }
        let rows = (model.project.soundLanes.max() ?? -1) + 1
        var sounds: [CGFloat] = []
        for _ in 0..<rows {
            sounds.append(y)
            y += Self.lane + Self.gap
        }
        return (overlays, story, sounds)
    }

    private func boxGesture(half: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag) = value, let drag else { return }
                if box == nil {
                    model.player.pause()
                    model.selection = nil
                }
                box = (drag.startLocation, drag.location)
                // At an end of what is in view: the timeline scrolls on, the box with it.
                let seen = drag.location.x - offset
                boxEdge = seen < 40 ? -1 : seen > width - 40 ? 1 : 0
                if boxEdge != 0 && boxScroll == nil { scrollWithBox(half: half) }
                chooseInBox(half: half)
            }
            .onEnded { _ in
                box = nil
                boxEdge = 0
                boxScroll?.cancel()
                boxScroll = nil
            }
    }

    private func scrollWithBox(half: CGFloat) {
        boxScroll = Task {
            while !Task.isCancelled, boxEdge != 0, var b = box {
                let limit = CGFloat(max(model.project.length, 1)) * pps
                let to = min(max(offset + boxEdge * 8, 0), limit)
                let moved = to - offset
                guard abs(moved) > 0.1 else { break }
                view = Double(to / pps)
                model.scrub(to: view)
                b.end.x += moved
                box = b
                chooseInBox(half: half)
                try? await Task.sleep(for: .milliseconds(30))
            }
            boxScroll = nil
        }
    }

    /// Every block the box covers, chosen.
    private func chooseInBox(half: CGFloat) {
        guard let b = box else { return }
        let rect = CGRect(x: min(b.start.x, b.end.x), y: min(b.start.y, b.end.y),
                          width: abs(b.end.x - b.start.x), height: abs(b.end.y - b.start.y))
        let p = model.project
        let tops = rowTops
        func hit(_ start: Double, _ length: Double, _ top: CGFloat, _ height: CGFloat) -> Bool {
            rect.intersects(CGRect(x: half + CGFloat(start) * pps, y: top, width: max(CGFloat(length) * pps, 6), height: height))
        }
        var found = Set<Target>()
        let starts = p.starts
        for (i, it) in p.items.enumerated() where hit(starts[i], it.duration, tops.storyline, storyline) { found.insert(.item(i)) }
        for (k, o) in p.overlays.enumerated() {
            if let top = tops.overlays[o.lane], hit(o.atS, o.duration, top, Self.lane) { found.insert(.overlay(k)) }
        }
        let lanes = p.soundLanes
        for (j, s) in p.sounds.enumerated() where tops.sounds.indices.contains(lanes[j]) {
            if hit(s.atS, s.duration, tops.sounds[lanes[j]], Self.lane) { found.insert(.sound(j)) }
        }
        if found != model.chosen { model.chosen = found }
    }

    // MARK: A piece from the waiting area (the owner, 2026-12-16)

    /// Where a carried piece would go: into the storyline before clip `index`, or over it on `lane` from `time` (above
    /// the highest lane, a new one).
    enum Spot: Equatable {
        case storyline(index: Int)
        case lane(Int, time: Double)
    }

    private func spot(for point: CGPoint, half: CGFloat, kind: Project.Overlay.Kind? = nil) -> Spot? {
        guard onScreen.contains(point) else { return nil }
        let local = CGPoint(x: point.x - onScreen.minX, y: point.y - onScreen.minY)
        let p = model.project
        let time = min(max(0, Double((local.x + offset - half) / pps)), p.length)
        let carried = kind ?? model.carrying.flatMap { model.waiting($0.id) }?.kind ?? .video
        let tops = rowTops
        let y = local.y - Self.ruler + rows
        let above = p.overlayLanes, below = p.lanesBelow
        func within(_ top: CGFloat, _ height: CGFloat) -> Bool { y >= top - Self.gap / 2 && y < top + height + Self.gap / 2 }
        // Over the storyline: a lane, or above the highest, a new one.
        for lane in 0..<above { if let top = tops.overlays[lane], within(top, Self.lane) { return .lane(lane, time: time) } }
        let highest = above > 0 ? tops.overlays[above - 1] ?? tops.storyline : tops.storyline
        if local.y < Self.ruler || y < highest - Self.gap / 2 { return .lane(above, time: time) }
        // On the storyline: among its clips (a title lies over it instead).
        if within(tops.storyline, storyline) {
            guard carried != .title else { return .lane(0, time: time) }
            let starts = p.starts
            return .storyline(index: p.items.indices.filter { starts[$0] + p.items[$0].duration / 2 < time }.count)
        }
        // Under it: a lane, or below the lowest, a new one.
        for n in 0..<below { if let top = tops.overlays[-(n + 1)], within(top, Self.lane) { return .lane(-(n + 1), time: time) } }
        return .lane(-(below + 1), time: time)
    }

    /// Where the carried piece would go, drawn: a line between the storyline's clips, or its length on a lane.
    @ViewBuilder
    private func dropMark(half: CGFloat) -> some View {
        if let c = model.carrying, !c.ended, let s = spot(for: c.point, half: half), let w = model.waiting(c.id) {
            let p = model.project
            switch s {
            case .storyline(let index):
                let t = index < p.items.count ? p.starts[index] : p.duration
                Capsule().fill(Color.trim)
                    .frame(width: 4, height: storyline + 8)
                    .offset(x: half + CGFloat(t) * pps - 2, y: rowTops.storyline - 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            case .lane(let lane, let time):
                let length = w.kind == .video ? library.durations[w.key] ?? Project.pictureSeconds : Project.pictureSeconds
                let tops = rowTops
                // A new lane: a line where it would open, above the highest or under the lowest.
                let top = tops.overlays[lane] ?? (lane >= 0
                    ? max(0, (lane > 0 ? tops.overlays[lane - 1] ?? tops.storyline : tops.storyline) - Self.gap - 4)
                    : (tops.overlays[lane + 1] ?? tops.storyline) + (lane + 1 < 0 ? Self.lane : storyline) + 2)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.trim.opacity(0.25))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.trim, lineWidth: 2))
                    .frame(width: max(CGFloat(length) * pps, 6), height: rowTops.overlays[lane] == nil ? 6 : Self.lane)
                    .offset(x: half + CGFloat(time) * pps, y: top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// What lies before the timeline's start (a sound or a lane's clip moved there on its wire): veiled, and said to
    /// be left out of the export (the owner, 2026-12-23: "Whatever is before 0.0 should show in the editor so the
    /// user knows it's there and to address it"). The web's `video.before`.
    @ViewBuilder
    private func beforeStart(half: CGFloat) -> some View {
        let p = model.project
        let early = max(0, -(p.sounds.map(\.atS) + p.overlays.map(\.atS)).reduce(0, min))
        if early > 0 {
            let w = CGFloat(early) * pps
            Rectangle()
                .fill(Color.black.opacity(0.4))
                .overlay(alignment: .trailing) { Rectangle().fill(Color.trim).frame(width: 1) }
                .overlay(alignment: .topTrailing) {
                    Text("Before 0:00 · not exported")
                        .font(.caption2.weight(.semibold)).foregroundStyle(Color.black)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.trim))
                        .fixedSize()
                        .padding(.trailing, 4)
                }
                .frame(width: w, height: contentHeight + 8)
                .offset(x: half - w, y: 0)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("\(VideoModel.time(early)) lies before the timeline's start and is not exported")
                .accessibilityIdentifier("video.before")
        }
    }

    /// A wired piece as the wires are drawn from it: when it starts, its row's top and height, and its sound.
    private struct WireEnd: Identifiable {
        let id: String
        let start: Double
        let top: CGFloat
        let height: CGFloat
        let sound: Int
    }

    /// The wires (Cut/Wire.swift): a line from each synced clip to its sound, where the two first lie over each
    /// other. The web's `video.wire`.
    private func wires(half: CGFloat) -> some View {
        let p = model.project
        let tops = rowTops
        let lanes = p.soundLanes
        let starts = p.starts
        // Each wired piece: when it starts, and its row's top and height.
        var ends: [WireEnd] = []
        for (i, it) in p.items.enumerated() {
            if let j = p.wire(of: .item(i)) { ends.append(WireEnd(id: it.id, start: starts[i], top: tops.storyline, height: storyline, sound: j)) }
        }
        for (k, o) in p.overlays.enumerated() {
            if let j = p.wire(of: .overlay(k)), let top = tops.overlays[o.lane] { ends.append(WireEnd(id: o.id, start: o.atS, top: top, height: Self.lane, sound: j)) }
        }
        return ZStack(alignment: .topLeading) {
            ForEach(ends) { e in
                let s = p.sounds[e.sound]
                let soundTop = lanes.indices.contains(e.sound) && tops.sounds.indices.contains(lanes[e.sound]) ? tops.sounds[lanes[e.sound]] : e.top
                let from = min(e.top + e.height, soundTop + Self.lane)
                let to = max(e.top, soundTop)
                VStack(spacing: 0) {
                    Circle().fill(Color.fg).frame(width: 7, height: 7)
                    Rectangle().fill(Color.fg).frame(width: 1)
                    Circle().fill(Color.fg).frame(width: 7, height: 7)
                }
                .frame(width: 7, height: max(14, to - from + 6))
                .offset(x: half + CGFloat(max(e.start, s.atS)) * pps + 5, y: from - 3)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var boxView: some View {
        if let b = box {
            let x = min(b.start.x, b.end.x), y = min(b.start.y, b.end.y)
            Rectangle()
                .fill(Color.trim.opacity(0.15))
                .overlay(Rectangle().strokeBorder(Color.trim, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                .frame(width: abs(b.end.x - b.start.x), height: abs(b.end.y - b.start.y))
                .offset(x: x, y: y)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A picture's small image for its overlay on the timeline, read once from its file at the size it is drawn.
struct PictureThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { Color.raised }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 200,
                      ] as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            }.value
        }
    }
}

/// What a cut of a faded clip asks (the owner, 2026-12-18: "a dialog bubble that points to the cut and asks the user if
/// they want to fade left, fade right, both or none"): the piece left of the cut fading out into it, the piece right of
/// it fading in from it, both, or neither. A tap elsewhere is "None".
struct CutFadeBubble: View {
    let choose: (Project.CutFade) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fade at the cut?")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.fg)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach([Project.CutFade.left, .right, .both, .none], id: \.self) { fade in
                    Button(fade.label) { choose(fade) }
                        .buttonStyle(ControlButtonStyle(chip: true))
                        .accessibilityLabel(Self.name(fade))
                        .accessibilityHint(Self.hint(fade))
                        .accessibilityIdentifier("cut.fade.\(fade.rawValue)")
                }
            }
        }
        .padding(12)
        .background(Color.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cut.fade")
    }

    /// What VoiceOver says of each choice.
    static func name(_ fade: Project.CutFade) -> String {
        switch fade {
        case .left: "Fade left of the cut"
        case .right: "Fade right of the cut"
        case .both: "Fade both sides of the cut"
        case .none: "No fade at the cut"
        }
    }

    static func hint(_ fade: Project.CutFade) -> String {
        switch fade {
        case .left: "The piece before the cut fades out into it"
        case .right: "The piece after the cut fades in from it"
        case .both: "The piece before the cut fades out and the piece after it fades in"
        case .none: "A plain cut: nothing of what plays changes"
        }
    }
}
