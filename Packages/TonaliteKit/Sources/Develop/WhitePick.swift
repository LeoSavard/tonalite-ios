// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The white balance eyedropper (the owner, 2026-12-26), as the web's: tonality-editor, web/src/lib/editor/
// editor.svelte.ts, `pickWhite`, and web/src/lib/gpu/develop.ts, `sampleSource`. A tap on something grey or white: the
// photo as decoded is averaged over a small square there, what the sensor clipped left out, and the temperature and tint
// are the ones that make that colour grey, by the model that renders them (`DevelopParameters.white`).

import ColorScience
import Foundation

public enum WhitePick {
    public enum Outcome: Equatable, Sendable {
        case white(WhiteBalance)
        /// Every pixel there is at the sensor's top: its colour says nothing.
        case clipped
        /// No light there, or a channel with none.
        case dark
    }

    /// The square read around `p` (0…1 across and down the photo as decoded, `width` × `height` pixels): about 9 points of
    /// the screen across at any zoom, at least 3 × 3 pixels, to average the noise, and at most 33 × 33, so that a thin grey
    /// line still counts. `pixelsPerPoint`: how many of the photo's pixels a point of the screen covers.
    public static func patch(at p: SIMD2<Double>, width: Int, height: Int, pixelsPerPoint: Double) -> (x: Range<Int>, y: Range<Int>) {
        let radius = Int(min(max((4 * pixelsPerPoint).rounded(), 1), 16))
        func side(_ v: Double, _ n: Int) -> Range<Int> {
            let c = Int((min(max(v, 0), 1) * Double(n - 1)).rounded())
            return max(c - radius, 0)..<min(c + radius + 1, n)
        }
        return (side(p.x, width), side(p.y, height))
    }

    /// Whether a pixel of a developed file (linear Rec. 2020) is at its top: a channel of it at white. A RAW's clipped
    /// pixels are known from its decode instead.
    public static func isAtWhite(_ c: SIMD3<Double>) -> Bool { (DisplayMatrices.rec2020ToSRGB * c).max() >= 0.99 }

    /// The white balance `pixels` give: the working image's (linear Rec. 2020), the clipped ones already left out. On a
    /// film negative the neutral is what the develop makes of them: inverted. `asShot` and `camera` as `DevelopParameters`
    /// takes them (`balance`), so the colour comes out grey in the picture. In the sliders' range, whole kelvins and tints.
    public static func outcome(
        _ pixels: [SIMD3<Double>], negative: Negative?, asShot: Chromaticity, camera: CameraColor?
    ) -> Outcome {
        guard !pixels.isEmpty else { return .clipped }
        let mean = pixels.reduce(SIMD3(repeating: 0), +) / Double(pixels.count)
        guard mean.min() > 0, mean.max().isFinite else { return .dark }
        let neutral = negative?.invert(mean) ?? mean
        guard neutral.min() > 0 else { return .dark }
        let w = WhiteBalance(DevelopParameters.white(neutralising: neutral, asShot: asShot, camera: camera))
        guard w.temperature.isFinite, w.tint.isFinite else { return .dark }
        return .white(WhiteBalance(temperature: min(max(w.temperature.rounded(), 2000), 12000), tint: min(max(w.tint.rounded(), -150), 150)))
    }
}
