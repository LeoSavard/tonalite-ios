// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The tests of tonality-editor's crates/merge/src/align.rs, translated, and the phone's own of what it adds.

import Foundation
import Testing
@testable import MultiFrame

/// `img` seen through `h` (output point p shows input point h⁻¹·p), bilinear, times `gain`.
private func warp(_ img: [Float], _ w: Int, _ h: Int, _ through: Homography, gain: Float) -> [Float] {
    let inv = through.inverse!
    var out = [Float](repeating: 0.05 * gain, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            let p = inv.apply(Double(x), Double(y))
            if p.x < 0 || p.y < 0 || p.x > Double(w - 2) || p.y > Double(h - 2) { continue }
            out[y * w + x] = gain * bilinear(img, w, h, p.x, p.y)
        }
    }
    return out
}

private func grey(_ img: [Float], _ w: Int, _ h: Int) -> Grey { Grey.logLuminance(w: w, h: h, linear: img) }

private func distance(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
    ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
}

/// A known homography (a pan, a small turn, a little perspective) is recovered from a frame and its warped copy
/// two stops darker, to well under a pixel at the corners.
@Test func aKnownHomographyIsRecoveredAcrossTwoStops() throws {
    let (w, h) = (900, 600)
    let a = card(w, h, seed: 7)
    let truth = Homography([0.98, -0.05, 60, 0.04, 0.99, -25, 2e-5, -1e-5, 1])
    let b = warp(a, w, h, truth, gain: 0.25)
    let found = try #require(Align.align(grey(a, w, h), grey(b, w, h)))
    print("homography recovered: \(found.inliers) of \(found.matches) matches agree, rms \(found.rms) px")
    #expect(found.inliers > 100, "\(found.inliers) inliers")
    for p in [(100.0, 100.0), (800, 120), (450, 300), (150, 520)] {
        let e = distance(truth.apply(p.0, p.1), found.h.apply(p.0, p.1))
        #expect(e < 0.75, "at \(p): off by \(e) px")
    }
    #expect(abs(Align.overlap(found.h, aw: w, ah: h, bw: w, bh: h) - Align.overlap(truth, aw: w, ah: h, bw: w, bh: h)) < 0.02)
    #expect(Align.trusted(found))
}

/// Two unrelated frames don't align. (The same card turned half round does, which is right.)
@Test func unrelatedFramesDoNotAlign() {
    let a = card(600, 400, seed: 7), b = card(600, 400, seed: 1_234_567)
    let r = Align.align(grey(a, 600, 400), grey(b, 600, 400))
    #expect(r == nil || r!.inliers < 20, "\(String(describing: r))")
    #expect(r == nil || !Align.trusted(r!))
}

@Test func dltIsExactOnFourPoints() throws {
    let h = Homography([1.1, 0.1, 5, -0.05, 0.9, 3, 1e-4, 2e-4, 1])
    let src: [(Double, Double)] = [(0, 0), (100, 0), (100, 80), (0, 80)]
    let dst = src.map { p -> (Double, Double) in let q = h.apply(p.0, p.1); return (q.x, q.y) }
    let got = try #require(Align.dlt(src, dst))
    for i in 0..<9 { #expect(abs(got.m[i] - h.m[i]) < 1e-6, "\(got.m)") }
    #expect(Align.dlt(Array(src.prefix(3)), Array(dst.prefix(3))) == nil, "three points fix no homography")
}

/// A homography times its inverse is the identity; one found on pictures reduced from their frames, carried to
/// the frames, maps the frames' pixels as the reduced one maps the pictures'.
@Test func aHomographyIsCarriedFromProxiesToFrames() throws {
    let h = Homography([1.01, 0.02, 12, -0.015, 0.99, -7, 1e-5, -2e-5, 1])
    let id = h * (try #require(h.inverse))
    for i in 0..<9 { #expect(abs(id.m[i] - Homography.identity.m[i]) < 1e-12) }
    #expect(abs(h.scale - (1.01 * 0.99 + 0.02 * 0.015).squareRoot()) < 1e-12)
    // A proxy a quarter of its frame, another a third of its own: the proxy pixel (10, 20) holds the frame's
    // pixels 40 … 43 across, their middle at 41.5.
    let carried = h.carried(from: 4, to: 3)
    let want = h.apply(10, 20)
    let got = carried.apply(41.5, 81.5)
    #expect(abs(got.x - (want.x * 3 + 1)) < 1e-9 && abs(got.y - (want.y * 3 + 1)) < 1e-9, "\(got) against \(want)")
    // Between pixel centres counted from the corner: the same point, half a pixel on.
    let centres = h.betweenCentres.apply(10.5, 20.5)
    #expect(abs(centres.x - (want.x + 0.5)) < 1e-12 && abs(centres.y - (want.y + 0.5)) < 1e-12)
}

/// A point's place is refined on its patch to a small part of a pixel, across an exposure difference.
@Test func aPointIsRefinedOnItsPatch() throws {
    let (w, h) = (300, 200)
    let a = gauss(card(w, h, seed: 11), w, h, sigma: 1.2)
    // `b` is `a` moved by (1.3, -0.8) and a stop darker; the homography given says (1, -1).
    let truth = Homography([1, 0, 1.3, 0, 1, -0.8, 0, 0, 1])
    let b = warp(a, w, h, truth, gain: 0.5)
    let (ga, gb) = (grey(a, w, h), grey(b, w, h))
    let guess = Homography([1, 0, 1, 0, 1, -1, 0, 0, 1])
    var errors: [Double] = []
    for f in Align.features(ga, max: 200) {
        guard let p = Align.refine(ga, gb, guess, (Double(f.x), Double(f.y))) else { continue }
        errors.append(distance((p.0, p.1), truth.apply(Double(f.x), Double(f.y))))
    }
    errors.sort()
    print("patches refined: \(errors.count), median error \(errors.isEmpty ? .nan : errors[errors.count / 2]) px")
    #expect(errors.count > 50)
    #expect(errors[errors.count / 2] < 0.1, "the median is off by \(errors[errors.count / 2]) px")
}

/// BRIEF's pattern is the server's: drawn from its seed, inside the patch.
@Test func thePatternIsDrawnFromTheServersSeed() {
    #expect(Align.pattern.count == 256 * 4)
    #expect(Align.pattern.allSatisfy { abs($0) <= 14 })
    // Its first draw: xorshift* from 0x2545F4914F6CDD1D, Box and Muller, σ = 31 / 5.
    var s: UInt64 = 0x2545_F491_4F6C_DD1D
    func u() -> Double {
        s ^= s >> 12; s ^= s << 25; s ^= s >> 27
        return (Double((s &* 0x2545_F491_4F6C_DD1D) >> 11) + 0.5) / 9_007_199_254_740_992
    }
    let a = u(), b = u()
    let first = Float(min(max((-2 * log(a)).squareRoot() * cos(2 * Double.pi * b) * 6.2, -14), 14))
    #expect(Align.pattern[0] == first)
}

/// Two frames focused far apart (each sharp where the other is blurred by three pixels) show no corner alike at
/// their own size; on pictures half and a quarter the size they align, to about a pixel at the corners. Two sharp
/// frames align at their own size, as the server's do.
@Test func framesFocusedFarApartAlignOnSmallerPictures() throws {
    let (w, h) = (800, 600)
    let sharp = card(w, h, seed: 9, count: 1400, radius: (4, 30))
    let soft = gauss(sharp, w, h, sigma: 3)
    let near = (0..<(w * h)).map { $0 % w < w / 2 ? sharp[$0] : soft[$0] }
    // The other frame, moved: a pixel of `near` at (x, y) is at `truth`(x, y) in it.
    let truth = Homography([1.006, 0, 3.4, 0, 1.006, -2.2, 0, 0, 1])
    let far = warp((0..<(w * h)).map { $0 % w < w / 2 ? soft[$0] : sharp[$0] }, w, h, truth, gain: 1)
    let (a, b) = (grey(near, w, h), grey(far, w, h))
    let whole = Align.align(a, b)
    #expect(whole == nil || !Align.trusted(whole!), "at their own size: \(String(describing: whole))")
    let (found, reduced) = try #require(Align.align(Align.Pyramid(a), Align.Pyramid(b)))
    print("focused far apart: \(found.inliers) of \(found.matches) matches agree on pictures \(reduced) times smaller, rms \(found.rms) px")
    #expect(reduced > 1 && Align.trusted(found))
    for p in [(40.0, 40.0), (760, 40), (400, 300), (40, 560), (760, 560)] {
        let e = distance(truth.apply(p.0, p.1), found.h.apply(p.0, p.1))
        #expect(e < 1.5, "at \(p): off by \(e) px")
    }
    // Sharp against sharp: their own size.
    let moved = warp(sharp, w, h, truth, gain: 0.5)
    let (same, at) = try #require(Align.align(Align.Pyramid(grey(sharp, w, h)), Align.Pyramid(grey(moved, w, h))))
    #expect(at == 1 && same.inliers > 100)
    #expect(distance(truth.apply(760, 560), same.h.apply(760, 560)) < 0.75)
}
