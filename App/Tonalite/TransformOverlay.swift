// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Transform tool (the owner, 2026-12-16: "the clip geometry tools … moving the position of clips in the image"):
// the chosen storyline clip's outline on the viewer, in the selection's yellow. A drag moves the picture, a pinch
// scales it, a twist turns it, a corner's handle scales it about its centre; with Crop on, an edge's handle crops
// that side. The centre and the square angles catch it. Drawn with Cut/Transform.swift's matrix, the one the
// compositor places the picture with (Export/VideoGrade.swift), so the outline and the picture agree. The web's
// timeline page (tonality-editor web/src/routes/videos/timelines/[id]/+page.svelte) has no transform yet: these
// are the phone's first, saved on the item as `transform` (docs/VIDEO-EDITOR.md, "Transform").

import Cut
import SwiftUI

struct TransformOverlay: View {
    let model: VideoModel
    let target: VideoModel.Selection
    /// The transform when a handle's drag began.
    @State private var base: Project.Transform?
    /// Each gesture's value when last seen: the plane's gestures apply what changed since, so a pinch, a twist and a
    /// drag at once add up, and one ending leaves the others going.
    /// Each with where its touch began: another start is another gesture, whose first value is from nothing.
    @State private var lastMove: (start: CGPoint, value: CGSize)?
    @State private var lastScale: (start: CGPoint, value: CGFloat)?
    @State private var lastTurn: (start: CGPoint, value: Angle)?
    /// Kept a moment after the last change, should a gesture end without saying so.
    @State private var keeping: Task<Void, Never>?
    /// Caught by the centre across, down, or a square angle: a guide shows it.
    @State private var caught: Set<Catch> = []

    enum Catch { case across, down, angle }

    var body: some View {
        GeometryReader { g in
            let frame = (width: Double(model.project.width), height: Double(model.project.height))
            let k = g.size.width / frame.width
            let t = model.transform(of: target)
            if let size = model.sourceSize(target) {
                let source = (width: Double(size.width), height: Double(size.height))
                let fill = model.project.encoding.fill
                let natural = model.isNatural(target)
                let m = t.matrix(source: source, frame: frame, fill: fill, natural: natural)
                let corners = t.corners(source: source, frame: frame, fill: fill, natural: natural).map { CGPoint(x: $0.x * k, y: $0.y * k) }
                let whole = Project.Transform(x: t.x, y: t.y, scale: t.scale, rotation: t.rotation)
                    .corners(source: source, frame: frame, fill: fill, natural: natural).map { CGPoint(x: $0.x * k, y: $0.y * k) }
                ZStack {
                    // The guides: the frame's middle, when the picture's centre is caught on it.
                    Path { p in
                        if caught.contains(.across) { p.move(to: CGPoint(x: g.size.width / 2, y: 0)); p.addLine(to: CGPoint(x: g.size.width / 2, y: g.size.height)) }
                        if caught.contains(.down) { p.move(to: CGPoint(x: 0, y: g.size.height / 2)); p.addLine(to: CGPoint(x: g.size.width, y: g.size.height / 2)) }
                    }
                    .stroke(Color.yellow.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    if model.cropping {
                        Path { p in p.addLines(whole); p.closeSubpath() }
                            .stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    Path { p in p.addLines(corners); p.closeSubpath() }
                        .stroke(Color.yellow, lineWidth: 2)
                    if model.cropping {
                        ForEach(Side.allCases, id: \.self) { side in
                            let (a, b) = side.corners
                            handle(edge: true).position(mid(corners[a], corners[b]))
                                .highPriorityGesture(cropDrag(side, t: t, matrix: m, source: source, k: k))
                        }
                    } else {
                        ForEach(0..<4, id: \.self) { c in
                            handle(edge: false).position(corners[c])
                                .highPriorityGesture(cornerDrag(t: t, size: g.size, start: corners[c]))
                        }
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
                .contentShape(Rectangle())
                .gesture(move(size: g.size))
                .simultaneousGesture(pinch)
                .simultaneousGesture(twist)
                .accessibilityElement()
                .accessibilityLabel("The clip's place in the frame")
                .accessibilityValue(TransformRow.reading(t))
                .accessibilityHint("Drag to move, pinch to scale, twist to turn")
                .accessibilityAdjustableAction { direction in
                    var n = t
                    n.scale = min(max(t.scale * (direction == .increment ? 1.1 : 1 / 1.1), Project.Transform.scales.lowerBound),
                                  Project.Transform.scales.upperBound)
                    model.setTransform(n, for: target)
                }
                .accessibilityIdentifier("transform.outline")
            }
        }
    }

    private func handle(edge: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.yellow)
            .frame(width: edge ? 22 : 14, height: edge ? 8 : 14)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }

    private func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    // MARK: Gestures

    /// The transform as it stands, the free one before the centre and the angles caught it.
    @State private var free: Project.Transform?

    private func change(_ body: (inout Project.Transform) -> Void) {
        var n = free ?? model.transform(of: target)
        body(&n)
        free = n
        model.previewTransform(caught(n), for: target)
        keepSoon()
    }

    /// One finger moves (two move by their middle).
    private func move(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                if lastMove?.start != v.startLocation { free = nil }
                let last = lastMove.flatMap { $0.start == v.startLocation ? $0.value : nil } ?? .zero
                lastMove = (v.startLocation, v.translation)
                change {
                    $0.x += (v.translation.width - last.width) / size.width
                    $0.y += (v.translation.height - last.height) / size.height
                }
            }
            .onEnded { _ in
                lastMove = nil
                finishIfStill()
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if lastScale?.start != v.startLocation { free = nil }
                let last = lastScale.flatMap { $0.start == v.startLocation ? $0.value : nil } ?? 1
                lastScale = (v.startLocation, v.magnification)
                guard last > 0 else { return }
                change {
                    $0.scale = min(max($0.scale * v.magnification / last, Project.Transform.scales.lowerBound),
                                   Project.Transform.scales.upperBound)
                }
            }
            .onEnded { _ in
                lastScale = nil
                finishIfStill()
            }
    }

    private var twist: some Gesture {
        RotateGesture()
            .onChanged { v in
                if lastTurn?.start != v.startLocation { free = nil }
                let last = lastTurn.flatMap { $0.start == v.startLocation ? $0.value : nil } ?? .zero
                lastTurn = (v.startLocation, v.rotation)
                change { $0.rotation += (v.rotation - last).degrees }
            }
            .onEnded { _ in
                lastTurn = nil
                finishIfStill()
            }
    }

    private func finishIfStill() {
        if lastMove == nil, lastScale == nil, lastTurn == nil { finish() }
    }

    /// The change kept a moment after the last movement, should the gesture end without saying so; the gesture's
    /// memory stays, so fingers held still and moved again go on from where they were (clearing it mid-pinch made the
    /// size jump, 2026-12-16).
    private func keepSoon() {
        keeping?.cancel()
        keeping = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let n = model.dragging else { return }
            model.setTransform(n, for: target)
        }
    }

    /// A corner's handle: the picture scaled about its centre, by how far the finger is from it.
    private func cornerDrag(t: Project.Transform, size: CGSize, start: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let b = base ?? t
                if base == nil { base = t }
                let centre = CGPoint(x: (0.5 + b.x) * size.width, y: (0.5 + b.y) * size.height)
                let was = hypot(start.x - centre.x, start.y - centre.y)
                let now = hypot(v.location.x - centre.x, v.location.y - centre.y)
                guard was > 1 else { return }
                var n = b
                n.scale = min(max(b.scale * now / was, Project.Transform.scales.lowerBound), Project.Transform.scales.upperBound)
                model.previewTransform(n, for: target)
                keepSoon()
            }
            .onEnded { _ in finish() }
    }

    enum Side: CaseIterable {
        case left, top, right, bottom
        /// The two corners of the kept picture its edge runs between (top left, top right, bottom right, bottom left).
        var corners: (Int, Int) {
            switch self {
            case .left: (3, 0)
            case .top: (0, 1)
            case .right: (1, 2)
            case .bottom: (2, 3)
            }
        }
    }

    /// An edge's handle: the finger's movement in the picture's own axes (the matrix undone), cropping that side.
    private func cropDrag(_ side: Side, t: Project.Transform, matrix: Project.Transform.Affine,
                          source: (width: Double, height: Double), k: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let b = base ?? t
                if base == nil { base = t }
                let linear = Project.Transform.Affine(a: matrix.a, b: matrix.b, c: matrix.c, d: matrix.d, tx: 0, ty: 0)
                guard let undo = linear.inverted else { return }
                let d = undo.apply((v.translation.width / k, v.translation.height / k))
                var c = b.crop
                let least = Project.Transform.Crop.least
                switch side {
                case .left: c.left = min(max(b.crop.left + d.x / source.width, 0), 1 - c.right - least)
                case .right: c.right = min(max(b.crop.right - d.x / source.width, 0), 1 - c.left - least)
                case .top: c.top = min(max(b.crop.top + d.y / source.height, 0), 1 - c.bottom - least)
                case .bottom: c.bottom = min(max(b.crop.bottom - d.y / source.height, 0), 1 - c.top - least)
                }
                var n = b
                n.crop = c
                model.previewTransform(n, for: target)
                keepSoon()
            }
            .onEnded { _ in finish() }
    }

    /// The centre caught within a hundredth of the frame of its middle, the angle within two degrees of a square one.
    private func caught(_ t: Project.Transform) -> Project.Transform {
        var n = t
        var now: Set<Catch> = []
        if abs(n.x) < 0.01 { n.x = 0; now.insert(.across) }
        if abs(n.y) < 0.01 { n.y = 0; now.insert(.down) }
        let square = (n.rotation / 90).rounded() * 90
        if abs(n.rotation - square) < 2 { n.rotation = square; now.insert(.angle) }
        if now != caught {
            if !now.subtracting(caught).isEmpty { UISelectionFeedbackGenerator().selectionChanged() }
            caught = now
        }
        return n
    }

    /// The change kept (once, however it ends), and the gestures' memory cleared.
    private func finish() {
        keeping?.cancel()
        keeping = nil
        if let n = model.dragging { model.setTransform(n, for: target) }
        base = nil
        free = nil
        lastMove = nil
        lastScale = nil
        lastTurn = nil
        caught = []
    }
}

/// Under the tools while the Transform tool is on: Crop, the reading, an overlay's opacity, Reset.
struct TransformRow: View {
    let model: VideoModel
    let target: VideoModel.Selection

    var body: some View {
        let t = model.transform(of: target)
        HStack(spacing: 8) {
            Button { model.cropping.toggle() } label: {
                Label("Crop", systemImage: "crop").labelStyle(.titleAndIcon).fixedSize().padding(.horizontal, 10)
            }
            .buttonStyle(ControlButtonStyle(pressed: model.cropping))
            .accessibilityLabel(model.cropping ? "Stop cropping" : "Crop")
            .accessibilityHint("The edges' handles crop the clip")
            .accessibilityIdentifier("transform.crop")
            Text(Self.reading(t)).font(.footnote).monospacedDigit().foregroundStyle(Color.fg2).lineLimit(1)
                .accessibilityIdentifier("transform.reading")
            if case .overlay(let k) = target, let o = model.project.overlays[safe: k] {
                // How much the overlay covers what is under it.
                Slider(value: Binding(get: { o.opacity }, set: { model.setOpacity($0, overlay: k, done: false) }), in: 0...1) { editing in
                    if !editing { model.setOpacity(model.project.overlays[safe: k]?.opacity ?? 1, overlay: k, done: true) }
                }
                .accessibilityLabel("Opacity")
                .accessibilityValue("\(Int((o.opacity * 100).rounded())) %")
                .accessibilityIdentifier("transform.opacity")
            } else {
                Spacer(minLength: 0)
            }
            Button { model.setTransform(Project.Transform(), for: target) } label: {
                Text("Reset").fixedSize().padding(.horizontal, 12)
            }
                .buttonStyle(ControlButtonStyle())
                .disabled(t.isIdentity)
                .accessibilityHint("The clip as the timeline fits it, uncropped")
                .accessibilityIdentifier("transform.reset")
        }
    }

    /// "120 % · 15° · cropped".
    static func reading(_ t: Project.Transform) -> String {
        var parts = ["\(Int((t.scale * 100).rounded())) %", "\(Int(t.rotation.rounded()))°"]
        if !t.crop.isNone { parts.append("cropped") }
        return parts.joined(separator: " · ")
    }
}
