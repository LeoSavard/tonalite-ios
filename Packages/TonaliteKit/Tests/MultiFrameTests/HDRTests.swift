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
    // The middle frame is the reference, then the darker one, then the brighter.
    var acc = HDR.Accum(w: w, h: h)
    acc.add(frame(frames[1]))
    var anchor = HDR.Anchor(frame(frames[1]))
    for f in [frames[0], frames[2]] {
        acc.add(frame(f), anchor: &anchor)
        anchor.measures(frame(f))
    }
    let (merged, fell) = acc.finish()
    #expect(fell == 0, "every pixel was measured by some frame")
    #expect(Double(acc.dropped) < 0.005 * Double(acc.measured), "nothing moved: \(acc.dropped) of \(acc.measured) dropped")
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

/// The picture is the reference's moment: what is in another frame only is left out, whole, and what is in the
/// reference stays, whole. Where the reference is blown out, a darker frame gives what was there, unless something
/// else was before it by then.
@Test func aPlaceIsTheReferencesMoment() {
    let n = 64
    let (gain, read) = (1e-4, 1e-7)
    /// `level` everywhere, and `thing` in a square: what a frame of exposure `k` made of them.
    func make(_ k: Double, _ level: Double, thing: Double? = nil) -> HDR.Frame {
        var rgb = [Float](repeating: Float(min(level * k, 1)), count: n * n * 3)
        if let thing { for y in 20..<40 { for x in 20..<40 { for c in 0..<3 { rgb[(y * n + x) * 3 + c] = Float(min(thing * k * (c == 0 ? 1 : 0.9), 1)) } } } }
        return HDR.Frame(picture: Decoded(w: n, h: n, rgb: rgb), scale: 1 / k, gain: gain, read: read)
    }
    func merge(_ reference: HDR.Frame, _ others: [HDR.Frame]) -> (rgb: [Float], accum: HDR.Accum) {
        var acc = HDR.Accum(w: n, h: n)
        acc.add(reference)
        var anchor = HDR.Anchor(reference)
        for f in others { acc.add(f, anchor: &anchor); anchor.measures(f) }
        return (acc.finish().rgb, acc)
    }
    func all(_ rgb: [Float], _ want: (Int, Int, Int) -> Double, within: Double) -> Bool {
        (0..<(n * n * 3)).allSatisfy { abs(Double(rgb[$0]) - want($0 / 3 % n, $0 / 3 / n, $0 % 3)) < within * want($0 / 3 % n, $0 / 3 / n, $0 % 3) }
    }
    func inside(_ x: Int, _ y: Int) -> Bool { x >= 20 && x < 40 && y >= 20 && y < 40 }

    // In the darker frame, and in the brighter one: nothing of it in any pixel, in any colour.
    for (dark, bright) in [(0.5, nil), (nil, 0.4), (0.5, 0.1)] as [(Double?, Double?)] {
        let (rgb, acc) = merge(make(1, 0.2), [make(0.5, 0.2, thing: dark), make(2, 0.2, thing: bright)])
        #expect(all(rgb, { _, _, _ in 0.2 }, within: 1e-3))
        #expect(acc.dropped >= 400 * ((dark != nil ? 1 : 0) + (bright != nil ? 1 : 0)) && acc.fell == 0, "\(acc.dropped) dropped")
    }
    // In the reference: there, its edges and its colours as they were.
    let (kept, _) = merge(make(1, 0.2, thing: 0.6), [make(0.5, 0.2), make(2, 0.2)])
    #expect(all(kept, { x, y, c in inside(x, y) ? 0.6 * (c == 0 ? 1 : 0.9) : 0.2 }, within: 1e-3))
    // A sky at three times the reference's white: the darker frame's, whose own white is over it.
    let (sky, blown) = merge(make(1, 3), [make(0.25, 3)])
    #expect(all(sky, { _, _, _ in 3 }, within: 1e-3) && blown.fell == 0 && blown.dropped == 0)
    // Something dark before it in the darker frame only: not that, the reference's white; the sky around it.
    let (bird, held) = merge(make(1, 3), [make(0.25, 3, thing: 0.1)])
    #expect(bird[(30 * n + 30) * 3 + 1] == 1 && abs(bird[(5 * n + 5) * 3 + 1] - 3) < 3e-3, "\(bird[(30 * n + 30) * 3 + 1])")
    #expect(held.fell >= 400 && held.fell < 600, "\(held.fell) pixels fell back")
    // What the darker frame measured there is what a frame darker still is held against.
    let (third, _) = merge(make(1, 3), [make(0.25, 3), make(0.0625, 3, thing: 8)])
    #expect(all(third, { _, _, _ in 3 }, within: 2e-3))
}

/// A frame that lies a pixel or two off its homography, more on one side than on the other, is placed: what a hand
/// does to a scene that is not all as far away.
@Test func aFrameIsPlacedBesideItsHomography() {
    let (w, h, fine) = (640, 448, 2)
    let scene = gauss(card(w * fine, h * fine, seed: 41, count: 1500, radius: (4, 30)).map { 0.05 + 0.4 * $0 }, w * fine, h * fine, sigma: 2)
    func shift(_ x: Int) -> Double { 0.4 + 1.8 * Double(x) / Double(w) }
    var rng = Rng(s: 3)
    let (gain, read) = (1e-4, 1e-7)
    func noisy(_ v: Float) -> Float { v + Float((gain * Double(v) + read).squareRoot() * rng.n()) }
    func at(_ x: Double, _ y: Double) -> Float { bilinear(scene, w * fine, h * fine, x * Double(fine) + 0.5, y * Double(fine) + 0.5) }
    var (still, moved) = ([Float](repeating: 0, count: w * h), [Float](repeating: 0, count: w * h))
    for y in 0..<h {
        for x in 0..<w {
            still[y * w + x] = noisy(at(Double(x), Double(y)))
            // What the reference has at x, this frame has at x + the shift there.
            moved[y * w + x] = noisy(at(Double(x) - shift(x), Double(y) + 0.7))
        }
    }
    let reference = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(still)), scale: 1, gain: gain, read: read)
    let other = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(moved)), scale: 1, gain: gain, read: read)
    let anchor = HDR.Anchor(reference)
    let moves = HDR.moves(other, anchor: anchor)
    var off: [Double] = []
    for y in stride(from: 30, to: h - 30, by: 20) {
        for x in stride(from: 30, to: w - 30, by: 20) {
            let m = moves.at(x, y)
            off.append(hypot(Double(m.x) - shift(x), Double(m.y) + 0.7))
        }
    }
    off.sort()
    print("moves off by \(off[off.count / 2]) px in the middle, \(off[off.count * 95 / 100]) at the 95th centile")
    // To a sixth of a pixel, and towards whole pixels: the bowls are read at whole-pixel moves.
    #expect(off[off.count / 2] < 0.15 && off[off.count * 95 / 100] < 0.2)
    // So far fewer of its samples are taken for a thing that moved.
    func dropped(_ moves: HDR.Moves?) -> Int {
        var acc = HDR.Accum(w: w, h: h), held = anchor
        acc.add(reference)
        acc.add(other, anchor: &held, moves: moves)
        return acc.dropped
    }
    #expect(dropped(moves) * 4 < dropped(nil), "\(dropped(moves)) against \(dropped(nil))")
}

/// A sensor that bends from 0.7 of its white is found out by the frame that let in less, and one that doesn't is not.
@Test func whereAFrameStopsBeingLinearIsMeasured() {
    let (w, h) = (400, 300)
    let scene = card(w, h, seed: 13, count: 900, radius: (4, 30)).map { 0.03 + 0.95 * $0 }
    func bent(_ v: Float) -> Float { v < 0.7 ? v : 0.7 + (v - 0.7) * 0.4 }
    let dark = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(scene.map { $0 / 4 })), scale: 4, gain: 0, read: 0)
    let bright = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(scene.map(bent))), scale: 1, gain: 0, read: 0)
    let straight = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(scene)), scale: 1, gain: 0, read: 0)
    let from = HDR.linearTo(bright, dark, w: w, h: h)
    #expect(from != nil && abs(from! - 0.7) < 0.051, "\(String(describing: from))")
    #expect(HDR.linearTo(straight, dark, w: w, h: h) == nil)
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

/// Where the decode flags a pixel clipped (the server's ingest's alpha: what it rebuilt), the merge takes it for
/// saturated whatever its value, as the server's does (crates/merge: `clipped || v ≥ NEAR_WHITE`): the flag comes
/// from the decode's alpha (`Photo.read`), a reduced pixel clipped where any of its own is, and a value the ingest
/// rebuilt under near-white is not averaged in with the frames that measured it.
@Test func whatTheDecodeFlaggedClippedMeasuredNothing() throws {
    let (w, h) = (8, 6)
    // A dark frame (scale 2) whose pixel (2, 2) was rebuilt at 0.7, under near-white; the truth there is 0.3 of it.
    var flags = [Bool](repeating: false, count: w * h)
    flags[2 * w + 2] = true
    var rgb = [Float](repeating: 0.15, count: w * h * 3)
    for c in 0..<3 { rgb[(2 * w + 2) * 3 + c] = 0.7 }
    let photo = Photo(name: "dark", width: w, height: h, rgb: rgb, clipped: flags)
    let picture = try photo.decoded(longEdge: 8)
    #expect(picture.clipped != nil)
    func sampled(_ f: HDR.Frame, _ x: Double, _ y: Double) -> Bool? {
        f.picture.rgb.withUnsafeBufferPointer { p in
            Half.values.withUnsafeBufferPointer { HDR.Sampler(f, rgb: p, values: $0).sample(x, y)?.clipped }
        }
    }
    let dark = HDR.Frame(picture: picture, scale: 2, gain: 1e-4, read: 1e-7)
    #expect(sampled(dark, 2, 2) == true, "0.7 is under 95 %, but rebuilt")
    #expect(sampled(dark, 1.5, 1.5) == true, "a sample that touches a flagged pixel measured nothing")
    #expect(sampled(dark, 4, 2) == false && sampled(dark, 2, 3.5) == false)
    // Unflagged, the same values are a measurement.
    #expect(sampled(HDR.Frame(picture: try Photo(name: "dark", width: w, height: h, rgb: rgb).decoded(longEdge: 8), scale: 2, gain: 1e-4, read: 1e-7), 2, 2) == false)
    #expect(try Photo(name: "dark", width: w, height: h, rgb: rgb).decoded(longEdge: 8).clipped == nil, "no flag, no mask")
    // Read at half its size, the 2 × 2 block the flagged pixel is in is clipped, the others not.
    let half = try photo.decoded(longEdge: 4)
    #expect(half.w == 4 && half.h == 3)
    let reduced = HDR.Frame(picture: half, scale: 2, gain: 1e-4, read: 1e-7)
    #expect(sampled(reduced, 1, 1) == true && sampled(reduced, 3, 1) == false && sampled(reduced, 3, 0) == false)

    // Merged with a bright frame (scale 1) that measured 0.3 there: the merge is 0.3, not pulled toward 1.4.
    let bright = HDR.Frame(picture: Decoded(w: w, h: h, rgb: [Float](repeating: 0.3, count: w * h * 3)), scale: 1, gain: 1e-4, read: 1e-7)
    var acc = HDR.Accum(w: w, h: h)
    acc.add(dark)
    acc.add(bright)
    let (out, fell) = acc.finish()
    #expect(fell == 0)
    #expect(abs(out[(2 * w + 2) * 3 + 1] - 0.3) < 1e-3, "the flagged pixel merged to \(out[(2 * w + 2) * 3 + 1])")
    // Where only the flagged frame sees it, it is what the pixel falls back to, as any saturated sample: the four
    // pixels whose bilinear taps reach it (the server tests all four taps too).
    var alone = HDR.Accum(w: w, h: h)
    alone.add(dark)
    #expect(alone.finish().fell == 4)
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
    // Nearly all of the picture says it; of two pictures that have nothing to do with each other, no such part does.
    #expect(try #require(HDR.measuredStep(a, b, w: w, h: h)).share > 0.8)
    let another = HDR.Frame(picture: Decoded(w: w, h: h, rgb: grey3(card(w, h, seed: 77).map { $0 / Float(step) })), scale: 1, gain: 0, read: 0)
    #expect(try #require(HDR.measuredStep(a, another, w: w, h: h)).share < 0.5)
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
