// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop step, process 1: the reference. Shaders/Develop.metal does exactly this, per pixel, and the Mac's
// evidence holds the two together (docs/CI.md).
//
// Linear Rec. 2020, scene-referred in; linear Rec. 2020, display-referred out (0 to the display's headroom):
//   1. white balance: a 3×3 matrix (ChromaticAdaptation.rebalance);
//   2. exposure: a gain of 2^stops;
//   3. tone, on luminance only so colours keep their ratios: in stops from mid-grey (t), highlights and shadows add
//      up to ±2 stops, weighted towards the bright (t from 0 to +4) and dark (t from −6 to 0) ends, then contrast
//      scales t by 2^contrast;
//   4. saturation: away from or towards the pixel's own luminance;
//   5. the display map: luminance x → a·x / (1 + b·x), which keeps mid-grey and approaches the headroom
//      (a placeholder tone curve until the owner chooses one by eye), then each channel limited to 0…headroom.

import ColorScience
import Foundation

/// Rec. 2020's luminance weights (ITU-R BT.2020).
public let rec2020Luma = SIMD3<Double>(0.2627, 0.6780, 0.0593)

/// Mid-grey: 18 % reflectance.
public let midGrey = 0.18

/// Everything the develop step needs, worked out once per recipe (not per pixel).
public struct DevelopParameters: Sendable, Hashable {
    public var whiteBalance: Matrix3
    public var gain: Double
    public var contrastSlope: Double
    public var highlights: Double
    public var shadows: Double
    public var saturation: Double
    public var headroom: Double
    public var mapA: Double
    public var mapB: Double

    /// - Parameters:
    ///   - asShot: the white the decoder made neutral (CIRAWFilter's neutral chromaticity; D65 for other files).
    ///   - headroom: the brightest the output may be, relative to SDR white: 1 for SDR, more on an HDR screen.
    public init(_ recipe: EditRecipe, asShot: Chromaticity, headroom: Double) {
        let target = recipe.whiteBalance?.chromaticity ?? asShot
        whiteBalance = ChromaticAdaptation.rebalance(in: .rec2020, asShot: asShot, target: target)
        gain = exp2(clamp(recipe.exposure, -5, 5))
        contrastSlope = exp2(clamp(recipe.contrast, -1, 1))
        highlights = clamp(recipe.highlights, -1, 1)
        shadows = clamp(recipe.shadows, -1, 1)
        saturation = 1 + clamp(recipe.saturation, -1, 1)
        self.headroom = max(1, headroom)
        // a·x / (1 + b·x) with f(midGrey) = midGrey and f(∞) = headroom.
        mapB = 1 / (self.headroom - midGrey)
        mapA = self.headroom * mapB
    }
}

public enum Develop {
    /// One pixel, in double precision.
    public static func apply(_ input: SIMD3<Double>, _ p: DevelopParameters) -> SIMD3<Double> {
        var rgb = p.whiteBalance * input * p.gain

        let y = dot(rec2020Luma, rgb)
        if y > 1e-6 {
            let t = log2(y / midGrey)
            let shaped = t + 2 * p.highlights * smoothstep(0, 4, t) + 2 * p.shadows * (1 - smoothstep(-6, 0, t))
            rgb *= midGrey * exp2(p.contrastSlope * shaped) / y
        }

        let y2 = dot(rec2020Luma, rgb)
        rgb = SIMD3(repeating: y2) + p.saturation * (rgb - SIMD3(repeating: y2))

        let y3 = dot(rec2020Luma, rgb)
        if y3 > 1e-6 {
            rgb *= (p.mapA * y3 / (1 + p.mapB * y3)) / y3
        }
        return SIMD3(clamp(rgb.x, 0, p.headroom), clamp(rgb.y, 0, p.headroom), clamp(rgb.z, 0, p.headroom))
    }

    /// The tone step's curve alone, in stops from mid-grey: what the luminance of a pixel `t` stops from mid-grey
    /// becomes (before the display map). For tests and, later, a curve display.
    public static func toneStops(_ t: Double, _ p: DevelopParameters) -> Double {
        p.contrastSlope * (t + 2 * p.highlights * smoothstep(0, 4, t) + 2 * p.shadows * (1 - smoothstep(-6, 0, t)))
    }
}

@inline(__always) func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }

@inline(__always) func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }

/// Metal's smoothstep: 0 below `e0`, 1 above `e1`, a cubic between. `e0 < e1`, as Metal requires.
@inline(__always) public func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = clamp((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}
