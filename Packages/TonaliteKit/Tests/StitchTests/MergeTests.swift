// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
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

private func worldLuminance(_ d: (Double, Double, Double)) -> Double {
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

    // The picture: the world's brightness (0.8 of it), where the frames overlap too, at the frames' own exposure (the
    // merge is written to open at the editor's, `Merge.editorExposure`).
    let frameStops = try MosaicDNG.read(dir.appendingPathComponent(pano.frames[0].file)).baselineExposure
    // The merge then adjusts the frames together (`Adjust`): the same here, for the same picture.
    Adjust.run(&frames, root: report.root, said: said)
    let plan = Plan.covering(frames, projection: Merge.panoramaShape(frames).0, middle: Merge.panoramaShape(frames).1, focal: frames[0].camera.focal)
    #expect(plan.width == out.result.width && plan.height == out.result.height)
    var errors: [Double] = []
    for y in stride(from: plan.height / 4, to: plan.height * 3 / 4, by: 7) {
        for x in stride(from: 10, to: plan.width - 10, by: 13) {
            guard let d = plan.direction(x, y) else { continue }
            let seen = try luminance(out.url, x, y, stops: out.result.baselineExposure - Merge.editorExposure + frameStops)
            guard seen > 0 else { continue }
            errors.append(abs(seen - 0.8 * worldLuminance(d)) / max(0.05, 0.8 * worldLuminance(d)))
        }
    }
    errors.sort()
    let median = errors[errors.count / 2]
    #expect(median < 0.06, "the median error \(median) over \(errors.count) points")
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
    _ = try ShotWriter.write(frames, depth: nil, into: dir, date: date, orientation: 6, together: .nearest)
    let out = try Merge.shot(dir)
    print(out.notes.joined(separator: "\n"))
    // Wider than the main camera's frame (the ultra wide around it), at the main lens's pixels.
    #expect(out.result.width > 320 && out.result.height > 240 && out.result.projection == .flat)
    #expect(out.url.lastPathComponent.hasSuffix("-merged.dng"))
    let r = try TIFF.Reader(Data(contentsOf: out.url))
    #expect(r.numbers(try r.directory(r.first)[274]) == [6], "turned as the shot was")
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
    var frames = try (0..<2).map { i in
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
