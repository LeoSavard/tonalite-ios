// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's histogram or waveform over its picture, to set the exposure by hand (the owner, 2026-12-24). Read from the
// sensor, not from the picture (Still's SensorScope): the right end, or the top, is where the sensor clips, a line a stop
// under it each, middle grey in green. Shown only once chosen, and gone with the camera.

import Still
import SwiftUI

enum ScopeTool: String, CaseIterable, Identifiable {
    case histogram, waveform
    var id: String { rawValue }
    var label: String { self == .histogram ? "Histogram" : "Waveform" }
}

struct ScopePanel: View {
    let tool: ScopeTool
    let scope: SensorScope?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in draw(context, size) }
                .frame(width: 168, height: 84)
            HStack(spacing: 4) {
                Text(tool.label)
                Spacer(minLength: 0)
                Text(clipping).foregroundStyle((scope?.clipped ?? 0) > 0.0005 ? Color.danger : Color.fg2)
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(Color.fg2)
            .frame(width: 168)
        }
        .padding(8)
        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tool.label)
        .accessibilityValue(clipping)
        .accessibilityIdentifier("photo.scope")
    }

    private var clipping: String {
        guard let scope else { return "waiting" }
        return scope.clipped < 0.00005 ? "none clipped" : String(format: "%.2f %% clipped", scope.clipped * 100)
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        let upright = tool == .waveform
        // A stop each, from the clip.
        for k in 0...Int(SensorScope.stops) {
            let at = 1 - Double(k) / SensorScope.stops
            line(context, size, at, upright, k == 0 ? Color.danger.opacity(0.7) : Color.white.opacity(0.12))
        }
        guard let scope else { return }
        if tool == .histogram {
            var plus = context
            plus.blendMode = .plusLighter
            let most = Double([scope.red, scope.green, scope.blue].map { $0.dropFirst().dropLast().max() ?? 1 }.max() ?? 1)
            for (bins, colour) in [(scope.red, Color(red: 1, green: 0.31, blue: 0.31)), (scope.green, Color(red: 0.31, green: 0.86, blue: 0.31)),
                                   (scope.blue, Color(red: 0.35, green: 0.47, blue: 1))] {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (i, n) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: (Double(i) + 0.5) / Double(bins.count) * size.width,
                                             y: size.height * (1 - min(1, (Double(n) / max(most, 1)).squareRoot() * 0.95))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                plus.fill(path, with: .color(colour.opacity(0.6)))
            }
        } else if let image = Self.picture(scope) {
            context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
        }
        line(context, size, scope.grey, upright, Color(red: 0.3, green: 0.85, blue: 0.4))
    }

    /// A line across the scale at `at`, 0 the darkest: standing in the histogram, lying in the waveform.
    private func line(_ context: GraphicsContext, _ size: CGSize, _ at: Double, _ lying: Bool, _ colour: Color) {
        var p = Path()
        if lying {
            p.move(to: CGPoint(x: 0, y: size.height * (1 - at)))
            p.addLine(to: CGPoint(x: size.width, y: size.height * (1 - at)))
        } else {
            p.move(to: CGPoint(x: size.width * at, y: 0))
            p.addLine(to: CGPoint(x: size.width * at, y: size.height))
        }
        context.stroke(p, with: .color(colour), lineWidth: 1)
    }

    /// The waveform as a picture, the clip at its top.
    private static func picture(_ s: SensorScope) -> CGImage? {
        let (w, h) = (SensorScope.columns, SensorScope.levels)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let n = Double(s.wave[(h - 1 - y) * w + x])
                guard n > 0 else { continue }
                let v = UInt8(min(255, 70 + n.squareRoot() * 45)), at = (y * w + x) * 4
                (px[at], px[at + 1], px[at + 2], px[at + 3]) = (v, v, v, v)
            }
        }
        guard let data = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}
