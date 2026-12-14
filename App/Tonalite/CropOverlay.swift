// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The crop tool over the photo, as Tonalité's CropOverlay (tonality-editor, web/src/lib/ui/CropOverlay.svelte): the
// crop's frame with a rule-of-thirds grid, everything outside it dimmed, and handles to resize it (corners and edges)
// or move it (inside). Works in the output's own coordinates (0…1 of what is shown, already turned); the model says
// whether a crop still lies inside the straightened picture (`cropFits`), and a drag stops at the last place that does.

import Develop
import Render
import SwiftUI

struct CropOverlay: View {
    let model: EditorModel

    private enum Grip: String, CaseIterable {
        case nw, n, ne, e, se, s, sw, w, move
        var isCorner: Bool { rawValue.count == 2 }
    }

    private struct Drag {
        let grip: Grip
        let start: [Double]
        let at: SIMD2<Double>
        var last: [Double]
    }

    @State private var drag: Drag?
    /// Smallest crop side, in points.
    private static let minSide = 32.0
    private static let space = "crop"

    var body: some View {
        GeometryReader { g in
            if let image = model.shownSize, let crop = model.cropOnScreen {
                let rect = model.viewport.placement(of: image, in: g.size).rect
                let frame = CGRect(
                    x: rect.minX + crop[0] * rect.width, y: rect.minY + crop[1] * rect.height,
                    width: (crop[2] - crop[0]) * rect.width, height: (crop[3] - crop[1]) * rect.height)
                ZStack(alignment: .topLeading) {
                    // Outside the crop, dimmed.
                    Path { p in
                        p.addRect(rect)
                        p.addRect(frame)
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    // The frame and its thirds.
                    Path { p in
                        p.addRect(frame)
                        for k in 1...2 {
                            let x = frame.minX + frame.width * Double(k) / 3, y = frame.minY + frame.height * Double(k) / 3
                            p.move(to: CGPoint(x: x, y: frame.minY)); p.addLine(to: CGPoint(x: x, y: frame.maxY))
                            p.move(to: CGPoint(x: frame.minX, y: y)); p.addLine(to: CGPoint(x: frame.maxX, y: y))
                        }
                    }
                    .stroke(Color(white: 0.957).opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
                    Rectangle()
                        .stroke(Color(white: 0.957), lineWidth: 1.5)
                        .frame(width: frame.width, height: frame.height)
                        .contentShape(Rectangle())
                        .offset(x: frame.minX, y: frame.minY)
                        .gesture(gesture(.move, rect: rect))
                        .accessibilityLabel("Crop: drag to move")
                        .accessibilityIdentifier("crop.move")
                    ForEach(Grip.allCases.filter { $0 != .move }, id: \.rawValue) { grip in
                        let c = center(of: grip, frame)
                        let r = grip.isCorner ? 9.0 : 7.0
                        ZStack {
                            // A larger, invisible target for a finger.
                            Circle().fill(Color.clear).frame(width: 44, height: 44).contentShape(Circle())
                            Circle().fill(Color(white: 0.957))
                                .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
                                .frame(width: r * 2, height: r * 2)
                        }
                        .position(c)
                        .gesture(gesture(grip, rect: rect))
                        .accessibilityLabel("Crop \(grip.rawValue) edge")
                        .accessibilityIdentifier("crop.grip.\(grip.rawValue)")
                    }
                }
                .coordinateSpace(.named(Self.space))
            }
        }
    }

    private func center(of grip: Grip, _ f: CGRect) -> CGPoint {
        switch grip {
        case .nw: CGPoint(x: f.minX, y: f.minY)
        case .n: CGPoint(x: f.midX, y: f.minY)
        case .ne: CGPoint(x: f.maxX, y: f.minY)
        case .e: CGPoint(x: f.maxX, y: f.midY)
        case .se: CGPoint(x: f.maxX, y: f.maxY)
        case .s: CGPoint(x: f.midX, y: f.maxY)
        case .sw: CGPoint(x: f.minX, y: f.maxY)
        case .w: CGPoint(x: f.minX, y: f.midY)
        case .move: CGPoint(x: f.midX, y: f.midY)
        }
    }

    private func gesture(_ grip: Grip, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { v in
                let p = SIMD2((v.location.x - rect.minX) / rect.width, (v.location.y - rect.minY) / rect.height)
                if drag == nil {
                    guard let crop = model.cropOnScreen else { return }
                    drag = Drag(grip: grip, start: crop, at: p, last: crop)
                }
                guard var d = drag else { return }
                let next = wanted(d.grip, d.start, p, p - d.at, rect: rect)
                var found = d.last
                if inside(next) {
                    found = next
                } else {
                    // As far toward the pointer as the picture allows.
                    var lo = 0.0, hi = 1.0
                    for _ in 0..<20 {
                        let mid = (lo + hi) / 2
                        let c = zip(d.last, next).map { $0 + ($1 - $0) * mid }
                        if inside(c) { (lo, found) = (mid, c) } else { hi = mid }
                    }
                }
                d.last = found
                drag = d
                model.setCrop(found)
            }
            .onEnded { _ in
                guard drag != nil else { return }
                drag = nil
                model.commit()
            }
    }

    private func inside(_ c: [Double]) -> Bool {
        c[0] >= -1e-6 && c[1] >= -1e-6 && c[2] <= 1 + 1e-6 && c[3] <= 1 + 1e-6 && model.cropFits(c)
    }

    /// The crop a grip asks for with the pointer at `p`, before it is checked against the picture.
    private func wanted(_ grip: Grip, _ s: [Double], _ p: SIMD2<Double>, _ d: SIMD2<Double>, rect: CGRect) -> [Double] {
        var (l, t, r, b) = (s[0], s[1], s[2], s[3])
        let minW = Self.minSide / rect.width, minH = Self.minSide / rect.height
        if grip == .move {
            let dx = min(max(d.x, -l), 1 - r), dy = min(max(d.y, -t), 1 - b)
            return [l + dx, t + dy, r + dx, b + dy]
        }
        let cx = min(max(p.x, 0), 1), cy = min(max(p.y, 0), 1)
        let name = grip.rawValue
        if name.contains("w") { l = min(cx, r - minW) }
        if name.contains("e") { r = max(cx, l + minW) }
        if name.contains("n") { t = min(cy, b - minH) }
        if name.contains("s") { b = max(cy, t + minH) }
        let ratio = model.recipe.geometry?.ratio ?? 0
        if ratio > 0 {
            // Screen proportions: a crop's width over its height in pixels.
            let k = ratio * (rect.height / rect.width)
            switch grip {
            case .n, .s:
                let w = (b - t) * k, mid = (s[0] + s[2]) / 2
                (l, r) = (mid - w / 2, mid + w / 2)
            case .e, .w:
                let h = (r - l) / k, mid = (s[1] + s[3]) / 2
                (t, b) = (mid - h / 2, mid + h / 2)
            default:
                // A corner: the larger of the two sizes the pointer implies, from the opposite corner.
                let w = max(r - l, (b - t) * k), h = w / k
                if name.contains("w") { l = r - w } else { r = l + w }
                if name.contains("n") { t = b - h } else { b = t + h }
            }
        }
        return [l, t, r, b]
    }
}
