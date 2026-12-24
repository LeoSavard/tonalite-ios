// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The HDR merge whole, on made-up photos (tonality-editor's `merge_bracket`, crates/devtools/src/merge.rs, has no
// test of its own): a bracket held by hand merges back to the radiance it was made from, and what moved between
// its frames is left out.

import Foundation
import Testing
@testable import MultiFrame

/// A frame of a scene's radiance (three channels of `tint`), exposed `k` times the reference's, with the noise of
/// a sensor (σ² = gain·v + read), clipped at its white, then as a decode that states `white` gives it.
private func exposed(_ radiance: [Float], tint: [Float], k: Double, white: Float, rng: inout Rng,
                     gain: Double = 2e-4, read: Double = 4e-7) -> [Float] {
    var rgb = [Float](repeating: 0, count: radiance.count * 3)
    for (i, r) in radiance.enumerated() {
        for c in 0..<3 {
            let v = Double(r * tint[c]) * k
            rgb[i * 3 + c] = Float(min(v + (gain * v + read).squareRoot() * rng.n(), 1)) * white
        }
    }
    return rgb
}

/// A bracket of a known radiance, two stops either side of its middle, each frame clipped at its white, the
/// outer two held a few pixels and a fraction of a degree off, their real steps a little off what they state:
/// merged, it is the radiance again, the highlights the middle frame clipped included.
@Test func aBracketHeldByHandMergesBackToItsRadiance() throws {
    let (w, h, fine) = (640, 448, 3)
    let scene = card(w * fine, h * fine, seed: 5, count: 900, radius: (9, 60)).map { 3.4 * $0 * $0 }
    let tint: [Float] = [1, 0.8, 0.6]
    let white: Float = 2.2
    // The frames: what each recorded of the light, what its EXIF states, and where it looked.
    let turn = 0.2 * Double.pi / 180
    let (cx, cy) = (Double(w) / 2, Double(h) / 2)
    let dark = Homography([cos(turn), -sin(turn), cx - cos(turn) * cx + sin(turn) * cy + 3.3,
                           sin(turn), cos(turn), cy - sin(turn) * cx - cos(turn) * cy - 2.1, 0, 0, 1])
    let bright = Homography([1.002, 0, -4.2, 0, 1.002, 1.7, 0, 0, 1])
    let frames: [(k: Double, stated: Double, view: Homography)] = [(0.26, 0.25, dark), (1, 1, .identity), (3.8, 4, bright)]
    var rng = Rng(s: 99)
    let truth = frame(of: scene, fine: fine, w: w, h: h)
    var photos: [Photo] = []
    for (i, f) in frames.enumerated() {
        let radiance = i == 1 ? truth : frame(of: scene, fine: fine, w: w, h: h, view: f.view)
        photos.append(Photo(name: "frame \(i)", width: w, height: h,
                            rgb: exposed(radiance, tint: tint, k: f.k, white: white, rng: &rng, gain: 5e-5, read: 1e-7),
                            light: f.stated, white: white))
    }
    let dir = try scratch("bracket")
    defer { try? FileManager.default.removeItem(at: dir) }
    var said: [String] = []
    let start = Date()
    let merged = try Bracket.merge(photos, to: dir.appendingPathComponent("merged.dng")) { what, _ in
        if said.last != what {
            said.append(what)
            print(String(format: "  %@ from %.2f s", what, Date().timeIntervalSince(start)))
        }
    }
    print(String(format: "bracket merged in %.1f s", Date().timeIntervalSince(start)))
    print(merged.notes.joined(separator: "\n"))
    #expect(said == ["Reading the photos", "Aligning", "Merging", "Writing"])
    #expect(merged.reference == 1 && merged.aligned == [true, true, true])
    #expect(merged.width == w && merged.height == h)
    // Each frame's scale is what it recorded, not what it stated.
    #expect(abs(merged.scales[0] * 0.26 - 1) < 0.015 && abs(merged.scales[2] * 3.8 - 1) < 0.015, "\(merged.scales)")
    #expect(merged.notes[0].contains("the reference frame 1"))

    // The file: 1.0 its white; its BaselineExposure brings the reference's white back to what its decode stated.
    let file = try readLinearDNG(dir.appendingPathComponent("merged.dng"))
    #expect(file.w == w && file.h == h && abs(file.baselineExposure - merged.baselineExposure) < 1e-3)
    #expect(file.notes.contains("HDR merge of 3 photos"))
    let unit = pow(2, file.baselineExposure) / white    // a file's value → the reference's whites
    // The merge's peak at 85 % of the file's white: under where the editor's decode takes a value for clipped.
    #expect(abs(unit * Bracket.peakShare - merged.peak) < 2e-3 * merged.peak && merged.peak > 2.5, "the merge's peak \(merged.peak), the file's white \(unit)")
    #expect(Bracket.headroom(peak: 0.5, white: 2.2) == 1 && Bracket.headroom(peak: 1e6, white: 2) == 128)
    // Against the radiance, and beside the middle frame alone (its own values, where it did not clip).
    var lit: [Double] = [], highlights: [Double] = [], shadows: [Double] = [], shadowsAlone: [Double] = []
    let middle = photos[1]
    let alone = try middle.decoded(longEdge: .max)
    for y in stride(from: 14, to: h - 14, by: 3) {
        for x in stride(from: 14, to: w - 14, by: 3) {
            for c in 0..<3 {
                let want = Double(truth[y * w + x] * tint[c]), got = Double(file.rgb[(y * w + x) * 3 + c] * unit)
                let e = abs(got / want - 1)
                // Over the middle frame's white: clipped there and in the brighter one, measured by the darkest.
                if want > 1.1 { highlights.append(e) }
                if want > 0.05 { lit.append(e) }
                if want < 0.01 {
                    shadows.append(e)
                    shadowsAlone.append(abs(Double(Half.float(alone.rgb[(y * w + x) * 3 + c]) / white) / want - 1))
                }
            }
        }
    }
    lit.sort(); highlights.sort(); shadows.sort(); shadowsAlone.sort()
    func centile(_ v: [Double], _ p: Int) -> Double { v[min(v.count - 1, v.count * p / 100)] }
    print(String(format: "bracket: lit, median error %.2f %%, 90th centile %.1f %%, 95th %.1f %%; %d highlights over white, median %.2f %%; shadows %.1f %% (the middle frame alone %.1f %%); %d fell back, %d of %d samples dropped",
                 100 * centile(lit, 50), 100 * centile(lit, 90), 100 * centile(lit, 95), highlights.count, 100 * centile(highlights, 50),
                 100 * centile(shadows, 50), 100 * centile(shadowsAlone, 50), merged.fell, merged.dropped, merged.measured))
    // Within a hundredth for most of the picture. Its edges (a dark thing against one three hundred times
    // brighter) are where a frame moved by part of a pixel can't say what the reference's pixel held: resampled
    // alone, the brighter frame is 23 % off at the 90th centile of these pixels and 110 % at the 95th; merged, the
    // samples that disagree are dropped and the reference's own kept.
    #expect(centile(lit, 50) < 0.01, "the median is \(centile(lit, 50)) off")
    #expect(centile(lit, 90) < 0.06, "the 90th centile is \(centile(lit, 90)) off")
    #expect(centile(lit, 95) < 0.1, "the 95th centile is \(centile(lit, 95)) off")
    // The middle frame alone clips these: it could not have said.
    #expect(highlights.count > 500 && centile(highlights, 50) < 0.01, "highlights \(centile(highlights, 50)) off")
    // And the shadows are the brighter frame's, cleaner than the middle frame's.
    #expect(shadows.count > 500 && centile(shadows, 50) < 0.6 * centile(shadowsAlone, 50), "shadows \(centile(shadows, 50)) off")
    // Unmeasured: along the borders the darkest frame, moved, doesn't see, where the others saturated; and along the
    // edges of what the reference is saturated at (a quarter of this picture, in a few hundred pieces), where a pixel is
    // part highlight and the darkest frame, between its pixels, says less than the reference's white: that stays.
    #expect(merged.fell < w * h * 4 / 100, "\(merged.fell) pixels fell back")
}

/// A thing that is in the darkest frame only, or in the brightest, is left out: the merge shows what the reference
/// saw there. One in the reference is there: the picture is of its moment.
@Test func whatMovedBetweenFramesIsLeftOut() throws {
    let (w, h) = (480, 320)
    var scene = card(w, h, seed: 21, count: 500, radius: (3, 20)).map { 0.2 * $0 }
    // Three plain places, each a thing's in one frame.
    let places = [(110, 90), (250, 170), (380, 240)]
    for (px, py) in places {
        for y in (py - 30)..<(py + 30) { for x in (px - 30)..<(px + 30) { scene[y * w + x] = 0.02 } }
    }
    let exposures = [0.25, 1.0, 4.0]
    var rng = Rng(s: 7)
    var photos: [Photo] = []
    for (i, k) in exposures.enumerated() {
        var radiance = scene
        let (px, py) = places[i]
        for y in (py - 14)..<(py + 14) {
            for x in (px - 14)..<(px + 14) where (x - px) * (x - px) + (y - py) * (y - py) < 196 { radiance[y * w + x] = 0.2 }
        }
        photos.append(Photo(name: "frame \(i)", width: w, height: h, rgb: exposed(radiance, tint: [1, 1, 1], k: k, white: 1, rng: &rng), light: k))
    }
    let dir = try scratch("ghosts")
    defer { try? FileManager.default.removeItem(at: dir) }
    let merged = try Bracket.merge(photos, to: dir.appendingPathComponent("merged.dng"))
    print(merged.notes.joined(separator: "\n"))
    let file = try readLinearDNG(dir.appendingPathComponent("merged.dng"))
    let unit = pow(2, file.baselineExposure)
    for (i, (px, py)) in places.enumerated() {
        var (sum, n) = (0.0, 0)
        for y in (py - 8)..<(py + 8) { for x in (px - 8)..<(px + 8) { sum += Double(file.rgb[(y * w + x) * 3 + 1] * unit); n += 1 } }
        // 0.02 is what was behind it; the thing was at 0.2.
        let want = i == 1 ? 0.2 : 0.02
        #expect(abs(sum / Double(n) - want) < 0.02 * want, "where frame \(i)'s thing was: \(sum / Double(n))")
    }
    #expect(merged.dropped > 4 * 600, "\(merged.dropped) samples dropped")
    #expect(merged.notes.contains { $0.contains("dropped as ghosts") })
    // Away from them the frames agree: next to nothing is dropped.
    #expect(Double(merged.dropped) < 0.03 * Double(merged.measured))
}

/// An iPhone gives each frame of a bracket a part of its ISO on the sensor and states the rest (DNG's
/// BaselineExposure): what a frame recorded is not what its shutter and its ISO say. Counted, the steps are the
/// frames'; and not stated, the pictures say them, being a stop and a half from what EXIF does.
@Test func aBracketWhoseFramesHaveAGainOfTheirOwn() throws {
    // The owner's of 2026-12-24: 1/362 s at ISO 80, 1/980 at 50, 1/91 at 80, with these BaselineExposures.
    let shots = [(1 / 362.0, 80.0, 1.93607), (1 / 980.0, 50.0, 0.585802), (1 / 91.0, 80.0, 1.413229)]
    let recorded = shots.map { Photo.light(seconds: $0.0, iso: $0.1, baselineExposure: $0.2) }
    let exif = shots.map { Photo.light(seconds: $0.0, iso: $0.1) }
    #expect(abs(log2(recorded[1] / recorded[0]) + 0.76) < 0.01 && abs(log2(recorded[2] / recorded[0]) - 2.51) < 0.01)
    #expect(abs(log2(exif[1] / exif[0]) + 2.12) < 0.02 && abs(Photo.light(seconds: 0.01, iso: 100, fNumber: 2) - 0.25) < 1e-12)

    let (w, h) = (480, 320)
    let scene = gauss(card(w, h, seed: 61, count: 700, radius: (3, 25)).map { 0.004 + 0.3 * $0 }, w, h, sigma: 0.8)
    let measured = [1, 0.646, 6.0]
    var rng = Rng(s: 12)
    let frames = measured.map { exposed(scene, tint: [1, 1, 1], k: $0, white: 1, rng: &rng, gain: 5e-5, read: 1e-7) }
    let dir = try scratch("gains")
    defer { try? FileManager.default.removeItem(at: dir) }
    for light in [recorded, exif] {
        let photos = (0..<3).map { Photo(name: "frame \($0)", width: w, height: h, rgb: frames[$0], light: light[$0]) }
        let merged = try Bracket.merge(photos, to: dir.appendingPathComponent("merged.dng"))
        print(merged.notes.joined(separator: "\n"))
        #expect(merged.reference == 0 && !merged.burst)
        #expect((0..<3).allSatisfy { abs(merged.scales[$0] * measured[$0] - 1) < 0.01 }, "\(merged.scales)")
        #expect(Double(merged.dropped) < 0.01 * Double(merged.measured) && merged.fell == 0, "\(merged.dropped) of \(merged.measured) samples dropped")
    }
}

/// Photos that state no exposure are ordered and scaled by their pictures; fewer than two are refused; a result
/// larger than the budget allows is read smaller.
@Test func aBracketWithoutEXIFAndABudget() throws {
    let (w, h) = (400, 300)
    let scene = card(w, h, seed: 31, count: 500, radius: (3, 20)).map { 1.6 * $0 }
    var rng = Rng(s: 5)
    let exposures = [4.0, 0.25, 1.0]
    let photos = exposures.enumerated().map { i, k in
        Photo(name: "\(i)", width: w, height: h, rgb: exposed(scene, tint: [1, 1, 1], k: k, white: 1, rng: &rng))
    }
    let dir = try scratch("no-exif")
    defer { try? FileManager.default.removeItem(at: dir) }
    let merged = try Bracket.merge(photos, to: dir.appendingPathComponent("merged.dng"))
    print(merged.notes.joined(separator: "\n"))
    #expect(merged.reference == 2, "the median by the pictures' brightness")
    #expect(abs(merged.scales[0] * 4 - 1) < 0.02 && abs(merged.scales[1] * 0.25 - 1) < 0.02, "\(merged.scales)")
    #expect(merged.notes[0].contains("states no exposure"))
    #expect(throws: MergeFailure.tooFew("an HDR merge needs two photos")) { try Bracket.merge([photos[0]], to: dir.appendingPathComponent("one.dng")) }
    // A budget of 180 000 pixels of six bytes holds a result of 30 000: 200 × 150 of these.
    #expect(Bracket.maxPixels(budget: 120_000_000) == 20_000_000)
    let small = try Bracket.merge(photos, to: dir.appendingPathComponent("small.dng"), budget: 180_000)
    #expect(small.width == 200 && small.height == 150, "\(small.width) × \(small.height)")
    #expect(small.notes[0].contains("read at 50 % of their size"))
}
