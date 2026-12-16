// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Grain: the exposure each spot got, made to flicker as a negative's grains make it, before the tone map takes it.
// Tonalité's own (tonality-editor, shaders/develop/grain.wgsl; DESIGN.md §7, "Grain"), translated; Shaders/Develop.metal
// does the same per pixel. Two octaves of value noise placed on the whole frame — clumps at the grain's size, and grains
// at half of it — from an integer hash, so every rendering of the frame (the screen, the loupe, the export) draws the
// same grain. Where an octave is finer than a pixel its lattice is the pixels themselves, and its strength falls with
// the grain's size over the pixel's (Selwyn's law: granularity times the square root of the area seen is constant).
//
// The hash is pcg2d, from M. Jarzynski, M. Olano, "Hash Functions for GPU Rendering", Journal of Computer Graphics
// Techniques 9(3), 2020.

import Foundation

/// Where a pixel is in the whole frame, for what is laid over the frame (grain): its column and row, and the frame's
/// long edge, in this rendering's pixels.
public struct FramePlace: Sendable, Hashable {
    public var x: Int32
    public var y: Int32
    public var longEdge: Double

    public init(x: Int32, y: Int32, longEdge: Double) {
        self.x = x
        self.y = y
        self.longEdge = longEdge
    }

    /// No frame: nothing is laid over it (a grain 0 pixels across has no strength).
    public static let none = FramePlace(x: 0, y: 0, longEdge: 0)
}

public enum GrainNoise {
    static func hash(_ v: SIMD2<UInt32>) -> SIMD2<UInt32> {
        var h = v &* 1664525 &+ 1013904223
        h.x &+= h.y &* 1664525
        h.y &+= h.x &* 1664525
        h ^= h &>> 16
        h.x &+= h.y &* 1664525
        h.y &+= h.x &* 1664525
        h ^= h &>> 16
        return h
    }

    /// A lattice point's value: four 16-bit uniforms summed (Irwin–Hall), close to Gaussian, mean 0, variance 1.
    static func node(_ i: SIMD2<Int32>, _ octave: UInt32) -> Double {
        let h = hash(SIMD2(UInt32(bitPattern: i.x), UInt32(bitPattern: i.y)) &+ SIMD2(octave &* 0x9e37_79b9, 0))
        let sum = Double(h.x & 0xffff) + Double(h.x >> 16) + Double(h.y & 0xffff) + Double(h.y >> 16)
        return (sum * (1 / 65535) - 2) * 1.7320508076
    }

    /// Value noise with lattice points `spacing` pixels apart, the first on pixel 0's centre, so at a spacing of 1 each
    /// pixel is a lattice point. Divided by the interpolation's own spread, which is variance 1 everywhere: no pattern
    /// of stronger and weaker grain along the lattice.
    static func octave(_ p: SIMD2<Int32>, _ spacing: Double, _ octave: UInt32) -> Double {
        let q = SIMD2(Double(p.x), Double(p.y)) * (1 / spacing)
        let fl = q.rounded(.down)
        let i = SIMD2(Int32(fl.x), Int32(fl.y))
        let f = q - fl
        let s = f * f * (3 - 2 * f)
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let v = lerp(
            lerp(node(i, octave), node(i &+ SIMD2(1, 0), octave), s.x),
            lerp(node(i &+ SIMD2(0, 1), octave), node(i &+ SIMD2(1, 1), octave), s.x),
            s.y)
        let w = ((1 - s.x) * (1 - s.x) + s.x * s.x) * ((1 - s.y) * (1 - s.y) + s.y * s.y)
        return v / w.squareRoot()
    }

    /// The grain at pixel `p` of the frame, for a grain `size` pixels across at this rendering: variance 1 where both
    /// octaves are larger than a pixel, less where pixels average them. `layer` 0 is black and white's and the neutral
    /// rendering's one grain.
    public static func noise(_ p: SIMD2<Int32>, size: Double, layer: UInt32 = 0) -> Double {
        let half = 0.5 * size
        let clumps = octave(p, max(size, 1), 2 * layer) * min(size, 1)
        let grains = octave(p, max(half, 1), 2 * layer + 1) * min(half, 1)
        return (clumps + 0.5 * grains) * 0.8944271910 // 1 / √(1 + 0.5²)
    }

    /// `c` with its exposure moved by `n` grains of `stops` standard deviation, keeping hue (Tonalité's `grain_apply`).
    /// A negative's grain grows with its density, so a RAW's is strongest toward the white point and least at the
    /// black point (`black`, `white`: stops from grey; the tone curve then flattens both ends); a staining developer's
    /// stain hides `stain` of it at the white point, less below. A developed file is already a print, so its grain is
    /// shaped to fade at black and white. The mean exposure is kept: exp2 of a Gaussian would otherwise brighten by
    /// σ² ln 2 / 2.
    static func apply(
        _ c: RGB, _ n: Double, stops: Double, stain: Double, black: Double, white: Double, developed: Bool
    ) -> RGB {
        let y = max(dot(c, luma2020), 0)
        let sigma: Double
        if developed {
            let e = Tone.encode(y)
            sigma = stops * 4 * e * (1 - e)
        } else {
            let t = clamp((log2(max(y, 1e-10) / 0.18) - black) / (white - black), 0, 1)
            sigma = stops * ((0.2 + t) / 1.2).squareRoot() * (1 - stain * t)
        }
        return c * exp2(sigma * n - 0.5 * sigma * sigma * 0.6931471806)
    }

    /// Colour film's grain (`Grain.layered`; Tonalité's `grain_apply_layers`): each channel is its own emulsion, so
    /// each flickers by its own noise `n` (layers 1–3 of `noise`), by as much as its own density gives it: `apply`'s
    /// rule for a RAW, on each layer's exposure rather than on the luminance. Each channel keeps its mean.
    static func applyLayers(_ c: RGB, _ n: RGB, stops: Double, stain: Double, black: Double, white: Double) -> RGB {
        func one(_ v: Double, _ n: Double) -> Double {
            let t = clamp((log2(max(v, 1e-10) / 0.18) - black) / (white - black), 0, 1)
            let sigma = stops * ((0.2 + t) / 1.2).squareRoot() * (1 - stain * t)
            return v * exp2(sigma * n - 0.5 * sigma * sigma * 0.6931471806)
        }
        return RGB(one(c.x, n.x), one(c.y, n.y), one(c.z, n.z))
    }
}
