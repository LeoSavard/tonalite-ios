// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The exposure's compensation by a finger, in photo and in video (the owner, 2026-12-31: "There also needs to be a quick way to
// set exposure compensation without using the Camera Control interface"): at the edge of the picture opposite the focus slider
// (FocusSlider.swift), and like it: it comes with a tap on the picture, or for its own glyph in photo, and leaves by itself a
// few seconds after the last touch. Brighter up, darker down, by thirds of a stop, a tick felt at each; 0 gives the exposure back
// to the camera.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import SwiftUI

public struct ExposureSlider: View {
    /// Stops from what the camera would choose.
    public let bias: Float
    /// What the camera takes.
    public let range: ClosedRange<Float>
    /// What it came for: another begins its few seconds again.
    public let tap: Int
    /// A tick is felt at each third; not while a take records, whose sound would have it.
    public let ticks: Bool
    public let set: (Float) -> Void
    public let gone: () -> Void

    @State private var start: Float?
    @State private var moves = 0
    @Environment(\.verticalSizeClass) private var height

    public init(bias: Float, range: ClosedRange<Float> = -3...3, tap: Int, ticks: Bool = true, set: @escaping (Float) -> Void, gone: @escaping () -> Void) {
        (self.bias, self.tap, self.ticks, self.set, self.gone) = (bias, tap, ticks, set, gone)
        // Three stops each way: further is another exposure, not a compensation.
        self.range = max(range.lowerBound, -3)...min(range.upperBound, 3)
    }

    private var length: CGFloat { height == .compact ? 150 : 200 }
    private static let knob: CGFloat = 26
    private var share: CGFloat { CGFloat((min(max(bias, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)) }
    private var isSet: Bool { abs(bias) > 0.01 }

    /// "+0.7", "0", as the video camera's tile has it.
    public static func words(_ bias: Float) -> String { abs(bias) < 0.05 ? "0" : String(format: "%+.1f", bias) }

    private func move(to v: Float) {
        moves += 1
        let third = (min(max(v, range.lowerBound), range.upperBound) * 3).rounded() / 3
        if abs(third - bias) > 0.01 { set(third) }
    }

    public var body: some View {
        VStack(spacing: 6) {
            Button(Self.words(bias)) { move(to: 0) }
                .chip(pressed: isSet)
                .monospacedDigit()
                .accessibilityLabel("Exposure " + Self.words(bias) + " stops")
                .accessibilityHint("Back to the camera's own")
                .identified("exposure.zero")
            Image(systemName: "sun.max.fill").font(.system(size: 13)).foregroundStyle(Color.fg2).accessibilityHidden(true)
            ZStack(alignment: .top) {
                Capsule().fill(Color.fg.opacity(0.35)).frame(width: 4, height: length)
                // Where the camera's own is.
                Capsule().fill(Color.fg.opacity(0.7)).frame(width: 14, height: 2)
                    .offset(y: Self.knob / 2 - 1 + (1 - CGFloat(-range.lowerBound / (range.upperBound - range.lowerBound))) * (length - Self.knob))
                Circle().fill(isSet ? Color.pick : Color.fg).frame(width: Self.knob, height: Self.knob)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(y: (1 - share) * (length - Self.knob))
            }
            .frame(width: 44, height: length)
            .contentShape(Rectangle())
            // The knob goes as far as the finger does, from wherever it comes down: it does not jump under it.
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                let from = start ?? bias
                start = from
                move(to: from - Float(g.translation.height / (length - Self.knob)) * (range.upperBound - range.lowerBound))
            }.onEnded { _ in start = nil })
            .overlay {
                Color.clear.allowsHitTesting(false).accessibilityElement()
                    .accessibilityLabel("Exposure compensation")
                    .accessibilityValue(Self.words(bias) + " stops")
                    .accessibilityAdjustableAction { move(to: bias + ($0 == .increment ? 1 : -1) / 3) }
                    .identified("exposure.slider")
            }
            Image(systemName: "sun.min").font(.system(size: 13)).foregroundStyle(Color.fg2).accessibilityHidden(true)
        }
        .padding(.vertical, 8).padding(.horizontal, 4)
        .background(Color.ground.opacity(0.55), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .sensoryFeedback(.selection, trigger: ticks ? bias : 0)
        .task(id: "\(tap) \(moves)") {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { gone() }
        }
    }
}
#endif
#endif
