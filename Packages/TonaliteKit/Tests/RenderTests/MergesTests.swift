// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The HDR merge and the focus stack through the editor's own decode (docs/MERGES.md): what the decodes (the
// server's, Core Image's) do to a RAW's highlights, which the merges' near-white and their files' white rest on; a
// bracket of made-up RAWs merged and opened as the editor opens it; a bracket of rendered photos whose red alone
// clipped; a stack of rendered photos.

#if canImport(CoreImage)
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Decode
@testable import MultiFrame
@testable import PhotoMerge
import Still
import Stitch

/// A half float's value (Float16 is not on every Mac this tests on).
private func half(_ h: UInt16) -> Float {
    let e = Int((h >> 10) & 0x1F), m = Float(h & 0x3FF)
    let v: Float = e == 0 ? m / 16_777_216 : (1 + m / 1024) * Float(sign: .plus, exponent: e - 15, significand: 1)
    return h & 0x8000 != 0 ? -v : v
}

/// A photo as the editor decodes it, whole: three floats a pixel.
private func decoded(_ url: URL) throws -> (w: Int, h: Int, rgb: [Float]) {
    var (w, h) = (0, 0)
    var rgb: [Float] = []
    try ImageDecoder.decodeRows(url, maxDimension: 1 << 20, begin: { (w, h) = ($0, $1); rgb = [Float](repeating: 0, count: $0 * $1 * 3) }) { y, rows, bytes in
        let halves = bytes.bindMemory(to: UInt16.self)
        for i in 0..<(rows * w) { for c in 0..<3 { rgb[(y * w + i) * 3 + c] = half(halves[i * 4 + c]) } }
    }
    return (w, h, rgb)
}

private struct Random {
    var s: UInt64
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    mutating func u() -> Double { Double(next() % 1_000_000) / 1_000_000 + 5e-7 }
    mutating func n() -> Double { let a = u(); return (-2 * log(a)).squareRoot() * cos(2 * Double.pi * u()) }
}

/// A test card: random discs and squares of different light on a dark ground, one value a pixel.
private func card(_ w: Int, _ h: Int, seed: UInt64, count: Int, radius: (Double, Double)) -> [Float] {
    var rng = Random(s: seed)
    func r() -> Double { Double(rng.next() % 10_000) / 10_000 }
    var lin = [Float](repeating: 0.05, count: w * h)
    for _ in 0..<count {
        let cx = r() * Double(w), cy = r() * Double(h), rad = radius.0 + r() * radius.1, v = 0.02 + r() * 0.9
        let square = r() < 0.5
        let (x0, y0) = (Int(max(cx - rad, 0)), Int(max(cy - rad, 0)))
        for y in y0..<max(y0, min(Int(cy + rad), h)) {
            for x in x0..<max(x0, min(Int(cx + rad), w)) {
                let (dx, dy) = (Double(x) - cx, Double(y) - cy)
                if square || dx * dx + dy * dy < rad * rad { lin[y * w + x] = Float(v) }
            }
        }
    }
    return lin
}

/// A frame of `w × h` of a scene drawn `fine` times finer, moved by (dx, dy) of its own pixels: each pixel the mean
/// of the scene under it.
private func frame(of scene: [Float], fine: Int, w: Int, h: Int, dx: Double = 0, dy: Double = 0) -> [Float] {
    let (sw, sh) = (w * fine, h * fine)
    func at(_ x: Double, _ y: Double) -> Float {
        let xc = min(max(x, 0), Double(sw - 1)), yc = min(max(y, 0), Double(sh - 1))
        let x0 = min(Int(xc), sw - 2), y0 = min(Int(yc), sh - 2)
        let fx = Float(xc - Double(x0)), fy = Float(yc - Double(y0))
        let top = scene[y0 * sw + x0] * (1 - fx) + scene[y0 * sw + x0 + 1] * fx
        let bottom = scene[(y0 + 1) * sw + x0] * (1 - fx) + scene[(y0 + 1) * sw + x0 + 1] * fx
        return top * (1 - fy) + bottom * fy
    }
    var out = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            var sum: Float = 0
            for j in 0..<fine { for i in 0..<fine { sum += at((Double(x) + dx) * Double(fine) + Double(i), (Double(y) + dy) * Double(fine) + Double(j)) } }
            out[y * w + x] = sum / Float(fine * fine)
        }
    }
    return out
}

/// A camera's RAW of `radiance` (its white at 1, each colour `tint` of it), exposed `k` times: an RGGB mosaic of 14
/// bits with a sensor's noise, its colours Rec. 2020's and its white balance none, so that the decode's values are
/// the sensor's times 2 to the baseline exposure; `seconds` at ISO 100 in its EXIF.
private func raw(_ radiance: [Float], w: Int, h: Int, tint: [Float], k: Double, seconds: Double, rng: inout Random, at date: Date = Date(),
                 noise: (gain: Double, read: Double) = (5e-5, 1e-7), ours: Bool = false) -> MosaicDNG {
    let (black, white): (Float, Float) = (256, 16383)
    let (gain, read) = noise
    var sensels = [UInt16](repeating: 0, count: w * h)
    let pattern: [UInt8] = [0, 1, 1, 2]
    for y in 0..<h {
        for x in 0..<w {
            let v = Double(radiance[y * w + x] * tint[Int(pattern[(y % 2) * 2 + x % 2])]) * k
            let noisy = v + (gain * v + read).squareRoot() * rng.n()
            sensels[y * w + x] = UInt16(min(white, max(0, black + Float(noisy) * (white - black))).rounded())
        }
    }
    var dng = MosaicDNG(width: w, height: h, sensels: sensels, pattern: pattern, black: black, white: white,
                        cameraToXYZ: LinearDNGWriter.rec2020ToXYZ)
    dng.exif.exposureSeconds = seconds
    dng.exif.iso = 100
    dng.dateTime = Shot.exifDate(date, timeZone: .current)
    // Another camera's opens at the stand-in; the phone's own, at the gain it states.
    if !ours { dng.software = "A camera" }
    return dng
}

private func scratch(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func centile(_ v: [Double], _ p: Int) -> Double { v.isEmpty ? .nan : v.sorted()[min(v.count - 1, v.count * p / 100)] }

/// A RAW as Core Image decodes it, set as the editor sets it (`ImageDecoder.loadApple`): the decode of a RAW the
/// phone does not unpack itself, and of every linear DNG. Whole, three floats a pixel, as `decoded`.
private func decodedByCoreImage(_ url: URL) throws -> (w: Int, h: Int, rgb: [Float]) {
    let (image, _, _, _, _) = try ImageDecoder.loadApple(url, maxDimension: .greatestFiniteMagnitude, toneMap: false)
    let extent = image.extent.integral
    let (w, h) = (Int(extent.width), Int(extent.height))
    let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    var halves = [UInt16](repeating: 0, count: w * h * 4)
    halves.withUnsafeMutableBytes {
        context.render(image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)), toBitmap: $0.baseAddress!,
                       rowBytes: w * 8, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAh, colorSpace: space)
    }
    var rgb = [Float](repeating: 0, count: w * h * 3)
    for i in 0..<(w * h) { for c in 0..<3 { rgb[i * 3 + c] = half(halves[i * 4 + c]) } }
    return (w, h, rgb)
}

/// What the merges' near-white for a RAW (`PhotoMerge.rawNearWhite`) and their files' white (`Bracket.peakShare`)
/// rest on: where the editor's decode stops measuring. Two decodes reach the merges (docs/MERGES.md, "Clipped
/// samples"). A RAW the phone unpacks (a DNG of a mosaic, these) is decoded as the server decodes it (docs/DESIGN.md,
/// "The RAW decode, the server's"): a sensel is measured up to the ingest's clip level (98 % of the brightest sample,
/// at most 98.5 % of the white: `Levels.ingestClip`), and what clipped is rebuilt at or above it. Core Image, which
/// decodes the RAWs the phone does not unpack and every linear DNG (the merges' own files), gives the sensor's values
/// times 2 to the baseline exposure; but a green at or above 90 % of the RAW's white it takes for clipped: a green
/// leaf's stays at 90 % however bright it was, and a pale thing's is rebuilt from its red and blue (about their
/// mean), which is a guess and no measurement. A red or a blue alone runs to the sensor's white. The merges' 85 % is
/// under both.
@Test func eachDecodeStopsMeasuringARawUnderTheMergesNearWhite() throws {
    let dir = try scratch("clip")
    defer { try? FileManager.default.removeItem(at: dir) }
    // Patches 64 wide of camera RGB; the decode's values over the decoded white.
    func patches(_ colours: [(Float, Float, Float)], name: String, neutral: [Float] = [1, 1, 1],
                 decode: (URL) throws -> (w: Int, h: Int, rgb: [Float])) throws -> [(Float, Float, Float)] {
        let (pw, h) = (64, 256), w = 64 * colours.count
        var rng = Random(s: 1)
        var out: [(Float, Float, Float)] = []
        var radiance = [Float](repeating: 1, count: w * h)
        // One mosaic a channel would do; simpler, the three colours of each patch written straight into the mosaic.
        var dng = raw(radiance, w: w, h: h, tint: [0, 0, 0], k: 0, seconds: 0.01, rng: &rng)
        // `neutral`: what the sensor reads of a white thing (the camera's white balance divides by it); a colour
        // here is as balanced, the sensel that times the neutral, clipped at the sensor's white.
        dng.asShotNeutral = neutral
        for y in 0..<h {
            for x in 0..<w {
                let p = colours[x / pw]
                let c = Int(dng.pattern[(y % 2) * 2 + x % 2])
                let v = [p.0, p.1, p.2][c] * neutral[c]
                dng.sensels[y * w + x] = UInt16(min(dng.white, dng.black + v * (dng.white - dng.black)).rounded())
            }
        }
        radiance = []
        let url = dir.appendingPathComponent(UUID().uuidString + "-" + name)
        try dng.write(to: url)
        let white = Float(pow(2, ImageDecoder.baselineExposure(url)))
        #expect(white == Float(pow(2, ImageDecoder.standInBaselineEV)), "a camera's RAW is decoded at the stand-in")
        let picture = try decode(url)
        for k in colours.indices {
            let i = (100 * picture.w + k * pw + pw / 2) * 3
            out.append((picture.rgb[i] / white, picture.rgb[i + 1] / white, picture.rgb[i + 2] / white))
        }
        return out
    }
    // These mosaics are the phone's own decode's (`DecodedImage.rawDecode`, `.tonalite`).
    let probe = dir.appendingPathComponent("probe.dng")
    var rng = Random(s: 1)
    try raw([Float](repeating: 0.5, count: 256 * 256), w: 256, h: 256, tint: [1, 1, 1], k: 1, seconds: 0.01, rng: &rng).write(to: probe)
    #expect(ImageDecoder.rawDecode(of: probe) == .tonalite)
    for (decoder, decode) in [("the server's", decoded), ("Core Image's", decodedByCoreImage)] as [(String, (URL) throws -> (w: Int, h: Int, rgb: [Float]))] {
        let server = decoder == "the server's"
        // Greys: the values themselves, to the white.
        let greys = try patches([0.1, 0.5, 0.8, 0.95, 1.0, 1.5].map { ($0, $0, $0) }, name: "greys.dng", decode: decode)
        for (want, got) in zip([0.1, 0.5, 0.8, 0.95, 1.0, 1.0] as [Float], greys) {
            #expect(abs(got.0 - want) < 0.01 && abs(got.1 - want) < 0.01 && abs(got.2 - want) < 0.01, "\(decoder): grey \(want): \(got)")
        }
        // With a white balance to apply (red × 2, blue × 1.54), a grey over the white runs on, rebuilt from the
        // colours that did not clip, to where the last one does: twice the white.
        let balanced = try patches([0.5, 1.0, 1.3, 2.0, 2.6].map { ($0, $0, $0) }, name: "balanced.dng", neutral: [0.5, 1, 0.65], decode: decode)
        for (want, got) in zip([0.5, 1.0, 1.3, 2.0, 2.0] as [Float], balanced) {
            #expect(abs(got.0 - want) < 0.03 && abs(got.1 - want) < 0.03 && abs(got.2 - want) < 0.03, "\(decoder): balanced grey \(want): \(got)")
        }
        // A green thing. The server's decode measures it to its clip level and gives what clipped at or above it;
        // Core Image stops its green at 90 %.
        let greens = try patches([0.5, 0.8, 0.88, 0.92, 1.0, 1.5].map { (0.3 * $0, $0, 0.2 * $0) }, name: "greens.dng", decode: decode)
        for (level, got) in zip([0.5, 0.8, 0.88, 0.92, 1.0, 1.5] as [Float], greens) {
            if server {
                #expect(level < 0.95 ? abs(got.1 - level) < 0.01 : got.1 > 0.97, "\(decoder): green \(level): \(got)")
            } else {
                #expect(abs(got.1 - min(level, 0.9)) < 0.01, "\(decoder): green \(level): \(got)")
            }
        }
        // A red thing: its red runs to the white.
        let reds = try patches([0.5, 0.92, 0.97, 1.5].map { ($0, 0.3 * $0, 0.2 * $0) }, name: "reds.dng", decode: decode)
        for (want, got) in zip([0.5, 0.92, 0.97, 1.0] as [Float], reds) { #expect(abs(got.0 - want) < 0.01, "\(decoder): red \(want): \(got)") }
        // A pale thing whose green clipped (it was 1.2). The server's decode gives it white, each of its three at or
        // above the clip level; Core Image rebuilds the green beside its red and blue, which are moved a little too.
        // (Four patches: Core Image opens no DNG under about 100 kB.)
        let pale = try patches([(0.95, 1.2, 0.99), (0.5, 0.5, 0.5), (0.5, 0.5, 0.5), (0.5, 0.5, 0.5)], name: "pale.dng", decode: decode)
        if server {
            #expect(min(pale[0].0, pale[0].1, pale[0].2) > 0.97, "\(decoder): a clipped green beside red and blue: \(pale[0])")
        } else {
            #expect(pale[0].1 > 0.94 && pale[0].1 < 1.0 && abs(pale[0].0 - 0.95) < 0.03 && abs(pale[0].2 - 0.99) < 0.03, "\(decoder): a clipped green beside red and blue: \(pale[0])")
        }
    }
    // So a decoded value is a measurement only under 90 % of the decoded white through Core Image, under the clip
    // level (some 97 % here) through the server's: the merges stop at 85 %, under both.
    #expect(PhotoMerge.rawNearWhite < 0.89 && PhotoMerge.rawNearWhite >= 0.85)

    // A linear DNG of floats, as the merges write theirs: green stops at 90 % of the file's white too.
    let url = dir.appendingPathComponent("linear.dng")
    let (w, h) = (384, 256)
    let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0.5)
    var rows = [Float](repeating: 0, count: w * h * 3)
    let levels: [Float] = [0.5, 0.84, 0.88, 0.95, 1.0, 1.0]
    for y in 0..<h {
        for x in 0..<w {
            let k = levels[x / 64], i = (y * w + x) * 3
            (rows[i], rows[i + 1], rows[i + 2]) = (0.3 * k, k, 0.2 * k)
        }
    }
    try rows.withUnsafeBufferPointer { try writer.append($0, rows: h) }
    try writer.finish()
    #expect(ImageDecoder.baselineExposure(url) == 0.5, "a merge keeps the BaselineExposure it states")
    let linear = try decoded(url)
    for (k, want) in zip(levels.indices, [0.5, 0.84, 0.88, 0.9, 0.9, 0.9] as [Float]) {
        let got = linear.rgb[(100 * w + k * 64 + 32) * 3 + 1] / Float(pow(2, 0.5))
        #expect(abs(got - want) < 0.01, "a merge's green \(want): \(got)")
    }
    // So a merge's brightest value is put at 85 % of its file's white.
    #expect(Bracket.peakShare < 0.89)
}

/// A bracket of a camera's RAWs, two stops either side, held a few pixels off, its greens the first to clip:
/// merged through the editor's decode, it opens as bright as its middle frame does in the editor, and holds the
/// highlights that frame clipped.
@Test func aBracketOfRAWsMergesAsBrightAsItsMiddleFrame() throws {
    let (w, h, fine) = (640, 448, 2)
    let scene = card(w * fine, h * fine, seed: 5, count: 900, radius: (6, 40)).map { 3.2 * $0 * $0 }
    let tint: [Float] = [0.8, 1, 0.6]
    let dir = try scratch("raw-bracket")
    defer { try? FileManager.default.removeItem(at: dir) }
    var rng = Random(s: 17)
    let truth = frame(of: scene, fine: fine, w: w, h: h)
    var sources: [PhotoMerge.Source] = []
    let bracket: [(String, Double, Double, Double, Double)] = [("dark.dng", 0.25, 1.0 / 400, 2.6, -1.4), ("middle.dng", 1.0, 1.0 / 100, 0.0, 0.0), ("bright.dng", 4.0, 1.0 / 25, -3.2, 2.3)]
    for (name, k, seconds, dx, dy) in bracket {
        let radiance = name == "middle.dng" ? truth : frame(of: scene, fine: fine, w: w, h: h, dx: dx, dy: dy)
        let url = dir.appendingPathComponent(name)
        try raw(radiance, w: w, h: h, tint: tint, k: k, seconds: seconds, rng: &rng).write(to: url)
        sources.append(PhotoMerge.Source(url: url, name: name))
    }
    // What the phone's decode says of them.
    let (photos, file) = PhotoMerge.describe(sources)
    #expect(photos.map(\.light) == [0.25, 1, 4])
    #expect(photos.allSatisfy { $0.linear && $0.clipSpace == nil && $0.nearWhite == PhotoMerge.rawNearWhite })
    #expect(photos.allSatisfy { abs($0.white - Float(pow(2, 1.15))) < 1e-5 })
    #expect(file.make == "Apple" && file.model == "iPhone")
    // One whose file states a stop of gain to come recorded half of what its shutter and its ISO say.
    var other = Random(s: 18)
    var gained = raw(truth, w: w, h: h, tint: tint, k: 0.5, seconds: 1.0 / 100, rng: &other)
    gained.baselineExposure = 1
    let gainedURL = dir.appendingPathComponent("gained.dng")
    try gained.write(to: gainedURL)
    #expect(abs((ImageDecoder.statedBaselineExposure(gainedURL) ?? 0) - 1) < 1e-4)
    #expect(abs((PhotoMerge.describe([PhotoMerge.Source(url: gainedURL, name: "gained.dng")]).0[0].light ?? 0) - 0.5) < 1e-4)
    // The phone's own is decoded at that gain, so its white is at 2; what it recorded is the same.
    gained.software = "Tonalite"
    let ownURL = dir.appendingPathComponent("own.dng")
    try gained.write(to: ownURL)
    let own = PhotoMerge.describe([PhotoMerge.Source(url: ownURL, name: "own.dng")]).0[0]
    #expect(abs(own.white - 2) < 1e-4 && abs((own.light ?? 0) - 0.5) < 1e-4)

    let out = dir.appendingPathComponent("merged.dng")
    var said: [String] = []
    let start = Date()
    let outcome = try PhotoMerge.hdr(sources, to: out) { what, _ in if said.last != what { said.append(what) } }
    print(String(format: "RAW bracket merged in %.1f s", Date().timeIntervalSince(start)))
    print(outcome.notes.joined(separator: "\n"))
    #expect(said == ["Reading the photos", "Aligning", "Merging", "Writing"])
    #expect(outcome.notes[0].contains("the reference middle.dng"))
    #expect(outcome.notes.contains { $0.hasPrefix("dark.dng: aligned") } && outcome.notes.contains { $0.hasPrefix("bright.dng: aligned") })
    #expect(outcome.result.width == w && outcome.result.height == h && outcome.result.projection == .flat && outcome.result.empty == 0)
    // The stand-in plus the merge's headroom: as the panorama's merges state theirs.
    #expect(outcome.result.baselineExposure > Merge.editorExposure + 1 && outcome.result.baselineExposure < Merge.editorExposure + 2)

    // Opened as the editor opens them: the merge beside its middle frame, and beside the radiance.
    let white = Float(pow(2, 1.15))
    let merged = try decoded(out)
    let middle = try decoded(sources[1].url)
    #expect(merged.w == w && merged.h == h)
    // The frames held off, each put where the reference sees it as the merge puts it: a bilinear sample (the
    // server's too, crates/merge's `sample`) at its known offset, in the middle frame's units; nil where a tap of it
    // is near its white.
    let held = try [0, 2].map { (picture: try decoded(sources[$0].url), k: Float(bracket[$0].1), dx: bracket[$0].3, dy: bracket[$0].4) }
    func placed(_ f: (picture: (w: Int, h: Int, rgb: [Float]), k: Float, dx: Double, dy: Double), _ x: Int, _ y: Int, _ c: Int) -> Float? {
        let (sx, sy) = (Double(x) - f.dx, Double(y) - f.dy)
        let (x0, y0) = (Int(sx.rounded(.down)), Int(sy.rounded(.down)))
        guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h else { return nil }
        let (fx, fy) = (Float(sx - Double(x0)), Float(sy - Double(y0)))
        var taps: [Float] = []
        for (tx, ty) in [(x0, y0), (x0 + 1, y0), (x0, y0 + 1), (x0 + 1, y0 + 1)] {
            let i = (ty * w + tx) * 3
            guard max(f.picture.rgb[i], f.picture.rgb[i + 1], f.picture.rgb[i + 2]) / white < PhotoMerge.rawNearWhite else { return nil }
            taps.append(f.picture.rgb[i + c] / white)
        }
        return ((taps[0] * (1 - fx) + taps[1] * fx) * (1 - fy) + (taps[2] * (1 - fx) + taps[3] * fx) * fy) / f.k
    }
    var beside: [Double] = [], lit: [Double] = [], alone: [Double] = [], highlights: [Double] = [], greens: [Double] = []
    // Where the bright frame measured (the merge's mostly), and where only the dark one did: the merge, the middle
    // frame and that frame put in place, at the same places.
    var underBright: [(merge: Double, middle: Double, put: Double)] = [], underDark: [(merge: Double, middle: Double, put: Double)] = []
    for y in stride(from: 12, to: h - 12, by: 2) {
        for x in stride(from: 12, to: w - 12, by: 2) {
            let i = (y * w + x) * 3
            let most = max(middle.rgb[i], middle.rgb[i + 1], middle.rgb[i + 2]) / white
            for c in 0..<3 {
                let want = Double(truth[y * w + x] * tint[c]), got = Double(merged.rgb[i + c] / white)
                // Where the middle frame is well exposed, the merge is as bright.
                if most > 0.1, most < 0.7 { beside.append(abs(Double(merged.rgb[i + c] / middle.rgb[i + c]) - 1)) }
                // Against the radiance, where the middle frame measured it too: the merge, and that frame alone.
                if want > 0.05, most < 0.8 {
                    lit.append(abs(got / want - 1))
                    alone.append(abs(Double(middle.rgb[i + c] / white) / want - 1))
                    let errors = (merge: abs(got / want - 1), middle: abs(Double(middle.rgb[i + c] / white) / want - 1))
                    if let v = placed(held[1], x, y, c) {
                        underBright.append((errors.merge, errors.middle, abs(Double(v) / want - 1)))
                    } else if let v = placed(held[0], x, y, c) {
                        underDark.append((errors.merge, errors.middle, abs(Double(v) / want - 1)))
                    }
                }
                if want > 1.1 { highlights.append(abs(got / want - 1)) }
                // Greens the middle frame gives at 90 % of its white, whatever they were.
                if c == 1, want > 0.92, want < 1.2 { greens.append(got / want - 1) }
            }
        }
    }
    print(String(format: "RAW bracket: beside its middle frame, median %.2f %% apart; against the radiance, median %.2f %%, 90th centile %.1f %% (the middle frame alone %.2f %%, %.1f %%); %d highlights, median %.2f %%; greens clipped in the middle frame %+.2f %%",
                 100 * centile(beside, 50), 100 * centile(lit, 50), 100 * centile(lit, 90), 100 * centile(alone, 50), 100 * centile(alone, 90),
                 highlights.count, 100 * centile(highlights, 50), 100 * centile(greens, 50)))
    #expect(beside.count > 5000 && centile(beside, 50) < 0.02, "the merge is \(centile(beside, 50)) from its middle frame")
    // The scene's edges are as hard as a pixel: what a demosaic makes of them is most of what either is off by.
    #expect(centile(lit, 50) < 0.02 && centile(lit, 50) < centile(alone, 50), "the merge is \(centile(lit, 50)) from the radiance")
    for (name, set) in [("the bright frame", underBright), ("only the dark frame", underDark)] {
        print(String(format: "RAW bracket: where %@ measured (%d), at the 90th centile the merge %.1f %%, the middle frame %.1f %%, that frame put in place %.1f %%",
                     name, set.count, 100 * centile(set.map(\.merge), 90), 100 * centile(set.map(\.middle), 90), 100 * centile(set.map(\.put), 90)))
    }
    // At the 90th centile, the edges. The frames are the server's demosaic (RCD), as sharp as a pixel's edge allows;
    // the frames held off are put in place by a bilinear sample, and at a hard edge the middle frame's sample is
    // dropped (one of its four taps near white, though weighed 0; until 2026-12-24 also as a ghost against the softer
    // estimate), leaving the dark frame's (crates/merge's `sample`). The figures are of before that day. So: where the bright frame measured, the merge is as near the radiance as the middle frame
    // alone (6.0 % against 5.3 % with the ingest's clip flags, 5.3 % before them, 2026-12-21: a flagged pixel and
    // the samples that touch it are dropped too); where only the dark one did, no further than that frame put in
    // place (21.7 % against 26.3 %; the middle frame alone, 9.3 %). Through Core Image's softer demosaic, until v0.2.2, the merge was
    // within 1.25 times its middle frame over all of them (23 % against 22 %): docs/TESTING.md, "The merges".
    let (bright, dark) = ((merge: underBright.map(\.merge), middle: underBright.map(\.middle)), (merge: underDark.map(\.merge), put: underDark.map(\.put)))
    #expect(underBright.count > 5000 && centile(bright.merge, 90) < 1.25 * centile(bright.middle, 90),
            "where the bright frame measured, the merge is \(centile(bright.merge, 90)) off, its middle frame \(centile(bright.middle, 90))")
    #expect(underDark.count > 5000 && centile(dark.merge, 90) < centile(dark.put, 90),
            "where only the dark frame measured, the merge is \(centile(dark.merge, 90)) off, that frame put in place \(centile(dark.put, 90))")
    #expect(highlights.count > 2000 && centile(highlights, 50) < 0.02, "highlights \(centile(highlights, 50)) off")
    // Taken for measurements at the server's 95 %, the middle frame's would pull these down.
    #expect(greens.count > 500 && abs(centile(greens, 50)) < 0.01, "greens \(centile(greens, 50)) off")
}

/// The server's ingest finds where each of a frame's colours saturates (a spike at the top of its histogram, or the
/// brightest sample: `Levels.ingestClip`, 98 % of it) and rebuilds what reached it from the colours that did not; its
/// alpha flags the pixels it rebuilt, and the server's merge takes them for saturated whatever their value
/// (crates/merge: `clipped || v ≥ NEAR_WHITE`). A camera whose green saturates short of its declared white, at 70 %
/// here, has a clip level under the merges' 85 %: a lamp's green that clipped in the middle frame decodes rebuilt
/// under 85 %, and would pass for a measurement there, beside the dark frame that measured it. The decode carries the
/// flag to the merge (`decodeRows`' alpha), the editor's picture stays opaque, and the merge takes the lamp from the
/// dark frame (docs/MERGES.md, "Clipped samples").
@Test func whatTheIngestRebuiltIsNoMeasurementInAMerge() throws {
    let (w, h) = (384, 256)
    let dir = try scratch("rebuilt")
    defer { try? FileManager.default.removeItem(at: dir) }
    // A green ground with some detail, at most 46 % of the middle frame's white; a lamp, its green at 1.6.
    let ground = card(w, h, seed: 3, count: 120, radius: (4, 20)).map { 0.5 * $0 }
    let lamp = (x: 128..<256, y: 64..<192), lampColour: [Float] = [0.5, 1.6, 0.4]
    func colour(_ x: Int, _ y: Int) -> [Float] {
        lamp.x.contains(x) && lamp.y.contains(y) ? lampColour : [0.3 * ground[y * w + x], ground[y * w + x], 0.2 * ground[y * w + x]]
    }
    var rng = Random(s: 29)
    var sources: [PhotoMerge.Source] = []
    for (name, k, seconds) in [("dark.dng", 0.25, 1.0 / 400), ("middle.dng", 1.0, 1.0 / 100)] {
        var dng = raw([Float](repeating: 0, count: w * h), w: w, h: h, tint: [0, 0, 0], k: 0, seconds: seconds, rng: &rng)
        // The sensor's saturation: 70 % of the white the file declares.
        let saturation = dng.black + 0.7 * (dng.white - dng.black)
        for y in 0..<h {
            for x in 0..<w {
                let v = Double(colour(x, y)[Int(dng.pattern[(y % 2) * 2 + x % 2])]) * k
                let noisy = v + (5e-5 * v + 1e-7).squareRoot() * rng.n()
                dng.sensels[y * w + x] = UInt16(min(saturation, max(0, dng.black + Float(noisy) * (dng.white - dng.black))).rounded())
            }
        }
        let url = dir.appendingPathComponent(name)
        try dng.write(to: url)
        sources.append(PhotoMerge.Source(url: url, name: name))
    }
    #expect(sources.allSatisfy { ImageDecoder.rawDecode(of: $0.url) == .tonalite })
    let white = Float(pow(2, 1.15))
    func inside(_ x: Int, _ y: Int) -> Bool { lamp.x.dropFirst(8).dropLast(8).contains(x) && lamp.y.dropFirst(8).dropLast(8).contains(y) }
    func near(_ x: Int, _ y: Int) -> Bool { ((lamp.x.lowerBound - 2)..<(lamp.x.upperBound + 2)).contains(x) && ((lamp.y.lowerBound - 2)..<(lamp.y.upperBound + 2)).contains(y) }

    // The decode's alpha: 0 where the ingest rebuilt, 1 elsewhere; the editor's picture of the same file, opaque.
    for (i, source) in sources.enumerated() {
        var (lit, flagged, around, flaggedAround) = (0, 0, 0, 0)
        var greens: [Double] = []
        var width = 0
        try ImageDecoder.decodeRows(source.url, maxDimension: 1 << 20, begin: { width = $0; _ = $1 }) { y, rows, bytes in
            let halves = bytes.bindMemory(to: UInt16.self)
            for r in 0..<rows {
                for x in 0..<width {
                    let a = half(halves[(r * width + x) * 4 + 3])
                    if inside(x, y + r) {
                        lit += 1
                        if a == 0 { flagged += 1 }
                        greens.append(Double(half(halves[(r * width + x) * 4 + 1]) / white))
                    } else if !near(x, y + r) {
                        around += 1
                        if a != 1 { flaggedAround += 1 }
                    }
                }
            }
        }
        print(String(format: "rebuilt: %@: the lamp's green decoded at %.3f of white, %d of %d of its pixels flagged; %d of %d of the ground's",
                     source.name, centile(greens, 50), flagged, lit, flaggedAround, around))
        if i == 0 {
            #expect(flagged == 0 && abs(centile(greens, 50) / 0.4 - 1) < 0.01, "the dark frame measured the lamp: \(flagged) flagged, \(centile(greens, 50))")
        } else {
            #expect(flagged == lit, "the middle frame's lamp was rebuilt: \(flagged) of \(lit) flagged")
            #expect(centile(greens, 50) < Double(PhotoMerge.rawNearWhite), "rebuilt under the merges' near-white: \(centile(greens, 50))")
        }
        #expect(flaggedAround == 0, "\(flaggedAround) of the ground's pixels flagged")
        let picture = try ImageDecoder.loadFull(.file(source.url), toneMap: false).0
        let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        var one = [UInt16](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAh])
        one.withUnsafeMutableBytes {
            context.render(picture, toBitmap: $0.baseAddress!, rowBytes: 8, bounds: CGRect(x: 192, y: 128, width: 1, height: 1), format: .RGBAh, colorSpace: space)
        }
        #expect(one[3] == 0x3C00, "the editor's picture is opaque where the ingest rebuilt")
    }

    // Merged: the lamp is the dark frame's measurement, not the middle frame's rebuilt green.
    let out = dir.appendingPathComponent("merged.dng")
    let outcome = try PhotoMerge.hdr(sources, to: out)
    print(outcome.notes.joined(separator: "\n"))
    #expect(outcome.notes[0].contains("the reference middle.dng"))
    let merged = try decoded(out)
    var greens: [Double] = []
    for y in 0..<h { for x in 0..<w where inside(x, y) { greens.append(Double(merged.rgb[(y * merged.w + x) * 3 + 1] / white) / Double(lampColour[1]) - 1) } }
    print(String(format: "rebuilt: the merged lamp's green %+.2f %% from what it was (median), %.2f %% at the 90th centile of its distance",
                 100 * centile(greens, 50), 100 * centile(greens.map(abs), 90)))
    #expect(abs(centile(greens, 50)) < 0.01 && centile(greens.map(abs), 90) < 0.03, "the merged lamp is \(centile(greens, 50)) off")
}

/// A burst as photo mode's camera leaves one (docs/PHOTO-MODE.md, "Brackets and bursts"): a folder of eight RAWs of
/// one exposure, each a pixel or two off the others with a phone sensor's grain, and `shot.json` naming them. Merged
/// through the editor's decode into `merged.dng` beside them, it opens as bright as one frame does, its grain about
/// one frame's over the root of eight, and what crossed one frame is left out.
@Test func aBurstOfRAWsMergesBesideThemWithItsGrainDown() throws {
    let (w, h, fine, n) = (640, 448, 2, 8)
    let scene = card(w * fine, h * fine, seed: 9, count: 160, radius: (20, 80)).map { 0.75 * $0 }
    let tint: [Float] = [0.8, 1, 0.6]
    let noise = (gain: 4e-4, read: 1e-6)
    let dir = try scratch("raw-burst")
    defer { try? FileManager.default.removeItem(at: dir) }
    var rng = Random(s: 23)
    let moves: [(Double, Double)] = [(0, 0), (1.3, -0.6), (-0.8, 1.7), (2.1, 0.9), (-1.6, -1.2), (0.4, 2.2), (-2.3, 0.3), (1.1, -1.9)]
    // Something crosses the sixth frame: a dark disc over a part of the picture.
    let thing = (x: 400.0, y: 250.0, r: 26.0)
    var frames: [Shot.Camera] = []
    for k in 0..<n {
        var radiance = frame(of: scene, fine: fine, w: w, h: h, dx: moves[k].0, dy: moves[k].1)
        if k == 5 {
            for y in 0..<h { for x in 0..<w where pow(Double(x) - thing.x, 2) + pow(Double(y) - thing.y, 2) < thing.r * thing.r { radiance[y * w + x] *= 0.3 } }
        }
        var camera = Shot.Camera(name: "main", file: "burst-main-\(k + 1).dng", width: w, height: h, time: Double(k) / 30)
        (camera.exposureSeconds, camera.iso) = (1.0 / 100, 100)
        // The phone's own frames, which state two stops of gain: they, and so their merge, open that bright.
        var dng = raw(radiance, w: w, h: h, tint: tint, k: 1, seconds: 1.0 / 100, rng: &rng, noise: noise, ours: true)
        dng.baselineExposure = 2
        try dng.write(to: dir.appendingPathComponent(camera.file))
        frames.append(camera)
    }
    var shot = Shot(taken: ISO8601DateFormatter().string(from: Date()), together: .single, cameras: [frames[0]])
    (shot.series, shot.frames) = (.burst, frames)
    try shot.write(dir)

    var said: [String] = []
    let start = Date()
    let outcome = try PhotoMerge.series(dir) { what, _ in if said.last != what { said.append(what) } }
    print(String(format: "RAW burst merged in %.1f s", Date().timeIntervalSince(start)))
    print(outcome.notes.joined(separator: "\n"))
    #expect(said == ["Reading the photos", "Aligning", "Merging", "Sharpening", "Writing"])
    #expect(outcome.url == dir.appendingPathComponent(Shot.mergedName(in: dir)) && FileManager.default.fileExists(atPath: outcome.url.path))
    #expect(outcome.notes[0].hasPrefix("Burst merge of 8 photos of one exposure, the reference burst-main-"))
    #expect(outcome.result.width == w && outcome.result.height == h)
    // The reference is the sharpest of the first three, alike here: whichever, its view is the merge's.
    let reference = try #require((0..<3).first { outcome.notes[0].contains("burst-main-\($0 + 1).dng") })
    let truth = frame(of: scene, fine: fine, w: w, h: h, dx: moves[reference].0, dy: moves[reference].1)

    let white: Float = 4
    #expect(outcome.result.baselineExposure > 1.9)
    let merged = try decoded(outcome.url)
    let one = try decoded(dir.appendingPathComponent(frames[reference].file))
    #expect(merged.w == w && merged.h == h)
    // Flat places: blocks of eight pixels whose surroundings, a dozen pixels each way, are one value of the scene
    // (a demosaic's reach, and the frames' shifts), and none of the thing's.
    var grain: [Double] = [], alone: [Double] = [], level: [Double] = [], sensor: [Double] = []
    for by in stride(from: 16, to: h - 32, by: 16) {
        for bx in stride(from: 16, to: w - 32, by: 16) {
            let v = truth[by * w + bx]
            var flat = v > 0.03 && pow(Double(bx) - thing.x, 2) + pow(Double(by) - thing.y, 2) > pow(thing.r + 30, 2)
            for y in (by - 12)..<(by + 20) where flat { for x in (bx - 12)..<(bx + 20) where abs(truth[y * w + x] - v) > 1e-6 { flat = false; break } }
            guard flat else { continue }
            func spread(_ rgb: [Float]) -> (mean: Double, sigma: Double) {
                var (sum, squares) = (0.0, 0.0)
                for y in by..<(by + 8) { for x in bx..<(bx + 8) { let g = Double(rgb[(y * w + x) * 3 + 1] / white); sum += g; squares += g * g } }
                let mean = sum / 64
                return (mean, max(squares / 64 - mean * mean, 0).squareRoot())
            }
            let (m, o) = (spread(merged.rgb), spread(one.rgb))
            grain.append(m.sigma)
            alone.append(o.sigma)
            level.append(m.mean / o.mean)
            sensor.append(o.sigma / (noise.gain * Double(v) + noise.read).squareRoot())
        }
    }
    let ratio = centile(zip(grain, alone).map { $0 / max($1, 1e-9) }, 50)
    print(String(format: "RAW burst: %d flat places; the merge's grain %.3f of one frame's at the median (1/√8 is %.3f); as bright within %.2f %%; one decoded frame's grain %.2f of its sensor's",
                 grain.count, ratio, 1 / Double(n).squareRoot(), 100 * abs(centile(level, 50) - 1), centile(sensor, 50)))
    #expect(grain.count > 100, "\(grain.count) flat places")
    #expect(ratio < 0.5 && ratio > 0.2, "the merge's grain is \(ratio) of one frame's")
    #expect(abs(centile(level, 50) - 1) < 0.01, "the merge is \(centile(level, 50)) as bright as its reference")
    // The thing that crossed the sixth frame: the place is as the other frames saw it.
    var (there, wanted) = (0.0, 0.0)
    for y in 0..<h { for x in 0..<w where pow(Double(x) - thing.x, 2) + pow(Double(y) - thing.y, 2) < pow(thing.r - 6, 2) {
        there += Double(merged.rgb[(y * w + x) * 3 + 1] / white)
        wanted += Double(truth[y * w + x] * tint[1])
    } }
    print(String(format: "RAW burst: where something crossed one frame, the merge is %.3f of the scene", there / wanted))
    #expect(abs(there / wanted - 1) < 0.03, "what crossed one frame is \(there / wanted) of the scene in the merge")
}

/// Where there is no camera (the simulator, dev/crawl), the shutter's bracket and burst are the test chart's
/// (`TestChart.series`): each merges beside its frames as the camera's would, the bracket about its own exposure,
/// the burst as a burst.
@Test func theTestChartsBracketAndBurstMergeAsTheCamerasWould() throws {
    let dir = try scratch("chart-series")
    defer { try? FileManager.default.removeItem(at: dir) }
    let white = Float(pow(2, 1.15))
    for kind in [Shot.Series.bracket, .burst] {
        let folder = dir.appendingPathComponent(kind.rawValue)
        let shot = try TestChart.series(kind, into: folder, date: Date())
        let start = Date()
        let outcome = try PhotoMerge.series(folder)
        print(String(format: "the chart's %@ merged in %.1f s", kind.rawValue, Date().timeIntervalSince(start)))
        print(outcome.notes.joined(separator: "\n"))
        #expect(outcome.url.lastPathComponent == Shot.mergedName(in: folder))
        let own = try #require(shot.cameras.first)
        let one = try decoded(folder.appendingPathComponent(own.file))
        // The size its own frame opens at. The chart's mosaic starts on blue (BGGR, `TestChart.frame`), and the decode puts
        // a mosaic on the RGGB phase as the server's ingest does (`Ingest.phase`: a column and a row off, whole 2 × 2
        // blocks kept): its 1024 × 768 open at 1022 × 766, in the editor and on the server alike (docs/TESTING.md).
        #expect(one.w == 1022 && one.h == 766, "the chart's frame opens at \(one.w) × \(one.h)")
        #expect(outcome.result.width == one.w && outcome.result.height == one.h, "the merge is \(outcome.result.width) × \(outcome.result.height)")
        if kind == .bracket {
            #expect(outcome.notes[0].hasPrefix("HDR merge of 6 photos") && outcome.notes[0].contains("the sharpest of the first 3"), "\(outcome.notes[0])")
        } else {
            #expect(outcome.notes[0].hasPrefix("Burst merge of 8 photos of one exposure"), "\(outcome.notes[0])")
        }
        #expect(!outcome.notes.contains { $0.contains("could not be aligned") || $0.contains("not aligned") }, "\(outcome.notes)")
        // As bright as the shot's own frame where that frame is well exposed.
        let merged = try decoded(outcome.url)
        #expect(merged.w == one.w && merged.h == one.h)
        var beside: [Double] = []
        for y in stride(from: 16, to: one.h - 16, by: 4) {
            for x in stride(from: 16, to: one.w - 16, by: 4) {
                let i = (y * one.w + x) * 3
                let most = max(one.rgb[i], one.rgb[i + 1], one.rgb[i + 2]) / white
                if most > 0.1, most < 0.7, one.rgb[i + 1] > 0.05 { beside.append(abs(Double(merged.rgb[i + 1] / one.rgb[i + 1]) - 1)) }
            }
        }
        #expect(beside.count > 5000 && centile(beside, 50) < 0.03, "the \(kind.rawValue)'s merge is \(centile(beside, 50)) from its own frame over \(beside.count) places")
    }
}

/// What the process holds now (its physical footprint, as the system counts it against an app), in MB, and the most
/// it has held.
private func held() -> (now: Double, most: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? (Double(info.phys_footprint) / 1e6, Double(info.ledger_phys_footprint_peak) / 1e6) : (.nan, .nan)
}

/// A bracket or a burst of the test chart at a camera's size, when SERIES_AT says it ("4224x3024", the iPhone 17
/// Pro's main camera): how long its merge takes and the most memory the process held, the files' making apart.
/// SERIES_KIND is `bracket` or `burst` (a burst by default), MERGE_BUDGET the budget (120 million by default),
/// SERIES_IN a folder to make it in and keep (made again only if it has no shot.json).
///   SERIES_AT=4224x3024 swift test --filter aSeriesOfTheChartAtACamerasSize
@Test(.enabled(if: ProcessInfo.processInfo.environment["SERIES_AT"] != nil))
func aSeriesOfTheChartAtACamerasSize() throws {
    let env = ProcessInfo.processInfo.environment
    let size = env["SERIES_AT"]!.split(separator: "x").compactMap { Int($0) }
    try #require(size.count == 2)
    let kind = Shot.Series(rawValue: env["SERIES_KIND"] ?? "burst") ?? .burst
    let folder = try env["SERIES_IN"].map { URL(fileURLWithPath: $0) } ?? scratch("chart-\(kind.rawValue)")
    if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("shot.json").path) {
        let made = Date()
        try TestChart.series(kind, into: folder, date: Date(), width: size[0], height: size[1])
        print(String(format: "made the chart's %@ at %d × %d in %.1f s, holding %.0f MB at most", kind.rawValue, size[0], size[1],
                     Date().timeIntervalSince(made), held().most))
    }
    let budget = Int(env["MERGE_BUDGET"] ?? "") ?? 120_000_000
    let before = held()
    let start = Date()
    var last = ""
    let outcome = try PhotoMerge.series(folder, budget: budget) { what, _ in
        if what != last {
            last = what
            print(String(format: "%@ from %.1f s, holding %.0f MB (%.0f MB at most so far)", what, Date().timeIntervalSince(start), held().now, held().most))
        }
    }
    print(outcome.notes.joined(separator: "\n"))
    print(String(format: "merged %@ (%d × %d) in %.1f s; the process's footprint %.0f MB at most (%.0f MB held and %.0f MB at most before the merge)",
                 outcome.url.path, outcome.result.width, outcome.result.height, Date().timeIntervalSince(start), held().most, before.now, before.most))
}

/// A bracket or a stack from anywhere, when HDR_PHOTOS or STACK_PHOTOS lists its photos (colon-separated), or a
/// folder of them: a check by eye on real photos, with how long it took and the most memory the process held.
/// MERGE_OUT is the DNG written (a temporary file by default), MERGE_BUDGET the budget (120 million by default),
/// STACK_FORCE=1 stacks photos that don't look like one stack.
///   HDR_PHOTOS=a.dng:b.dng:c.dng swift test --filter aBracketOrAStackFromAnywhere
@Test(.enabled(if: ProcessInfo.processInfo.environment["HDR_PHOTOS"] != nil || ProcessInfo.processInfo.environment["STACK_PHOTOS"] != nil))
func aBracketOrAStackFromAnywhere() throws {
    let env = ProcessInfo.processInfo.environment
    let stack = env["HDR_PHOTOS"] == nil
    var urls = (env["HDR_PHOTOS"] ?? env["STACK_PHOTOS"]!).split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    if urls.count == 1, (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        urls = try FileManager.default.contentsOfDirectory(at: urls[0], includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    let sources = urls.map { PhotoMerge.Source(url: $0, name: $0.lastPathComponent) }
    let out = env["MERGE_OUT"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory.appendingPathComponent(stack ? "photos-stacked.dng" : "photos-hdr.dng")
    let budget = Int(env["MERGE_BUDGET"] ?? "") ?? 120_000_000
    let start = Date()
    var last = ""
    let before = held().most
    let progress: (String, Double) -> Void = { what, share in
        if what != last {
            last = what
            print(String(format: "%@ from %.1f s, holding %.0f MB (%.0f MB at most so far)", what, Date().timeIntervalSince(start), held().now, held().most))
        }
    }
    let outcome = stack ? try PhotoMerge.focusStack(sources, to: out, force: env["STACK_FORCE"] == "1", budget: budget, progress: progress)
        : try PhotoMerge.hdr(sources, to: out, budget: budget, progress: progress)
    print(outcome.notes.joined(separator: "\n"))
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print(String(format: "wrote %@ (%d × %d, BaselineExposure %+.2f) in %.1f s; the process's footprint %.0f MB at most (%.0f MB before the merge), %.0f MB resident at most",
                 out.path, outcome.result.width, outcome.result.height, outcome.result.baselineExposure, Date().timeIntervalSince(start),
                 held().most, before, Double(usage.ru_maxrss) / 1e6))
}

/// An image of 16 bits in sRGB (its values linear, encoded here), with how it was exposed in its EXIF.
private func tiff(_ linear: [Float], w: Int, h: Int, to url: URL, seconds: Double? = nil, fNumber: Double? = nil, taken: String? = nil) throws {
    var pixels = [UInt16](repeating: 0, count: w * h * 3)
    for (i, v) in linear.enumerated() {
        let c = min(max(v, 0), 1)
        pixels[i] = UInt16((c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055) * 65535 + 0.5)
    }
    let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
    let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: w * 6,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                        provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    var exif: [CFString: Any] = [:]
    if let seconds { exif[kCGImagePropertyExifExposureTime] = seconds; exif[kCGImagePropertyExifISOSpeedRatings] = [200] }
    if let fNumber { exif[kCGImagePropertyExifFNumber] = fNumber }
    if let taken { exif[kCGImagePropertyExifDateTimeOriginal] = taken }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw MosaicDNG.Failure.shape("no TIFF written") }
}

/// A bracket of rendered photos (sRGB, as a JPEG is) on a tripod, a red thing in it that clips its red alone in
/// the middle frame: red at its most in sRGB is 0.63 of Rec. 2020's, which would pass for a measurement there; looked
/// for in the photo's own primaries, it is left to the darker frame.
@Test func aRenderedPhotosOwnPrimariesSayWhereItClipped() throws {
    let (w, h) = (480, 320)
    let pattern = card(w, h, seed: 41, count: 500, radius: (3, 20))
    // sRGB's primaries in linear Rec. 2020, and back.
    let toRec2020: [Float] = [0.6274, 0.3293, 0.0433, 0.0691, 0.9195, 0.0114, 0.0164, 0.0880, 0.8956]
    var scene = [Float](repeating: 0, count: w * h * 3)
    for y in 0..<h {
        for x in 0..<w {
            // A red sign on the left, its red at 1.5 × the middle frame's white; greys elsewhere.
            let red = x < w / 3 && (60..<260).contains(y)
            let v = pattern[y * w + x]
            let colour: (Float, Float, Float) = red ? (1.5 * (0.6 + 0.4 * v), 0.16 * (0.6 + 0.4 * v), 0.08 * (0.6 + 0.4 * v)) : (v, v, v)
            (scene[(y * w + x) * 3], scene[(y * w + x) * 3 + 1], scene[(y * w + x) * 3 + 2]) = colour
        }
    }
    let dir = try scratch("rendered-bracket")
    defer { try? FileManager.default.removeItem(at: dir) }
    var rng = Random(s: 3)
    var sources: [PhotoMerge.Source] = []
    for (name, k, seconds) in [("under.tiff", 0.25, 1.0 / 800), ("normal.tiff", 1.0, 1.0 / 200), ("over.tiff", 4.0, 1.0 / 50)] {
        let exposed = scene.map { v -> Float in
            let e = Double(v) * k
            return Float(e + (5e-5 * e + 1e-7).squareRoot() * rng.n())
        }
        let url = dir.appendingPathComponent(name)
        try tiff(exposed, w: w, h: h, to: url, seconds: seconds, fNumber: 2)
        sources.append(PhotoMerge.Source(url: url, name: name))
    }
    // What the phone's decode says of them: rendered, their white at 1, clipped in sRGB's primaries.
    let (photos, _) = PhotoMerge.describe(sources)
    #expect(photos.allSatisfy { !$0.linear && $0.white == 1 && $0.nearWhite == HDR.nearWhite })
    let clip = try #require(photos[1].clipSpace)
    let fromRec2020: [Float] = [1.6605, -0.5876, -0.0728, -0.1246, 1.1329, -0.0083, -0.0182, -0.1006, 1.1187]
    for i in 0..<9 { #expect(abs(clip[i] - fromRec2020[i]) < 2e-3, "Rec. 2020 → sRGB: \(clip)") }
    // Shutter × ISO / f²: 1/200 s at ISO 200, f/2.
    #expect(abs((photos[1].light ?? 0) - 0.25) < 1e-9 && abs((photos[2].light ?? 0) / (photos[0].light ?? 1) - 16) < 1e-6)

    let out = dir.appendingPathComponent("merged.dng")
    let outcome = try PhotoMerge.hdr(sources, to: out)
    print(outcome.notes.joined(separator: "\n"))
    #expect(outcome.notes[0].contains("the reference normal.tiff"))
    let merged = try decoded(out)
    var reds: [Double] = [], greys: [Double] = []
    for y in stride(from: 70, to: 250, by: 2) {
        for x in stride(from: 10, to: w - 10, by: 2) where x < w / 3 - 10 || x > w / 3 + 10 {
            let i = (y * w + x) * 3
            let s = (scene[i], scene[i + 1], scene[i + 2])
            // The scene's red, in Rec. 2020 as the merge is.
            let want = Double(toRec2020[0] * s.0 + toRec2020[1] * s.1 + toRec2020[2] * s.2)
            if x < w / 3 { reds.append(Double(merged.rgb[i]) / want - 1) } else if want > 0.05 { greys.append(Double(merged.rgb[i]) / want - 1) }
        }
    }
    print(String(format: "rendered bracket: the red sign's red %+.2f %% from the scene's (median), the greys %+.2f %%", 100 * centile(reds, 50), 100 * centile(greys, 50)))
    // Its red clipped in the middle frame (1.5 × its white) and in the brighter: the darker frame's.
    #expect(reds.count > 1000 && abs(centile(reds, 50)) < 0.02, "the red sign is \(centile(reds, 50)) off")
    #expect(abs(centile(greys, 50)) < 0.02, "the greys are \(centile(greys, 50)) off")
}

/// A stack of two rendered photos, each sharp over half the view, given in the wrong order: taken in the order
/// they were shot, the later the reference, and sharp everywhere.
@Test func aStackOfPhotosIsTakenInTheOrderShotAndComesOutSharp() throws {
    let (w, h) = (512, 384)
    let sharp = card(w, h, seed: 9, count: 900, radius: (4, 24))
    // A blur: four passes of a box of three, each way (a Gaussian of 1.6 pixels, near enough).
    var soft = sharp
    for _ in 0..<4 {
        for horizontal in [true, false] {
            let from = soft
            for y in 0..<h {
                for x in 0..<w {
                    var sum: Float = 0
                    for d in -1...1 { sum += horizontal ? from[y * w + min(max(x + d, 0), w - 1)] : from[min(max(y + d, 0), h - 1) * w + x] }
                    soft[y * w + x] = sum / 3
                }
            }
        }
    }
    func grey(_ v: [Float]) -> [Float] { v.flatMap { [$0, $0, $0] } }
    let near = (0..<(w * h)).map { $0 % w < w / 2 ? sharp[$0] : soft[$0] }
    let far = (0..<(w * h)).map { $0 % w < w / 2 ? soft[$0] : sharp[$0] }
    let dir = try scratch("stack")
    defer { try? FileManager.default.removeItem(at: dir) }
    try tiff(grey(near), w: w, h: h, to: dir.appendingPathComponent("near.tiff"), taken: "2026:12:17 10:00:01")
    try tiff(grey(far), w: w, h: h, to: dir.appendingPathComponent("far.tiff"), taken: "2026:12:17 10:00:03")
    // The later one first.
    let sources = ["far.tiff", "near.tiff"].map { PhotoMerge.Source(url: dir.appendingPathComponent($0), name: $0) }
    let out = dir.appendingPathComponent("stacked.dng")
    var said: [String] = []
    let outcome = try PhotoMerge.focusStack(sources, to: out) { what, _ in if said.last != what { said.append(what) } }
    print(outcome.notes.joined(separator: "\n"))
    #expect(said == ["Reading the photos", "Aligning", "Finding what is sharp", "Blending", "Writing"])
    #expect(outcome.notes[0] == "focus stack of 2 photos, the reference far.tiff (the middle one)")
    #expect(outcome.notes.contains { $0.hasPrefix("far.tiff → near.tiff") })
    #expect(outcome.result.width >= w - 16 && outcome.result.height >= h - 16 && outcome.result.projection == .flat)
    // Photos that are not one stack are refused: a wholly different picture does not align.
    try tiff(grey(card(w, h, seed: 1234, count: 900, radius: (4, 24))), w: w, h: h, to: dir.appendingPathComponent("other.tiff"), taken: "2026:12:17 10:00:05")
    #expect(throws: MergeFailure.self) {
        try PhotoMerge.focusStack(sources + [PhotoMerge.Source(url: dir.appendingPathComponent("other.tiff"), name: "other.tiff")],
                                  to: dir.appendingPathComponent("refused.dng"))
    }

    // Opened as the editor opens it: against the sharp picture, on each half. The result may be cropped by a block
    // along an edge: found where it matches best is not needed, the notes' crop is its top left's place.
    let stacked = try decoded(out)
    #expect(stacked.w == outcome.result.width && stacked.h == outcome.result.height)
    let crop = (x: (w - stacked.w) / 8 * 8, y: (h - stacked.h) / 8 * 8)
    func error(_ picture: (Int, Int) -> Float, left: Bool, offset: (Int, Int)) -> Double {
        var (e, n) = (0.0, 0)
        for y in 16..<(stacked.h - 16) {
            for x in 16..<(stacked.w - 16) {
                let (fx, fy) = (x + offset.0, y + offset.1)
                guard left ? fx < w / 2 - 24 : fx >= w / 2 + 24 else { continue }
                e += Double(abs(picture(x, y) - sharp[fy * w + fx]))
                n += 1
            }
        }
        return e / Double(n)
    }
    // Where the result lies in the reference: the offset, of those a crop in blocks of 8 allows, that fits best.
    var best = (error: Double.infinity, offset: (0, 0))
    for oy in stride(from: 0, through: crop.y, by: 8) {
        for ox in stride(from: 0, through: crop.x, by: 8) {
            let e = error({ x, y in stacked.rgb[(y * stacked.w + x) * 3 + 1] }, left: false, offset: (ox, oy))
            if e < best.error { best = (e, (ox, oy)) }
        }
    }
    let left = error({ x, y in stacked.rgb[(y * stacked.w + x) * 3 + 1] }, left: true, offset: best.offset)
    let blurred = error({ x, y in far[(y + best.offset.1) * w + x + best.offset.0] }, left: true, offset: best.offset)
    print(String(format: "stack of photos: mean error %.4f left, %.4f right; the reference's blurred half %.4f", left, best.error, blurred))
    // The left half came from the other photo; the right is the reference's own, less what the blurred photo's
    // edges, spread wider than the sharp one's, take of the flat places beside them.
    #expect(left < 0.35 * blurred, "left: stack \(left), the reference's blur \(blurred)")
    #expect(best.error < 0.25 * blurred, "right: stack \(best.error)")
}
#endif
