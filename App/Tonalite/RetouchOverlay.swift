// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The retouch spots over the photo, as Tonalité's PhotoView draws them (tonality-editor, web/src/lib/editor/
// PhotoView.svelte, "spotMarks"): a solid circle on each spot, a dashed one where heal and clone take from, the
// selected spot's stronger, and a handle at each to drag it (the web's `dragSpot`). A tap elsewhere goes through to
// the photo's gestures, which add a spot while a tool is armed.

import Develop
import Render
import SwiftUI

struct RetouchOverlay: View {
    let model: EditorModel
    private static let space = "retouch"

    var body: some View {
        GeometryReader { g in
            if let image = model.shownSize, let picture = model.pictureSize {
                let rect = model.viewport.placement(of: image, in: g.size).rect
                // Picture pixels and shown pixels share a scale (a crop or a turn keeps it): points per pixel.
                let scale = rect.width / max(image.width, 1)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(model.recipe.spots.enumerated()), id: \.offset) { i, s in
                        let selected = model.spotSelected == i
                        let at = screen(SIMD2(s.at[0], s.at[1]), rect)
                        let r = max(s.radius * Double(max(picture.x, picture.y)) * scale, 2)
                        Circle()
                            .stroke(selected ? Color.pick : .white, lineWidth: selected ? 2 : 1.5)
                            .frame(width: 2 * r, height: 2 * r)
                            .position(at)
                            .allowsHitTesting(false)
                        if s.kind != .redEye {
                            let from = screen(SIMD2(s.from[0], s.from[1]), rect)
                            Circle()
                                .stroke(selected ? Color.pick : .white, style: StrokeStyle(lineWidth: selected ? 2 : 1.5, dash: [5, 4]))
                                .frame(width: 2 * r, height: 2 * r)
                                .position(from)
                                .allowsHitTesting(false)
                            handle(from, index: i, source: true, rect: rect)
                        }
                        handle(at, index: i, source: false, rect: rect)
                    }
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
                .coordinateSpace(name: Self.space)
            }
        }
    }

    /// A picture point (0…1) on the screen, in points.
    private func screen(_ p: SIMD2<Double>, _ rect: CGRect) -> CGPoint {
        let shown = model.shownPoint(CGPoint(x: p.x, y: p.y))
        return CGPoint(x: rect.minX + shown.x * rect.width, y: rect.minY + shown.y * rect.height)
    }

    /// A screen point (points) in the picture (0…1).
    private func picture(_ p: CGPoint, _ rect: CGRect) -> CGPoint {
        model.picturePoint(CGPoint(x: (p.x - rect.minX) / max(rect.width, 1), y: (p.y - rect.minY) / max(rect.height, 1)))
    }

    private func handle(_ at: CGPoint, index i: Int, source: Bool, rect: CGRect) -> some View {
        Circle()
            .fill(Color.black.opacity(0.3))
            .overlay(Circle().stroke(.white, style: StrokeStyle(lineWidth: 2, dash: source ? [3, 2] : [])))
            .frame(width: 16, height: 16)
            .frame(width: 32, height: 32)
            .contentShape(Circle())
            .position(at)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .onChanged { v in model.moveSpot(i, source: source, to: picture(v.location, rect)) }
                    .onEnded { _ in model.commit() })
            .accessibilityLabel(source ? "Spot \(i + 1)'s source" : "Spot \(i + 1)")
            .accessibilityHint("Drag to move it")
            .accessibilityIdentifier("spot.\(i).\(source ? "from" : "at")")
    }
}
