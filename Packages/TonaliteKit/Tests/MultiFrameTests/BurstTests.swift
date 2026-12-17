// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A burst through the HDR merge (docs/PHOTO-MODE.md, "Brackets and bursts"): frames of one exposure are the same
// merge with every scale at 1, an inverse-variance mean, which for equal noise is the plain mean: its noise falls as
// 1/√N. What a burst has of its own (`Bracket.merge`'s burst rules): the sharpest of its first frames is the
// reference, and every other frame's samples are tested against that frame, so that what moved in one frame is left
// out whatever its contrast. The phone's own tests: the server has no burst.

import Foundation
import Testing
@testable import MultiFrame

/// A frame of a scene's radiance at one exposure, with a sensor's noise (σ² = gain·v + read), each channel its own.
private func noisy(_ radiance: [Float], tint: [Float], rng: inout Rng, gain: Double, read: Double) -> [Float] {
    var rgb = [Float](repeating: 0, count: radiance.count * 3)
    for (i, r) in radiance.enumerated() {
        for c in 0..<3 {
            let v = Double(r * tint[c])
            rgb[i * 3 + c] = Float(min(v + (gain * v + read).squareRoot() * rng.n(), 1))
        }
    }
    return rgb
}

/// A small move of the hand between two frames of a burst: `dx`, `dy` pixels and a turn of `degrees` about the
/// middle of a `w × h` frame.
private func hand(_ w: Int, _ h: Int, dx: Double, dy: Double, degrees: Double) -> Homography {
    let t = degrees * Double.pi / 180
    let (cx, cy) = (Double(w) / 2, Double(h) / 2)
    return Homography([cos(t), -sin(t), cx - cos(t) * cx + sin(t) * cy + dx,
                       sin(t), cos(t), cy - sin(t) * cx - cos(t) * cy + dy, 0, 0, 1])
}

/// A disc of `radius` at (`px`, `py`), `factor` times what is there.
private func disc(_ radiance: inout [Float], w: Int, at px: Int, _ py: Int, radius: Int, factor: Float) {
    for y in (py - radius)..<(py + radius) {
        for x in (px - radius)..<(px + radius) where (x - px) * (x - px) + (y - py) * (y - py) < radius * radius {
            radiance[y * w + x] *= factor
        }
    }
}

/// Eight frames of one exposure, each with its own noise, the first and third a little shaken, and a thing in one
/// frame only, twice: a brighter one in the sixth, a darker one in the seventh. Held by hand, each frame is a few
/// pixels and a fraction of a degree off the others; on a tripod, none is. Merged: a burst, its reference the
/// sharp second frame, every scale 1, the noise where the scene is plain one frame's over √8, and the things left
/// out.
@Test(arguments: [true, false])
func aBurstComesOutWithItsNoiseOverTheRootOfItsFrames(heldByHand: Bool) throws {
    let (w, h, fine, n) = (640, 448, 3, 8)
    // A scene as a lens gives it: its edges a pixel soft.
    let scene = gauss(card(w * fine, h * fine, seed: 11, count: 700, radius: (9, 70)).map { 0.02 + 0.5 * $0 }, w * fine, h * fine, sigma: 2.4)
    let tint: [Float] = [1, 0.9, 0.7]
    let (gain, read) = (4e-4, 1e-6)
    let moves: [(Double, Double, Double)] = [(1.2, 2.7, 0.03), (0, 0, 0), (-3.1, 0.6, -0.08), (2.3, -1.4, 0.05), (0.7, 0.2, 0),
                                             (-1.7, -2.2, 0.1), (3.6, 1.1, -0.04), (-0.4, 3.3, 0.06)]
    var rng = Rng(s: 2026)
    let truth = frame(of: scene, fine: fine, w: w, h: h)
    // The things, each on a plain place: in the sixth frame half as bright again, in the seventh a third as bright.
    let things = [(frame: 5, x: 430, y: 300, factor: Float(1.5)), (frame: 6, x: 200, y: 130, factor: Float(0.35))]
    var photos: [Photo] = []
    for k in 0..<n {
        let (dx, dy, turn) = moves[k]
        var radiance = heldByHand && k != 1 ? frame(of: scene, fine: fine, w: w, h: h, view: hand(w, h, dx: dx, dy: dy, degrees: turn)) : truth
        // The first and the third shaken: a pixel's blur.
        if k == 0 || k == 2 { radiance = gauss(radiance, w, h, sigma: 1) }
        for t in things where t.frame == k { disc(&radiance, w: w, at: t.x, t.y, radius: 16, factor: t.factor) }
        // One exposure for all: 1/120 s at ISO 400.
        photos.append(Photo(name: "frame \(k)", width: w, height: h, rgb: noisy(radiance, tint: tint, rng: &rng, gain: gain, read: read),
                            light: 400.0 / 120))
    }
    let dir = try scratch("burst")
    defer { try? FileManager.default.removeItem(at: dir) }
    var said: [String] = []
    let start = Date()
    let merged = try Bracket.merge(photos, to: dir.appendingPathComponent("merged.dng")) { what, _ in
        if said.last != what { said.append(what) }
    }
    print(String(format: "burst %@ merged in %.1f s", heldByHand ? "held by hand" : "on a tripod", Date().timeIntervalSince(start)))
    print(merged.notes.joined(separator: "\n"))
    // One pass: nothing to remove ghosts from after.
    #expect(said == ["Reading the photos", "Aligning", "Merging", "Writing"])
    #expect(merged.burst && merged.reference == 1, "the reference is frame \(merged.reference)")
    #expect(merged.notes[0].contains("Burst merge of 8 photos") && merged.notes[0].contains("the reference frame 1"))
    #expect(merged.aligned.allSatisfy { $0 })
    // One exposure: every frame's measured step is next to nothing.
    #expect(merged.scales.allSatisfy { abs($0 - 1) < 0.005 }, "\(merged.scales)")
    #expect(merged.width == w && merged.height == h && merged.fell == 0)

    let file = try readLinearDNG(dir.appendingPathComponent("merged.dng"))
    #expect(file.notes.contains("Burst merge of 8 photos"))
    let unit = pow(2, file.baselineExposure)
    // The noise where the scene is plain (its truth within 2 % over the 5 × 5 pixels around), away from the things
    // and the borders: the error over what one frame's noise is there.
    var (sum, bias, count) = (0.0, 0.0, 0)
    for y in stride(from: 12, to: h - 12, by: 2) {
        for x in stride(from: 12, to: w - 12, by: 2) {
            if things.contains(where: { ($0.x - x) * ($0.x - x) + ($0.y - y) * ($0.y - y) < 30 * 30 }) { continue }
            let t = truth[y * w + x]
            var flat = true
            for j in -2...2 { for i in -2...2 where abs(truth[(y + j) * w + x + i] - t) > 0.02 * t { flat = false } }
            guard flat else { continue }
            for c in 0..<3 {
                let want = Double(t * tint[c])
                let sigma = (gain * want + read).squareRoot()
                let got = Double(file.rgb[(y * w + x) * 3 + c] * unit)
                sum += (got - want) * (got - want) / (sigma * sigma)
                bias += (got - want) / sigma
                count += 1
            }
        }
    }
    let noise = (sum / Double(count)).squareRoot(), root = 1 / Double(n).squareRoot()
    print(String(format: "burst of %d %@: noise %.3f of one frame's where plain (1/√%d is %.3f), mean error %+.3f of it, over %d values; %d of %d samples dropped (%.2f %%)",
                 n, heldByHand ? "held by hand" : "on a tripod", noise, n, root, bias / Double(count), count, merged.dropped, merged.measured,
                 100 * Double(merged.dropped) / Double(merged.measured)))
    #expect(count > 20_000)
    if heldByHand {
        // A frame moved by part of a pixel is read between its pixels, which averages their noise too: a frame
        // half a pixel off each way gives a quarter of its variance. So less than 1/√8, and not by much.
        #expect(noise < 1.03 * root && noise > 0.6 * root, "noise \(noise) of one frame's")
    } else {
        #expect(abs(noise / root - 1) < 0.05, "noise \(noise) of one frame's, 1/√8 is \(root)")
    }
    #expect(abs(bias / Double(count)) < 0.1, "the mean is \(bias / Double(count)) of a frame's noise off")
    // Where each thing was: what was behind it.
    for t in things {
        var (sum, m) = (0.0, 0)
        for y in (t.y - 9)..<(t.y + 9) { for x in (t.x - 9)..<(t.x + 9) { sum += Double(file.rgb[(y * w + x) * 3 + 1] * unit / (truth[y * w + x] * tint[1])); m += 1 } }
        #expect(abs(sum / Double(m) - 1) < 0.01, "where frame \(t.frame)'s thing was (× \(t.factor)): \(sum / Double(m)) of what was behind it")
    }
    // The things' own samples, and little else: a soft edge a frame saw from part of a pixel away.
    #expect(merged.dropped > 2 * 600 && Double(merged.dropped) < 0.02 * Double(merged.measured), "\(merged.dropped) of \(merged.measured) samples dropped")
}

/// At a low ISO a thing in one frame of eight moves the frames' mean by more than a frame's noise allows: tested
/// against the mean (the bracket's two passes), every frame's sample is dropped there, the thing's and the others'
/// alike, and the pixel is left to whichever frame the merge falls back to. (A dark thing most of all: the mean
/// weighs each sample by the inverse of its variance, which is least for the darkest.) A burst is tested against
/// its reference frame: the thing in another frame is left out, and the thing in the reference frame stays, whole.
@Test func whatMovedInABurstIsLeftOutWhateverItsContrast() throws {
    let (w, h, n) = (480, 320, 8)
    let scene = gauss(card(w, h, seed: 23, count: 300, radius: (6, 40)).map { 0.05 + 0.4 * $0 }, w, h, sigma: 1)
    let (gain, read) = (2e-5, 2e-7)
    let things = [(frame: 0, x: 110, y: 90, factor: Float(1.6)), (frame: 4, x: 250, y: 170, factor: Float(1.6)), (frame: 6, x: 380, y: 240, factor: Float(0.35))]
    var plain = scene
    // Three plain places for them.
    for t in things { for y in (t.y - 30)..<(t.y + 30) { for x in (t.x - 30)..<(t.x + 30) { plain[y * w + x] = 0.2 } } }
    var rng = Rng(s: 77)
    var pictures: [[Float]] = []
    for k in 0..<n {
        // The second and third a little shaken: the first is the reference.
        var radiance = k == 1 || k == 2 ? gauss(plain, w, h, sigma: 1) : plain
        for t in things where t.frame == k { disc(&radiance, w: w, at: t.x, t.y, radius: 14, factor: t.factor) }
        pictures.append(noisy(radiance, tint: [1, 1, 1], rng: &rng, gain: gain, read: read))
    }
    func middle(_ rgb: [Float], _ t: (frame: Int, x: Int, y: Int, factor: Float), times k: Float = 1) -> Double {
        var (sum, m) = (0.0, 0)
        for y in (t.y - 8)..<(t.y + 8) { for x in (t.x - 8)..<(t.x + 8) { sum += Double(rgb[(y * w + x) * 3 + 1] * k); m += 1 } }
        return sum / Double(m)
    }

    // As a bracket's two passes would have it: every sample against the frames' mean.
    var mean = HDR.Accum(w: w, h: h)
    let frames = pictures.map { HDR.Frame(picture: Decoded(w: w, h: h, rgb: $0), scale: 1, gain: gain, read: read) }
    for f in frames { mean.add(f) }
    let estimate = mean.estimate()
    mean.reset()
    for f in frames { mean.add(f, estimate: estimate) }
    // Of the dark thing's 615 pixels, how many no frame is kept for.
    let (against, _) = mean.finish()
    var lost = 0
    let dark = things[2]
    for y in (dark.y - 14)..<(dark.y + 14) {
        for x in (dark.x - 14)..<(dark.x + 14) where (x - dark.x) * (x - dark.x) + (y - dark.y) * (y - dark.y) < 196 {
            // Fallen back to one frame: the first's value, exactly.
            if against[(y * w + x) * 3 + 1] == Half.float(Half.bits(pictures[0][(y * w + x) * 3 + 1])) { lost += 1 }
        }
    }
    print("against the mean: \(lost) of the dark thing's pixels are one frame's alone, every sample dropped")
    #expect(lost > 500, "\(lost) pixels fell back")

    let photos = pictures.enumerated().map { Photo(name: "frame \($0)", width: w, height: h, rgb: $1, light: 100.0 / 250) }
    let dir = try scratch("burst-ghosts")
    defer { try? FileManager.default.removeItem(at: dir) }
    let merged = try Bracket.merge(photos, to: dir.appendingPathComponent("merged.dng"))
    print(merged.notes.joined(separator: "\n"))
    #expect(merged.burst && merged.reference == 0 && merged.fell == 0)
    let file = try readLinearDNG(dir.appendingPathComponent("merged.dng"))
    let unit = pow(2, file.baselineExposure)
    // In the reference: kept, and as noisy there as one frame is. In another frame: left out.
    #expect(abs(middle(file.rgb, things[0], times: unit) - 0.32) < 0.004, "the reference's own thing: \(middle(file.rgb, things[0], times: unit))")
    #expect(abs(middle(file.rgb, things[1], times: unit) - 0.2) < 0.002, "where frame 4's thing was: \(middle(file.rgb, things[1], times: unit))")
    #expect(abs(middle(file.rgb, things[2], times: unit) - 0.2) < 0.002, "where frame 6's thing was: \(middle(file.rgb, things[2], times: unit))")
    // What was dropped: the things, seven frames' samples where the reference has one and one frame's where
    // another has; and along the scene's edges the two shaken frames' samples, which at this noise are plainly not
    // what the sharp reference saw: they don't soften it.
    #expect(merged.dropped > 9 * 500 && Double(merged.dropped) < 0.05 * Double(merged.measured), "\(merged.dropped) of \(merged.measured) samples dropped")
}

/// Photos two stops apart are a bracket, photos of one exposure a burst, photos a quarter of a stop apart (the
/// camera's own exposure drifting between photos taken one by one) a burst still; photos that state no exposure
/// are never one. And where a burst's reference measured nothing, the other frames' samples are kept.
@Test func photosOfOneExposureAreABurst() throws {
    let (w, h) = (320, 240)
    let scene = gauss(card(w, h, seed: 3, count: 200, radius: (5, 30)).map { 0.05 + 0.5 * $0 }, w, h, sigma: 1)
    var rng = Rng(s: 9)
    func photos(_ lights: [Double?]) -> [Photo] {
        lights.enumerated().map { i, light in
            let k = Float(light ?? 1)
            return Photo(name: "\(i)", width: w, height: h, rgb: noisy(scene.map { $0 * k }, tint: [1, 1, 1], rng: &rng, gain: 2e-4, read: 4e-7), light: light)
        }
    }
    let dir = try scratch("burst-or-bracket")
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appendingPathComponent("merged.dng")
    #expect(try Bracket.merge(photos([1, 1, 1, 1]), to: out).burst)
    let lights = [1, 1.19, 0.84]
    let drifting = try Bracket.merge(photos(lights), to: out)
    // Each frame's scale is what the reference let in over what it did.
    #expect(drifting.burst && (0..<3).allSatisfy { abs(drifting.scales[$0] * lights[$0] / lights[drifting.reference] - 1) < 0.01 }, "\(drifting.scales)")
    let bracket = try Bracket.merge(photos([0.25, 1, 1.2]), to: out)
    #expect(!bracket.burst && bracket.notes[0].contains("HDR merge of 3 photos"))
    #expect(try !Bracket.merge(photos([nil, nil, nil]), to: out).burst)

    // The anchor: the reference's own values, and infinity where it is saturated; a sample there is kept.
    var first = [Float](repeating: 0.5, count: 4 * 4 * 3)
    for c in 0..<3 { first[c] = 0.99 }
    let reference = HDR.Frame(picture: Decoded(w: 4, h: 4, rgb: first), scale: 1, gain: 1e-4, read: 1e-7)
    let anchor = HDR.anchor(reference)
    #expect(anchor[0] == 0x7C00 && Half.float(anchor[3]) == 0.5)
    var accum = HDR.Accum(w: 4, h: 4)
    accum.add(reference)
    var other = [Float](repeating: 0.5, count: 4 * 4 * 3)
    for c in 0..<3 { (other[c], other[3 + c]) = (0.9, 0.9) }     // under white where the reference clipped; and a ghost
    accum.add(HDR.Frame(picture: Decoded(w: 4, h: 4, rgb: other), scale: 1, gain: 1e-4, read: 1e-7), estimate: anchor, anchorNoise: (1e-4, 1e-7))
    let (rgb, fell) = accum.finish()
    #expect(fell == 0 && abs(rgb[0] - 0.9) < 1e-3 && abs(rgb[3] - 0.5) < 1e-3 && accum.dropped == 1, "\(rgb[0]), \(rgb[3]), \(accum.dropped) dropped")
}
