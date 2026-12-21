// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité's loupe (tonality-editor, web/src/lib/ui/Loupe.svelte), on the device: a square in a corner of the photo
// showing the detail at full resolution around a point, developed with the edit, at 100, 150 or 200 % (each image
// pixel a sharp square). Tap on the photo to move it, or drag at fit (PhotoGestures.swift); its button changes the
// scale.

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
                // As on Tonalité's phone: a square at the top left, 45 % of the photo's width and at most 220 points;
                // the column of buttons is on the other side.
                let side = min(g.size.width * 0.45, g.size.height * 0.5, 220)
                let center = moving ?? model.loupeCenter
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
                    tile(renderer, side: side)
                        .padding(8)
                }
            }
        }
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
                    .accessibilityIdentifier("loupe.digest")
            }
            #endif
            if model.loupeLoading {
                ProgressView().controlSize(.small).tint(Color.fg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(6)
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.nextLoupeScale() }
        .onAppear { model.loupePixels = Int((side * displayScale).rounded()) }
        .onChange(of: side) { _, s in model.loupePixels = Int((s * displayScale).rounded()) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Loupe: the detail at \(Int(model.loupeScale * 100)) %")
    }
}
