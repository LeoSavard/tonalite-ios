// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The tests of tonality-editor's crates/merge/src/hdr.rs, translated, and the phone's own of what it adds.

import Foundation
import Testing
@testable import MultiFrame

/// A scene spanning 11.5 stops, three exposures two stops apart, each with Poisson–Gaussian noise (the normal
/// approximation is enough here) and clipping at white. The merge recovers radiance the bright frame clipped from
/// the dark one, beats the best single frame's noise in the shadows, and stays unbiased.
@Test func aBracketMergesToLessNoiseAndNoClipping() {
    let (w, h) = (512, 64)
    // Radiance in the middle frame's units: 2^-10 at the left to 2^1.5 at the right, within what the darkest
    // frame (two stops down) still measures.
    func radiance(_ x: Int) -> Double { pow(2, -10 + 11.5 * Double(x) / Double(w - 1)) }
    let (gain, read) = (2e-4, 4e-7)
    var rng = Rng(s: 42)
    var frames: [(rgb: [Float], scale: Double)] = []
    for ev in [-2.0, 0, 2] {
        let k = pow(2, ev)  // what this frame records of the radiance
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let v = radiance(x) * k
                for c in 0..<3 {
                    let noisy = v + (gain * v + read).squareRoot() * rng.n()
                    rgb[(y * w + x) * 3 + c] = Float(min(noisy, 1))
                }
            }
        }
        frames.append((rgb, 1 / k))
    }
    func frame(_ f: (rgb: [Float], scale: Double)) -> HDR.Frame {
        HDR.Frame(picture: Decoded(w: w, h: h, rgb: f.rgb), scale: f.scale, gain: gain, read: read)
    }
    var acc = HDR.Accum(w: w, h: h)
    for f in frames { acc.add(frame(f)) }
    #expect(acc.fell == 0, "every pixel was measured by some frame")
    let first = acc.estimate()
    acc.reset()
    for f in frames { acc.add(frame(f), estimate: first) }
    let (merged, fell) = acc.finish()
    #expect(fell == 0)
    // Columns: mean and spread of green over the rows, against the truth.
    func col(_ img: [Float], _ x: Int) -> (mean: Double, spread: Double) {
        let v = (0..<h).map { Double(img[($0 * w + x) * 3 + 1]) }
        let m = v.reduce(0, +) / Double(h)
        return (m, (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(h)).squareRoot())
    }
    // Highlights: 1.2 stops over the middle frame's white, clipped in two frames, measured by the darkest.
    let xHi = Int(Double(w - 1) * 11.2 / 11.5)
    #expect(abs(col(merged, xHi).mean / radiance(xHi) - 1) < 0.03, "highlight \(col(merged, xHi).mean) against \(radiance(xHi))")
    // Shadows: 8 stops under, where the bright frame is the cleanest single measurement.
    let xLo = Int(Double(w - 1) * 2 / 11.5)
    let (m, s) = col(merged, xLo)
    let bright = col(frames[2].rgb, xLo)
    #expect(abs(m / radiance(xLo) - 1) < 0.05, "shadow mean \(m) against \(radiance(xLo))")
    #expect(s < bright.spread / 4 * 1.15, "merged noise \(s) against the bright frame's \(bright.spread) (scaled ×¼)")
    print("bracket: highlight \(col(merged, xHi).mean / radiance(xHi)), shadow \(m / radiance(xLo)) of the truth, noise \(s) against \(bright.spread / 4)")
}

/// Something that moved in one frame is taken from the others.
@Test func aGhostIsDropped() {
    let n = 64
    let (gain, read) = (1e-4, 1e-7)
    func make(_ k: Double, ghost: Bool) -> [Float] {
        var rgb = [Float](repeating: Float(0.2 * k), count: n * n * 3)
        if ghost {
            for y in 20..<40 { for x in 20..<40 { for c in 0..<3 { rgb[(y * n + x) * 3 + c] = Float(0.6 * k) } } }
        }
        return rgb
    }
    let frames = [(make(0.5, ghost: false), 2.0), (make(1, ghost: true), 1.0), (make(2, ghost: false), 0.5)]
        .map { HDR.Frame(picture: Decoded(w: n, h: n, rgb: $0.0), scale: $0.1, gain: gain, read: read) }
    var acc = HDR.Accum(w: n, h: n)
    for f in frames { acc.add(f) }
    let (first, _) = acc.finish()
    let estimate = acc.estimate()
    acc.reset()
    for f in frames { acc.add(f, estimate: estimate) }
    let (merged, _) = acc.finish()
    func at(_ img: [Float], _ x: Int, _ y: Int) -> Float { img[(y * n + x) * 3 + 1] }
    #expect(at(first, 30, 30) > 0.22, "the first pass is pulled by the ghost: \(at(first, 30, 30))")
    #expect(abs(at(merged, 30, 30) - 0.2) < 0.01, "the second drops it: \(at(merged, 30, 30))")
    #expect(abs(at(merged, 5, 5) - 0.2) < 1e-3)
    // Where the ghost was, every frame's sample disagrees with the smeared first pass: 400 pixels of three frames.
    #expect(acc.dropped == 3 * 400, "\(acc.dropped) samples dropped")
    #expect(acc.measured == 3 * n * n)
}

/// A frame's saturation is read off its values, where the server's demosaic flags it: at or above near-white of
/// its own white, in any channel, at any of the four pixels a sample is made of; and in the primaries it clipped
/// in, where those are not the decoded ones.
@Test func saturationIsReadOffTheValues() {
    // 4 × 2, its white at 2: a pixel at 1.95 (over 95 %), one at 1.8, the rest at 0.5.
    var rgb = [Float](repeating: 0.5, count: 4 * 2 * 3)
    (rgb[0], rgb[1], rgb[2]) = (0.5, 1.95, 0.5)
    (rgb[9], rgb[10], rgb[11]) = (1.8, 0.5, 0.5)
    var f = HDR.Frame(picture: Decoded(w: 4, h: 2, rgb: rgb), unit: 0.5, scale: 1, gain: 1e-4, read: 1e-7)
    func clipped(_ x: Double, _ y: Double) -> Bool? {
        f.picture.rgb.withUnsafeBufferPointer { p in
            Half.values.withUnsafeBufferPointer { HDR.Sampler(f, rgb: p, values: $0).sample(x, y)?.clipped }
        }
    }
    #expect(clipped(0, 0) == true)
    #expect(clipped(0.5, 0.5) == true, "a sample that touches a saturated pixel measured nothing")
    #expect(clipped(1.5, 1) == false)
    #expect(clipped(3, 0) == false, "1.8 of 2 is under 95 %")
    #expect(clipped(-0.1, 0) == nil && clipped(3.01, 0) == nil)
    // Core Image's RAW decode stops measuring at 90 %: the phone's near-white for it is 85 %.
    f.nearWhite = 0.85
    #expect(clipped(3, 0) == true)
    // sRGB's red at its most is 0.63 in Rec. 2020's red: looked for in its own primaries, it is saturated.
    f.nearWhite = 0.95
    f.unit = 1
    let rec2020FromSRGB: [Float] = [0.6274, 0.3293, 0.0433, 0.0691, 0.9195, 0.0114, 0.0164, 0.0880, 0.8956]
    let red = [rec2020FromSRGB[0], rec2020FromSRGB[3], rec2020FromSRGB[6]]
    f.picture = Decoded(w: 2, h: 2, rgb: [Float]((0..<4).flatMap { _ in red }))
    #expect(clipped(0, 0) == false, "0.63 passes for a measurement in Rec. 2020")
    f.clipSpace = [1.6605, -0.5876, -0.0728, -0.1246, 1.1329, -0.0083, -0.0182, -0.1006, 1.1187]
    #expect(clipped(0, 0) == true)
    // Not a number: no measurement.
    f.clipSpace = nil
    f.picture = Decoded(w: 2, h: 2, rgb: [Float](repeating: .nan, count: 12))
    #expect(clipped(0, 0) == true)
}

/// A pixel every frame saturated at keeps the darkest frame's value, whichever order the frames come in; one the
/// darkest frame doesn't see keeps the next darkest's (the server's keeps nothing there).
@Test func whatNoFrameMeasuredFallsBackToTheDarkestFrame() {
    let n = 8
    func make(_ v: Float) -> Decoded { Decoded(w: n, h: n, rgb: [Float](repeating: v, count: n * n * 3)) }
    // A light at 40 × the reference's white: the frames at +0, −2 and −4 EV all read their white.
    let bright = HDR.Frame(picture: make(1), scale: 1, gain: 1e-4, read: 1e-7)
    let middle = HDR.Frame(picture: make(1), scale: 4, gain: 1e-4, read: 1e-7)
    // The darkest moved: it sees the right half only.
    let dark = HDR.Frame(picture: make(1), scale: 16, gain: 1e-4, read: 1e-7, fromRef: Homography([1, 0, -4, 0, 1, 0, 0, 0, 1]))
    for order in [[bright, middle, dark], [dark, middle, bright], [middle, dark, bright]] {
        var acc = HDR.Accum(w: n, h: n)
        for f in order { acc.add(f) }
        let (out, fell) = acc.finish()
        #expect(fell == n * n)
        #expect(out[(3 * n + 6) * 3] == 16, "the darkest frame's where it sees")
        #expect(out[(3 * n + 1) * 3] == 4, "the next darkest's where it doesn't: \(out[(3 * n + 1) * 3])")
    }
}

/// The exposure step between two frames is what the pictures say, not what EXIF says: here 1.9 stops, through a
/// shift, with a part of the brighter frame saturated.
@Test func theExposureStepIsMeasured() throws {
    let (w, h) = (320, 200)
    let scene = card(w, h, seed: 3).map { $0 * 1.5 }
    let step = pow(2.0, 1.9)
    let shift = Homography([1, 0, 3, 0, 1, -2, 0, 0, 1])
    let bright = scene.map { min($0, 1) }
    var dark = [Float](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w { dark[y * w + x] = bilinear(scene, w, h, Double(x) - 3, Double(y) + 2) / Float(step) } }
    let a = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(bright)), scale: 1, gain: 0, read: 0)
    let b = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(dark)), scale: 1, gain: 0, read: 0, fromRef: shift.betweenCentres)
    let measured = try #require(HDR.measuredRatio(a, b, w: w, h: h))
    #expect(abs(log2(measured) - 1.9) < 0.02, "\(log2(measured)) stops measured")
    // Too few pixels well exposed in both: no measurement.
    let black = HDR.Frame(picture: Decoded(w: w, h: h, rgb: [Float](repeating: 0.001, count: w * h * 3)), scale: 1, gain: 0, read: 0)
    #expect(HDR.measuredRatio(a, black, w: w, h: h) == nil)
}

@Test func halfFloatsAreTheirBits() {
    #expect(Half.float(0x3C00) == 1 && Half.float(0x4000) == 2 && Half.float(0x3800) == 0.5 && Half.float(0xC000) == -2)
    #expect(Half.float(0x0001) == 1.0 / 16_777_216)
    #expect(Half.bits(1) == 0x3C00 && Half.bits(-2) == 0xC000 && Half.bits(0) == 0)
    #expect(Half.bits(.infinity) == 0x7C00 && Half.bits(1e9) == 0x7C00)
    #expect(Half.float(Half.bits(.nan)).isNaN)
    // Every finite half goes to a float and back; positive halves order as their bits do.
    for h in stride(from: UInt16(0), to: 0x7C00, by: 7) {
        #expect(Half.bits(Half.float(h)) == h)
        #expect(Half.float(h) < Half.float(h + 1))
    }
    #expect(abs(Half.float(Half.bits(0.1234)) - 0.1234) < 0.1234 / 2048)
}
