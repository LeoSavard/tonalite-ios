// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The crop tool while looking around a panorama (docs/PANORAMA.md, "Looking around"): the frame, a pane held between
// the camera and the scene, drawn where it stands: its outline and its thirds curve as the pane does (Develop's `Pane`),
// and everything outside it is dimmed. Corners and edges size it and the handle in its middle moves it; a drag anywhere
// else looks around (PhotoGestures). A finger at the canvas's edge turns the view on, so that a frame can grow wider
// than what is seen at once. A drag stops at the picture's edge, and slides along it.

import Develop
import SwiftUI

struct FrameOverlay: View {
    let model: EditorModel

    private struct Drag: Equatable {
        let grip: Pane.Grip
        /// The frame when the finger came down, and the direction it took hold of.
        let start: Pane
        let from: SIMD3<Double>
        /// From the finger to what it holds, in points: a grip is not taken by its very middle.
        let hold: CGSize
        var at: CGPoint
    }

    @State private var drag: Drag?
    private static let space = "frame"
    /// How near the canvas's edge a finger turns the view on, in points, and how fast at most: shares of what is
    /// seen, a second.
    private static let edge = 36.0
    private static let speed = 0.55

    var body: some View {
        GeometryReader { g in
            if let view = model.lookPane?.map, let pane = model.recipe.geometry?.pane?.map {
                let outline = view.shown(outline: pane.outline())
                ZStack(alignment: .topLeading) {
                    // Outside the frame, dimmed: all of it, when the frame is behind.
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: g.size))
                        add(outline, to: &p, g.size, closed: true)
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    // Its thirds, and its outline.
                    Path { p in
                        for k in [1.0 / 3, 2.0 / 3] {
                            for line in [pane.line(SIMD2(k, 0), SIMD2(k, 1)), pane.line(SIMD2(0, k), SIMD2(1, k))] {
                                for piece in view.shown(line: line) { add(piece, to: &p, g.size, closed: false) }
                            }
                        }
                    }
                    .stroke(Color(white: 0.957).opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
                    Path { p in add(outline, to: &p, g.size, closed: true) }
                        .stroke(Color(white: 0.957), lineWidth: 1.5)
                        .allowsHitTesting(false)
                    ForEach(Pane.Grip.allCases, id: \.rawValue) { grip in
                        if let at = place(of: grip, pane, in: view, g.size) {
                            handle(grip)
                                .position(at)
                                .gesture(gesture(grip, at: at, size: g.size))
                                .accessibilityLabel(grip == .move ? "Frame: drag to move" : "Frame \(grip.rawValue) edge")
                                .accessibilityIdentifier("frame.grip.\(grip.rawValue)")
                        }
                    }
                }
                .coordinateSpace(.named(Self.space))
                .task(id: drag != nil) { await turnOn(g.size) }
            }
        }
    }

    private func add(_ points: [SIMD2<Double>], to p: inout Path, _ size: CGSize, closed: Bool) {
        guard points.count > 1 else { return }
        p.addLines(points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
        if closed { p.closeSubpath() }
    }

    @ViewBuilder private func handle(_ grip: Pane.Grip) -> some View {
        ZStack {
            // A larger, invisible target for a finger.
            Circle().fill(Color.clear).frame(width: 44, height: 44).contentShape(Circle())
            if grip == .move {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.fg)
                    .frame(width: 34, height: 34)
                    .background(Color.ground.opacity(0.7), in: Circle())
            } else {
                let r = grip.rawValue.count == 2 ? 9.0 : 7.0
                Circle().fill(Color(white: 0.957))
                    .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
                    .frame(width: r * 2, height: r * 2)
            }
        }
    }

    /// Where a grip is drawn: nowhere when it is behind or off the canvas, but for the one a finger has.
    private func place(of grip: Pane.Grip, _ pane: Pane.Map, in view: Pane.Map, _ size: CGSize) -> CGPoint? {
        let held = drag?.grip == grip
        guard let q = view.point(pane.direction(Pane.place(of: grip))) else { return held ? drag?.at : nil }
        let p = CGPoint(x: q.x * size.width, y: q.y * size.height)
        let near = CGRect(origin: .zero, size: size).insetBy(dx: -12, dy: -12)
        return near.contains(p) ? p : held ? drag?.at : nil
    }

    private func gesture(_ grip: Pane.Grip, at: CGPoint, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                if drag == nil {
                    guard let pane = model.recipe.geometry?.pane else { return }
                    let from = grip == .move ? pane.aim : pane.map.direction(Pane.place(of: grip))
                    drag = Drag(grip: grip, start: pane, from: from,
                                hold: CGSize(width: at.x - v.startLocation.x, height: at.y - v.startLocation.y), at: v.location)
                }
                drag?.at = v.location
                // Taken and not moved, the frame stays as it is.
                if v.translation != .zero { follow(size) }
            }
            .onEnded { _ in
                guard drag != nil else { return }
                drag = nil
                model.commit()
            }
    }

    /// The frame as the finger has it: what it holds goes to the direction under it.
    private func follow(_ size: CGSize) {
        guard let drag, let view = model.lookPane?.map, size.width > 0, size.height > 0 else { return }
        let to = view.direction(SIMD2((drag.at.x + drag.hold.width) / size.width, (drag.at.y + drag.hold.height) / size.height))
        model.setPane(drag.start.pulled(drag.grip, from: drag.from, to: to, ratio: model.recipe.geometry?.paneRatio ?? 0))
    }

    /// While a finger that holds the frame is near the canvas's edge, the view turns that way.
    private func turnOn(_ size: CGSize) async {
        let began = ContinuousClock.now
        var last = began
        while !Task.isCancelled, drag != nil {
            try? await Task.sleep(for: .milliseconds(16))
            let now = ContinuousClock.now
            let passed = min(0.05, Double((now - last).components.attoseconds) / 1e18)
            last = now
            // A finger that only rests on a grip at the edge has asked for nothing yet.
            guard let at = drag?.at, now - began > .milliseconds(250), let around = model.around else { continue }
            func push(_ v: Double, _ length: Double) -> Double {
                let near = min(Self.edge, length / 4)
                return v < near ? -min(1, (near - v) / near) : v > length - near ? min(1, (v - length + near) / near) : 0
            }
            let by = SIMD2(push(at.x, size.width), push(at.y, size.height)) * (Self.speed * passed)
            guard by != .zero else { continue }
            let next = model.gaze.dragged(by: -by, around, aspect: model.lookAspect)
            guard next != model.gaze else { continue }
            model.gaze = next
            follow(size)
        }
    }
}
