// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A gradient layer's handles over the photo (tonality-editor, web/src/lib/ui/GradientHandles.svelte). The gradient is
// kept in the picture before the crop, so everything here is in that frame and goes to the screen through the crop's
// map, as the retouch spots do. Linear: the line from full effect to none, with a guide across each end; drag an end,
// or the line to move both. Radial: the ellipse (and, dashed, where its feather starts), a handle at the centre to
// move it and one at the end of each axis to size and turn it. Not yet as on the web: the lens correction's warp is
// not on the way to the screen (the masks are drawn in the picture before it).

import Develop
import Render
import SwiftUI

struct MaskOverlay: View {
    let model: EditorModel
    let index: Int
    private static let space = "masks"
    /// The gradient as the drag found it, and where the finger came down (the web's `grabbed`).
    @State private var grabbed: (at: CGPoint, gradient: MaskGradient)?

    var body: some View {
        GeometryReader { g in
            if let image = model.shownSize, let picture = model.pictureSize, model.recipe.masks.indices.contains(index),
               let gradient = model.recipe.masks[index].gradient {
                let rect = model.viewport.placement(of: image, in: g.size).rect
                let shown = SIMD2(Double(picture.x), Double(picture.y))
                ZStack(alignment: .topLeading) {
                    switch gradient.kind {
                    case .linear: linear(gradient, shown: shown, rect: rect)
                    case .radial: radial(gradient, shown: shown, rect: rect)
                    }
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
                .coordinateSpace(name: Self.space)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Gradient handles")
            }
        }
    }

    // MARK: Linear

    @ViewBuilder private func linear(_ g: MaskGradient, shown: SIMD2<Double>, rect: CGRect) -> some View {
        let a = screen(g.from, rect), b = screen(g.to, rect)
        // A guide across each end: solid at full effect, dashed at none.
        ForEach([0, 1], id: \.self) { k in
            let l = across(g, at: k == 0 ? g.from : g.to, shown: shown, rect: rect)
            Path { p in
                p.move(to: l.0)
                p.addLine(to: l.1)
            }
            .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: k == 0 ? [] : [4, 4]))
            .allowsHitTesting(false)
        }
        // The line, wide enough for a finger, moves both ends.
        Path { p in
            p.move(to: a)
            p.addLine(to: b)
        }
        .stroke(Color.white.opacity(0.001), lineWidth: 28)
        .contentShape(Path { p in p.move(to: a); p.addLine(to: b) }.strokedPath(StrokeStyle(lineWidth: 28)))
        .gesture(drag("line", shown: shown, rect: rect))
        .accessibilityHidden(true)
        Path { p in
            p.move(to: a)
            p.addLine(to: b)
        }
        .stroke(Color.white.opacity(0.8), lineWidth: 1.5)
        .allowsHitTesting(false)
        knob(at: a, radius: 9, handle: "from", label: "Full effect", shown: shown, rect: rect)
        knob(at: b, radius: 7, handle: "to", label: "No effect", shown: shown, rect: rect)
    }

    /// A guide across the linear gradient at `p`, perpendicular to it, reaching past the photo's edges.
    private func across(_ g: MaskGradient, at p: [Double], shown: SIMD2<Double>, rect: CGRect) -> (CGPoint, CGPoint) {
        let (dx, dy) = ((g.to[0] - g.from[0]) * shown.x, (g.to[1] - g.from[1]) * shown.y)
        let n = max((dx * dx + dy * dy).squareRoot(), 1e-9)
        let reach = max(shown.x, shown.y) * 2
        return (
            screen([p[0] - dy / n * reach / shown.x, p[1] + dx / n * reach / shown.y], rect),
            screen([p[0] + dy / n * reach / shown.x, p[1] - dx / n * reach / shown.y], rect))
    }

    // MARK: Radial

    @ViewBuilder private func radial(_ g: MaskGradient, shown: SIMD2<Double>, rect: CGRect) -> some View {
        outline(g, scale: 1, shown: shown, rect: rect)
            .stroke(Color.white.opacity(0.8), lineWidth: 1.5)
            .allowsHitTesting(false)
        if g.feather > 0 {
            outline(g, scale: 1 - g.feather / 100, shown: shown, rect: rect)
                .stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .allowsHitTesting(false)
        }
        knob(at: screen(g.centre, rect), radius: 9, handle: "centre", label: "Centre", shown: shown, rect: rect)
        knob(at: screen(axisEnd(g, 0, shown: shown), rect), radius: 7, handle: "a", label: "Size and angle", shown: shown, rect: rect)
        knob(at: screen(axisEnd(g, 1, shown: shown), rect), radius: 7, handle: "b", label: "Width", shown: shown, rect: rect)
    }

    /// The end of a radial axis, as a point of the picture.
    private func axisEnd(_ g: MaskGradient, _ which: Int, shown: SIMD2<Double>) -> [Double] {
        let a = g.angle * .pi / 180 + (which == 1 ? .pi / 2 : 0)
        let len = (g.axes.indices.contains(which) ? g.axes[which] : 0.25) * max(shown.x, shown.y)
        return [g.centre[0] + len * cos(a) / shown.x, g.centre[1] + len * sin(a) / shown.y]
    }

    /// The ellipse's outline, `scale` of its size, on the screen.
    private func outline(_ g: MaskGradient, scale: Double, shown: SIMD2<Double>, rect: CGRect) -> Path {
        let long = max(shown.x, shown.y)
        let (ca, sa) = (cos(g.angle * .pi / 180), sin(g.angle * .pi / 180))
        let axes = (g.axes.first ?? 0.25, g.axes.count > 1 ? g.axes[1] : 0.18)
        return Path { p in
            for k in 0...64 {
                let t = Double(k) / 64 * 2 * .pi
                let (u, v) = (cos(t) * axes.0 * long * scale, sin(t) * axes.1 * long * scale)
                let s = screen([g.centre[0] + (u * ca - v * sa) / shown.x, g.centre[1] + (u * sa + v * ca) / shown.y], rect)
                if k == 0 { p.move(to: s) } else { p.addLine(to: s) }
            }
        }
    }

    // MARK: Dragging

    private func knob(at p: CGPoint, radius: CGFloat, handle: String, label: String, shown: SIMD2<Double>, rect: CGRect) -> some View {
        Circle()
            .fill(Color.white.opacity(0.9))
            .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1.5))
            .frame(width: 2 * radius, height: 2 * radius)
            .frame(width: 36, height: 36)
            .contentShape(Circle())
            .position(p)
            .gesture(drag(handle, shown: shown, rect: rect))
            .accessibilityLabel(label)
            .accessibilityHint("Drag to move it")
            .accessibilityIdentifier("gradient.\(handle)")
    }

    private func drag(_ handle: String, shown: SIMD2<Double>, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                guard model.recipe.masks.indices.contains(index), let now = model.recipe.masks[index].gradient else { return }
                let p = picture(v.location, rect)
                let from = grabbed ?? (picture(v.startLocation, rect), now)
                grabbed = from
                var g = from.gradient
                let shift = [Double(p.x - from.at.x), Double(p.y - from.at.y)]
                let q = [Double(p.x), Double(p.y)]
                let long = max(shown.x, shown.y)
                switch (g.kind, handle) {
                case (.linear, "from"): g.from = q
                case (.linear, "to"): g.to = q
                case (.linear, _):
                    g.from = [g.from[0] + shift[0], g.from[1] + shift[1]]
                    g.to = [g.to[0] + shift[0], g.to[1] + shift[1]]
                case (.radial, "centre"): g.centre = [g.centre[0] + shift[0], g.centre[1] + shift[1]]
                case (.radial, _):
                    // An axis end: its length from the centre, in the long edge's units; the first one also turns it.
                    let (dx, dy) = ((q[0] - g.centre[0]) * shown.x / long, (q[1] - g.centre[1]) * shown.y / long)
                    let axes = (g.axes.first ?? 0.25, g.axes.count > 1 ? g.axes[1] : 0.18)
                    if handle == "a" {
                        g.axes = [max(0.01, (dx * dx + dy * dy).squareRoot()), axes.1]
                        g.angle = atan2(dy, dx) * 180 / .pi
                    } else {
                        let a = g.angle * .pi / 180
                        g.axes = [axes.0, max(0.01, abs(-dx * sin(a) + dy * cos(a)))]
                    }
                }
                model.setMask(index) { $0.gradient = g }
            }
            .onEnded { _ in
                grabbed = nil
                model.commit()
            }
    }

    /// A picture point (0…1) on the screen, in points.
    private func screen(_ p: [Double], _ rect: CGRect) -> CGPoint {
        let shown = model.shownPoint(CGPoint(x: p.count > 0 ? p[0] : 0.5, y: p.count > 1 ? p[1] : 0.5))
        return CGPoint(x: rect.minX + shown.x * rect.width, y: rect.minY + shown.y * rect.height)
    }

    /// A screen point (points) in the picture (0…1), not kept on it: a handle may go past the edge.
    private func picture(_ p: CGPoint, _ rect: CGRect) -> CGPoint {
        model.picturePoint(CGPoint(x: (p.x - rect.minX) / max(rect.width, 1), y: (p.y - rect.minY) / max(rect.height, 1)), clamped: false)
    }
}
