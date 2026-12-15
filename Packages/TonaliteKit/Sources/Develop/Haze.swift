// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Dehaze without depth (tonality-editor, DESIGN.md §7, "Dehaze"): the dark channel prior (He, Sun and Tang, "Single
// image haze removal using dark channel prior", CVPR 2009 / TPAMI 2011) on the scene's light. Koschmieder's model
// holds in linear light — a hazy pixel is I = J·t + A·(1 − t), the scene's own colour J attenuated by the
// transmission t and the airlight A added — which is where Tonalité has the picture before any tone curve. Ported
// from Tonalité's own (the owner's Apache-2.0 work: crates/engine/src/haze.rs, shaders/client/haze_*.wgsl and
// shaders/develop/haze.wgsl). In double precision; Shaders/Haze.metal and Develop.metal do the same on the GPU, and
// the Mac's evidence holds the two together (docs/CI.md).
//
// The map, on the local-contrast map's grid (the frame averaged down, `LocalMap.scale`):
//  1. the dark channel: each texel's smallest white-balanced channel, its minimum over a patch;
//  2. the airlight: the colour where that is greatest (ties go to the brighter);
//  3. the normalised dark channel (each channel over the airlight's) and its patch minimum: t = 1 − ω·that;
//  4. the guided filter's coefficients for t against the picture's log luminance, which develop applies at each
//     pixel against its own, so the transmission's edges are at full resolution.
// Applied (`apply`): the amount is a change of the air's extinction — t raised to a power e (t = e^(−βd), so t^e is
// e times the optical depth); e = 1 leaves the picture, +100 takes e to 0 (the haze removed), −100 to 2 (twice the
// haze). Rewritten with no division by t: I' = A + (I − A)·t^(e − 1).

import ColorScience
import Foundation

public struct HazeMap: Sendable, Equatable {
    /// The dark channel's patch, as a share of the long edge (He et al.'s 15 px on pictures about 600 across).
    public static let patchShare = 0.012
    /// The guided refinement's radius as a share of the long edge, and its ε in log₂ units squared.
    public static let refineShare = 0.04
    public static let refineEps = 0.01
    /// How much of the haze the coarse transmission accounts for (He et al.'s ω).
    public static let omega = 0.95
    /// The smallest transmission the inversion trusts (He et al.'s t₀): below it, noise would be amplified past use.
    public static let leastTransmission = 0.1

    public let width: Int
    public let height: Int
    /// The transmission's smoothed linear model t = a·I + b at each texel, I the pixel's log luminance.
    public let a: [Double]
    public let b: [Double]
    /// The airlight, white-balanced, before exposure.
    public let air: RGB

    /// The patch minimum's radius in texels, for a frame `width` × `height`.
    public static func patch(width: Int, height: Int) -> Int {
        let texels = Double(max(width, height)) / Double(LocalMap.scale(width: width, height: height))
        return max(1, Int((patchShare * texels).rounded()))
    }

    /// The map of a frame of linear RGB pixels (as decoded), `width` × `height`, row by row, three values each,
    /// developed with `whiteBalance`: the dark channel compares white-balanced channels.
    public init(rgb: [Float], width: Int, height: Int, whiteBalance: Matrix3) {
        let k = LocalMap.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        self.width = w
        self.height = h
        // The frame averaged down: its colour, white-balanced, and its guide.
        var colour = [RGB](repeating: .zero, count: w * h)
        var guide = [Double](repeating: 0, count: w * h)
        for ty in 0..<h {
            for tx in 0..<w {
                var sum = RGB.zero
                var n = 0.0
                for y in (ty * k)..<min((ty + 1) * k, height) {
                    for x in (tx * k)..<min((tx + 1) * k, width) {
                        let i = 3 * (y * width + x)
                        sum += RGB(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
                        n += 1
                    }
                }
                let mean = sum / max(n, 1)
                colour[ty * w + tx] = pointwiseMax(whiteBalance * mean, .zero)
                guide[ty * w + tx] = LocalMap.guide(mean)
            }
        }
        let r = Self.patch(width: width, height: height)
        func dark(_ air: RGB) -> [Double] {
            let a = pointwiseMax(air, RGB(repeating: 1e-6))
            return Self.patchMinimum(colour.map { let n = $0 / a; return min(n.x, min(n.y, n.z)) }, w, h, r)
        }
        // The airlight: where the plain dark channel is greatest, the brighter of ties.
        let plain = dark(RGB(repeating: 1))
        var best = (dark: -1.0, lum: -1.0, colour: RGB(repeating: 1))
        for i in 0..<(w * h) {
            let lum = dot(colour[i], LocalMap.guideLuma)
            if plain[i] > best.dark || (plain[i] == best.dark && lum > best.lum) { best = (plain[i], lum, colour[i]) }
        }
        air = pointwiseMax(best.colour, RGB(repeating: 1e-6))
        // The coarse transmission from the normalised dark channel, refined against the picture.
        let coarse = dark(air).map { clamp(1 - Self.omega * $0, 0, 1) }
        let refined = LocalMap.guided(
            guide: guide, input: coarse, w, h, LocalMap.radius(width: width, height: height, share: Self.refineShare),
            Self.refineEps)
        a = refined.a
        b = refined.b
    }

    /// The minimum over a square patch of radius `r`, across then down, the window clamped at the edges
    /// (shaders/client/haze_min.wgsl).
    static func patchMinimum(_ v: [Double], _ w: Int, _ h: Int, _ r: Int) -> [Double] {
        func pass(_ v: [Double], across: Bool) -> [Double] {
            var out = v
            for y in 0..<h {
                for x in 0..<w {
                    var m = Double.infinity
                    for k in -r...r {
                        let px = across ? min(max(x + k, 0), w - 1) : x
                        let py = across ? y : min(max(y + k, 0), h - 1)
                        m = min(m, v[py * w + px])
                    }
                    out[y * w + x] = m
                }
            }
            return out
        }
        return pass(pass(v, across: true), across: false)
    }

    /// The transmission's model at a point of the map, `f` in texels (0 the first texel's centre), bilinear, clamped
    /// at the edges.
    public func model(at f: SIMD2<Double>) -> SIMD2<Double> {
        let m = LocalMap.bilinear([a, b], width: width, height: height, at: f)
        return SIMD2(m[0], m[1])
    }

    /// The pixel's own bound on its transmission (Meng, Wang, Duan, Xiang and Pan, "Efficient image dehazing with
    /// boundary constraint and contextual regularization", ICCV 2013): the scene's radiance can't be negative, so
    /// I ≥ A·(1 − t) in every channel and t ≥ 1 − min(I / A). It never exceeds the true transmission, so it only
    /// corrects a map that came out too low, as the guided map does on fine dark detail against a bright sky.
    static func bound(_ c: RGB, air: RGB) -> Double {
        let n = c / pointwiseMax(air, RGB(repeating: 1e-6))
        return 1 - min(n.x, min(n.y, n.z))
    }

    /// Dehaze on a pixel (`haze_apply`): `c` the pixel on the scene's light, `air` the airlight at the pixel's
    /// exposure, `t` its transmission (`model` at the pixel's log luminance, clamped to 0…1), `amount` −1…1.
    public static func apply(_ c: RGB, air: RGB, t: Double, amount: Double) -> RGB {
        let e = 1 - amount
        let gain = pow(max(max(t, bound(c, air: air)), leastTransmission), e - 1)
        return pointwiseMax(air + (c - air) * gain, .zero)
    }

    /// The transmission at a pixel from its model and the pixel as decoded.
    public static func transmission(_ source: RGB, model: SIMD2<Double>) -> Double {
        clamp(model.x * LocalMap.guide(source) + model.y, 0, 1)
    }
}
