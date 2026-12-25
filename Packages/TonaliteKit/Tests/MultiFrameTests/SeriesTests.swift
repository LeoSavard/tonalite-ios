// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's bracket and burst merged from their own sensels (docs/MERGES.md, "From the sensels"): made-up mosaics
// with the noise measured of an iPhone 17 Pro's main camera, held by hand, against the scene they are of.

import Foundation
import RawDecode
import Testing
@testable import MultiFrame
@testable import Still

private let (w, h, fine) = (640, 448, 3)
private let black: Float = 16, range: Float = 4079

/// A coloured scene, `fine` times finer than a frame, its edges as a lens gives them.
/// `lamps`: some places this many times brighter.
private func scene(_ seed: UInt64, times k: Float = 1, lamps: Float = 1) -> [[Float]] {
    let light = card(w * fine, h * fine, seed: seed, count: 900, radius: (6, 60))
    let hue = card(w * fine, h * fine, seed: seed + 1, count: 300, radius: (20, 90))
    let lamp = card(w * fine, h * fine, seed: seed + 2, count: 60, radius: (30, 90)).map { $0 > 0.6 ? lamps : 1 }
    return (0..<3).map { c in
        gauss(zip(zip(light, lamp).map { $0 * $1 }, hue).map { l, u in k * (0.004 + 0.2 * l) * (c == 1 ? 1 : c == 0 ? 0.55 + 0.4 * u : 0.95 - 0.4 * u) }, w * fine, h * fine, sigma: 1.6)
    }
}

/// Frame `k`'s view of it: a few pixels and a part of one off the first, and a little turned.
private func view(_ k: Int) -> Homography {
    let moves: [(Double, Double, Double)] = [(0, 0, 0), (1.2, 2.7, 0.03), (-3.1, 0.6, -0.08), (2.3, -1.4, 0.05), (0.7, 0.2, 0.01),
                                             (-1.7, -2.2, 0.1), (3.6, 1.1, -0.04), (-0.4, 3.3, 0.06)]
    let (dx, dy, degrees) = moves[k], t = degrees * Double.pi / 180, (cx, cy) = (Double(w) / 2, Double(h) / 2)
    return Homography([cos(t), -sin(t), cx - cos(t) * cx + sin(t) * cy + dx, sin(t), cos(t), cy - sin(t) * cx - cos(t) * cy + dy, 0, 0, 1])
}

/// The main camera's mosaic, BGGR; the ultra wide's and the telephoto's, RGGB.
private let mainPattern: [UInt8] = [2, 1, 1, 0], otherPattern: [UInt8] = [0, 1, 1, 2]

/// A mosaic of `planes` with `light` times the light, as the sensor gives it.
private func sensels(_ planes: [[Float]], light: Float, pattern: [UInt8] = mainPattern, rng: inout Rng) -> [UInt16] {
    return (0..<(w * h)).map { i in
        let level = planes[Int(pattern[(i / w % 2) * 2 + i % w % 2])][i] * light * range
        let v = level + Float((4 + 0.0065 * Double(level)).squareRoot() * rng.n())
        return UInt16(min(4095, max(0, (black + v).rounded())))
    }
}

/// The series in a folder of its own, each frame `lights` times the first's light.
private func series(_ kind: Shot.Series, _ scene: [[Float]], lights: [Float], orientation: UInt16 = 1, depth: DepthMap? = nil, focal: Double? = nil, pattern: [UInt8] = mainPattern, in dir: URL,
                    change: (Int, inout [[Float]]) -> Void = { _, _ in }) throws -> [[Float]] {
    var writer = try ShotWriter.Series(kind, into: dir, date: Date(), orientation: orientation, depthToCome: depth != nil), rng = Rng(s: 77), truth: [[Float]] = []
    for (k, light) in lights.enumerated() {
        var planes = scene.map { frame(of: $0, fine: fine, w: w, h: h, view: view(k)) }
        if k == 0 { truth = planes }
        change(k, &planes)
        var camera = Shot.Camera(name: "main", file: "", width: w, height: h, time: Double(k) / 30)
        (camera.exposureSeconds, camera.iso) = (Double(light) / 400, 80)
        camera.intrinsics = focal.map { [$0, 0, Double(w) / 2, 0, $0, Double(h) / 2, 0, 0, 1] }
        try writer.add(ShotWriter.Frame(camera: camera, packed: Data(Btp2.pack(sensels(planes, light: light, pattern: pattern, rng: &rng), width: w, height: h)),
                                        bytesPerRow: w * 3 / 2, pattern: pattern, black: black, white: 4095,
                                        cameraToXYZ: LinearDNGWriter.rec2020ToXYZ, gain: 1))
    }
    _ = try writer.finish(depth: depth.map {
        var d = ShotWriter.Depth(map: $0, time: 1)
        if let focal {
            (d.referenceWidth, d.referenceHeight) = (w, h)
            d.intrinsics = [focal, 0, Double(w) / 2, 0, focal, Double(h) / 2, 0, 0, 1]
        }
        return d
    })
    return truth
}

/// The root of the mean squared error of a merge against `truth`, in light's own square root (as an eye has it), over
/// the pixels `where` says; the merge begins `x0`, `y0` in.
private func off(_ url: URL, _ truth: [[Float]], from o: Int, where at: (Float) -> Bool = { _ in true }) throws -> Double {
    let file = try readLinearDNG(url), unit = pow(2, file.baselineExposure)
    var (sum, n) = (0.0, 0)
    for y in 16..<(h - 16) { for x in 16..<(w - 16) {
        let i = y * w + x, j = ((y - o) * file.w + x - o) * 3
        guard at(truth[1][i]) else { continue }
        for c in 0..<3 {
            let d = Double(max(file.rgb[j + c] * unit, 0).squareRoot() - truth[c][i].squareRoot())
            sum += d * d; n += 1
        }
    } }
    #expect(n > 3000)
    return (sum / Double(n)).squareRoot()
}

/// Eight frames held by hand: the merge from the sensels is much nearer the scene than the merge of the eight
/// demosaicked, whose error is mostly what each demosaic and each resampling took.
@Test func aBurstsSenselsSayWhatItsDemosaicsGuessed() throws {
    let dir = try scratch("series-burst")
    defer { try? FileManager.default.removeItem(at: dir) }
    let truth = try series(.burst, scene(5), lights: [Float](repeating: 1, count: 8), in: dir)
    var said: [String] = []
    let url = dir.appendingPathComponent("merged.dng"), plain = dir.appendingPathComponent("plain.dng"), one = dir.appendingPathComponent("one.dng")
    let start = Date()
    let merged = try Bracket.series(dir, to: url, white: 1) { what, _ in if said.last != what { said.append(what) } }
    print(String(format: "burst from its sensels in %.1f s", Date().timeIntervalSince(start)) + "\n" + merged.notes.joined(separator: "\n"))
    #expect(said == ["Reading the photos", "Aligning", "Merging", "Sharpening", "Writing"])
    #expect(merged.burst && merged.reference < 3 && merged.notes[0].hasPrefix("Burst merge of 8 photos of one exposure"))
    // The size its frames open at, a sensel in from each side of a pattern that begins on blue.
    #expect(merged.width == w - 2 && merged.height == h - 2)
    // The same frames demosaicked and merged as any photos are.
    let shot = try Shot.read(dir), files = try #require(shot.frames).map { dir.appendingPathComponent($0.file) }
    // Held against the frame the first took, whichever of the first three it was: its own view of the scene.
    let seen = merged.reference == 0 ? truth : scene(5).map { frame(of: $0, fine: fine, w: w, h: h, view: view(merged.reference)) }
    func photo(_ k: Int) -> Photo { Photo(name: "\(k)", light: 1, iso: 80) { try MosaicDNG.read(files[k]) } }
    let before = try Bracket.merge((0..<8).map(photo), to: plain)
    _ = try Bracket.merge([photo(merged.reference), photo(merged.reference)], to: one)
    #expect(before.reference == merged.reference)
    let (now, then, alone) = (try off(url, seen, from: 1), try off(plain, seen, from: 0), try off(one, seen, from: 0))
    print(String(format: "off by %.5f from the sensels, %.5f demosaicked, %.5f one frame", now, then, alone))
    #expect(now < 0.8 * then && now < 0.7 * alone)
}

/// A bracket as `Bracketing.Plan` takes one: the shadows cleaner than the shot's own frame by far, the lights it lost
/// held, what moved in a brighter frame left out, and all as bright as the shot.
@Test func aSeriesOfThreeExposuresHoldsBothEnds() throws {
    let dir = try scratch("series-bracket")
    defer { try? FileManager.default.removeItem(at: dir) }
    // Up to twice what the first frame holds.
    let thing = (x: 300, y: 220)
    func put(_ planes: inout [[Float]], _ v: Float) {
        for c in 0..<3 { for y in (thing.y - 12)..<(thing.y + 12) { for x in (thing.x - 12)..<(thing.x + 12) { planes[c][y * w + x] = v } } }
    }
    let truth = try series(.bracket, scene(9, lamps: 14), lights: [1, 1, 1, 0.25, 5.6, 5.6], in: dir) { k, planes in
        if k == 4 { put(&planes, 0.02) }
    }
    let url = dir.appendingPathComponent("merged.dng"), one = dir.appendingPathComponent("one.dng")
    let merged = try Bracket.series(dir, to: url, white: 1)
    print(merged.notes.joined(separator: "\n"))
    #expect(!merged.burst && merged.reference < 3 && merged.notes[0].hasPrefix("HDR merge of 6 photos"))
    #expect(abs(log2(merged.scales[3] / 4)) < 0.03 && abs(log2(merged.scales[4] * 5.6)) < 0.03, "\(merged.scales)")
    let seen = merged.reference == 0 ? truth : scene(9, lamps: 14).map { frame(of: $0, fine: fine, w: w, h: h, view: view(merged.reference)) }
    let file = dir.appendingPathComponent(try #require(Shot.read(dir).frames)[merged.reference].file)
    let own = Photo(name: "own", light: 1, iso: 80) { try MosaicDNG.read(file) }
    _ = try Bracket.merge([own, own], to: one)
    let dark: (Float) -> Bool = { $0 < 0.05 }, lost: (Float) -> Bool = { $0 > 1.1 }
    let (shadows, alone) = (try off(url, seen, from: 1, where: dark), try off(one, seen, from: 0, where: dark))
    let (lights, clipped) = (try off(url, seen, from: 1, where: lost), try off(one, seen, from: 0, where: lost))
    print(String(format: "shadows off by %.5f, one frame's %.5f; lights %.4f, one frame's %.4f", shadows, alone, lights, clipped))
    #expect(shadows < 0.8 * alone && lights < 0.35 * clipped)
    // What was in one of the brighter frames is not in the merge.
    let read = try readLinearDNG(url), unit = pow(2, read.baselineExposure)
    var (sum, wanted) = (0.0, 0.0)
    for y in (thing.y - 8)..<(thing.y + 8) { for x in (thing.x - 8)..<(thing.x + 8) {
        sum += Double(read.rgb[((y - 1) * read.w + x - 1) * 3 + 1] * unit); wanted += Double(seen[1][y * w + x])
    } }
    #expect(abs(sum / wanted - 1) < 0.03, "\(sum / wanted) of the scene where something was in one frame")
}

/// Lamps that move by a part of a pixel from frame to frame, twenty times brighter than what is beside them: no dot is drawn
/// at their edges, in one colour or in all (the owner's first brackets and burst had some, 2026-12-24).
@Test func noDotsAreDrawnBesideLampsThatMove() throws {
    let dir = try scratch("series-lamps")
    defer { try? FileManager.default.removeItem(at: dir) }
    var lamps = Rng(s: 41)
    let places = (0..<60).map { _ in (x: 30 + lamps.u() * Double(w - 60), y: 30 + lamps.u() * Double(h - 60), r: 2 + 4 * lamps.u()) }
    _ = try series(.bracket, scene(13), lights: [1, 5.6, 0.4], in: dir) { k, planes in
        for p in places {
            let q = view(k).inverse!.apply(p.x + 0.4 * Double(k), p.y - 0.3 * Double(k))
            for y in Int(q.y - p.r - 2)...Int(q.y + p.r + 2) { for x in Int(q.x - p.r - 2)...Int(q.x + p.r + 2) {
                let part = Float(min(max(p.r + 0.5 - ((Double(x) - q.x) * (Double(x) - q.x) + (Double(y) - q.y) * (Double(y) - q.y)).squareRoot(), 0), 1))
                for c in 0..<3 { planes[c][y * w + x] += part * (0.6 - 0.1 * Float(c) - planes[c][y * w + x]) }
            } }
        }
    }
    let url = dir.appendingPathComponent("merged.dng"), one = dir.appendingPathComponent("one.dng")
    let merged = try Bracket.series(dir, to: url, white: 1)
    #expect(merged.reference == 0)
    let file = dir.appendingPathComponent(try #require(Shot.read(dir).frames)[0].file)
    let own = Photo(name: "own", light: 1, iso: 80) { try MosaicDNG.read(file) }
    _ = try Bracket.merge([own, own], to: one)
    let (a, b) = (try readLinearDNG(url), try readLinearDNG(one)), (ka, kb) = (pow(2, a.baselineExposure), pow(2, b.baselineExposure))
    // A colour far under, or far over, all the frame itself has around.
    var dots = 0
    for y in 8..<(h - 8) { for x in 8..<(w - 8) { for c in 0..<3 {
        let v = a.rgb[((y - 1) * a.w + x - 1) * 3 + c] * ka
        var (least, most) = (Float.infinity, -Float.infinity)
        for j in -1...1 { for i in -1...1 { let u = b.rgb[((y + j) * b.w + x + i) * 3 + c] * kb; least = min(least, u); most = max(most, u) } }
        if v < 0.4 * least - 0.003 || v > most + 0.3 * (most - least) + 0.006 { dots += 1 }
    } } }
    print("\(dots) dots")
    #expect(dots < 3, "\(dots) dots")
}

/// Nearly all of the brighter frames white, nothing says where they lie: they are left out, and spoil nothing.
@Test func aBrighterFrameThatCannotBePlacedIsLeftOut() throws {
    let dir = try scratch("series-lost")
    defer { try? FileManager.default.removeItem(at: dir) }
    let truth = try series(.bracket, scene(9, times: 11), lights: [1, 5.6, 5.6], in: dir)
    let url = dir.appendingPathComponent("merged.dng"), merged = try Bracket.series(dir, to: url, white: 1)
    let left = merged.notes.filter { $0.contains("left out: where it lies") }.count
    #expect(merged.reference == 0 && left > 0, "\(merged.notes)")
    let file = dir.appendingPathComponent(try #require(Shot.read(dir).frames)[0].file), one = dir.appendingPathComponent("one.dng")
    let own = Photo(name: "own", light: 1, iso: 80) { try MosaicDNG.read(file) }
    _ = try Bracket.merge([own, own], to: one)
    let dark: (Float) -> Bool = { $0 < 0.15 }
    let (now, alone) = (try off(url, truth, from: 1, where: dark), try off(one, truth, from: 0, where: dark))
    print(String(format: "%d left out; shadows off by %.5f, one frame's %.5f", left, now, alone))
    #expect(now < 1.02 * alone)
}

/// A frame held upright lies on its side on the sensor: the merge is upright, its own colours, and as bright as asked.
@Test func aSeriesIsMergedUpright() throws {
    let dir = try scratch("series-upright")
    defer { try? FileManager.default.removeItem(at: dir) }
    let truth = try series(.burst, scene(3), lights: [1, 1], orientation: 6, in: dir)
    let url = dir.appendingPathComponent("merged.dng"), merged = try Bracket.series(dir, to: url, white: 2)
    #expect(merged.width == h - 2 && merged.height == w - 2)
    let file = try readLinearDNG(url), unit = pow(2, file.baselineExposure)
    #expect(file.w == h - 2 && abs(merged.baselineExposure - 1) < 0.3)
    // Not told how bright, it opens at the gain its reference states, as that frame does by itself.
    let own = try Bracket.series(dir, to: dir.appendingPathComponent("own.dng")), stated = try MosaicDNG.read(dir.appendingPathComponent(Shot.read(dir).frames![own.reference].file)).baselineExposure
    #expect(own.reference == merged.reference && abs((merged.baselineExposure - own.baselineExposure) - (1 - stated)) < 1e-4)
    let seen = merged.reference == 0 ? truth : scene(3).map { frame(of: $0, fine: fine, w: w, h: h, view: view(merged.reference)) }
    var beside: [Double] = []
    for y in stride(from: 20, to: w - 20, by: 5) { for x in stride(from: 20, to: h - 20, by: 5) {
        // A quarter turn clockwise: shown at (x, y) is stored at (y, height − 1 − x).
        let i = (h - 3 - x + 1) * w + y + 1
        for c in 0..<3 where seen[c][i] > 0.02 { beside.append(Double(file.rgb[(y * file.w + x) * 3 + c] * unit / 2 / seen[c][i])) }
    } }
    beside.sort()
    #expect(beside.count > 5000 && abs(beside[beside.count / 2] - 1) < 0.01 && beside[beside.count / 10] > 0.9, "\(beside[beside.count / 2])")
}

/// The ultra wide's and the telephoto's sensors begin on red: a burst and a bracket of theirs come out as near the scene
/// as the main camera's, and whole, for nothing is cut off a pattern that begins on red.
@Test(arguments: [Shot.Series.burst, .bracket]) func aSeriesOfTheOtherLensesIsAsNearTheScene(_ kind: Shot.Series) throws {
    let lights: [Float] = kind == .burst ? [Float](repeating: 1, count: 6) : [1, 1, 1, 0.25, 5.6, 5.6]
    var errors: [Double] = []
    for pattern in [mainPattern, otherPattern] {
        let dir = try scratch("series-pattern")
        defer { try? FileManager.default.removeItem(at: dir) }
        let o = pattern == mainPattern ? 1 : 0, truth = try series(kind, scene(5), lights: lights, pattern: pattern, in: dir)
        let url = dir.appendingPathComponent("merged.dng"), merged = try Bracket.series(dir, to: url, white: 1)
        #expect(merged.width == w - 2 * o && merged.height == h - 2 * o)
        let seen = merged.reference == 0 ? truth : scene(5).map { frame(of: $0, fine: fine, w: w, h: h, view: view(merged.reference)) }
        errors.append(try off(url, seen, from: o))
    }
    print(String(format: "\(kind): off by %.5f beginning on blue, %.5f on red", errors[0], errors[1]))
    #expect(errors[1] < 1.1 * errors[0])
}

/// A series taken with depth: the merge carries the map, upright as it is, and is the picture it is without.
@Test func aSeriesDepthGoesIntoItsMerge() throws {
    let dir = try scratch("series-depth"), plain = try scratch("series-no-depth")
    defer { for d in [dir, plain] { try? FileManager.default.removeItem(at: d) } }
    // Farther along the sensor's rows and, less, down them, with a hole.
    let (dw, dh) = (w / 8, h / 8)
    var metres = (0..<(dw * dh)).map { 1 + Float($0 % dw) / 10 + Float($0 / dw) / 100 }
    metres[3 * dw + 5] = 0
    _ = try series(.burst, scene(3), lights: [1, 1, 1], orientation: 6, depth: DepthMap(width: dw, height: dh, metres: metres), in: dir)
    _ = try series(.burst, scene(3), lights: [1, 1, 1], orientation: 6, in: plain)
    let url = dir.appendingPathComponent("merged.dng"), without = plain.appendingPathComponent("merged.dng")
    let merged = try Bracket.series(dir, to: url, white: 1), other = try Bracket.series(plain, to: without, white: 1)
    #expect(merged.reference == other.reference)
    let map = try #require(DNGDepth(Data(contentsOf: url)))
    #expect(map.width == dh && map.height == dw)
    for y in 0..<map.height { for x in 0..<map.width {
        // A quarter turn clockwise, as the picture's.
        let (sx, sy) = (y, dh - 1 - x)
        #expect(abs(map.metres[y * map.width + x] - (1 + Float(sx) / 10 + Float(sy) / 100)) < 0.06, "\(x), \(y)")
    } }
    #expect(try DNGDepth(Data(contentsOf: without)) == nil)
    let (a, b) = (try readLinearDNG(url), try readLinearDNG(without))
    #expect(a.w == b.w && a.baselineExposure == b.baselineExposure && a.rgb == b.rgb)
}

/// With what places the lens, the merge's map is made at a quarter of the frame's pixels, still upright.
@Test func aSeriesDepthIsMadeFinerAndUpright() throws {
    let dir = try scratch("series-fine-depth")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (dw, dh) = (w / 8, h / 8), metres = (0..<(dw * dh)).map { 2 + Float($0 % dw) / 40 + Float($0 / dw) / 100 }
    _ = try series(.burst, scene(3), lights: [1, 1], orientation: 6, depth: DepthMap(width: dw, height: dh, metres: metres), focal: 0.66 * Double(w), in: dir)
    let url = dir.appendingPathComponent("merged.dng"), merged = try Bracket.series(dir, to: url, white: 1)
    let map = try #require(DNGDepth(Data(contentsOf: url)))
    #expect(map.width == h / 4 && map.height == w / 4 && merged.notes.contains { $0.hasPrefix("depth from the LiDAR") })
    for y in stride(from: 4, to: map.height - 4, by: 7) { for x in stride(from: 4, to: map.width - 4, by: 7) {
        let (sx, sy) = (Float(y) / 2, Float(map.width - 1 - x) / 2)
        #expect(abs(map.metres[y * map.width + x] / (2 + sx / 40 + sy / 100) - 1) < 0.03, "\(x), \(y)")
    } }
}

/// The sensor's noise is found from the frames alone, whatever is in them, and goes with the ISO.
@Test func theSensorsNoiseIsFoundFromItsFrames() throws {
    var rng = Rng(s: 5)
    let planes = scene(21, times: 2).map { frame(of: $0, fine: fine, w: w, h: h) }
    let all = [Float(0.3), 1, 3].map { light -> (iso: Double, points: [(x: Double, v: Double)]) in
        let d = MosaicDNG(width: w, height: h, sensels: sensels(planes, light: light, rng: &rng), pattern: [2, 1, 1, 0], black: black, white: 4095,
                          cameraToXYZ: LinearDNGWriter.rec2020ToXYZ)
        return (80, Mosaic(d, clip: 0.985, iso: 80).plain())
    }
    let law = try #require(Mosaic.noise(all))
    for v in [0.005, 0.05, 0.4] {
        let found = law.gain * 80 * v + law.read * 6400, own = (4 + 0.0065 * v * 4079) / (4079 * 4079)
        print("noise at \(v): \(found / own) of the sensor's")
        #expect(found / own > 0.6 && found / own < 1.7, "at \(v): \(found / own) of the sensor's own")
    }
}
