// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité's histogram (tonality-editor, web/src/lib/ui/Histogram.svelte), compact over the photo: red, green and
// blue added together on a square-root scale, see-through as the buttons beside it are. Its corners show and toggle
// clipping: at black (left, blue) and at the screen's white (right, red).

import Render
import SwiftUI

struct HistogramView: View {
    let data: HistogramData?
    @Binding var clipHigh: Bool
    @Binding var clipLow: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                guard let data else { return }
                var peak: UInt32 = 1
                for ch in [data.red, data.green, data.blue] { for i in 1..<255 { peak = max(peak, ch[i]) } }
                let scale = { (v: UInt32) in min(size.height, (Double(v) / Double(peak)).squareRoot() * size.height * 0.95) }
                context.blendMode = .plusLighter
                let channels: [([UInt32], Color)] = [
                    (data.red, Color(red: 1, green: 0.31, blue: 0.31).opacity(0.55)),
                    (data.green, Color(red: 0.31, green: 0.86, blue: 0.31).opacity(0.55)),
                    (data.blue, Color(red: 0.35, green: 0.47, blue: 1).opacity(0.6)),
                ]
                for (bins, colour) in channels {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    for i in 0..<256 {
                        path.addLine(to: CGPoint(x: Double(i) / 255 * size.width, y: size.height - scale(bins[i])))
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                    context.fill(path, with: .color(colour))
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Histogram")
            .accessibilityValue(summary)
            .identified("histogram")
            HStack {
                corner(low: true)
                Spacer()
                corner(low: false)
            }
        }
        .frame(width: 112, height: 56)
        .background(.ultraThinMaterial.opacity(0.7), in: .rect(cornerRadius: Metrics.controlRadius))
        .background(Color.ground.opacity(0.4), in: .rect(cornerRadius: Metrics.controlRadius))
        .clipShape(.rect(cornerRadius: Metrics.controlRadius))
        .environment(\.colorScheme, .dark)
    }

    /// What the histogram says, in words: where the pixels are (the brightness half of them are under, and the shares
    /// at black and at white), or that none are counted yet.
    private var summary: String {
        guard let data, data.total > 0 else { return "Nothing counted yet" }
        let share = { (n: UInt32) in Int((Double(n) / Double(data.total) * 100).rounded()) }
        let counted = data.luma.reduce(0) { $0 + UInt64($1) }
        var below: UInt64 = 0
        var median = data.luma.count - 1
        for (i, n) in data.luma.enumerated() {
            below += UInt64(n)
            if below * 2 >= counted { median = i; break }
        }
        let middle = Int((Double(median) / Double(max(data.luma.count - 1, 1)) * 100).rounded())
        return "Half below \(middle) %, \(share(data.atBlack)) % at black, \(share(data.atWhite)) % at white"
    }

    /// A small triangle: lit when some pixels are clipped, coloured when their marking is on.
    private func corner(low: Bool) -> some View {
        let on = low ? clipLow : clipHigh
        let count = (low ? data?.atBlack : data?.atWhite) ?? 0
        let share = data.map { $0.total > 0 ? Double(count) / Double($0.total) * 100 : 0 } ?? 0
        let colour: Color = on ? (low ? Color(red: 0, green: 0, blue: 1) : Color(red: 1, green: 0, blue: 0))
            : count > 0 ? Color.fg2 : Color.raised
        return Button {
            if low { clipLow.toggle() } else { clipHigh.toggle() }
        } label: {
            Path { p in
                // The corner's own triangle: top-left for black, top-right for white.
                p.move(to: .zero)
                p.addLine(to: CGPoint(x: 10, y: 0))
                p.addLine(to: CGPoint(x: low ? 0 : 10, y: 10))
                p.closeSubpath()
            }
            .fill(colour)
            .frame(width: 10, height: 10)
            .padding(4)
            .frame(width: 32, height: 32, alignment: low ? .topLeading : .topTrailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(low ? "Show shadow clipping" : "Show highlight clipping")
        .accessibilityValue(String(format: "%.1f %% of pixels", share))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
