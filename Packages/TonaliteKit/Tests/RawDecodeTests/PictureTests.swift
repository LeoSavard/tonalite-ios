// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The linear picture's reductions against the server's arithmetic (tonality-editor, crates/engine/src/ingest.rs
// `downsample`; crates/engine/src/lib.rs `RgbaF32::downsampled`): the size a proxy gets.

import Foundation
import Testing
@testable import RawDecode

@Suite struct PictureTests {
    /// The server's `downsample` sizes a proxy in double precision: `scale = min(long_edge / max(w, h), 1)`, each
    /// side `max(round(side × scale), 1)`, `round` half away from zero. Written here again, step by step, from the
    /// server's text; the phone's `reducedSize` must give the same for every long edge a proxy is asked at.
    static func serversSize(_ w: Int, _ h: Int, _ longEdge: Int) -> (Int, Int) {
        let scale = Swift.min(Double(longEdge) / Double(Swift.max(w, h)), 1.0)
        func side(_ s: Int) -> Int {
            let scaled = Double(s) * scale
            // Half away from zero: the fraction .5 goes up for a positive number.
            let floor = scaled.rounded(.down)
            let rounded = scaled - floor >= 0.5 ? floor + 1 : floor
            return Swift.max(Int(rounded), 1)
        }
        return (side(w), side(h))
    }

    @Test(arguments: [(6000, 4000), (4000, 6000), (4032, 3024), (3024, 4032), (6048, 4024), (101, 67), (1, 1), (7, 3)])
    func aProxysSizeIsTheServers(size: (Int, Int)) {
        let (w, h) = size
        var checked = 0
        for longEdge in 1...4096 {
            let got = LinearPicture.reducedSize(width: w, height: h, longEdge: longEdge)
            let want = Self.serversSize(w, h, longEdge)
            #expect(got.width == want.0 && got.height == want.1, "\(w) × \(h) at a long edge of \(longEdge): \(got) for \(want)")
            #expect(got.width >= 1 && got.height >= 1 && Swift.max(got.width, got.height) <= Swift.max(longEdge, 1))
            checked += 1
        }
        #expect(checked == 4096)
        // Never enlarged.
        let same = LinearPicture.reducedSize(width: w, height: h, longEdge: Swift.max(w, h) * 2)
        #expect(same.width == w && same.height == h)
    }

    @Test func aPictureReducedHasThatSize() {
        let picture = LinearPicture(width: 101, height: 67, data: [Float](repeating: 0.5, count: 101 * 67 * 4))
        for longEdge in [1, 2, 3, 40, 50, 67, 100, 101, 200] {
            let want = LinearPicture.reducedSize(width: 101, height: 67, longEdge: longEdge)
            let got = picture.reduced(longEdge: longEdge)
            #expect(got.width == want.width && got.height == want.height, "long edge \(longEdge): \(got.width) × \(got.height) for \(want)")
        }
    }

    // MARK: The final bilinear resample

    /// A small picture a texture of halves could hold: light falling across the frame with grain on it, a hard edge,
    /// a strip just below zero, every value a half float's (as the server's `the_resample_is_its_cpu_twin` lays out).
    static func halvesPicture(width w: Int, height h: Int) -> LinearPicture {
        var data = [Float](repeating: 0, count: w * h * 4)
        for i in 0..<data.count {
            let (p, c) = (i / 4, i % 4)
            let (x, y) = (Float(p % w) / Float(w), Float(p / w) / Float(h))
            let hash = UInt32(truncatingIfNeeded: i) &* 2_654_435_761
            let grain = Float((hash >> 8) % 1000) / 1000 - 0.5
            let light = 16 * Float(pow(2.0, Double(-17 * (0.6 * x + 0.4 * y)))) * [1, 0.8, 0.6, 0.5][c]
            let v: Float = if y > 0.9 && x < 0.3 { -0.01 * x * (1 + 0.1 * grain) }
                else if x > 0.7 && y < 0.5 { light * 0.1 * (1 + 0.05 * grain) }
                else { light * (1 + 0.05 * grain) }
            data[i] = Half.value(Half.bits(v))
        }
        return LinearPicture(width: w, height: h, data: data)
    }

    /// The server's `shaders/ingest/resample.wgsl` (its PEER.md, S-71) written again from its text, in double
    /// precision and with a floating floor where the shader divides integers: output pixel `i` of `out` is centred at
    /// source ((2i + 1)·in − out) / (2·out); the texel at its floor and the next, each clamped into the picture, are
    /// blended by the fraction, `a + (b − a)·t`, columns first and then rows.
    static func serversResample(_ p: LinearPicture, width tw: Int, height th: Int) -> [Double] {
        func place(_ i: Int, _ out: Int, _ size: Int) -> (Int, Int, Double) {
            let centre = (Double(2 * i + 1) * Double(size) - Double(out)) / Double(2 * out)
            let floor = centre.rounded(.down)
            let clamp = { (v: Int) in Swift.min(Swift.max(v, 0), size - 1) }
            return (clamp(Int(floor)), clamp(Int(floor) + 1), centre - floor)
        }
        var out = [Double](repeating: 0, count: tw * th * 4)
        for y in 0..<th {
            let (y0, y1, ty) = place(y, th, p.height)
            for x in 0..<tw {
                let (x0, x1, tx) = place(x, tw, p.width)
                for c in 0..<4 {
                    let at = { (sx: Int, sy: Int) in Double(p.data[(sy * p.width + sx) * 4 + c]) }
                    let top = at(x0, y0) + (at(x1, y0) - at(x0, y0)) * tx
                    let bottom = at(x0, y1) + (at(x1, y1) - at(x0, y1)) * tx
                    out[(y * tw + x) * 4 + c] = top + (bottom - top) * ty
                }
            }
        }
        return out
    }

    @Test(arguments: [(9, 7, 5, 3), (9, 7, 7, 5), (12, 8, 11, 7), (5, 5, 1, 1), (8, 3, 3, 3)])
    func theResampleIsTheServersFormula(sizes: (Int, Int, Int, Int)) {
        let (w, h, tw, th) = sizes
        let picture = Self.halvesPicture(width: w, height: h)
        let got = picture.resampled(width: tw, height: th)
        let want = Self.serversResample(picture, width: tw, height: th)
        #expect(got.width == tw && got.height == th && got.data.count == want.count)
        for (i, (g, d)) in zip(got.data, want).enumerated() {
            // Single precision against double: a last bit or two of the blend, nothing of the formula.
            #expect(abs(Double(g) - d) <= 4 * Double(g.ulp) + 1e-9, "\(w) × \(h) to \(tw) × \(th), value \(i): \(g) for \(d)")
        }
        // Stored as the GPU's texture stores it, toward zero (S-38): the same half, every value.
        let stored = got.stored(.towardZero)
        for (i, (g, d)) in zip(stored.data, want).enumerated() {
            #expect(g == Half.value(Half.bits(Float(d), .towardZero)), "\(w) × \(h) to \(tw) × \(th), value \(i) stored: \(g) for \(d)")
        }
    }

    @Test func aResampleToTheSameSizeIsThePicture() {
        let picture = Self.halvesPicture(width: 9, height: 7)
        #expect(picture.resampled(width: 9, height: 7) == picture)
    }

    /// The last column and row are read where the next texel would be past the edge: clamped to them, so a picture
    /// resampled on one axis alone keeps the other's edge, each value the blend of that edge's own two texels, and a
    /// 1 × 1 result reads inside the frame.
    @Test func theEdgeIsClamped() {
        let picture = Self.halvesPicture(width: 9, height: 7)
        /// Output `i` of `out` over `size` texels: the two texels and the fraction, by a floating floor.
        func place(_ i: Int, _ out: Int, _ size: Int) -> (Int, Int, Float) {
            let centre = (Double(2 * i + 1) * Double(size) - Double(out)) / Double(2 * out)
            let floor = centre.rounded(.down)
            return (Swift.min(Int(floor), size - 1), Swift.min(Int(floor) + 1, size - 1), Float(centre - floor))
        }
        let columns = picture.resampled(width: 9, height: 4)
        for y in 0..<4 {
            let (y0, y1, ty) = place(y, 4, 7)
            for c in 0..<4 {
                let a = picture.data[(y0 * 9 + 8) * 4 + c], b = picture.data[(y1 * 9 + 8) * 4 + c]
                let want = a + (b - a) * ty
                #expect(abs(columns.data[(y * 9 + 8) * 4 + c] - want) <= 4 * want.ulp, "last column, row \(y), channel \(c)")
            }
        }
        let rows = picture.resampled(width: 4, height: 7)
        for x in 0..<4 {
            let (x0, x1, tx) = place(x, 4, 9)
            for c in 0..<4 {
                let a = picture.data[(6 * 9 + x0) * 4 + c], b = picture.data[(6 * 9 + x1) * 4 + c]
                let want = a + (b - a) * tx
                #expect(abs(rows.data[(6 * 4 + x) * 4 + c] - want) <= 4 * want.ulp, "last row, column \(x), channel \(c)")
            }
        }
        // One pixel: the centre of the picture, between its middle texels, nothing read past an edge.
        let one = picture.resampled(width: 1, height: 1)
        let want = Self.serversResample(picture, width: 1, height: 1)
        for c in 0..<4 { #expect(abs(Double(one.data[c]) - want[c]) <= 4 * Double(one.data[c].ulp)) }
    }
}
