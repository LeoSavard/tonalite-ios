// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité's loupe (tonality-editor, web/src/lib/ui/Loupe.svelte), on the device: a square (30 % of the width, at most
// 150 points) in the letterbox beside the photo or a top corner, off the point it looks at (`corner`), showing the
// detail at full resolution around a point, developed with the edit, at 100, 150 or 200 % (each image pixel a sharp
// square). Tap on the photo to move it, or drag at fit (PhotoGestures.swift); its button changes the scale.

import Render
import SwiftUI

struct LoupeOverlay: View {
    let model: EditorModel
    /// Where a finger on the photo is taking the loupe (PhotoGestures): its mark follows at once, the detail when
    /// the finger lifts.
    let moving: CGPoint?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if model.loupeOn, let info = model.info, let renderer = model.loupeRenderer {
            GeometryReader { g in
                // Where the photo is, zoomed and panned as it is shown.
                let placement = model.viewport.placement(
                    of: model.shownSize ?? CGSize(width: info.aspect, height: 1), in: g.size).rect
                let side = Self.side(in: g.size)
                // The loupe's centre is a point of the whole picture; its mark goes where the crop shows that point (a
                // merged panorama opens cropped, and its mark was off what the loupe showed: the owner, 2026-12-24).
                let mark = model.shownPoint(model.loupeCenter, lens: false)
                let center = moving ?? mark
                // Placed by where the loupe looks once the finger has lifted (`loupeCenter`), so it doesn't jump
                // while a finger is moving.
                let corner = Self.corner(side: side, in: g.size, photo: placement, mark: mark,
                                         histogram: model.showHistogram)
                ZStack(alignment: .topLeading) {
                    // Where the loupe looks.
                    Circle()
                        .stroke(Color.white, lineWidth: 1.5)
                        .shadow(color: .black.opacity(0.7), radius: 1)
                        .frame(width: 22, height: 22)
                        .position(
                            x: placement.minX + center.x * placement.width,
                            y: placement.minY + center.y * placement.height)
                        .allowsHitTesting(false)
                    tile(renderer, side: corner.width)
                        .offset(x: corner.minX, y: corner.minY)
                        .animation(.easeInOut(duration: 0.2), value: corner)
                }
            }
        }
    }

    /// The square's side (the owner, 2026-12-21: the loupe was "very large and kind of in the way"): about 30 % of
    /// the photo area's width, at most 150 points (it was 45 % and 220).
    static func side(in size: CGSize) -> CGFloat {
        min(size.width * 0.3, size.height * 0.4, 150)
    }

    /// The width kept clear on the right for the column of buttons (ContentView's `onPhoto`: 44-point buttons and
    /// their margin).
    static let column: CGFloat = 52
    static let margin: CGFloat = 8

    /// Where the square goes, off what it looks at (the owner, 2026-12-21): in the empty band above or below the
    /// picture where there is one (a letterboxed photo; the larger band, the square made smaller to fit it, down to 70 %
    /// of its side), else the top left; the top right, beside the column of buttons, when the mark is under the top
    /// left square, under the histogram when it is shown (HistogramView: 56 points high, opening left of the column).
    static func corner(side: CGFloat, in size: CGSize, photo: CGRect, mark: CGPoint, histogram: Bool = false) -> CGRect {
        let above = photo.minY - 2 * margin, below = size.height - photo.maxY - 2 * margin
        let band = max(above, below)
        if band >= side * 0.7 {
            let s = min(side, band)
            let y = above >= below ? photo.minY - margin - s : photo.maxY + margin
            return CGRect(x: margin, y: y, width: s, height: s)
        }
        let point = CGPoint(x: photo.minX + mark.x * photo.width, y: photo.minY + mark.y * photo.height)
        let left = CGRect(x: margin, y: margin, width: side, height: side)
        let right = CGRect(x: size.width - column - margin - side, y: histogram ? margin + 56 + margin : margin,
                           width: side, height: side)
        // The mark's ring (22 points) counts as under the square.
        let covers = { (r: CGRect) in r.insetBy(dx: -11, dy: -11).contains(point) }
        return covers(left) && !covers(right) ? right : left
    }

    private func tile(_ renderer: PhotoRenderer, side: CGFloat) -> some View {
        @Bindable var model = model
        return ZStack(alignment: .bottomLeading) {
            PhotoCanvas(renderer: renderer)
                .allowsHitTesting(false)
            Button {
                model.nextLoupeScale()
            } label: {
                Text("\(Int(model.loupeScale * 100)) %")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.fg)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 56, minHeight: Metrics.control)
                    .background(.ultraThinMaterial.opacity(0.8), in: .rect(cornerRadius: Metrics.controlRadius))
            }
            .buttonStyle(.plain)
            .padding(4)
            .accessibilityLabel("Loupe scale \(Int(model.loupeScale * 100)) %: change")
            #if DEBUG
            // The crawl's check that a server photo's loupe is the file's (`-TonaliteLoupeDigest`).
            if let digest = model.loupeDigest {
                Text(digest).font(.system(size: 2)).opacity(0.05)
                    .identified("loupe.digest")
            }
            #endif
            if model.loupeLoading {
                ProgressView().controlSize(.small).tint(Color.fg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(6)
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: Metrics.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).stroke(Color.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.nextLoupeScale() }
        .onAppear { model.loupePixels = Int((side * displayScale).rounded()) }
        .onChange(of: side) { _, s in model.loupePixels = Int((s * displayScale).rounded()) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Loupe: the detail at \(Int(model.loupeScale * 100)) %")
    }
}
