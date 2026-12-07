// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité's loupe (tonality-editor, web/src/lib/ui/Loupe.svelte), on the device: a square in a corner of the photo
// showing the detail at full resolution around a point, developed with the edit, at 100, 150 or 200 % (each image
// pixel a sharp square). Tap the photo to move it; double-tap the loupe, or its button, to change the scale.

import Render
import SwiftUI

struct LoupeOverlay: View {
    let model: EditorModel
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if model.loupeOn, let info = model.info, let renderer = model.loupeRenderer {
            GeometryReader { g in
                let placement = PresentKernel.fit(CGSize(width: info.aspect, height: 1), in: g.size)
                let side = min(g.size.width * 0.45, g.size.height * 0.5, 220)
                ZStack(alignment: .bottomTrailing) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { p in
                            model.loupeCenter = CGPoint(
                                x: min(max((p.x - placement.minX) / placement.width, 0), 1),
                                y: min(max((p.y - placement.minY) / placement.height, 0), 1))
                        }
                    // Where the loupe looks.
                    Circle()
                        .stroke(Color.white, lineWidth: 1.5)
                        .shadow(color: .black.opacity(0.7), radius: 1)
                        .frame(width: 22, height: 22)
                        .position(
                            x: placement.minX + model.loupeCenter.x * placement.width,
                            y: placement.minY + model.loupeCenter.y * placement.height)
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
