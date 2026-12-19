// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Retouch (tonality-editor, DESIGN.md §15 "Retouch"; crates/color/src/params.rs `Spot`, crates/engine/src/retouch.rs,
// shaders/client/retouch.wgsl, web/src/lib/editor/retouch.ts, the owner's Apache-2.0 work), as the reference in
// plain Swift; Shaders/Retouch.metal and Render/RetouchKernel.swift do the same on the GPU.
//
// Heal, clone and red-eye spots on the photo's linear light, first of all the passes, in order: a spot can take
// from what an earlier one healed. Heal is gradient-domain cloning (Pérez, Gangnet and Blake, "Poisson image
// editing", SIGGRAPH 2003): the source's gradients kept, the target's surroundings met at the edge; on a disc the
// correction is the Poisson integral of the edge's mismatch, exact in one pass. The mismatch is taken in log light,
// so a source lit differently is corrected by a ratio, as light differs.

import Foundation

/// What a spot does (Tonalité's `SpotKind`).
public enum SpotKind: String, Codable, Sendable, CaseIterable {
    /// The source's texture, its light matched to the target's surroundings.
    case heal
    /// The source as it is.
    case clone
    /// A red pupil's red taken down to its green and blue.
    case redEye

    public var label: String {
        switch self {
        case .heal: "Heal"
        case .clone: "Clone"
        case .redEye: "Red eye"
        }
    }
}

/// One retouch spot (Tonalité's `Spot`). Positions are in the photo as shown upright, before lens correction, as
/// fractions of its width and height; the radius is a share of the long edge.
public struct Spot: Codable, Sendable, Hashable {
    public var kind: SpotKind = .heal
    /// The place retouched.
    public var at: [Double] = [0.5, 0.5]
    /// Where heal and clone take from (red eye ignores it).
    public var from: [Double] = [0.6, 0.5]
    public var radius: Double = 0.02
    /// 0…100: how much of the radius the edge fades over.
    public var feather: Double = 0
    /// 0…100.
    public var opacity: Double = 100

    public init(kind: SpotKind = .heal, at: [Double] = [0.5, 0.5], from: [Double] = [0.6, 0.5], radius: Double = 0.02, feather: Double = 0, opacity: Double = 100) {
        self.kind = kind
        self.at = at
        self.from = from
        self.radius = radius
        self.feather = feather
        self.opacity = opacity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(SpotKind.self, forKey: .kind) ?? .heal
        at = try c.decodeIfPresent([Double].self, forKey: .at) ?? [0.5, 0.5]
        from = try c.decodeIfPresent([Double].self, forKey: .from) ?? [0.6, 0.5]
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 0.02
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 100
        if at.count != 2 { at = [0.5, 0.5] }
        if from.count != 2 { from = [0.6, 0.5] }
    }

    /// The Size slider's scale: 0…100 from 0.2 % to 10 % of the long edge, evenly in ratio (the web's section).
    public static func sizeValue(_ radius: Double) -> Double { log(max(radius, 1e-9) / 0.002) / log(0.1 / 0.002) * 100 }
    public static func radius(sizeValue v: Double) -> Double { 0.002 * pow(0.1 / 0.002, v / 100) }
}

/// A spot in a texture's pixels (the engine's `PixelSpot`): positions from the texture's first pixel, the radius
/// in pixels, feather and opacity 0…1.
public struct PixelSpot: Sendable, Equatable {
    public var kind: SpotKind
    public var at: SIMD2<Double>
    public var from: SIMD2<Double>
    public var radius: Double
    public var feather: Double
    public var opacity: Double

    public init(kind: SpotKind, at: SIMD2<Double>, from: SIMD2<Double>, radius: Double, feather: Double, opacity: Double) {
        self.kind = kind
        self.at = at
        self.from = from
        self.radius = radius
        self.feather = feather
        self.opacity = opacity
    }

    /// `s` in a frame of `frame` pixels, for a texture whose first pixel sits at `offset` in that frame (zero for
    /// the whole frame; a loupe's tile sets it).
    public init(_ s: Spot, frame: SIMD2<Int>, offset: SIMD2<Double> = .zero) {
        let (w, h) = (Double(frame.x), Double(frame.y))
        kind = s.kind
        at = SIMD2(s.at[0] * w, s.at[1] * h) - offset
        from = SIMD2(s.from[0] * w, s.from[1] * h) - offset
        radius = max(s.radius, 0) * max(w, h)
        feather = min(max(s.feather, 0), 100) / 100
        opacity = min(max(s.opacity, 0), 100) / 100
    }

    /// How far from the centre the pass reads and writes: the disc, and heal's rim samples just outside it.
    public var reach: Double { radius * 1.12 + 2 }

    /// The box the spot covers in a `width` × `height` texture, `(x0, y0, x1, y1)` exclusive at the far end; nil
    /// when it falls outside.
    public func box(width: Int, height: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        func clampX(_ v: Double) -> Int { Int(min(max(v, 0), Double(width))) }
        func clampY(_ v: Double) -> Int { Int(min(max(v, 0), Double(height))) }
        let b = (x0: clampX((at.x - reach).rounded(.down)), y0: clampY((at.y - reach).rounded(.down)),
                 x1: clampX((at.x + reach).rounded(.up)), y1: clampY((at.y + reach).rounded(.up)))
        return b.x1 > b.x0 && b.y1 > b.y0 ? b : nil
    }
}

/// The retouch pass (client/retouch.wgsl) in plain Swift, and where a spot takes from (editor/retouch.ts).
public enum RetouchFilter {
    /// Edge samples around the disc for heal's membrane.
    public static let edgeSamples = 64

    /// A bilinear read at `p` (pixels; texel centres at .5), clamped to the edge: the GPU's linear sampler.
    static func sample(_ rgb: [Float], _ w: Int, _ h: Int, _ p: SIMD2<Double>) -> SIMD3<Double> {
        let q = SIMD2(min(max(p.x - 0.5, 0), Double(w - 1)), min(max(p.y - 0.5, 0), Double(h - 1)))
        let x0 = Int(q.x.rounded(.down)), y0 = Int(q.y.rounded(.down))
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let tx = q.x - Double(x0), ty = q.y - Double(y0)
        func at(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let i = 3 * (y * w + x)
            return SIMD3(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
        }
        let top = at(x0, y0) * (1 - tx) + at(x1, y0) * tx
        let bottom = at(x0, y1) * (1 - tx) + at(x1, y1) * tx
        return top * (1 - ty) + bottom * ty
    }

    static func logLight(_ c: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(log2(max(c.x, 1e-6)), log2(max(c.y, 1e-6)), log2(max(c.z, 1e-6)))
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// `rgb` (linear Float triples, `width` × `height`) with `spots` applied in order, each over its own box. `wb`
    /// multiplies the light for red eye's test (1 on the phone, whose decode is balanced already).
    public static func apply(rgb: [Float], width w: Int, height h: Int, spots: [PixelSpot], wb: SIMD3<Double> = SIMD3(repeating: 1)) -> [SIMD3<Double>] {
        var image = rgb
        for s in spots {
            guard let box = s.box(width: w, height: h) else { continue }
            let radius = max(s.radius, 0.5)
            let src = image
            // The light just outside the disc around `c` in direction `u`: three samples across the edge's first
            // tenth of a radius, so a single noisy pixel doesn't decide the membrane.
            func rim(_ c: SIMD2<Double>, _ u: SIMD2<Double>) -> SIMD3<Double> {
                (logLight(sample(src, w, h, c + u * radius * 1.02)) + logLight(sample(src, w, h, c + u * radius * 1.06))
                    + logLight(sample(src, w, h, c + u * radius * 1.10))) / 3
            }
            var mismatch: [SIMD3<Double>] = []
            if s.kind == .heal {
                mismatch = (0..<edgeSamples).map { k in
                    let phi = 2 * Double.pi * (Double(k) + 0.5) / Double(edgeSamples)
                    let u = SIMD2(cos(phi), sin(phi))
                    return rim(s.at, u) - rim(s.from, u)
                }
            }
            for y in box.y0..<box.y1 {
                for x in box.x0..<box.x1 {
                    let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                    let here = sample(src, w, h, p)
                    let d = p - s.at
                    let r = (d.x * d.x + d.y * d.y).squareRoot()
                    guard r < radius else { continue }
                    let edge = radius * min(max(1 - s.feather, 0), 1)
                    let weight = s.opacity * (1 - smoothstep(edge, radius + 1e-3, r))
                    var out = here
                    switch s.kind {
                    case .redEye:
                        let b = here * wb
                        let t = smoothstep(1.2, 1.8, b.x / max(max(b.y, b.z), 1e-6))
                        out = SIMD3(b.x + (0.5 * (b.y + b.z) - b.x) * t, b.y, b.z) / wb
                    case .clone:
                        out = sample(src, w, h, p - s.at + s.from)
                    case .heal:
                        let source = sample(src, w, h, p - s.at + s.from)
                        let theta = atan2(d.y, d.x)
                        var m = SIMD3<Double>(repeating: 0), total = 0.0
                        for k in 0..<edgeSamples {
                            let phi = 2 * Double.pi * (Double(k) + 0.5) / Double(edgeSamples)
                            let rho = radius
                            let kernel = (rho * rho - r * r) / max(rho * rho - 2 * rho * r * cos(theta - phi) + r * r, 1e-6)
                            m += mismatch[k] * kernel
                            total += kernel
                        }
                        let e = m / total
                        out = SIMD3(max(source.x, 0) * exp2(e.x), max(source.y, 0) * exp2(e.y), max(source.z, 0) * exp2(e.z))
                    }
                    let mixed = here + (out - here) * weight
                    let i = 3 * (y * w + x)
                    image[i] = Float(mixed.x); image[i + 1] = Float(mixed.y); image[i + 2] = Float(mixed.z)
                }
            }
        }
        var out = [SIMD3<Double>](repeating: .zero, count: w * h)
        for i in 0..<(w * h) {
            let r = Double(image[3 * i]), g = Double(image[3 * i + 1]), b = Double(image[3 * i + 2])
            out[i] = SIMD3(r, g, b)
        }
        return out
    }

    /// Where a heal or clone at `p` (0…1 of the picture; radius `r` a share of the long edge) should take from: of
    /// the places two to four radii away, inside the picture, the one whose surroundings (rings of log luminance
    /// around it) are most like the target's, so the edge the patch blends into is the same kind of surface. `lum`
    /// is `w` × `h` log luminance, row by row (editor/retouch.ts `chooseSource`).
    public static func chooseSource(lum: [Float], width w: Int, height h: Int, at p: SIMD2<Double>, radius r: Double) -> SIMD2<Double> {
        let long = Double(max(w, h))
        func at(_ x: Double, _ y: Double) -> Double {
            Double(lum[min(h - 1, max(0, Int(y.rounded()))) * w + min(w - 1, max(0, Int(x.rounded())))])
        }
        func rings(_ cx: Double, _ cy: Double) -> [Double] {
            var v: [Double] = []
            for k in [1.2, 1.45, 1.7] {
                for a in 0..<24 {
                    let t = Double(a) / 24 * 2 * .pi
                    v.append(at(cx + cos(t) * k * r * long, cy + sin(t) * k * r * long))
                }
            }
            return v
        }
        let (tx, ty) = (p.x * Double(w), p.y * Double(h))
        let target = rings(tx, ty)
        var best = SIMD2(p.x + 2.5 * r * (long / Double(w)), p.y)
        var bestScore = Double.infinity
        for d in [2.2, 2.8, 3.6] {
            for a in 0..<24 {
                let t = Double(a) / 24 * 2 * .pi
                let (cx, cy) = (tx + cos(t) * d * r * long, ty + sin(t) * d * r * long)
                let reach = 1.8 * r * long
                if cx < reach || cy < reach || cx > Double(w) - reach || cy > Double(h) - reach { continue }
                let c = rings(cx, cy)
                let score = zip(c, target).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(c.count)
                if score < bestScore { (bestScore, best) = (score, SIMD2(cx / Double(w), cy / Double(h))) }
            }
        }
        return best
    }
}
