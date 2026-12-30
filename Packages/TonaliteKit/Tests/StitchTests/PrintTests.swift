// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A paper print from close-ups of it (docs/PRINT.md).

import Foundation
import Testing
@testable import Still
@testable import Stitch

/// What is printed at a place of the made-up print: the test world's colours, laid flat.
private func printed(_ x: Double, _ y: Double) -> (Double, Double, Double) {
    let l = (x * x * 0.36 + y * y * 0.36 + 1).squareRoot()
    return TestWorld.colour((x * 0.6 / l, y * 0.6 / l, 1 / l))
}

private let lens = Intrinsics(focal: 600, cx: 240, cy: 180)

/// A camera over the print's place (x, y) at `distance`, leaning a little.
private func over(_ x: Double, _ y: Double, distance: Double = 1, lean: (Double, Double, Double) = (0, 0, 0)) -> PrintSolve.Pose {
    PrintSolve.Pose(r: [1, 0, 0, 0, 1, 0, 0, 0, 1], t: (-x, -y, distance)).moved(lean, (0, 0, 0))
}

private func curled() -> PrintSolve.Surface {
    var s = PrintSolve.Surface.flat((-1.2, -1.0), (1.2, 1.0))
    for j in 0..<s.down {
        for i in 0..<s.across {
            let (u, v) = (Double(i) / Double(s.across - 1) * 2 - 1, Double(j) / Double(s.down - 1) * 2 - 1)
            s.heights[j * s.across + i] = 0.012 * (u * u - 0.5) + 0.008 * u * v
        }
    }
    return s
}

private func photo(_ name: String, _ pose: PrintSolve.Pose, _ surface: PrintSolve.Surface, gain: Double = 1, veil: Double = 0,
                   sparkle: Bool = false, times k: Int = 1) -> Frame {
    // `k` times as many pixels each way, of the same view.
    let (w, h) = (480 * k, 360 * k)
    let lens = Intrinsics(focal: lens.focal * Double(k), cx: lens.cx * Double(k), cy: lens.cy * Double(k))
    var rgb = [UInt16](repeating: 0, count: w * h * 3)
    for y in 0..<h {
        for x in 0..<w {
            let (u, v) = ((Double(x) + 0.5 - lens.cx) / lens.focal, (Double(y) + 0.5 - lens.cy) / lens.focal)
            guard let m = surface.met(pose, u, v) else { continue }
            var c = printed(m.0, m.1)
            // The veil: more to one side of the photo. The sparkle: a point in six, each way, much lighter.
            let add = veil * (0.5 + Double(x) / Double(w)) + (sparkle && x % 6 == 0 && y % 6 == 0 ? 0.5 : 0)
            c = (c.0 * 0.5 * gain + add, c.1 * 0.5 * gain + add, c.2 * 0.5 * gain + add)
            let i = (y * w + x) * 3
            (rgb[i], rgb[i + 1], rgb[i + 2]) = (Picture.code(Float(c.0)), Picture.code(Float(c.1)), Picture.code(Float(c.2)))
        }
    }
    return Frame(name: name, lens: "test", picture: Picture(width: w, height: h, rgb: rgb), rotation: .identity, camera: lens)
}

private let stands: [PrintSolve.Pose] = [
    over(-0.35, -0.2, lean: (0.02, -0.01, 0.03)), over(0, -0.2, lean: (-0.01, 0.02, -0.02)), over(0.35, -0.2, lean: (0.01, 0.01, 0.01)),
    over(-0.35, 0.2, lean: (0, -0.02, 0.02)), over(0, 0.2, distance: 1.05, lean: (0.02, 0.01, 0)), over(0.35, 0.2, lean: (-0.02, 0, -0.03)),
]

@Test func camerasAndCurlAreFoundFromWhatThePhotosShare() throws {
    // Details scattered over a curled print, each seen by the cameras it is before.
    let surface = curled()
    var seed: UInt64 = 7
    func random() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 11) / Double(1 << 53)
    }
    let points = (0..<1500).map { _ in (random() * 1.6 - 0.8, random() * 1.1 - 0.55) }
    let reach = (240.0 / 600, 180.0 / 600)
    var pairs: [PrintSolve.Pair] = []
    for a in 0..<stands.count {
        for b in (a + 1)..<stands.count {
            var matches: [PrintSolve.Match] = []
            for p in points {
                let h = surface.height(p.0, p.1)
                guard let u = stands[a].sees(p.0, p.1, h), let v = stands[b].sees(p.0, p.1, h),
                      abs(u.0) < reach.0, abs(u.1) < reach.1, abs(v.0) < reach.0, abs(v.1) < reach.1 else { continue }
                matches.append((u, v))
            }
            guard let agreed = PrintSolve.agreeing(matches, near: 20.0 / 600) else { continue }
            pairs.append(PrintSolve.Pair(a: a, b: b, matches: agreed.kept, map: agreed.map))
        }
    }
    #expect(pairs.count >= 7)
    let reaches = [(Double, Double)](repeating: reach, count: stands.count)
    let flat = PrintSolve.solve(pairs, count: stands.count, reach: reaches, unit: 1.0 / 600, curl: false)
    let found = PrintSolve.solve(pairs, count: stands.count, reach: reaches, unit: 1.0 / 600)
    print(String(format: "left: %.3f px taken for flat, %.3f px with its curl", flat.left, found.left))
    #expect(found.poses.allSatisfy { $0 != nil })
    #expect(found.left < 0.1)
    #expect(flat.left > 3 * found.left)
}

@Test func theLensIsFoundWithTheCameras() throws {
    // The same details as a lens that bends drew them: a sensor's frames, not straightened.
    let surface = curled(), glass = Distortion(k1: -0.12, k2: 0.02)
    var seed: UInt64 = 11
    func random() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 11) / Double(1 << 53)
    }
    // A wide lens: the photos reach three times as far from their middles.
    let reach = (0.9, 0.675)
    let wide = stands.map { p in PrintSolve.Pose(r: p.r, t: (p.t.0 * 2.5, p.t.1 * 2.5, p.t.2)) }
    let points = (0..<2500).map { _ in (random() * 4 - 2, random() * 3 - 1.5) }
    var pairs: [PrintSolve.Pair] = []
    for a in 0..<wide.count {
        for b in (a + 1)..<wide.count {
            var matches: [PrintSolve.Match] = []
            for p in points {
                let h = surface.height(p.0, p.1)
                guard let u = wide[a].sees(p.0, p.1, h), let v = wide[b].sees(p.0, p.1, h),
                      let du = glass.distort(u.0, u.1), let dv = glass.distort(v.0, v.1),
                      abs(du.0) < reach.0, abs(du.1) < reach.1, abs(dv.0) < reach.0, abs(dv.1) < reach.1 else { continue }
                matches.append((du, dv))
            }
            guard let agreed = PrintSolve.agreeing(matches, near: 20.0 / 600) else { continue }
            pairs.append(PrintSolve.Pair(a: a, b: b, matches: agreed.kept, map: agreed.map))
        }
    }
    #expect(pairs.count >= 7)
    let reaches = [(Double, Double)](repeating: reach, count: wide.count)
    let pinhole = PrintSolve.solve(pairs, count: wide.count, reach: reaches, unit: 1.0 / 600)
    let found = PrintSolve.solve(pairs, count: wide.count, reach: reaches, unit: 1.0 / 600, lens: true)
    print(String(format: "left: %.3f px taken for a pinhole, %.3f px with its lens found, %.4f and %.4f for %.4f and %.4f",
                 pinhole.left, found.left, found.lens.k1, found.lens.k2, glass.k1, glass.k2))
    #expect(found.left < 0.1)
    #expect(pinhole.left > 3 * found.left)
    #expect(abs(found.lens.k1 - glass.k1) < 0.02)
}

/// How far a merge's picture is from its first photo, which is clean in every merge here, where that photo saw the
/// print: the mean of what is between their greens, the picture's brought to the photo's by one gain.
private func off(_ frames: [Frame], _ options: PrintMerge.Options = .init()) throws -> (apart: Double, width: Int, height: Int, notes: [String]) {
    let ready = try PrintMerge.prepare(frames, options: options)
    var rgb: [Float] = []
    let w = ready.sheet.width
    _ = try PrintMerge.rows(ready.placed, ready.sheet, headroom: 1) { rows, n in rgb.append(contentsOf: rows.prefix(n * w * 3)) }
    let first = try #require(ready.placed.first { $0.frame.name == "0" })
    var pairs: [(Float, Float)] = []
    for y in stride(from: first.box.y0, to: first.box.y1, by: 2) {
        for x in stride(from: first.box.x0, to: first.box.x1, by: 2) {
            guard let at = PrintMerge.seen(first, ready.sheet, Double(x), Double(y)), at.x > 40, at.y > 40, at.x < 440, at.y < 320,
                  let own = first.frame.picture.sample(at.x, at.y), own.1 > 0.02 else { continue }
            pairs.append((rgb[(y * w + x) * 3 + 1], own.1))
        }
    }
    #expect(pairs.count > 10000)
    let ratios = pairs.map { $0.0 / $0.1 }.sorted()
    let gain = ratios[ratios.count / 2]
    let apart = pairs.reduce(0.0) { $0 + Double(abs($1.0 / gain - $1.1)) } / Double(pairs.count)
    return (apart, w, ready.sheet.height, ready.lines)
}

@Test func aPrintIsMergedWithoutOnePhotosGlareOrSparkle() throws {
    let surface = curled()
    let clean = stands.enumerated().map { photo("\($0.offset)", $0.element, surface, gain: [1, 0.9, 1.1][$0.offset % 3]) }
    var veiled = clean, sparkling = clean
    veiled[1] = photo("1", stands[1], surface, gain: 0.9, veil: 0.06)
    veiled[3] = photo("3", stands[3], surface, veil: 0.04)
    sparkling[1] = photo("1", stands[1], surface, gain: 0.9, sparkle: true)
    let t = Date()
    let a = try off(clean)
    print(String(format: "%d × %d in %.1f s; ", a.width, a.height, Date().timeIntervalSince(t)) + a.notes.joined(separator: "; "))
    #expect(a.width > 800 && a.height > 550)
    #expect(a.notes.contains { $0.hasPrefix("6 photos placed") })
    let kept = try off(veiled, { var o = PrintMerge.Options(); o.glare = false; return o }())
    let taken = try off(veiled)
    let sparkle = try off(sparkling)
    print(String(format: "off the first photo: %.4f clean; two photos veiled %.4f, their glare taken off %.4f; one sparkling %.4f",
                 a.apart, kept.apart, taken.apart, sparkle.apart))
    #expect(a.apart < 0.006)
    // On photos this small the veil's own smoothing is half a photo wide: here only that taking it off spoils nothing.
    #expect(taken.apart < kept.apart + 0.003)
    #expect(sparkle.apart < a.apart + 0.001)
}

/// The owner's photos, where a folder of them is named: `index.json` ([{"name", "width", "height", "focal"}]) and each
/// photo's `<name>.rgb48` (linear, 16 bits little-endian, 65535 its white). Writes `merged.f32` and `merged.json`
/// beside them.
@Test func realCloseUpsOfAPrint() throws {
    guard let path = ProcessInfo.processInfo.environment["TONALITE_PRINT_FRAMES"] else { return }
    struct Entry: Decodable { var name: String; var width: Int; var height: Int; var focal: Double }
    let folder = URL(fileURLWithPath: path)
    let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appendingPathComponent("index.json")))
    let frames: [Frame] = try entries.map { e in
        let data = try Data(contentsOf: folder.appendingPathComponent(e.name + ".rgb48"))
        let rgb: [UInt16] = data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt16.self)
            return (0..<(e.width * e.height * 3)).map { Picture.code(Float(p[$0]) / 65535) }
        }
        return Frame(name: e.name, lens: "real", picture: Picture(width: e.width, height: e.height, rgb: rgb), rotation: .identity,
                     camera: Intrinsics(focal: e.focal, cx: Double(e.width) / 2, cy: Double(e.height) / 2))
    }
    var options = PrintMerge.Options()
    options.glare = ProcessInfo.processInfo.environment["TONALITE_PRINT_GLARE"] != "0"
    let t = Date()
    let ready = try PrintMerge.prepare(frames, options: options) { stage, share in if share == 0 { print(stage, String(format: "%.0f s", Date().timeIntervalSince(t))) } }
    print(ready.lines.joined(separator: "\n"))
    let out = folder.appendingPathComponent("merged.f32")
    _ = FileManager.default.createFile(atPath: out.path, contents: nil)
    let handle = try FileHandle(forWritingTo: out)
    _ = try PrintMerge.rows(ready.placed, ready.sheet, headroom: 1) { rows, n in
        handle.write(Data(buffer: UnsafeBufferPointer(rebasing: rows.prefix(n * ready.sheet.width * 3))))
    }
    try handle.close()
    try Data("{\"width\": \(ready.sheet.width), \"height\": \(ready.sheet.height)}".utf8).write(to: folder.appendingPathComponent("merged.json"))
    print(String(format: "%d × %d in %.0f s", ready.sheet.width, ready.sheet.height, Date().timeIntervalSince(t)))
}

@Test func theGuideFindsTheCameraOverThePrintAndPlansTheCloseUps() throws {
    // The first photo from far, of the whole print; close-ups from under half as far.
    let flat = PrintSolve.Surface.flat((-2, -2), (2, 2))
    var guide = PrintGuide(overview: photo("whole", over(0, 0, distance: 2.2), flat, times: 3))
    let first = try #require(guide.find(photo("a", over(-0.3, -0.2, distance: 1), flat)))
    // The print's (x, y) is at 240 + 600 x / 2.2 of the first photo's 480 pixels across.
    func expected(_ x: Double, _ y: Double) -> PrintGuide.Place { .init(x: (240 + 600 * x / 2.2) / 480, y: (180 + 600 * y / 2.2) / 360) }
    let e = expected(-0.3, -0.2)
    print(String(format: "found at %.3f, %.3f (%.3f, %.3f), %.2f times closer, %d details agree", first.middle.x, first.middle.y, e.x, e.y, first.closer, first.agree))
    #expect(abs(first.middle.x - e.x) < 0.01 && abs(first.middle.y - e.y) < 0.01)
    #expect(abs(first.closer - 2.2) < 0.15)
    // Its own middle is the middle of it, and the first photo's is to the right of that and below (0.3 and 0.2 of the
    // print from it, of the 0.8 and 0.6 the close-up sees).
    let own = try #require(first.inPicture(first.middle)), centre = try #require(first.inPicture(.init(x: 0.5, y: 0.5)))
    #expect(abs(own.x - 0.5) < 0.01 && abs(own.y - 0.5) < 0.01)
    #expect(abs(centre.x - 0.875) < 0.02 && abs(centre.y - 0.833) < 0.02)
    guide.plan(for: first)
    // A close-up sees 1 / 2.2 of the first photo each way: three across and three down share 0.4 between two.
    #expect(guide.columns == 3 && guide.rows == 3)
    #expect(guide.next == 0)
    guide.took(at: first.middle)
    #expect(guide.spots[0].taken && guide.next == 1)
    // A small frame of the preview, the camera moved on: found where it is.
    let moved = try #require(guide.find(photo("b", over(0.25, 0.15, distance: 1.1, lean: (0.02, -0.02, 0.05)), flat)))
    let m = expected(0.25, 0.15)
    #expect(abs(moved.middle.x - m.x) < 0.02 && abs(moved.middle.y - m.y) < 0.02)
    // Two taken with one between them not: a hole.
    guide.took(at: guide.spots[2].at)
    #expect(guide.holes == [1])
}

@Test func aPrintTakenWithTheStandInCameraIsGuidedAndMerged() throws {
    // What the app's screen does with no camera: the whole print, then a close-up at each of the guide's points.
    let fields = PrintCapture.standInFields
    var guide = PrintGuide(overview: PrintCapture.picture(PrintCapture.standIn(at: nil), fieldOfView: fields.whole, edge: 1600))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("print-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var package = PrintCapture.Package(taken: "2026-12-30T12:00:00Z", lens: "ultraWide")
    var aim = PrintGuide.Place(x: 0.3, y: 0.3)
    var count = 0
    while count < 20 {
        let frame = PrintCapture.standIn(at: aim, time: Double(count))
        let found = try #require(guide.find(PrintCapture.picture(frame, fieldOfView: fields.near)))
        #expect(abs(found.middle.x - aim.x) < 0.03 && abs(found.middle.y - aim.y) < 0.03)
        if count == 0 { guide.plan(for: found) }
        guide.took(at: found.middle)
        count += 1
        package.frames.append(try PanoramaCapture.write([frame], index: count, lens: "ultraWide", orientation: 1, looking: .identity, track: nil,
                                                        fieldOfView: fields.near, folder: folder, date: Date(timeIntervalSince1970: 0)))
        guard let next = guide.next else { break }
        aim = guide.spots[next].at
    }
    print("the stand-in print: \(guide.columns) × \(guide.rows) points, \(count) close-ups")
    #expect(guide.next == nil && count <= guide.spots.count + 1)
    try package.write(folder)
    let out = try PrintCapture.merge(folder, to: folder.appendingPathComponent("merged.dng"))
    print(out.notes.joined(separator: "; "))
    #expect(out.leftOut.isEmpty)
    #expect(out.result.width > 900 && out.result.height > 650)
    // The stand-in's lens bends nothing, and is found so: the picture is the one made without looking for a lens.
    let lens = try #require(out.notes.first { $0.hasPrefix("the lens's distortion") })
    let found = lens.split(whereSeparator: { " ,:".contains($0) }).compactMap { Double($0) }
    #expect(found.count == 2 && found.allSatisfy { abs($0) < 0.005 })
    let plain = try PrintCapture.merge(folder, to: folder.appendingPathComponent("plain.dng"), lens: false)
    print("with the lens looked for \(out.result.width) × \(out.result.height), without \(plain.result.width) × \(plain.result.height)")
    #expect(abs(out.result.width - plain.result.width) < 12 && abs(out.result.height - plain.result.height) < 12)
}
