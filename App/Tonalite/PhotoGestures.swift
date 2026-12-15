// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité's gestures on the photo (web/src/lib/editor/editor.svelte.ts, "gestures on the photo"; the arithmetic is
// Viewport.swift, its viewport.ts): pinch to zoom around the fingers, one finger to pan while zoomed, a double tap for
// 100 % and back to fit, press and hold to see the photo as shot (or the version compared, as the web's `setBefore`).
// With the loupe on, a tap puts it there, as on the web; at fit, where a finger has nothing to pan, a drag also takes
// it along (the owner asked for a loupe that moves, 2026-12-07).

import Render
import SwiftUI

struct PhotoGestures: View {
    let model: EditorModel
    /// Where a finger is taking the loupe: its mark follows at once, the detail when the finger lifts.
    @Binding var loupeMoving: CGPoint?
    @Environment(\.displayScale) private var displayScale
    @State private var pinchFrom: Viewport?
    @State private var dragged: CGSize?
    /// A finger has held the photo still long enough (the web's 450 ms): the compared version shows until it lifts.
    @GestureState private var held = false
    /// When the last hold ended: the lift that ends a hold is no tap for the loupe.
    @State private var heldUntil = Date.distantPast

    var body: some View {
        GeometryReader { g in
            Color.clear
                .contentShape(Rectangle())
                .gesture(drag(g.size))
                .simultaneousGesture(pinch(g.size))
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { v in
                    guard let image = model.shownSize else { return }
                    model.viewport = model.viewport.doubleTapped(
                        at: v.location, image: image, in: g.size, pixelsPerPoint: displayScale)
                })
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45, maximumDistance: 8)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .updating($held) { value, state, _ in
                            // Not while a retouch tool is armed: a finger there is placing a spot (the web's hold).
                            if case .second(true, _) = value, model.retouchTool == nil { state = true }
                        })
                .onChange(of: held) { _, on in
                    model.holding = on
                    if !on { heldUntil = Date() }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: held) { _, on in on }
                .simultaneousGesture(SpatialTapGesture(count: 1).onEnded { v in
                    guard Date().timeIntervalSince(heldUntil) > 0.3, let image = model.shownSize,
                          let at = model.viewport.imagePoint(v.location, image: image, in: g.size) else { return }
                    // With a retouch tool armed, a tap adds a spot there (the web's `addSpot`); else it moves the loupe.
                    if model.retouchTool != nil {
                        model.addSpot(at: model.picturePoint(at))
                    } else if model.loupeOn {
                        model.loupeCenter = model.picturePoint(at)
                    }
                })
                .accessibilityElement()
                .accessibilityLabel("Photo")
                .accessibilityValue(zoomDescription(g.size))
                .accessibilityHint("Pinch or double-tap to zoom; press and hold to see it \(model.comparedName.lowercased())")
                .accessibilityAction(named: "Show \(model.comparedName.lowercased())") {
                    model.holding.toggle()
                }
                .accessibilityAddTraits(.allowsDirectInteraction)
                .accessibilityIdentifier("photo")
        }
    }

    /// One finger: pans while zoomed; at fit, with the loupe on, takes the loupe along.
    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                guard pinchFrom == nil else { return }
                if model.viewport.isZoomed {
                    let last = dragged ?? .zero
                    model.viewport = model.viewport.panned(
                        by: CGSize(width: v.translation.width - last.width, height: v.translation.height - last.height))
                    dragged = v.translation
                } else if model.loupeOn {
                    loupeMoving = clamped(v.location, size)
                }
            }
            .onEnded { v in
                dragged = nil
                if let moving = loupeMoving {
                    model.loupeCenter = model.picturePoint(moving)
                    loupeMoving = nil
                }
            }
    }

    /// Two fingers: zoomed around where they came down, from the zoom they started at.
    private func pinch(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let from = pinchFrom ?? model.viewport
                pinchFrom = from
                dragged = nil
                model.viewport = from.zoomed(to: from.zoom * v.magnification, around: v.startLocation, in: size)
            }
            .onEnded { _ in pinchFrom = nil }
    }

    /// The point of the photo under `p`, kept on the photo.
    private func clamped(_ p: CGPoint, _ size: CGSize) -> CGPoint? {
        guard let image = model.shownSize else { return nil }
        let r = model.viewport.placement(of: image, in: size).rect
        guard r.width > 0, r.height > 0 else { return nil }
        return CGPoint(x: min(max((p.x - r.minX) / r.width, 0), 1), y: min(max((p.y - r.minY) / r.height, 0), 1))
    }

    private func zoomDescription(_ size: CGSize) -> String {
        guard let image = model.shownSize else { return "" }
        let percent = model.viewport.percent(image: image, in: size, pixelsPerPoint: displayScale)
        return percent == 0 ? "Fitted" : "Zoomed to \(percent) %"
    }
}
