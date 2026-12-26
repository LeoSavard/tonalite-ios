// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The ingest's passes in plain Swift, each a translation of one of Tonalité's shaders (tonality-editor,
// shaders/ingest): normalize.wgsl and common.wgsl (Tonalité's own, Apache-2.0), xtrans_bin.wgsl (Tonalité's own), and
// hilite_half, hilite_reduce, hilite_assemble, hilite_doub, rcd_common, rcd_conv, rcd_green, rcd_rb_diag and
// rcd_rb_green.wgsl, which are Tonalité's WGSL ports of vkdt's highlight reconstruction and RCD demosaic:
//
//   Copyright 2019 Johannes Hanika (vkdt, https://github.com/hanatos/vkdt, BSD-2-Clause; ported from vkdt
//   src/pipe/modules/hilite and src/pipe/modules/demosaic @ 13756b3e). WGSL port copyright Tonalité contributors.
//   The RCD method is by Luis Sanz Rodríguez (LuisSR on GitHub). Redistribution and use in source and binary forms,
//   with or without modification, are permitted provided that the conditions of the BSD 2-Clause licence are met;
//   see NOTICE for its text.
//
// Single precision throughout, in the shaders' own order of operations, each pass over the whole frame as the
// server's GPU runs it. Reads past an edge are clamped to it, as the shaders clamp them. Every formula is spelled as
// the WGSL spells it (the owner, 2026-12-26: one canonical form on both sides): `mix` as WGSL defines its builtin,
// `dot` where the shader has `dot`, a vector's largest channel as `max(c.r, max(c.g, c.b))`, a comparison of every
// channel as `all(c < white)`; Swift has no `clamp`, so `clamp(x, 0, 1)` is `min(max(x, 0), 1)` throughout.

import Foundation

enum IngestPasses {
    typealias V3 = SIMD3<Float>
    typealias V4 = SIMD4<Float>

    /// Highlight reconstruction never draws a value more than this many times the clip level (common.wgsl).
    static let headroom = IngestConstants.hiliteHeadroom

    @inline(__always) static func clampIndex(_ v: Int, _ n: Int) -> Int { v < 0 ? 0 : (v >= n ? n - 1 : v) }
    @inline(__always) static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }
    /// WGSL's `mix`, as its specification writes it: `a + (b - a) * t`.
    @inline(__always) static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    @inline(__always) static func mix(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }
    /// WGSL's `dot` on three channels (the `simd` module's is not on Linux).
    @inline(__always) static func dot(_ a: V3, _ b: V3) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }

    /// A picture of one value a pixel, read with its edge clamped.
    struct Plane {
        let width: Int, height: Int
        var v: [Float]
        init(_ width: Int, _ height: Int) { (self.width, self.height) = (width, height); v = [Float](repeating: 0, count: width * height) }
    }

    struct Plane4 {
        let width: Int, height: Int
        var v: [V4]
        init(_ width: Int, _ height: Int) { (self.width, self.height) = (width, height); v = [V4](repeating: .zero, count: width * height) }
    }

    // MARK: The passes in order (crates/engine/src/ingest.rs, `encode_demosaic`)

    static func run(_ samples: [UInt16], _ p: Ingest.Parameters) -> LinearPicture {
        let (w, h) = (p.width, p.height)
        let norm = normalize(samples, p)
        let block = p.sensor == 1 ? 3 : 2
        let (hw, hh) = (w / block, h / block)
        // The highlight reconstruction pyramid: reduced while both sides exceed 1, fifteen levels at most.
        var levels = [half(norm, p, hw, hh)]
        while let prev = levels.last, prev.width > 1, prev.height > 1, levels.count < 15 {
            levels.append(reduce(prev, p, (prev.width - 1) / 2 + 1, (prev.height - 1) / 2 + 1))
        }
        var coarse = levels.removeLast()
        while let fine = levels.popLast() { coarse = assemble(fine, coarse, p) }
        let cfa = doub(norm, coarse, p)
        if p.sensor == 1 { return xtransBin(cfa, norm, p, hw, hh) }
        let (vh, pq, lp) = rcdConv(cfa)
        let green = rcdGreen(cfa, vh, lp, p)
        let rb = rcdDiagonal(cfa, pq, green, p)
        return rcdFinal(vh, green, rb, norm, p)
    }

    // MARK: normalize.wgsl

    /// Black level subtraction and scaling to 1 at the sensor's saturation, with hot-pixel suppression on Bayer
    /// sensors: a sample far above all four same-colour neighbours two pixels away is replaced by their mean.
    static func normalize(_ samples: [UInt16], _ p: Ingest.Parameters) -> Plane {
        let (w, h) = (p.width, p.height)
        var base = Plane(w, h)
        samples.withUnsafeBufferPointer { raw in
            base.v.withUnsafeMutableBufferPointer { out in
                for y in 0..<h {
                    for x in 0..<w {
                        let c = Int(p.pattern[(y % 6) * 6 + x % 6])
                        out[y * w + x] = max((Float(raw[y * w + x]) - p.black[c]) / (p.white - p.black[c]), 0)
                    }
                }
            }
        }
        guard p.sensor == 0 else { return base }
        var out = base
        base.v.withUnsafeBufferPointer { n in
            out.v.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        let v = n[y * w + x]
                        let a = n[y * w + clampIndex(x + 2, w)], b = n[y * w + clampIndex(x - 2, w)]
                        let c = n[clampIndex(y + 2, h) * w + x], d = n[clampIndex(y - 2, h) * w + x]
                        let m = max(max(a, b), max(c, d))
                        if v > IngestConstants.hotPixelRatio * m, v > IngestConstants.hotPixelFloor, v < p.clip {
                            o[y * w + x] = 0.25 * (a + b + c + d)
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: common.wgsl

    /// How much a measured pixel says about what clipped beside it: `m` is its largest channel over the clip level.
    @inline(__always) static func hiliteWeight(_ m: Float) -> Float {
        let x = min(max(m, 0), 1), x2 = x * x
        return x2 * x2
    }

    /// The white balance the fill reads, a file that declares none taken as neutral.
    @inline(__always) static func hiliteWB(_ p: Ingest.Parameters) -> V3 {
        let wb = V3(p.wb[0], p.wb[1], p.wb[2])
        if !(dot(wb, wb) > 1e-3) { return V3(repeating: 1) }
        return wb
    }

    /// The surface and source light (a, b) that best fit a·u + b to `t` over the channels weighted in `k`.
    @inline(__always) static func hiliteSolve(_ u: V3, _ t: V3, _ k: V3) -> (a: Float, b: Float) {
        let kn = k / (k.x + k.y + k.z)
        let mu = dot(kn, u)
        let mt = dot(kn, t)
        let du = u - V3(repeating: mu), dt = t - V3(repeating: mt)
        let e = 0.05 * mu
        let a0 = min(mt / max(mu, 1e-9), 1)
        let a = min(max((dot(kn * du, dt) + e * e * a0) / (dot(kn * du, du) + e * e), 0), 1)
        let b = mt - a * mu
        if b < 0 { return (min(dot(kn * u, t) / max(dot(kn * u, u), 1e-9), 1), 0) }
        return (a, b)
    }

    /// What a pixel's clipped samples held, from the estimate `u` and what the pixel did record (`hilite_fill`).
    @inline(__always) static func hiliteFill(_ u: V3, sum: V3, n: V3, top: V3, wb: V3, clip: Float) -> V3 {
        let uw = u * wb
        let umax = max(uw.x, max(uw.y, uw.z))
        if !(umax > 1e-6) { return .zero }
        let got = n .> V3(repeating: 0)
        let v = sum / pointwiseMax(n, V3(repeating: 1))
        var k = V3.zero.replacing(with: 1, where: got)
        let t = top.replacing(with: v, where: got) * wb
        var est = uw
        let anyGot = any(got)
        if anyGot {
            let ab = hiliteSolve(uw, t, k)
            est = ab.a * uw + V3(repeating: ab.b)
        }
        var short = (t - est).replacing(with: 0, where: got)
        var c = 0
        if short.y > short[c] { c = 1 }
        if short.z > short[c] { c = 2 }
        if anyGot, short[c] > 0 {
            // The shader selects component `c` (a store by a computed index misled a driver); the value is the same.
            k[c] = 1
            let ab = hiliteSolve(uw, t, k)
            est = ab.a * uw + V3(repeating: ab.b)
        }
        if anyGot {
            est = pointwiseMax(est, t)
        } else {
            short = t - est
            est += V3(repeating: max(max(short.x, max(short.y, short.z)), 0))
        }
        return pointwiseMin(est / wb, V3(repeating: headroom * clip))
    }

    // MARK: hilite_half.wgsl

    /// A reduced-size demosaic for the highlight reconstruction: each 2 × 2 (Bayer) or 3 × 3 (X-Trans) block as one
    /// RGB, a clipped green ignored where the other is usable; alpha is the block's weight in the fill.
    static func half(_ norm: Plane, _ p: Ingest.Parameters, _ hw: Int, _ hh: Int) -> Plane4 {
        let (w, h) = (norm.width, norm.height)
        let white = p.clip
        var out = Plane4(hw, hh)
        norm.v.withUnsafeBufferPointer { n in
            @inline(__always) func at(_ x: Int, _ y: Int) -> Float { n[clampIndex(y, h) * w + clampIndex(x, w)] }
            for by in 0..<hh {
                for bx in 0..<hw {
                    var rgba = V4(0, 0, 0, 1)
                    if p.sensor == 1 {
                        let (ox, oy) = (3 * bx, 3 * by)
                        var c0 = at(ox, oy), c1 = at(ox, oy + 1), c2 = at(ox, oy + 2)
                        var c3 = at(ox + 1, oy), c4 = at(ox + 1, oy + 1), c5 = at(ox + 1, oy + 2)
                        var c6 = at(ox + 2, oy), c7 = at(ox + 2, oy + 1), c8 = at(ox + 2, oy + 2)
                        if c1 >= white { c1 = c7 }
                        if c7 >= white { c7 = c1 }
                        if c3 >= white { c3 = c5 }
                        if c5 >= white { c5 = c3 }
                        let maxg = max(max(max(c0, c2), c4), max(c6, c8))
                        if maxg >= white { c0 = 1; c2 = 1; c4 = 1; c6 = 1; c8 = 1 }
                        let colA = (c1 + c7) * 0.5, colB = (c3 + c5) * 0.5
                        if (bx + by) & 1 > 0 { rgba.x = colA; rgba.z = colB } else { rgba.z = colA; rgba.x = colB }
                        rgba.y = (c0 + c2 + c4 + c6 + c8) / 5
                    } else {
                        let (ox, oy) = (2 * bx, 2 * by)
                        let red = at(ox, oy), blue = at(ox + 1, oy + 1)
                        var z = at(ox + 1, oy), x = at(ox, oy + 1)
                        if x >= white { x = z }
                        if z >= white { z = x }
                        rgba = V4(red, (x + z) / 2, blue, 1)
                    }
                    let top = max(rgba.x, max(rgba.y, rgba.z))
                    rgba.w = top < white ? hiliteWeight(top / white) : 0
                    out.v[by * hw + bx] = rgba
                }
            }
        }
        return out
    }

    // MARK: hilite_reduce.wgsl

    static let gauss = IngestConstants.hilitePyramidWeights

    /// A clipping-aware Gauss reduce: one pyramid level down, clipped pixels left out, colours near white
    /// desaturated; alpha is the weighted share of the taps that were measured.
    static func reduce(_ src: Plane4, _ p: Ingest.Parameters, _ cw: Int, _ ch: Int) -> Plane4 {
        let (pw, ph) = (src.width, src.height)
        var white = p.clip
        if !(white > 0) { white = 1 }
        let wb = hiliteWB(p)
        let lumaEdges = IngestConstants.reduceLumaEdges, saturationEdges = IngestConstants.reduceSaturationEdges
        var out = Plane4(cw, ch)
        src.v.withUnsafeBufferPointer { s in
            for oy in 0..<ch {
                for ox in 0..<cw {
                    var col = V3.zero
                    var wgt: Float = 0
                    for jj in -2...2 {
                        for ii in -2...2 {
                            let tap = s[clampIndex(2 * oy + jj, ph) * pw + clampIndex(2 * ox + ii, pw)]
                            var rgb = V3(tap.x, tap.y, tap.z)
                            let u = gauss[ii + 2] * gauss[jj + 2] * tap.w
                            let rgbw = rgb * wb
                            let cmax = max(rgbw.x, max(rgbw.y, rgbw.z))
                            let cmin = min(rgbw.x, min(rgbw.y, rgbw.z))
                            let sat = (cmax - cmin) / max(1e-3, cmax)
                            if u > 0, all(rgb .< V3(repeating: white)) {
                                let s = smoothstep(lumaEdges.0, lumaEdges.1, max(rgb.x, max(rgb.y, rgb.z)) / white)
                                var t = smoothstep(saturationEdges.0, saturationEdges.1, sat)
                                let ds = p.desat * p.desat
                                t = min(max(IngestConstants.reduceGain * ds * ds * s * t, 0), 1)
                                rgb = mix(rgb, V3(repeating: cmax + cmin) / wb * 0.5, t)
                                col += rgb * u
                                wgt += u
                            }
                        }
                    }
                    if wgt > 0 { col /= wgt } else { col = V3(repeating: 1) }
                    out.v[oy * cw + ox] = V4(col, wgt)
                }
            }
        }
        return out
    }

    // MARK: hilite_assemble.wgsl

    /// The coarse level expanded into the clipped pixels of the fine one, a push-pull fill.
    static func assemble(_ fine: Plane4, _ coarse: Plane4, _ p: Ingest.Parameters) -> Plane4 {
        let (fw, fh) = (fine.width, fine.height), (cw, ch) = (coarse.width, coarse.height)
        let wb = hiliteWB(p)
        let g = gauss
        var out = Plane4(fw, fh)
        coarse.v.withUnsafeBufferPointer { cs in
            // A coarse pixel premultiplied by its weight, so the expansion is weighted by it.
            @inline(__always) func load(_ x: Int, _ y: Int) -> V4 {
                let c = cs[clampIndex(y, ch) * cw + clampIndex(x, cw)]
                return V4(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
            }
            for oy in 0..<fh {
                for ox in 0..<fw {
                    var c = V4.zero
                    let (ix, iy) = (ox / 2, oy / 2)
                    switch (ox & 1) + 2 * (oy & 1) {
                    case 0:
                        for ii in -1...1 { for jj in -1...1 { c += load(ix + ii, iy + jj) * (g[2 * jj + 2] * g[2 * ii + 2]) } }
                    case 1:
                        for ii in 0...1 { for jj in -1...1 { c += load(ix + ii, iy + jj) * (g[2 * jj + 2] * g[2 * ii + 1]) } }
                    case 2:
                        for ii in -1...1 { for jj in 0...1 { c += load(ix + ii, iy + jj) * (g[2 * jj + 1] * g[2 * ii + 2]) } }
                    default:
                        for ii in 0...1 { for jj in 0...1 { c += load(ix + ii, iy + jj) * (g[2 * jj + 1] * g[2 * ii + 1]) } }
                    }
                    let upsm: V3
                    if !(c.w > 0) {
                        // Nothing measured anywhere near, at any scale: the light source's own colour.
                        let source = V3(repeating: 1) / wb
                        upsm = source / max(source.x, max(source.y, source.z))
                    } else {
                        upsm = V3(c.x, c.y, c.z) / c.w
                    }
                    let fine4 = fine.v[oy * fw + ox]
                    let f = V3(fine4.x, fine4.y, fine4.z)
                    let clipped = f .>= V3(repeating: p.clip)
                    var o: V3
                    if all(clipped) {
                        o = upsm
                    } else if any(clipped) {
                        let m = V3(repeating: 1).replacing(with: 0, where: clipped)
                        let est = hiliteFill(upsm, sum: f * m, n: m, top: f, wb: wb, clip: p.clip)
                        o = f.replacing(with: pointwiseMax(est, f), where: clipped)
                    } else {
                        o = mix(upsm, f, min(max(IngestConstants.assembleAlphaGain * fine4.w, 0), 1))
                    }
                    out.v[oy * fw + ox] = V4(o, 1)
                }
            }
        }
        return out
    }

    // MARK: hilite_doub.wgsl

    /// The reconstructed colour written back into the mosaic where samples approach clipping, a block at a time.
    static func doub(_ norm: Plane, _ coarse: Plane4, _ p: Ingest.Parameters) -> Plane {
        let (w, h) = (norm.width, norm.height)
        let (hw, hh) = (coarse.width, coarse.height)
        let white = p.clip, softw = IngestConstants.softWhite * white
        let wbBase = hiliteWB(p)
        var out = Plane(w, h)
        norm.v.withUnsafeBufferPointer { n in
            @inline(__always) func at(_ x: Int, _ y: Int) -> Float { n[clampIndex(y, h) * w + clampIndex(x, w)] }
            out.v.withUnsafeMutableBufferPointer { o in
                @inline(__always) func put(_ x: Int, _ y: Int, _ v: Float) { if x < w, y < h { o[y * w + x] = v } }
                for by in 0..<hh {
                    for bx in 0..<hw {
                        let c4 = coarse.v[by * hw + bx]
                        var upsm = V3(c4.x, c4.y, c4.z)
                        var wb = wbBase
                        if p.sensor == 1 {
                            if (bx + by) & 1 == 0 { upsm = V3(upsm.z, upsm.y, upsm.x); wb = V3(wb.z, wb.y, wb.x) }
                            let (ox, oy) = (3 * bx, 3 * by)
                            // c1, c7 red; c3, c5 blue; the rest green.
                            var c: [Float] = [at(ox, oy), at(ox, oy + 1), at(ox, oy + 2), at(ox + 1, oy), at(ox + 1, oy + 1),
                                              at(ox + 1, oy + 2), at(ox + 2, oy), at(ox + 2, oy + 1), at(ox + 2, oy + 2)]
                            let channel = [1, 0, 1, 2, 1, 2, 1, 0, 1]
                            var sum = V3.zero, count = V3.zero, top = V3.zero
                            for i in 0..<9 {
                                let k = channel[i]
                                top[k] = max(top[k], c[i])
                                if c[i] < softw { sum[k] += c[i]; count[k] += 1 }
                            }
                            if max(top[0], max(top[1], top[2])) > softw {
                                let est = hiliteFill(upsm, sum: sum, n: count, top: top, wb: wb, clip: white)
                                for i in 0..<9 { c[i] = mix(c[i], max(est[channel[i]], c[i]), smoothstep(softw, white, c[i])) }
                            }
                            put(ox, oy, c[0]); put(ox, oy + 1, c[1]); put(ox, oy + 2, c[2])
                            put(ox + 1, oy, c[3]); put(ox + 1, oy + 1, c[4]); put(ox + 1, oy + 2, c[5])
                            put(ox + 2, oy, c[6]); put(ox + 2, oy + 1, c[7]); put(ox + 2, oy + 2, c[8])
                        } else {
                            let (ox, oy) = (2 * bx, 2 * by)
                            // As vkdt gathers them: red at (0, 0), greens at (1, 0) and (0, 1), blue at (1, 1). The shader
                            // holds the four as one vec4 (x g2, y blue, z g1, w red) and does each step on all four at once;
                            // here each is its own scalar, the same operations in the same order (checked 2026-12-26).
                            var red = at(ox, oy), g1 = at(ox + 1, oy), g2 = at(ox, oy + 1), blue = at(ox + 1, oy + 1)
                            if max(max(g2, blue), max(g1, red)) > softw {
                                let mr: Float = red < softw ? 1 : 0, m1: Float = g1 < softw ? 1 : 0
                                let m2: Float = g2 < softw ? 1 : 0, mb: Float = blue < softw ? 1 : 0
                                let sum = V3(red * mr, g2 * m2 + g1 * m1, blue * mb)
                                let count = V3(mr, m2 + m1, mb)
                                let top = V3(red, max(g2, g1), blue)
                                let est = hiliteFill(upsm, sum: sum, n: count, top: top, wb: wb, clip: white)
                                red = mix(red, max(est.x, red), smoothstep(softw, white, red))
                                g1 = mix(g1, max(est.y, g1), smoothstep(softw, white, g1))
                                g2 = mix(g2, max(est.y, g2), smoothstep(softw, white, g2))
                                blue = mix(blue, max(est.z, blue), smoothstep(softw, white, blue))
                            }
                            put(ox, oy, red); put(ox + 1, oy, g1); put(ox, oy + 1, g2); put(ox + 1, oy + 1, blue)
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: xtrans_bin.wgsl

    /// The X-Trans proxy: each 3 × 3 block (five greens, two reds, two blues) as one RGB pixel.
    static func xtransBin(_ cfa: Plane, _ norm: Plane, _ p: Ingest.Parameters, _ hw: Int, _ hh: Int) -> LinearPicture {
        let (w, h) = (cfa.width, cfa.height)
        var out = [Float](repeating: 0, count: hw * hh * 4)
        @inline(__always) func at(_ t: Plane, _ x: Int, _ y: Int) -> Float { t.v[clampIndex(y, h) * w + clampIndex(x, w)] }
        for by in 0..<hh {
            for bx in 0..<hw {
                let (ox, oy) = (3 * bx, 3 * by)
                let g = (at(cfa, ox, oy) + at(cfa, ox, oy + 2) + at(cfa, ox + 1, oy + 1) + at(cfa, ox + 2, oy) + at(cfa, ox + 2, oy + 2)) / 5
                let a = (at(cfa, ox, oy + 1) + at(cfa, ox + 2, oy + 1)) * 0.5
                let b = (at(cfa, ox + 1, oy) + at(cfa, ox + 1, oy + 2)) * 0.5
                let rgb = (bx + by) & 1 > 0 ? V3(a, g, b) : V3(b, g, a)
                var clip: Float = 0
                for j in 0..<3 { for i in 0..<3 where at(norm, ox + i, oy + j) >= p.clip { clip = 1 } }
                let o = (by * hw + bx) * 4
                out[o] = rgb.x; out[o + 1] = rgb.y; out[o + 2] = rgb.z; out[o + 3] = clip
            }
        }
        return LinearPicture(width: hw, height: hh, data: out)
    }

    // MARK: rcd_common.wgsl

    /// The colour of a pixel of a mosaic on the RGGB phase: 0 red, 1 green, 2 blue.
    @inline(__always) static func rggb(_ x: Int, _ y: Int) -> Int {
        if (x + y) & 1 == 1 { return 1 }
        return y & 1 == 0 ? 0 : 2
    }

    @inline(__always) static func discriminator(_ c: Float, _ n: Float) -> Float {
        abs(0.5 - c) < abs(0.5 - n) ? n : c
    }

    // MARK: rcd_conv.wgsl

    /// The vertical/horizontal discriminator at every pixel; the diagonal discriminator and the low-pass green at
    /// red and blue pixels.
    static func rcdConv(_ cfaPlane: Plane) -> (vh: Plane, pq: Plane, lp: Plane) {
        let (w, h) = (cfaPlane.width, cfaPlane.height)
        var vh = Plane(w, h), pq = Plane(w, h), lp = Plane(w, h)
        let lw: [Float] = [0.5, 1.0, 0.5]
        let eps = IngestConstants.rcdEpsilon
        cfaPlane.v.withUnsafeBufferPointer { s in
            for y in 0..<h {
                for x in 0..<w {
                    @inline(__always) func cfa(_ dx: Int, _ dy: Int) -> Float { s[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                    var v: Float = 0, hsum: Float = 0
                    for i in -1...1 {
                        v += cfa(i, -3) - 3 * cfa(i, -2) - cfa(i, -1) + 6 * cfa(i, 0) - cfa(i, 1) - 3 * cfa(i, 2) + cfa(i, 3)
                        hsum += cfa(-3, i) - 3 * cfa(-2, i) - cfa(-1, i) + 6 * cfa(0, i) - cfa(1, i) - 3 * cfa(2, i) + cfa(3, i)
                    }
                    v *= v
                    hsum *= hsum
                    vh.v[y * w + x] = v / (eps + v + hsum)
                    guard (x + y) & 1 == 0 else { continue }
                    var pd = eps, qd = eps
                    for i in -1...1 {
                        pd += cfa(-3 + i, -3 + i) - cfa(1 + i, -1 + i) - cfa(1 + i, 1 + i) + cfa(3 + i, 3 + i)
                            - 3 * (cfa(-2 + i, -2 + i) + cfa(2 + i, 2 + i)) + 6 * cfa(i, i)
                        qd += cfa(3 + i, -3 - i) - cfa(1 + i, -1 - i) - cfa(-1 + i, 1 - i) + cfa(-3 + i, 3 - i)
                            - 3 * (cfa(2 + i, -2 - i) + cfa(-2 + i, 2 - i)) + 6 * cfa(i, -i)
                    }
                    pd *= pd
                    qd *= qd
                    pq.v[y * w + x] = pd / (pd + qd)
                    var low: Float = 0
                    for j in -1...1 { for i in -1...1 { low += lw[j + 1] * lw[i + 1] * cfa(i, j) } }
                    lp.v[y * w + x] = max(IngestConstants.rcdLowPassEpsilon, low)
                }
            }
        }
        return (vh, pq, lp)
    }

    // MARK: rcd_green.wgsl

    /// Green at red and blue pixels: white-balanced green at every pixel.
    static func rcdGreen(_ cfaPlane: Plane, _ vhPlane: Plane, _ lpPlane: Plane, _ p: Ingest.Parameters) -> Plane {
        let (w, h) = (cfaPlane.width, cfaPlane.height)
        let wbG = p.wb[1]
        let eps = IngestConstants.rcdEpsilon
        var out = Plane(w, h)
        for y in 0..<h {
            for x in 0..<w {
                @inline(__always) func cfa(_ dx: Int, _ dy: Int) -> Float { cfaPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                @inline(__always) func vh(_ dx: Int, _ dy: Int) -> Float { vhPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                @inline(__always) func lp(_ dx: Int, _ dy: Int) -> Float { lpPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                if rggb(x, y) == 1 { out.v[y * w + x] = cfa(0, 0) * wbG; continue }
                let vhc = vh(0, 0)
                let vhn = 0.25 * (vh(-1, -1) + vh(1, -1) + vh(-1, 1) + vh(1, 1))
                let discr = discriminator(vhc, vhn)
                let nGrad = eps + abs(cfa(0, -1) - cfa(0, 1)) + abs(cfa(0, 0) - cfa(0, -2)) + abs(cfa(0, -1) - cfa(0, -3)) + abs(cfa(0, -2) - cfa(0, -4))
                let sGrad = eps + abs(cfa(0, -1) - cfa(0, 1)) + abs(cfa(0, 0) - cfa(0, 2)) + abs(cfa(0, 1) - cfa(0, 3)) + abs(cfa(0, 2) - cfa(0, 4))
                let wGrad = eps + abs(cfa(-1, 0) - cfa(1, 0)) + abs(cfa(0, 0) - cfa(-2, 0)) + abs(cfa(-1, 0) - cfa(-3, 0)) + abs(cfa(-2, 0) - cfa(-4, 0))
                let eGrad = eps + abs(cfa(-1, 0) - cfa(1, 0)) + abs(cfa(0, 0) - cfa(2, 0)) + abs(cfa(1, 0) - cfa(3, 0)) + abs(cfa(2, 0) - cfa(4, 0))
                let nEst = cfa(0, -1) * 2 * lp(0, 0) / (eps + lp(0, 0) + lp(0, -2))
                let sEst = cfa(0, 1) * 2 * lp(0, 0) / (eps + lp(0, 0) + lp(0, 2))
                let wEst = cfa(-1, 0) * 2 * lp(0, 0) / (eps + lp(0, 0) + lp(-2, 0))
                let eEst = cfa(1, 0) * 2 * lp(0, 0) / (eps + lp(0, 0) + lp(2, 0))
                let vEst = min(max((sGrad * nEst + nGrad * sEst) / (nGrad + sGrad), 0), IngestConstants.rcdClamp.green)
                let hEst = min(max((wGrad * eEst + eGrad * wEst) / (eGrad + wGrad), 0), IngestConstants.rcdClamp.green)
                out.v[y * w + x] = mix(vEst, hEst, discr) * wbG
            }
        }
        return out
    }

    // MARK: rcd_rb_diag.wgsl

    /// Blue at red pixels and red at blue pixels, from the diagonal discriminator: red in x, blue in z.
    static func rcdDiagonal(_ cfaPlane: Plane, _ pqPlane: Plane, _ gPlane: Plane, _ p: Ingest.Parameters) -> Plane4 {
        let (w, h) = (cfaPlane.width, cfaPlane.height)
        let (wbR, wbB) = (p.wb[0], p.wb[2])
        let eps = IngestConstants.rcdEpsilon
        var out = Plane4(w, h)
        for y in 0..<h {
            for x in 0..<w {
                let c = rggb(x, y)
                if c == 1 { continue }
                let red = c == 0
                @inline(__always) func sg(_ dx: Int, _ dy: Int) -> Float { gPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                @inline(__always) func pq(_ dx: Int, _ dy: Int) -> Float { pqPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                // The opposite colour's samples: blue around a red pixel, red around a blue one.
                @inline(__always) func sc(_ dx: Int, _ dy: Int) -> Float {
                    let qx = clampIndex(x + dx, w), qy = clampIndex(y + dy, h)
                    let colour = rggb(qx, qy)
                    let v = cfaPlane.v[qy * w + qx]
                    if red { return colour == 2 ? v * wbB : 0 }
                    return colour == 0 ? v * wbR : 0
                }
                let own = cfaPlane.v[y * w + x] * (red ? wbR : wbB)
                let pqc = pq(0, 0)
                let pqn = 0.25 * (pq(-1, -1) + pq(1, -1) + pq(-1, 1) + pq(1, 1))
                let discr = discriminator(pqc, pqn)
                let nwGrad = eps + abs(sc(-1, -1) - sc(1, 1)) + abs(sc(-1, -1) - sc(-3, -3)) + abs(sg(0, 0) - sg(-2, -2))
                let neGrad = eps + abs(sc(1, -1) - sc(-1, 1)) + abs(sc(1, -1) - sc(3, -3)) + abs(sg(0, 0) - sg(2, -2))
                let swGrad = eps + abs(sc(1, -1) - sc(-1, 1)) + abs(sc(-1, 1) - sc(-3, 3)) + abs(sg(0, 0) - sg(-2, 2))
                let seGrad = eps + abs(sc(-1, -1) - sc(1, 1)) + abs(sc(1, 1) - sc(3, 3)) + abs(sg(0, 0) - sg(2, 2))
                let nwEst = sc(-1, -1) - sg(-1, -1)
                let neEst = sc(1, -1) - sg(1, -1)
                let swEst = sc(-1, 1) - sg(-1, 1)
                let seEst = sc(1, 1) - sg(1, 1)
                let pEst = (nwGrad * seEst + seGrad * nwEst) / (nwGrad + seGrad)
                let qEst = (neGrad * swEst + swGrad * neEst) / (neGrad + swGrad)
                let other = min(max(sg(0, 0) + mix(pEst, qEst, discr), 0), IngestConstants.rcdClamp.redBlue)
                out.v[y * w + x] = red ? V4(own, 0, other, 1) : V4(other, 0, own, 1)
            }
        }
        return out
    }

    // MARK: rcd_rb_green.wgsl

    /// Red and blue at green pixels; then the white balance undone and the clip coverage put in alpha.
    static func rcdFinal(_ vhPlane: Plane, _ gPlane: Plane, _ rbPlane: Plane4, _ norm: Plane, _ p: Ingest.Parameters) -> LinearPicture {
        let (w, h) = (gPlane.width, gPlane.height)
        let wb = V3(p.wb[0], p.wb[1], p.wb[2])
        let eps = IngestConstants.rcdEpsilon
        var out = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                @inline(__always) func sg(_ dx: Int, _ dy: Int) -> Float { gPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                @inline(__always) func vh(_ dx: Int, _ dy: Int) -> Float { vhPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)] }
                @inline(__always) func sc(_ c: Int, _ dx: Int, _ dy: Int) -> Float {
                    let v = rbPlane.v[clampIndex(y + dy, h) * w + clampIndex(x + dx, w)]
                    return c == 0 ? v.x : v.z
                }
                var rgb: V3
                if rggb(x, y) != 1 {
                    let v = rbPlane.v[y * w + x]
                    rgb = V3(v.x, sg(0, 0), v.z)
                } else {
                    let vhc = vh(0, 0)
                    let vhn = 0.25 * (vh(-1, -1) + vh(1, -1) + vh(-1, 1) + vh(1, 1))
                    let discr = discriminator(vhc, vhn)
                    let n1 = eps + abs(sg(0, 0) - sg(0, -2)), s1 = eps + abs(sg(0, 0) - sg(0, 2))
                    let w1 = eps + abs(sg(0, 0) - sg(-2, 0)), e1 = eps + abs(sg(0, 0) - sg(2, 0))
                    var pair: (Float, Float) = (0, 0)
                    for k in 0..<2 {
                        let c = k == 0 ? 0 : 2
                        let snAbs = abs(sc(c, 0, -1) - sc(c, 0, 1))
                        let ewAbs = abs(sc(c, -1, 0) - sc(c, 1, 0))
                        let nGrad = n1 + snAbs + abs(sc(c, 0, -1) - sc(c, 0, -3))
                        let sGrad = s1 + snAbs + abs(sc(c, 0, 1) - sc(c, 0, 3))
                        let wGrad = w1 + ewAbs + abs(sc(c, -1, 0) - sc(c, -3, 0))
                        let eGrad = e1 + ewAbs + abs(sc(c, 1, 0) - sc(c, 3, 0))
                        let nEst = sc(c, 0, -1) - sg(0, -1)
                        let sEst = sc(c, 0, 1) - sg(0, 1)
                        let wEst = sc(c, -1, 0) - sg(-1, 0)
                        let eEst = sc(c, 1, 0) - sg(1, 0)
                        let vEst = (nGrad * sEst + sGrad * nEst) / (nGrad + sGrad)
                        let hEst = (eGrad * wEst + wGrad * eEst) / (eGrad + wGrad)
                        let value = min(max(sg(0, 0) + mix(vEst, hEst, discr), 0), IngestConstants.rcdClamp.redBlue)
                        if k == 0 { pair.0 = value } else { pair.1 = value }
                    }
                    rgb = V3(pair.0, sg(0, 0), pair.1)
                }
                // Clip coverage: any original sample in this pixel's 2 × 2 neighbourhood at saturation.
                var clip: Float = 0
                for j in 0...1 { for i in 0...1 where norm.v[clampIndex(y + j, h) * w + clampIndex(x + i, w)] >= p.clip { clip = 1 } }
                rgb = rgb / wb
                let o = (y * w + x) * 4
                out[o] = rgb.x; out[o + 1] = rgb.y; out[o + 2] = rgb.z; out[o + 3] = clip
            }
        }
        return LinearPicture(width: w, height: h, data: out)
    }
}
