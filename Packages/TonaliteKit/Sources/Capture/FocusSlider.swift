// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The focus by hand, beside a tap that focuses (the owner, 2026-12-25: "the tap to focus struggles with objects near the
// camera, it could be nice to have a focus distance slider appear at the right or left edge of the screen (depending on the
// handedness setting) when a user taps to focus in case the autofocus doesn't work"). At the thumb's edge of the picture, in
// photo and in video: far at the top, near at the foot, with how near the lens can go. It leaves by itself a few seconds
// after the tap, unless a finger has moved it: the focus is then by hand, and stays, until Auto under it is tapped.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import SwiftUI

public struct FocusSlider: View {
    /// Where the lens is: 0 the nearest it focuses, 1 the farthest.
    public let lens: Float
    /// Set by a finger, and held.
    public let byHand: Bool
    /// The nearest the lens focuses, in centimetres, where iOS says it.
    public let nearest: Int?
    /// The tap it came for: another begins its few seconds again.
    public let tap: Int
    public let set: (Float) -> Void
    public let auto: () -> Void
    public let gone: () -> Void

    @State private var start: Float?
    @State private var moves = 0

    public init(lens: Float, byHand: Bool, nearest: Int?, tap: Int, set: @escaping (Float) -> Void, auto: @escaping () -> Void, gone: @escaping () -> Void) {
        (self.lens, self.byHand, self.nearest, self.tap, self.set, self.auto, self.gone) = (lens, byHand, nearest, tap, set, auto, gone)
    }

    private static let length: CGFloat = 200, knob: CGFloat = 26

    public var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "mountain.2.fill").font(.system(size: 13)).foregroundStyle(Color.fg2).accessibilityHidden(true)
            ZStack(alignment: .top) {
                Capsule().fill(Color.fg.opacity(0.35)).frame(width: 4, height: Self.length)
                Circle().fill(byHand ? Color.pick : Color.fg).frame(width: Self.knob, height: Self.knob)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(y: CGFloat(1 - min(max(lens, 0), 1)) * (Self.length - Self.knob))
            }
            .frame(width: 44, height: Self.length)
            .contentShape(Rectangle())
            // The knob goes as far as the finger does, from wherever it comes down: it does not jump under it.
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                let from = start ?? lens
                start = from
                moves += 1
                set(min(max(from - Float(g.translation.height / (Self.length - Self.knob)), 0), 1))
            }.onEnded { _ in start = nil })
            VStack(spacing: 1) {
                Image(systemName: "camera.macro").font(.system(size: 13))
                if let nearest { Text("\(nearest) cm").font(.caption2.monospacedDigit()) }
            }
            .foregroundStyle(Color.fg2)
            .accessibilityHidden(true)
            if byHand {
                Button("Auto", action: auto).chip()
                    .accessibilityLabel("Focus by itself again")
                    .identified("focus.auto")
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 4)
        .background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .overlay {
            // One slider for VoiceOver and for the tests.
            Color.clear.allowsHitTesting(false).accessibilityElement()
                .accessibilityLabel("Focus distance")
                .accessibilityValue("\(Int((lens * 100).rounded())) %, \(byHand ? "by hand" : "auto")")
                .accessibilityAdjustableAction { set(min(max(lens + ($0 == .increment ? 0.05 : -0.05), 0), 1)) }
                .identified("focus.slider")
        }
        .task(id: "\(tap) \(moves) \(byHand)") {
            guard !byHand else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { gone() }
        }
    }
}
#endif
#endif
