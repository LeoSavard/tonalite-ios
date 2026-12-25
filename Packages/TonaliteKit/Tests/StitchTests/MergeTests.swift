// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import RawDecode
import Testing
@testable import Still
@testable import Stitch

private func folder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private let deg = Double.pi / 180

/// The merged DNG's luminance at (x, y), as the world's linear brightness.
private func luminance(_ url: URL, _ x: Int, _ y: Int, stops: Float) throws -> Double {
    let rgb = try LinearDNGWriter.pixel(url, x: x, y: y).map { Double($0) * pow(2, Double(stops)) }
    return 0.2627 * rgb[0] + 0.6780 * rgb[1] + 0.0593 * rgb[2]
}

func worldLuminance(_ d: (Double, Double, Double)) -> Double {
    let c = TestWorld.colour(d)
    return 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
}

@Test func aPanoramaIsAlignedItsExposuresMatchedAndMergedIntoTheWorld() throws {
    let dir = try folder()
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    var pano = Panorama(taken: "2026-12-13T12:00:00Z", lens: "main", exposureHeld: false)
    // Three frames 30° apart; the phone's motion off by up to 1.5°; the corners 30 % darker; the last a third brighter.
    let truth = [Rotation.camera(yaw: 30 * deg, pitch: 0), .camera(yaw: 0, pitch: 2 * deg), .camera(yaw: -30 * deg, pitch: 0, roll: 1 * deg)]
    let said = [Rotation.camera(yaw: 31 * deg, pitch: 0.5 * deg), .camera(yaw: 0, pitch: 2 * deg), .camera(yaw: -28.8 * deg, pitch: -0.8 * deg)]
    for i in 0..<3 {
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240,
                                exposure: i == 2 ? 0.8 * 1.33 : 0.8, vignette: 0.3)
        let name = Panorama.fileName(i + 1, lens: "main")
        try ShotWriter.dng(f, orientation: 1, date: Date()).write(to: dir.appendingPathComponent(name))
        var frame = Panorama.Frame(file: name, width: 320, height: 240, time: Double(i), rotation: said[i])
        frame.intrinsics = f.camera.intrinsics
        pano.frames.append(frame)
    }
    try pano.write(dir)
    let out = try Merge.panorama(dir)
    print(out.notes.joined(separator: "\n"))
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(Shot.mergedName(in: dir)).path))

    // Aligned: every frame back where it truly looked, against the middle one, within a twelfth of a degree (under
    // half a pixel; a twentieth before 2026-12-22, when the frames were developed bilinearly: as sharp as the editor
    // develops them, the third frame is left 0.06° of roll off, a tenth of a pixel at its edge, which `Adjust` takes out).
    var frames = try (0..<3).map { i in
        Frame(name: "\(i)", lens: "main", picture: Picture.develop(try MosaicDNG.read(dir.appendingPathComponent(pano.frames[i].file))),
             rotation: said[i], camera: k)
    }
    let report = Align.refine(&frames, root: 1)
    for i in [0, 2] {
        let error = (frames[i].rotation * frames[1].rotation.transposed * (truth[i] * truth[1].transposed).transposed).angle / deg
        #expect(error < 0.083, "frame \(i) off by \(error)°; turned \(report.turned[i])°, score \(report.score[i])")
    }
    // Exposures: the third frame's gain about a third, the fall-off about −0.36 at the corner.
    let p = Photometric.fit(frames, reference: 1)
    #expect(abs(exp(p.gains[2]) - 1.33) < 0.05, "gain \(exp(p.gains[2]))")
    #expect(abs(exp(p.gains[0]) - 1) < 0.05, "gain \(exp(p.gains[0]))")
    let (a, b) = p.falloff["main"] ?? (0, 0)
    #expect(abs(exp(a + b) - 0.7) < 0.06, "the corners' fall-off \(exp(a + b))")

    // The picture: the world's brightness (0.8 of it), where the frames overlap too, as the frames open by
    // themselves.
    // The merge then adjusts the frames together (`Adjust`): the same here, for the same picture.
    Adjust.run(&frames, root: report.root, said: said)
    let plan = Plan.covering(frames, projection: Merge.panoramaShape(frames).0, middle: Merge.panoramaShape(frames).1, focal: frames[0].camera.focal)
    #expect(plan.width == out.result.width && plan.height == out.result.height)
    var errors: [Double] = []
    for y in stride(from: plan.height / 4, to: plan.height * 3 / 4, by: 7) {
        for x in stride(from: 10, to: plan.width - 10, by: 13) {
            guard let d = plan.direction(x, y) else { continue }
            let seen = try luminance(out.url, x, y, stops: out.result.baselineExposure)
            guard seen > 0 else { continue }
            errors.append(abs(seen - 0.8 * worldLuminance(d)) / max(0.05, 0.8 * worldLuminance(d)))
        }
    }
    errors.sort()
    let median = errors[errors.count / 2]
    #expect(median < 0.06, "the median error \(median) over \(errors.count) points")
}

@Test func aFrameTakenWhenTheLightHadChangedIsBroughtToTheOthers() throws {
    // Five frames in a row, 22° apart, one exposure. The middle one, which the others are placed from, was taken when
    // the light was down: 0.4 of the others' brightness, redder and less blue (a screen that lit the room went dark).
    // Until 2026-12-24 every frame was brought to the one the others are placed from: the picture came out as dark
    // as that frame (the owner's capture of 2026-12-23: a stop and a half), and a gain alone left the frame a patch
    // of another colour in it. Merged twice, in the steady light and with the change: the same picture.
    let dir = try folder()
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let light: (Float, Float, Float) = (0.4 * 1.2, 0.4, 0.4 * 0.7)
    func merged(changed: Bool, _ name: String) throws -> (Merge.Outcome, [Frame]) {
        let frames = [44.0, 22, 0, -22, -44].enumerated().map { i, yaw -> Frame in
            let rotation = Rotation.camera(yaw: yaw * deg, pitch: 0.03)
            let f = TestWorld.frame(name: "main", rotation: rotation, camera: k, width: 320, height: 240, exposure: 0.8)
            var picture = Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date()))
            if changed, i == 2 {
                var rgb = picture.rgb
                for j in stride(from: 0, to: rgb.count, by: 3) {
                    rgb[j] = Picture.code(Picture.value(rgb[j]) * light.0)
                    rgb[j + 1] = Picture.code(Picture.value(rgb[j + 1]) * light.1)
                    rgb[j + 2] = Picture.code(Picture.value(rgb[j + 2]) * light.2)
                }
                picture = Picture(width: 320, height: 240, rgb: rgb)
            }
            return Frame(name: String(format: "%03d-main.dng", i + 1), lens: "main", picture: picture, rotation: rotation, camera: k)
        }
        let developed = Merge.Developed(frames: frames, url: dir.appendingPathComponent(name), taken: "2026-12-24T10:00:00Z",
                                        notes: ["panorama of 5 frames, main, exposure held"], mapped: false)
        return (try Merge.panorama(developed), frames)
    }
    let (steady, frames) = try merged(changed: false, "steady.dng")
    let (changed, _) = try merged(changed: true, "changed.dng")
    print(changed.notes.joined(separator: "\n"))
    let (s, t) = (try #require(steady.solution), try #require(changed.solution))
    // The frame the others are placed from is the one whose light changed.
    #expect(t.root == 2)
    // What each frame's red, green and blue are divided by: the others' nothing, the middle one's what the light did.
    for (i, f) in t.frames.enumerated() {
        let c = try #require(f.colour)
        let wanted = i == 2 ? [log(Double(light.0)), log(Double(light.1)), log(Double(light.2))] : [0, 0, 0]
        for n in 0..<3 { #expect(abs(f.gain + c[n] - wanted[n]) < 0.04, "frame \(i): gain \(f.gain), colour \(c)") }
    }
    // The two pictures, where the frames look: red, green and blue the same within a few hundredths.
    func plan(_ s: Merge.Solution) -> Plan {
        Plan(projection: s.projection, middle: Rotation(s.middle), focal: s.planFocal, origin: (s.origin[0], s.origin[1]),
             width: s.width, height: s.height)
    }
    func read(_ out: Merge.Outcome, _ plan: Plan, _ d: (Double, Double, Double)) throws -> [Double]? {
        guard let p = plan.projection.place(plan.middle.apply(d)) else { return nil }
        let x = Int(p.0 * plan.focal + plan.origin.x), y = Int(p.1 * plan.focal + plan.origin.y)
        guard x >= 2, y >= 2, x < plan.width - 2, y < plan.height - 2 else { return nil }
        let rgb = try LinearDNGWriter.pixel(out.url, x: x, y: y).map { Double($0) * pow(2, Double(out.result.baselineExposure)) }
        return rgb.min()! > 0.02 ? rgb : nil
    }
    var apart: [[Double]] = [[], [], []], inside: [Double] = []
    for (i, f) in frames.enumerated() {
        for y in stride(from: 20.0, to: 220, by: 22) {
            for x in stride(from: 20.0, to: 300, by: 27) {
                let d = f.direction(x, y)
                guard let a = try read(steady, plan(s), d), let b = try read(changed, plan(t), d) else { continue }
                for n in 0..<3 { apart[n].append(abs(log(b[n] / a[n]))) }
                if i == 2 { inside.append(abs(log(b[1] / a[1]))) }
            }
        }
    }
    #expect(inside.count > 40, "\(inside.count) places read in the middle frame")
    for n in 0..<3 {
        let sorted = apart[n].sorted()
        let (median, most) = (sorted[sorted.count / 2], sorted[sorted.count * 95 / 100])
        print(String(format: "colour %d: the two pictures %.3f apart at the middle place of %d, %.3f at 95 %%", n, median, sorted.count, most))
        #expect(median < 0.03 && most < 0.12, "colour \(n): \(median), \(most)")
    }
    // (Each value read is the file's times its `BaselineExposure`: the picture is as bright as its frames in the
    // steady light, not as the one frame whose light was down, 0.9 lower in log.)
}

@Test func aShotOfThreeLensesIsMergedAtTheMainLenssResolution() throws {
    let dir = try folder()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let lenses: [(String, Double, Rotation)] = [("main", 70, .identity),
                                               ("ultraWide", 105, Align.turn((0.3 * deg, -0.2 * deg, 0))),
                                               ("telephoto", 22, Align.turn((-0.2 * deg, 0.25 * deg, 0.1 * deg)))]
    let look = Rotation.camera(yaw: 0.4, pitch: 0.05)
    var frames: [ShotWriter.Frame] = []
    for (name, fov, offset) in lenses {
        let k = Intrinsics(fieldOfView: fov, width: 320, height: 240)
        var f = TestWorld.frame(name: name, rotation: offset * look, camera: k, width: 320, height: 240,
                                exposure: name == "ultraWide" ? 0.6 : 0.8, vignette: name == "ultraWide" ? 0.45 : 0.15)
        // The calibration says the lenses are parallel: the merge finds the rest.
        if name != "main" { f.camera.fromMain = [1, 0, 0, 10, 0, 1, 0, 0, 0, 0, 1, 0] }
        frames.append(f)
    }
    // The LiDAR's map of the main camera's view: a near thing at its left, the rest four metres off.
    let near: Float = 0.8, far: Float = 4
    let depth = ShotWriter.Depth(map: DepthMap(width: 80, height: 60, metres: (0..<4800).map { $0 % 80 < 30 ? near : far }), time: 0)
    _ = try ShotWriter.write(frames, depth: depth, into: dir, date: date, orientation: 6, together: .nearest)
    let out = try Merge.shot(dir)
    print(out.notes.joined(separator: "\n"))
    // Wider than the main camera's frame (the ultra wide around it), at the main lens's pixels.
    #expect(out.result.width > 320 && out.result.height > 240 && out.result.projection == .flat)
    #expect(out.url.lastPathComponent.hasSuffix("-merged.dng"))
    let r = try TIFF.Reader(Data(contentsOf: out.url))
    #expect(r.numbers(try r.directory(r.first)[274]) == [6], "turned as the shot was")
    // The merge has a map of all of itself: the main camera's where that camera looked, going on around it.
    let map = try #require(DNGDepth(Data(contentsOf: out.url), asStored: true), "the merge has no depth")
    #expect(abs(Double(map.width) / Double(map.height) - Double(out.result.width) / Double(out.result.height)) < 0.05 && map.width > 80)
    let k = Intrinsics(fieldOfView: 70, width: 320, height: 240), plan = try #require(out.solution)
    func metres(_ x: Double, _ y: Double) -> Float {  // at a pixel of the main camera's frame, or beyond it
        let u = (x - 160) / k.focal * plan.planFocal + plan.origin[0], v = (y - 120) / k.focal * plan.planFocal + plan.origin[1]
        let i = min(max(Int(u / Double(out.result.width) * Double(map.width)), 0), map.width - 1)
        let j = min(max(Int(v / Double(out.result.height) * Double(map.height)), 0), map.height - 1)
        return map.metres[j * map.width + i]
    }
    for y in [30.0, 120, 210] {
        #expect(abs(metres(60, y) - near) < 0.03 && abs(metres(220, y) - far) < 0.15, "\(metres(60, y)) and \(metres(220, y)) m at row \(y)")
        #expect(metres(-40, y) < 1.5 && metres(360, y) > 2.5, "beyond the frame: \(metres(-40, y)) and \(metres(360, y)) m at row \(y)")
    }
}

@Test func aShotOfThreeLensesInALampLitRoomKeepsItsLight() throws {
    // The phone's three cameras at a room lit from where they look (2026-12-13, the owner's shot of a lamp-lit room:
    // its merge was white). Three lenses sharing their middles can't tell the room's light falling off from their own
    // corners': only the reference keeps no fall-off, the others are fitted to it, and none is ever extrapolated.
    let dir = try folder()
    let look = Rotation.camera(yaw: 0.4, pitch: 0.05)
    let toward = look.transposed.apply((0, 0, 1))
    var frames: [ShotWriter.Frame] = []
    for (name, fov) in [("main", 70.0), ("ultraWide", 105.0), ("telephoto", 22.0)] {
        let k = Intrinsics(fieldOfView: fov, width: 320, height: 240)
        var f = TestWorld.frame(name: name, rotation: look, camera: k, width: 320, height: 240,
                                exposure: name == "telephoto" ? 0.4 : 0.8, vignette: name == "ultraWide" ? 0.45 : 0.15,
                                spot: (toward, 2.5))
        if name != "main" { f.camera.fromMain = [1, 0, 0, 10, 0, 1, 0, 0, 0, 0, 1, 0] }
        frames.append(f)
    }
    _ = try ShotWriter.write(frames, depth: nil, into: dir, date: Date(), orientation: 1, together: .nearest)
    let out = try Merge.shot(dir)
    print(out.notes.joined(separator: "\n"))
    let notes = out.notes.joined(separator: " ")
    #expect(!notes.contains("fall-off main"), "the reference lens keeps no fall-off")
    // The merged file's exposure is the frames' give or take a few stops, not twenty: what made the merge white.
    let r = try TIFF.Reader(Data(contentsOf: out.url))
    let baseline = r.numbers(try r.directory(r.first)[50730]).first ?? 99
    #expect(abs(baseline) < 4, "BaselineExposure \(baseline)")
}

@Test func framesStraightDownMergeFlatAndFramesWithNothingInThemStayWhereTheMotionSaid() throws {
    // The phone on its back, its camera to the table: two black frames looking straight down, the motion 0.2° apart.
    let k = Intrinsics(fieldOfView: 70, width: 320, height: 240)
    let said = [Rotation.camera(yaw: 1.8, pitch: -88 * deg), .camera(yaw: 1.8, pitch: -87.8 * deg)]
    var frames = (0..<2).map { i in
        let f = TestWorld.frame(name: "main", rotation: said[i], camera: k, width: 320, height: 240, exposure: 0)
        let dng = ShotWriter.dng(f, orientation: 6, date: Date())
        return Frame(name: "\(i)", lens: "main", picture: Picture.develop(dng), rotation: said[i], camera: k)
    }
    let report = Align.refine(&frames, root: 0)
    #expect(report.kept[1], "a black frame matched (score \(report.score[1]))")
    #expect(frames[1].rotation == said[1])
    let (projection, middle) = Merge.panoramaShape(frames)
    #expect(projection == .flat)
    let plan = Plan.covering(frames, projection: projection, middle: middle, focal: k.focal)
    #expect(plan.width < 400 && plan.height < 400, "\(plan.width) × \(plan.height) for two frames of 320 × 240")
}

@Test func aPictureFromStraightAboveHasItsFramesRows() {
    // A table from above: two frames a little apart along their long side, their rows at any heading; the mean
    // direction leans a hair off straight down, one way or another. The picture's rows are the frames', and it is
    // no larger than what they saw.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let blank = Picture(width: 320, height: 240, rgb: [UInt16](repeating: 100, count: 320 * 240 * 3))
    for heading in [0.3, 1.2, 2.9, 4.4] {
        for lean in [0.0, 1.0, 2.5, 4.0] {
            let down = Rotation.camera(yaw: heading, pitch: -90 * deg)
            let frames = [-0.1, 0.1].enumerated().map { i, along in
                Frame(name: "\(i)", lens: "main", picture: blank,
                      rotation: Rotation.turn((0.004 * cos(lean), 0.004 * sin(lean) + along, 0)) * down, camera: k)
            }
            let (projection, middle) = Merge.panoramaShape(frames)
            #expect(projection == .flat)
            // The picture's rows along the frames' rows or their columns.
            let rows = abs((0..<3).reduce(0.0) { $0 + middle.m[$1] * down.m[$1] })
            #expect(rows > 0.999 || rows < 0.02, "the picture's rows are at \(acos(min(1, rows)) / deg)° to the frames' (heading \(heading), lean \(lean))")
            // 56 px longer than a frame, and as much wider as a frame leant a tenth of a radian is drawn.
            let plan = Plan.covering(frames, projection: projection, middle: middle, focal: k.focal)
            #expect(min(plan.width, plan.height) < 270 && max(plan.width, plan.height) < 400,
                    "\(plan.width) × \(plan.height) for two frames of 320 × 240, 56 px apart")
        }
    }
    // Steeply down and not straight down, the phone upright in the hand (its sensor's rows up and down): the picture
    // stands as the level one would, by the quarter turn of the frames' rows nearest it.
    let held = [-0.08, 0.08].enumerated().map { i, yaw in
        Frame(name: "\(i)", lens: "main", picture: blank, rotation: .camera(yaw: 0.5 + yaw, pitch: -72 * deg, roll: 93 * deg), camera: k)
    }
    let (_, middle) = Merge.panoramaShape(held)
    let level = Rotation.camera(yaw: 0.5, pitch: -72 * deg)
    #expect((middle * level.transposed).angle < 8 * deg, "the picture stands \((middle * level.transposed).angle / deg)° from the level one")
    // At the horizon the picture is level, whatever the frames' rows.
    let tilted = [-0.2, 0.2].enumerated().map { i, yaw in
        Frame(name: "\(i)", lens: "main", picture: blank, rotation: .camera(yaw: yaw, pitch: 0.1, roll: 4 * deg), camera: k)
    }
    let (_, flat) = Merge.panoramaShape(tilted)
    #expect(abs(flat.m[2]) < 1e-9, "the picture's rows are not level")
}

@Test func aDarkScenesFramesAgreeAndItsSeamsKeepFromTheirNoise() throws {
    // Six frames in two rows, one exposure, everything they see hundreds of times under white, as in the owner's
    // captures of 2026-12-24: each frame darker towards its first and last rows, by as much
    // as a stop and by less in some frames than in others, and noisier there. Until then no place under a hundredth
    // of white was read: the frames had gains of chance or none, and showed as patches; and the cut took the noise
    // for detail and ran along the frames' ends.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func random() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 33) / Double(1 << 31)
    }
    let strength = [0.0, 0.5, 1, 1, 0.3, 0]
    var frames: [Frame] = []
    for i in 0..<6 {
        let rotation = Rotation.camera(yaw: [24.0, 0, -24][i % 3] * deg, pitch: (i < 3 ? 10.0 : -10) * deg)
        let f = TestWorld.frame(name: "main", rotation: rotation, camera: k, width: 320, height: 240, exposure: 0.8)
        var rgb = Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())).rgb
        for y in 0..<240 {
            let t = abs(Double(y) / 119.5 - 1)
            let shade = exp(-strength[i] * M_LN2 * t * t), noise = 6e-5 * (1 + 3 * t * t)
            for j in y * 320 * 3..<(y + 1) * 320 * 3 {
                let chance = (random() + random() + random() - 1.5) * 2
                rgb[j] = Picture.code(Float(Double(Picture.value(rgb[j])) * 0.003 * shade + chance * noise))
            }
        }
        frames.append(Frame(name: "\(i)", lens: "main", picture: Picture(width: 320, height: 240, rgb: rgb), rotation: rotation, camera: k))
    }
    let sights = Photometric.sights(frames)
    #expect(sights.count > 3000, "\(sights.count) places")
    let fit = Photometric.fit(frames, reference: 0, level: true, sights: sights).coloured(frames, sights: sights).smoothed(frames, sights: sights)
    // What is left between every two frames, over what they share, by thirds of the first's rows: a step a seam there
    // would show.
    func steps(_ p: Photometric) -> Double {
        var parts: [Int: [Double]] = [:]
        for s in sights {
            let (a, b) = s.pair(3)
            let fa = Double(p.factor(s.a, frames[s.a], x: s.pa.0, y: s.pa.1)), fb = Double(p.factor(s.b, frames[s.b], x: s.pb.0, y: s.pb.1))
            parts[(s.a * 6 + s.b) * 3 + min(2, Int(s.pa.1 / 80)), default: []].append(log(a / fa) - log(b / fb))
        }
        let each = parts.values.filter { $0.count >= 40 }.map { abs(Photometric.middle($0)) }
        #expect(each.count > 15)
        return each.max() ?? 0
    }
    let (before, after) = (steps(.none(6)), steps(fit))
    print(String(format: "a dark scene: the largest step %.3f, then %.3f", before, after))
    #expect(before > 0.3 && after < 0.08, "\(before), \(after)")

    // The seams: where a frame sees a place near its end and another well inside, the other has it.
    let shape = Merge.panoramaShape(frames)
    let plan = Plan.covering(frames, projection: shape.0, middle: shape.1, focal: k.focal)
    let seams = Seams.cut(frames, plan: plan, photometric: fit, cells: 40_000)
    let looks = frames.enumerated().map { Seams.look($1, $0, plan: plan, cell: seams.cell, gw: seams.width, gh: seams.height, photometric: fit) }
    var (poor, all) = (0, 0)
    for y in 0..<seams.height {
        for x in 0..<seams.width {
            let label = Int(seams.labels[y * seams.width + x])
            guard label >= 0, let mine = looks[label].index(x, y) else { continue }
            let best = looks.compactMap { l in l.index(x, y).map { l.inner[$0] } }.max() ?? 0
            guard best > 0.4 else { continue }
            all += 1
            if looks[label].inner[mine] < 0.1 { poor += 1 }
        }
    }
    print("a dark scene: \(poor) of \(all) cells taken from a frame's very end")
    #expect(Double(poor) < 0.03 * Double(all), "\(poor) of \(all)")
}
