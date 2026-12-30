// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The merge for little light (docs/MERGES.md, "Low light"), on made-up frames whose noise is as the phone's is in
// little light: a part of it coarse, and that part shared from one frame to the next; the last rows noisier.

import Foundation
import RawDecode
import Testing
@testable import MultiFrame
@testable import Still

private let (w, h, fine) = (384, 288, 2)
private let black: Float = 16, level: Float = 30
/// What each colour's sensels get of the light.
private let gains: [Float] = [0.6, 1, 0.45]
private let pattern: [UInt8] = [0, 1, 1, 2]

/// Something that moves across the frames: where its middle is at frame `k`, and how far it has turned.
private struct Mover {
    var x: Double, y: Double, radius: Double
    var step: (x: Double, y: Double) = (0, 0)
    var turn = 0.0

    /// Its light at (`x`, `y`) of frame `k`: stripes, or nil outside it.
    func light(_ px: Double, _ py: Double, _ k: Int) -> Float? {
        let (dx, dy) = (px - x - step.x * Double(k), py - y - step.y * Double(k))
        guard dx * dx + dy * dy < radius * radius else { return nil }
        let t = turn * Double(k)
        return 0.55 + 0.35 * Float(sin((dx * cos(t) + dy * sin(t)) * 0.9))
    }
}

/// A fast thing, a slow one, and one that turns where it is.
private let movers = [Mover(x: 70, y: 70, radius: 13, step: (9, 1)), Mover(x: 280, y: 80, radius: 13, step: (0.6, 0.3)), Mover(x: 150, y: 210, radius: 18, turn: 0.12)]

/// How far frame `k` lies from the first, by hand.
private let moves: [(x: Double, y: Double)] = [(0, 0), (1.3, 2.6), (-3.2, 0.7), (2.4, -1.5), (0.6, 0.3), (-1.8, -2.3)]

private struct Burst {
    var frames: [MosaicDNG] = []
    /// What each frame shows, without noise: red, green and blue, levels above black.
    var truths: [[[Float]]] = []

    func frames(_ which: [Int], lights: [Double]? = nil) -> [LowLight.Frame] {
        which.enumerated().map { n, k in
            let f = frames[k]
            return LowLight.Frame(name: "frame-\(k)", light: lights?[n] ?? 8) { f }
        }
    }
}

/// A burst of `count` frames of a scene. `moving`: with the three movers. `lamps`: discs many times over white.
/// `other`: this frame shows another scene.
private func burst(_ count: Int, seed: UInt64 = 5, moving: Bool = false, lamps: Bool = false, other: Int? = nil) -> Burst {
    func scene(_ seed: UInt64) -> [Float] {
        var s = card(w * fine, h * fine, seed: seed, count: 500, radius: (5, 40))
        // A dark corner, where the noise goes under black as often as over.
        for y in 0..<(64 * fine) { for x in 0..<(96 * fine) { s[y * w * fine + x] = 0.004 } }
        return gauss(s, w * fine, h * fine, sigma: 1.4 * Float(fine))
    }
    let (here, there) = (scene(seed), scene(seed + 40))
    var rng = Rng(s: seed &* 977 + 13), out = Burst(), shared = [Float](repeating: 0, count: w * h)
    for k in 0..<count {
        let s = other == k ? there : here, move = moves[k % moves.count]
        var truth = [[Float]](repeating: [Float](repeating: 0, count: w * h), count: 3)
        for y in 0..<h { for x in 0..<w {
            let (px, py) = (Double(x) + move.x, Double(y) + move.y)
            var v = bilinear(s, w * fine, h * fine, px * Double(fine), py * Double(fine))
            if moving { for m in movers { if let l = m.light(px, py, k) { v = l } } }
            if lamps, (px - 200) * (px - 200) + (py - 150) * (py - 150) < 400 || (px - 300) * (px - 300) + (py - 220) * (py - 220) < 144 { v = 400 }
            for c in 0..<3 { truth[c][y * w + x] = min(v * level * gains[c], 4079) }
        } }
        // The noise: white, and a coarse part of which most stays from a frame to the next.
        let fresh = gauss((0..<(w * h)).map { _ in Float(rng.n()) }, w, h, sigma: 1.5).map { $0 * 2 * Float.pi.squareRoot() * 1.5 }
        for i in 0..<(w * h) { shared[i] = k == 0 ? fresh[i] : 0.85 * shared[i] + (1 - 0.85 * 0.85).squareRoot() * fresh[i] }
        var sensels = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, clean = truth[Int(pattern[(y & 1) * 2 + (x & 1)])][i], rows: Float = y >= h - 6 ? 3 : 1
            let noise = rows * ((1.2 + 0.02 * clean).squareRoot() * Float(rng.n()) + 0.5 * shared[i])
            sensels[i] = UInt16(min(max((black + (clean >= 4079 ? 4079 : clean + noise)).rounded(), 0), 4095))
        } }
        out.frames.append(MosaicDNG(width: w, height: h, sensels: sensels, pattern: pattern, black: black, white: 4095, cameraToXYZ: LinearDNGWriter.rec2020ToXYZ))
        out.truths.append(truth)
    }
    return out
}

/// The root of the mean squared distance of `rgb` from `truth` over a part of the picture, levels.
private func off(_ rgb: [[Float]], _ truth: [[Float]], _ part: (x: Int, y: Int, w: Int, h: Int) = (16, 16, w - 32, h - 32)) -> Double {
    var sum = 0.0
    for c in 0..<3 { for y in part.y..<(part.y + part.h) { for x in part.x..<(part.x + part.w) {
        let d = Double(rgb[c][y * w + x] - truth[c][y * w + x])
        sum += d * d
    } } }
    return (sum / Double(3 * part.w * part.h)).squareRoot()
}

/// The bands' constant is what white noise gives.
@Test func thePlainestPlacesOfNoiseAreAsMeasured() {
    for (a, b) in zip(LowLightBands.measure(size: 512), LowLightBands.plainest).prefix(4) { #expect(abs(a - b) < 0.03) }
}

/// The demosaic draws each colour from its own sensels: a slope of light comes back as it is, each colour's own, and
/// values under black stay under it.
@Test func theDemosaicKeepsASlopeAndWhatIsUnderBlack() {
    let (n, colours) = (32, pattern.map(Int.init))
    func scene(_ c: Int, _ x: Int, _ y: Int) -> Float { gains[c] * (Float(x) * 0.5 - Float(y) * 0.25) - 3 }
    let rgb = LowLightBands.demosaic((0..<(n * n)).map { scene(colours[($0 / n & 1) * 2 + ($0 % n & 1)], $0 % n, $0 / n) }, n, n, colours: colours)
    var (most, least): (Float, Float) = (0, 0)
    for c in 0..<3 { for y in 4..<(n - 4) { for x in 4..<(n - 4) {
        most = max(most, abs(rgb[c][y * n + x] - scene(c, x, y))); least = min(least, rgb[c][y * n + x])
    } } }
    #expect(most < 1e-3 && least < -5)
}

/// Two pictures a few pixels and a part of one apart are found so; two of nothing in common have no place.
@Test func aShiftIsFoundUnderNoise() {
    let b = burst(3, other: 2), grey = b.frames.map { f in
        MosaicMerge.grey(of: f.sensels.map { Float($0) - black }, w, h, pattern.map(Int.init))
    }
    let place = PhaseShift.place(grey[0], grey[1], w / 2, h / 2)
    #expect(place.found && abs(place.dx + Float(moves[1].x / 2)) < 0.15 && abs(place.dy + Float(moves[1].y / 2)) < 0.15)
    #expect(!PhaseShift.place(grey[0], grey[2], w / 2, h / 2).found)
}

/// A still scene: every frame gives nearly all of itself, the merge is far nearer the scene than one frame cleaned
/// the same way, and the dark corner keeps its values under black, its mean where the scene's is.
@Test func aStillSceneIsMergedWhole() throws {
    let b = burst(6), merged = try LowLight.merge(b.frames(Array(0..<6)))
    let truth = b.truths[merged.reference], one = try LowLight.merge(b.frames([merged.reference]))
    print(merged.notes.joined(separator: "\n"))
    #expect(merged.reference < 3 && merged.used.allSatisfy { $0 } && merged.placed.allSatisfy { $0 })
    #expect(merged.gave.allSatisfy { $0 > 0.9 })
    let (all, alone) = (off(merged.rgb, truth), off(one.rgb, truth))
    print(String(format: "still: %.3f levels from the scene, one frame %.3f", all, alone))
    #expect(all < 0.7 * alone)
    let dark = (x: 16, y: 16, w: 64, h: 32)
    var (sum, least, mean) = (0.0, Float.infinity, 0.0)
    for y in dark.y..<(dark.y + dark.h) { for x in dark.x..<(dark.x + dark.w) {
        sum += Double(merged.rgb[1][y * w + x]); mean += Double(truth[1][y * w + x]); least = min(least, merged.rgb[1][y * w + x])
    } }
    #expect(least < 0 && abs(sum - mean) / Double(dark.w * dark.h) < 0.1)
}

/// What moved is left to the reference: around each mover the merge is no further from the scene than one frame
/// is, nothing of the other frames shows where the fast one passed, and the still part is merged as before.
@Test func whatMovedIsTheReferencesOwn() throws {
    let b = burst(6, moving: true), merged = try LowLight.merge(b.frames(Array(0..<6)))
    let k = merged.reference, truth = b.truths[k], one = try LowLight.merge(b.frames([k]))
    for (n, m) in movers.enumerated() {
        // Where it is in the reference, and a margin.
        let (cx, cy, r) = (Int(m.x + m.step.x * Double(k) - moves[k].x), Int(m.y + m.step.y * Double(k) - moves[k].y), Int(m.radius) + 6)
        let part = (x: cx - r, y: cy - r, w: 2 * r, h: 2 * r), (all, alone) = (off(merged.rgb, truth, part), off(one.rgb, truth, part))
        print(String(format: "mover %d: %.3f levels from the scene, one frame %.3f", n, all, alone))
        #expect(all < 1.1 * alone)
    }
    // The fast one's path through the other frames, where the reference shows the scene behind it.
    let path = (x: Int(movers[0].x) + 9 * 3 + 8, y: Int(movers[0].y) - 12, w: 16, h: 28), (all, alone) = (off(merged.rgb, truth, path), off(one.rgb, truth, path))
    print(String(format: "its path: %.3f levels from the scene, one frame %.3f", all, alone))
    #expect(all < 1.1 * alone)
    let still = (x: 200, y: 140, w: 150, h: 120)
    #expect(off(merged.rgb, truth, still) < 0.75 * off(one.rgb, truth, still))
}

/// Lights over white: where the reference measured nothing its own white stands, and the ring around a light is no
/// further from the scene than one frame's.
@Test func aLightOverWhiteStaysTheReferences() throws {
    let b = burst(5, lamps: true), merged = try LowLight.merge(b.frames(Array(0..<5)))
    let k = merged.reference, truth = b.truths[k], one = try LowLight.merge(b.frames([k]))
    let (cx, cy) = (200 - moves[k].x, 150 - moves[k].y)
    var (inside, ring, alone, n) = (0.0, 0.0, 0.0, 0)
    for y in 0..<h { for x in 0..<w {
        let d = ((Double(x) - cx) * (Double(x) - cx) + (Double(y) - cy) * (Double(y) - cy)).squareRoot()
        if d < 14 { inside = max(inside, Double(abs(merged.rgb[1][y * w + x] - 4079))) }
        if d > 24, d < 34 {
            for c in 0..<3 {
                ring += pow(Double(merged.rgb[c][y * w + x] - truth[c][y * w + x]), 2); alone += pow(Double(one.rgb[c][y * w + x] - truth[c][y * w + x]), 2)
            }
            n += 1
        }
    } }
    print(String(format: "a light: %.1f levels from white inside; its ring %.3f from the scene, one frame's %.3f", inside, (ring / Double(3 * n)).squareRoot(), (alone / Double(3 * n)).squareRoot()))
    #expect(inside < 41 && ring < 1.2 * alone)
}

/// A frame of something else has no place: it gives next to nothing, and the merge is as good as without it.
@Test func aFrameThatShowsSomethingElseGivesNothing() throws {
    let b = burst(5, other: 3), merged = try LowLight.merge(b.frames(Array(0..<5)))
    let truth = b.truths[merged.reference], without = try LowLight.merge(b.frames([0, 1, 2, 4]))
    print(merged.notes.joined(separator: "\n"))
    #expect(merged.gave[3] == 0 && merged.gave[4] > 0.9 && merged.notes.contains { $0.hasPrefix("frame-3: shows something else") })
    #expect(off(merged.rgb, truth) < 1.08 * off(without.rgb, b.truths[without.reference]))
}

/// One frame alone is cleaned, and nearer the scene for it.
@Test func oneFrameAloneIsCleaned() throws {
    let b = burst(1), merged = try LowLight.merge(b.frames([0])), f = b.frames[0]
    let plain = LowLightBands.demosaic(f.sensels.map { Float($0) - black }, w, h, colours: pattern.map(Int.init))
    #expect(merged.reference == 0 && merged.used == [true] && merged.gave == [1])
    #expect(merged.notes[0].hasPrefix("Low light merge of 1 photo of one exposure"))
    // A fifth nearer the scene than the frame was, with the finest band's noise given back as grain and without
    // (three tenths, until a dark place's bar was raised: one frame of this scene is dark all over).
    let smooth = try LowLight.merge(b.frames([0]), settings: LowLight.Settings(smoothing: 1.25, grain: 0))
    #expect(off(merged.rgb, b.truths[0]) < 0.8 * off(plain, b.truths[0]))
    #expect(off(smooth.rgb, b.truths[0]) < 0.8 * off(plain, b.truths[0]))
}

/// A frame of another exposure is left out and said so.
@Test func aFrameOfAnotherExposureIsLeftOut() throws {
    let b = burst(4), merged = try LowLight.merge(b.frames([0, 1, 2, 3], lights: [8, 8, 16, 8]))
    #expect(merged.used == [true, true, false, true] && merged.gave[2] == 0 && merged.reference != 2)
    #expect(merged.notes[0].hasPrefix("Low light merge of 3 photos") && merged.notes.contains { $0.contains("frame-2: left out, another exposure (+1.0 EV)") })
}

/// The file: a linear DNG the size its frames open at, upright, as bright as its reference but for its camera's
/// own black, its notes saying what
/// each frame gave and how it was cleaned.
@Test func theFileOpensAsBrightAsItsReference() throws {
    let dir = try scratch("low-light")
    defer { try? FileManager.default.removeItem(at: dir) }
    let b = burst(4)
    var writer = try ShotWriter.Series(.burst, into: dir, date: Date(), orientation: 6, depthToCome: false)
    for (k, f) in b.frames.enumerated() {
        var camera = Shot.Camera(name: "telephoto", file: "", width: w, height: h, time: Double(k) / 4)
        (camera.exposureSeconds, camera.iso) = (0.25, 800)
        try writer.add(ShotWriter.Frame(camera: camera, packed: Data(Btp2.pack(f.sensels, width: w, height: h)), bytesPerRow: w * 3 / 2, pattern: pattern,
                                        black: black, white: 4095, cameraToXYZ: LinearDNGWriter.rec2020ToXYZ, gain: 1))
    }
    _ = try writer.finish(depth: nil)
    var said: [String] = []
    let url = dir.appendingPathComponent("merged.dng")
    let merged = try LowLight.series(dir, to: url, settings: LowLight.Settings(smoothing: 1.5, grain: 0.25)) { what, _ in if said.last != what { said.append(what) } }
    #expect(said == ["Reading the photos", "Merging", "Cleaning", "Writing"])
    let file = try readLinearDNG(url), unit = pow(2, file.baselineExposure) * 4079
    // On its side: the sensor's width is the file's height.
    #expect(file.w == merged.width && file.h == merged.height && file.w == h && file.h == w)
    #expect(file.notes.contains("Low light merge of 4 photos") && file.notes.contains("smoothing 1.50, grain 0.25") && file.notes.contains("gave"))
    #expect(merged.underBlack > 0 && merged.underBlack < 0.1)
    // As bright as the scene: the green of the whole, in the sensor's levels.
    let truth = b.truths[merged.reference][1]
    var (sum, mean) = (0.0, 0.0)
    for i in 0..<(file.w * file.h) { sum += Double(file.rgb[i * 3 + 1] * unit) }
    for v in truth { mean += Double(v) }
    // The telephoto's green sensels read 0.38 of a level under their stated black, and the merge takes that off.
    #expect(file.notes.contains("its black by sensel: -0.40, -0.38, -0.38, +0.04"))
    #expect(abs((sum - mean) / Double(truth.count) - 0.38) < 0.15 && abs(sum / mean - 1) < 0.06)
}

/// A camera's own reading with no light is taken off sensel by sensel: here a level on the last of each 2 × 2, the
/// blue one, and nothing on the others.
@Test func blackBySenselIsTakenOff() throws {
    let b = burst(4)
    var settings = LowLight.Settings.standard
    let plain = try LowLight.merge(b.frames(Array(0..<4)), settings: settings)
    settings.dark = [0, 0, 0, 1]
    let merged = try LowLight.merge(b.frames(Array(0..<4)), settings: settings)
    func mean(_ p: [Float]) -> Double { p.reduce(0.0) { $0 + Double($1) } / Double(p.count) }
    #expect(abs(mean(plain.rgb[2]) - mean(merged.rgb[2]) - 1) < 0.05)
    #expect(abs(mean(plain.rgb[0]) - mean(merged.rgb[0])) < 0.02 && abs(mean(plain.rgb[1]) - mean(merged.rgb[1])) < 0.02)
    #expect(LowLight.dark(camera: "front") == [0, 0, 0, 0] && LowLight.dark(camera: "telephoto")[3] - LowLight.dark(camera: "telephoto")[0] > 0.4)
}

/// The gyroscope's measure of a frame's blur: a steady turn draws a line, whose spread is its length over the root
/// of twelve; a motion file is read with its notes; a frame the samples do not cover has none.
@Test func aFramesShakeIsItsPathsSpread() {
    var text = "# notes\n# more\nt,qw,rot_x,rot_y,rot_z\n"
    for k in 0...200 { text += String(format: "%.3f,1,%.5f,%.5f,0.5\n", 100 + Double(k) * 0.01, 0.003, -0.004) }
    let samples = Shake.samples(text)
    #expect(samples.count == 201 && samples[3] == Shake.Sample(t: 100.03, x: 0.003, y: -0.004))
    let blur = Shake.blur(samples, from: 100.5, to: 100.75, focal: 12000, leaves: 0.4)
    let line = 0.005 * 0.25 * 12000 * 0.4
    #expect(abs((blur ?? 0) - line / 12.0.squareRoot()) < 0.01 * line)
    #expect(Shake.blur(samples, from: 99.9, to: 100.1, focal: 12000) == nil && Shake.blur(samples, from: 101.9, to: 102.1, focal: 12000) == nil)
    #expect(Shake.samples("a,b\n1,2\n").isEmpty)
    // The first about as steady as the steadiest is the reference; one whose blur squared is over its own by more than 1.5 squared is out.
    #expect(Shake.kept([2.0, 0.9, 0.3, 1.4])?.reference == 1 && Shake.kept([2.0, 1.2, 0.3, 1.4])?.reference == 2)
    // and however shaken, the steadiest few are kept.
    let kept = Shake.kept([2.0, 0.3, 1.4, 1.6, 4.0], least: 0)
    #expect(kept?.reference == 1 && kept?.kept == [false, true, true, false, false])
    #expect(Shake.kept([2.0, 0.3, 1.4, 1.6, 4.0], least: 3)?.kept == [false, true, true, true, false])
    #expect(Shake.kept([2.0, 0.3, 1.4, 1.6, 4.0])?.kept == [true, true, true, true, true])
    #expect(!Shake.enough([2.0, 0.3, 1.4], wanted: 3, limit: 8) && Shake.enough([2.0, 0.3, 1.4, 0.2], wanted: 3, limit: 8) && Shake.enough([9, 0.3], wanted: 3, limit: 2))
}

/// With every frame's shake known the first about as steady as the steadiest is the reference, near the press, and a frame
/// much more shaken is left out; without, the sharpest picture of the first few, as before.
@Test func theFirstOfTheSteadiestIsTheReference() throws {
    let b = burst(6)
    var frames = b.frames(Array(0..<6))
    for (k, shake) in [2.5, 0.9, 0.6, 1.1, 0.2, 4.0].enumerated() { frames[k].shake = shake }
    let merged = try LowLight.merge(frames)
    #expect(merged.reference == 1 && merged.gave.allSatisfy { $0 > 0.9 })
    // A burst of ten: the two most shaken are over the limit and beyond the eight steadiest.
    // (The reference in it once: a copy of it, which no camera gives, would outweigh the rest.)
    frames = b.frames([0, 1, 2, 3, 4, 5, 0, 4, 2, 3])
    for (k, shake) in [2.5, 0.9, 0.6, 1.1, 0.2, 4.0, 0.3, 0.4, 0.5, 0.7].enumerated() { frames[k].shake = shake }
    let ten = try LowLight.merge(frames)
    print(ten.notes.joined(separator: "\n"))
    #expect(ten.reference == 1 && ten.gave[0] == 0 && ten.gave[5] == 0 && ten.gave[4] > 0.9 && ten.gave[9] > 0.9)
    let one = off(try LowLight.merge(b.frames([1])).rgb, b.truths[1]), all = off(ten.rgb, b.truths[1])
    #expect(all < 0.8 * one, "\(all) beside one frame's \(one)")
    // Six that show something else: the shaken one is merged after all, since only three others show the same.
    let c = burst(6, other: 3)
    frames = c.frames([0, 1, 2, 3, 3, 3, 3, 3, 3, 4])
    for (k, shake) in [5.0, 0.2, 0.3, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.5].enumerated() { frames[k].shake = shake }
    let few = try LowLight.merge(frames)
    #expect(few.reference == 1 && few.gave[0] > 0.9 && few.gave[2] > 0.9 && few.gave[9] > 0.9 && few.gave[3..<9].allSatisfy { $0 == 0 }, "\(few.gave)")
    // One frame's shake not known: by the pictures, as before.
    frames = b.frames(Array(0..<6))
    for (k, shake) in [2.5, 0.9, 0.6, 1.1, 0.2, 4.0].enumerated() where k != 2 { frames[k].shake = shake }
    let before = try LowLight.merge(frames)
    #expect(before.reference < 3 && before.gave.allSatisfy { $0 > 0.9 })
}

/// A loop held to a few threads still does each of its turns once.
@Test func aLoopHeldToAFewThreadsDoesEachTurnOnce() {
    var done = [Int](repeating: 0, count: 37)
    done.withUnsafeMutableBufferPointer { d in Parallel.each(37, atMost: 3) { d[$0] += 1 } }
    #expect(done.allSatisfy { $0 == 1 })
}

/// Nothing a burst holds stops the merge: the same frame twice, frames of nothing, of one value, one cut short or
/// that cannot be read, another size. Each ends in a picture or an error thrown, and what was wrong is left out
/// and said.
@Test func nothingABurstHoldsStopsTheMerge() throws {
    let b = burst(3)
    func frame(_ name: String, _ d: MosaicDNG) -> LowLight.Frame { LowLight.Frame(name: name, light: 8) { d } }
    func finite(_ p: LowLight.Picture) -> Bool { p.rgb.allSatisfy { $0.allSatisfy { $0.isFinite } } }
    let good = b.frames[0]
    var (zeros, flat, short, small) = (good, good, good, good)
    zeros.sensels = [UInt16](repeating: 0, count: good.sensels.count)
    flat.sensels = [UInt16](repeating: 40, count: good.sensels.count)
    short.sensels = Array(good.sensels.prefix(good.sensels.count / 3))
    (small.width, small.height, small.sensels) = (w / 2, h / 2, Array(good.sensels.prefix(w * h / 4)))
    // The same frame twice, and three times.
    #expect(finite(try LowLight.merge([frame("a", good), frame("b", good)])))
    #expect(finite(try LowLight.merge([frame("a", good), frame("b", good), frame("c", good), frame("d", b.frames[1])])))
    // Frames of nothing and of one value, alone and among others, first and last.
    for odd in [zeros, flat] {
        #expect(finite(try LowLight.merge([frame("a", odd)])))
        #expect(finite(try LowLight.merge([frame("a", odd), frame("b", odd), frame("c", odd)])))
        #expect(finite(try LowLight.merge([frame("a", odd), frame("b", good), frame("c", b.frames[1]), frame("d", b.frames[2])])))
        #expect(finite(try LowLight.merge([frame("a", good), frame("b", b.frames[1]), frame("c", odd), frame("d", b.frames[2])])))
    }
    // A frame cut short, one of another size, one that cannot be read: left out and said, the rest merged.
    struct Unreadable: Error {}
    let broken = LowLight.Frame(name: "broken", light: 8) { throw Unreadable() }
    for (name, odd) in [("short", frame("short", short)), ("small", frame("small", small)), ("broken", broken)] {
        let merged = try LowLight.merge([frame("a", good), frame("b", b.frames[1]), odd, frame("d", b.frames[2])])
        #expect(finite(merged) && merged.gave[2] == 0 && merged.gave[1] > 0.9 && merged.notes.contains { $0.hasPrefix(name) && $0.contains("left out") })
        // First of the burst: the others are merged without it.
        let first = try LowLight.merge([odd, frame("b", b.frames[1]), frame("c", good), frame("d", b.frames[2])])
        #expect(finite(first) && first.reference != 0 && first.gave[0] == 0)
        // Alone: an error, not a stop (the small one is a frame, and is cleaned).
        if name == "small" { #expect(finite(try LowLight.merge([odd]))) } else { #expect(throws: (any Error).self) { try LowLight.merge([odd]) } }
    }
    #expect(throws: (any Error).self) { try LowLight.merge([]) }
}

/// A motion file that is empty, of one row, with gaps, with words for numbers, or that does not cover the frames
/// gives no shake, and the merge goes by the pictures.
@Test func aMotionFileThatSaysNothingGivesNoShake() {
    let head = "t,rot_x,rot_y\n"
    #expect(Shake.samples("").isEmpty && Shake.samples(head).isEmpty && Shake.samples("# only notes\n").isEmpty)
    #expect(Shake.blur([], from: 1, to: 2, focal: 3000) == nil)
    let one = Shake.samples(head + "1.0,0.01,0.01\n")
    #expect(one.count == 1 && Shake.blur(one, from: 0.9, to: 1.1, focal: 3000) == nil && Shake.blur(one, from: 1, to: 1, focal: 3000) == nil)
    // Words, missing cells, times that go back, and numbers that are not: those rows are passed over.
    let odd = Shake.samples(head + "1.0,0.01,0.01\nabc,1,2\n1.01\n0.5,9,9\n1.02,nan,0\ninf,0,0\n1.03,0.01,0.01\n")
    #expect(odd.map(\.t) == [1.0, 1.03])
    // A gap inside the frame, and samples that end before it does.
    var gap = head
    for k in 0..<100 where !(40..<60).contains(k) { gap += "\(1 + Double(k) * 0.01),0.01,0.01\n" }
    let samples = Shake.samples(gap)
    #expect(Shake.blur(samples, from: 1.1, to: 1.3, focal: 3000) != nil && Shake.blur(samples, from: 1.3, to: 1.7, focal: 3000) == nil)
    #expect(Shake.blur(samples, from: 1.9, to: 2.5, focal: 3000) == nil && Shake.blur(samples, from: 0.5, to: 1.2, focal: 3000) == nil)
    #expect(Shake.blur(samples, from: 1.1, to: 1.3, focal: .nan) == nil && Shake.blur(samples, from: .nan, to: 1.3, focal: 3000) == nil)
    #expect(Shake.kept([]) == nil && Shake.kept([.nan, 1])?.kept.count == 2 && Shake.enough([], wanted: 1, limit: 0))
}

/// A burst's folder with a file cut short, a file that is no photo, and a motion file that says nothing is still
/// merged from what is sound; a folder of one frame is cleaned.
@Test func aFolderWithBrokenFilesIsStillMerged() throws {
    func folder(_ name: String, _ count: Int) throws -> (URL, [String]) {
        let dir = try scratch(name), b = burst(count)
        var writer = try ShotWriter.Series(.burst, into: dir, date: Date(), orientation: 1, depthToCome: false)
        for (k, f) in b.frames.enumerated() {
            var camera = Shot.Camera(name: "front", file: "", width: w, height: h, time: Double(k) / 4)
            (camera.exposureSeconds, camera.iso, camera.intrinsics) = (0.25, 800, [3000, 0, 0, 0, 3000, 0, 0, 0, 1])
            try writer.add(ShotWriter.Frame(camera: camera, packed: Data(Btp2.pack(f.sensels, width: w, height: h)), bytesPerRow: w * 3 / 2, pattern: pattern,
                                            black: black, white: 4095, cameraToXYZ: LinearDNGWriter.rec2020ToXYZ, gain: 1))
        }
        _ = try writer.finish(depth: nil)
        return (dir, try Shot.read(dir).frames?.map(\.file) ?? [])
    }
    let (dir, files) = try folder("low-light-broken", 4)
    defer { try? FileManager.default.removeItem(at: dir) }
    let short = dir.appendingPathComponent(files[1]), whole = try Data(contentsOf: short)
    try whole.prefix(whole.count / 3).write(to: short)
    try Data("not a photo".utf8).write(to: dir.appendingPathComponent(files[3]))
    for motion in ["", "t,rot_x,rot_y\n", "t,rot_x,rot_y\n0.1,0,0\n", "\u{0}\u{1}words, and, more\n1,2\n"] {
        try Data(motion.utf8).write(to: dir.appendingPathComponent(Shake.fileName))
        let merged = try LowLight.series(dir, to: dir.appendingPathComponent("merged.dng"))
        #expect(merged.gave[1] == 0 && merged.gave[3] == 0 && merged.gave[0] > 0.9 && merged.gave[2] > 0.9)
        #expect(merged.notes.filter { $0.contains("left out") }.count == 2)
    }
    let (single, _) = try folder("low-light-one", 1)
    defer { try? FileManager.default.removeItem(at: single) }
    try Data().write(to: single.appendingPathComponent(Shake.fileName))
    #expect(try LowLight.series(single, to: single.appendingPathComponent("merged.dng")).gave == [1])
}

/// The simulator's stand-in for the camera's low light mode (`TestChart.series`) merges as the camera's would: four
/// frames of the chart, each a pixel or two off the first, no motion file beside them.
@Test func theStandInsLowLightSeriesIsMerged() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("low-light-stand-in-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let shot = try TestChart.series(.lowLight, into: folder, date: Date(timeIntervalSince1970: 1_800_000_000), width: 384, height: 288)
    let url = folder.appendingPathComponent(Shot.mergedName(in: folder))
    let merged = try LowLight.series(folder, to: url)
    #expect(shot.frames?.count == 4 && merged.used == [true, true, true, true])
    #expect(merged.notes[0].hasPrefix("Low light merge of 4 photos of one exposure"))
    #expect(FileManager.default.fileExists(atPath: url.path))
}
