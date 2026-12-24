// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The projection a panorama is drawn on: its own, the one asked for before the merge or after, and one that would
// leave most of it out (docs/PANORAMA.md, "Which projection").

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

/// A panorama's folder of frames 320 × 240 looking at `looks` (yaw and pitch, degrees), through a lens 60° across.
private func package(_ looks: [(Double, Double)]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pano-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    var pano = Panorama(taken: "2026-12-24T12:00:00Z", lens: "main", exposureHeld: true)
    for (i, look) in looks.enumerated() {
        let rotation = Rotation.camera(yaw: look.0 * deg, pitch: look.1 * deg)
        var frame = Panorama.Frame(file: Panorama.fileName(i + 1, lens: "main"), width: 320, height: 240, time: Double(i), rotation: rotation)
        frame.intrinsics = [k.focal, 0, k.cx, 0, k.focal, k.cy, 0, 0, 1]
        let f = TestWorld.frame(name: "main", rotation: rotation, camera: k, width: 320, height: 240, exposure: 0.5)
        try ShotWriter.dng(f, orientation: 1, date: Date()).write(to: dir.appendingPathComponent(frame.file))
        pano.frames.append(frame)
    }
    try pano.write(dir)
    return dir
}

/// 208° across: a cylinder by itself, since a flat picture leaves out over a third of it, and under half.
private let wide = [(74.0, 2.0), (37, -1), (0, 1), (-37, 0), (-74, 0)]

@Test func aProjectionAskedForIsTheOneDrawnAndIsWrittenDown() throws {
    let dir = try package(wide)
    defer { try? FileManager.default.removeItem(at: dir) }
    let own = try Merge.panorama(dir)
    #expect(own.result.projection == .cylinder)
    let said = try #require(Merge.Decided.read(dir))
    #expect(said.asked == nil && said.solution.projection == .cylinder)
    #expect(!own.notes.contains { $0.hasPrefix("asked for") })
    let flat = try Merge.panorama(dir, projection: .flat)
    #expect(flat.result.projection == .flat && flat.url == own.url)
    let asked = try #require(Merge.Decided.read(dir))
    #expect(asked.asked == .flat && asked.solution.projection == .flat)
    #expect(flat.notes.contains("asked for: flat"))
    // Drawn from what it decided, as a server does, it is that picture and still says it was asked for.
    var developed = try Merge.develop(dir)
    developed.url = dir.appendingPathComponent("drawn.dng")
    let drawn = try Merge.panorama(developed, as: asked)
    #expect(try Data(contentsOf: drawn.url) == Data(contentsOf: flat.url))
    #expect(drawn.asked == .flat && drawn.unmet == asked.unmet)
}

@Test func aPanoramaMergedAgainIsTheOneAMergeFromTheBeginningMakesBesideTheFirst() throws {
    let dir = try package(wide), other = try package(wide)
    defer { for d in [dir, other] { try? FileManager.default.removeItem(at: d) } }
    let first = try Merge.panorama(dir)
    let (picture, decided) = (try Data(contentsOf: first.url), try Data(contentsOf: dir.appendingPathComponent(Merge.decidedName)))
    #expect(Merge.made(in: dir).map(\.projection) == [.cylinder])
    // What is reused, and what is not: nothing is aligned, adjusted or matched again.
    var stages: [String] = []
    let again = try Merge.again(dir, as: .flat, progress: { stage, _ in if stages.last != stage { stages.append(stage) } })
    #expect(stages == ["Developing", "Cutting seams", "Closing seams", "Merging"])
    #expect(again.url.lastPathComponent == "merged_\(dir.lastPathComponent)-flat.dng")
    let whole = try Merge.panorama(other, projection: .flat)
    #expect(again.notes == whole.notes && again.solution == whole.solution)
    #expect(try Data(contentsOf: again.url) == Data(contentsOf: whole.url), "merged again, the picture is another")
    #expect(Merge.Decided.read(dir, as: .flat) == Merge.Decided.read(other))
    // The first is as it was, and is what the package's own files are.
    #expect(try Data(contentsOf: first.url) == picture)
    #expect(try Data(contentsOf: dir.appendingPathComponent(Merge.decidedName)) == decided)
    #expect(Panorama.finished(in: dir) == ["merged_\(dir.lastPathComponent).dng", "merge.json", "panorama.json"])
    // Both are told of, the last made first, and one that was stopped on the way is not.
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: first.url.path)
    try Data([0]).write(to: dir.appendingPathComponent(Shot.mergedName(in: dir, as: "sphere")))
    let made = Merge.made(in: dir)
    #expect(made.map(\.projection) == [.flat, .cylinder] && made.map(\.first) == [false, true])
    #expect(made.map(\.picture.lastPathComponent) == [again.url.lastPathComponent, first.url.lastPathComponent])
    // Each picture's file says how it lies around the camera, and what its merge decided says the same of it, found by
    // the picture's name wherever a copy of it is; of another size, or another name, it says nothing.
    let root = dir.deletingLastPathComponent()
    for (one, projection) in [(first, "cylinder"), (again, "flat")] {
        let (w, h) = (one.result.width, one.result.height)
        let said = try #require(PanoramaPlace(of: one.url)), decided = try #require(Merge.place(of: one.url.lastPathComponent, in: root, width: w, height: h))
        #expect(said.projection == projection && decided.projection == projection)
        for side in [\PanoramaPlace.left, \.top, \.right, \.bottom] { #expect(abs(said[keyPath: side] - decided[keyPath: side]) < 1e-6) }
        #expect(said.left < 0 && said.right > 0 && abs((said.right - said.left) / (said.bottom - said.top) - Double(w) / Double(h)) < 1e-4)
        #expect(Merge.place(of: one.url.lastPathComponent, in: root, width: w + 1, height: h) == nil)
    }
    // Both, listed from the shots' folder, and still known from the book once it is gone.
    let all = Merge.places(in: root).filter { $0.name.hasPrefix("merged_" + dir.lastPathComponent) }
    #expect(all.map(\.name) == [first, again].map(\.url.lastPathComponent) && all.map(\.width) == [first, again].map(\.result.width))
    #expect(all.map(\.place.projection) == ["cylinder", "flat"] && Merge.places(in: root.appendingPathComponent("nowhere")).isEmpty)
    #expect(Merge.place(of: "merged_nowhere.dng", in: root, width: 1, height: 1) == nil)
    #expect(Merge.place(of: "merged_../x.dng", in: root, width: 1, height: 1) == nil)
}

@Test func howAPictureLiesAroundTheCameraIsReadBackFromWhatItSaysAndNothingElseIs() throws {
    let place = try #require(PanoramaPlace(projection: "sphere", focal: 1000, origin: (3000, 800.5), width: 6200, height: 1500))
    #expect(place.left == -3 && place.right == 3.2)
    let back = try #require(PanoramaPlace(in: "method: stitch 6; " + place.said))
    #expect(abs(back.bottom - place.bottom) < 1e-8 && back.projection == "sphere" && back.left == -3)
    #expect(PanoramaPlace(in: "sphere, 10 × 20") == nil && PanoramaPlace(in: PanoramaPlace.word) == nil)
    #expect(PanoramaPlace(in: PanoramaPlace.word + "cone, left -1, top -1, right 1, bottom 1") == nil)
    #expect(PanoramaPlace(in: PanoramaPlace.word + "flat, left 1, top -1, right -1, bottom 1") == nil)
    #expect(PanoramaPlace(in: PanoramaPlace.word + "flat, left nan, top -1, right 1, bottom 1") == nil)
    // Cut short anywhere, a file is read as far as it goes and no further.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("place-\(UUID().uuidString).dng")
    defer { try? FileManager.default.removeItem(at: file) }
    let writer = try LinearDNGWriter(url: file, width: 8, height: 4, baselineExposure: 0, notes: place.said)
    try writer.finish()
    #expect(PanoramaPlace(of: file) == back)
    let bytes = [UInt8](try Data(contentsOf: file))
    for n in 0..<min(bytes.count, 2000) { _ = PanoramaPlace.description(head: Array(bytes[..<n])) }
}

@Test func aMergeThatDidNotWriteAllIsMergedAgainFromTheBeginning() throws {
    let dir = try package(wide)
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try Merge.panorama(dir)
    let full = try Merge.again(dir, as: .flat)
    let picture = try Data(contentsOf: full.url)
    // As the builds before this one wrote it: without how the frames were before they met.
    var decided = try #require(Merge.Decided.read(dir))
    decided.unmet = nil
    try decided.write(to: dir.appendingPathComponent(Merge.decidedName))
    var stages: Set<String> = []
    let again = try Merge.again(dir, as: .flat, progress: { stage, _ in stages.insert(stage) })
    #expect(stages.contains("Aligning"))
    #expect(try Data(contentsOf: again.url) == picture)
    // Another method's is not drawn on either.
    decided.solution.method = "another merge 7"
    #expect(Merge.solved(try Merge.develop(dir), by: decided) == nil)
}

@Test func aProjectionThatWouldLeaveOutMostOfThePanoramaIsRefusedBeforeAnythingIsDeveloped() throws {
    // All the way round: no flat picture holds it, and a cylinder does.
    let dir = try package((0..<8).map { (Double($0) * 45, 0) })
    defer { try? FileManager.default.removeItem(at: dir) }
    var developed = false
    #expect(throws: Merge.Unfit.self) { try Merge.panorama(dir, projection: .flat, progress: { _, _ in developed = true }) }
    #expect(throws: Merge.Unfit.self) { try Merge.again(dir, as: .flat, progress: { _, _ in developed = true }) }
    #expect(!developed)
    #expect(Merge.made(in: dir).isEmpty)
    let choices = Merge.choices(try Panorama.read(dir))
    #expect(choices.map(\.projection) == [.flat, .cylinder, .sphere])
    #expect(choices.map(\.fits) == [false, true, true])
    #expect(choices.map(\.own) == [false, true, false])
}

@Test func whatEachProjectionWouldMakeIsKnownFromTheRecordAlone() throws {
    let dir = try package(wide)
    defer { try? FileManager.default.removeItem(at: dir) }
    let pano = try Panorama.read(dir)
    let choices = Merge.choices(pano)
    #expect(choices.map(\.fits) == [true, true, true] && choices.map(\.own) == [false, true, false])
    #expect(choices.allSatisfy { $0.smaller == 1 })
    for c in choices {
        // The merge's own picture of it, whose frames were placed a little otherwise.
        let made = try Merge.panorama(dir, projection: c.projection).result
        #expect(abs(made.width - c.width) <= max(8, c.width / 50) && abs(made.height - c.height) <= max(8, c.height / 50),
                "\(c.projection): \(c.width) × \(c.height) said, \(made.width) × \(made.height) made")
    }
    // Held to a third of a flat picture's pixels, it is drawn √3 times smaller a side.
    let flat = choices[0]
    let held = Merge.choices(pano, maxPixels: flat.width * flat.height / 3)
    #expect(abs(held[0].smaller - 3.0.squareRoot()) < 0.02, "\(held[0].smaller)")
    #expect(held[1].smaller < held[0].smaller)
    // Under two frames there is nothing to merge.
    var one = pano
    one.frames.removeLast(4)
    #expect(Merge.choices(one).isEmpty)
}

@Test func aFlatPictureOfAViewTooWideForItIsCutAtItsEdgesAndSaysHowMuchIsLeftOut() throws {
    // 170° across: flat ends 65° either way, and is whole from edge to edge.
    let dir = try package([(55.0, 0.0), (28, 1), (0, 0), (-28, -1), (-55, 0)])
    defer { try? FileManager.default.removeItem(at: dir) }
    let pano = try Panorama.read(dir)
    let flat = try #require(Merge.choices(pano).first { $0.projection == .flat })
    #expect(flat.own && flat.leaves > 0.15 && flat.leaves < 1.0 / 3, "\(flat.leaves)")
    let focal = try #require(pano.frames[0].camera).focal
    #expect(abs(Double(flat.width) - 2 * tan(65 * deg) * focal) < 4, "\(flat.width)")
    let made = try Merge.panorama(dir)
    #expect(made.result.projection == .flat)
    #expect(made.notes.contains { $0.hasPrefix("beyond its edges: ") }, "\(made.notes)")
    // Not a word of it where nothing is left out: a cylinder holds this one.
    let cylinder = try #require(Merge.choices(pano).first { $0.projection == .cylinder })
    #expect(!cylinder.own && cylinder.leaves == 0)
    #expect(!(try Merge.again(dir, as: .cylinder)).notes.contains { $0.hasPrefix("beyond its edges: ") })
}

@Test func aPanoramaAllTheWayRoundIsWholeOppositeItsMiddleAndAtThePoles() throws {
    // Eight frames round the horizon: until method 6 the picture ended 172° either way.
    let ring = try package((0..<8).map { (Double($0) * 45, 0) })
    defer { try? FileManager.default.removeItem(at: ring) }
    let round = try Merge.panorama(ring)
    let s = try #require(round.solution)
    let across: Double = Double(s.width) / s.planFocal
    #expect(s.projection == .cylinder && abs(across - 2 * Double.pi) < 0.02, "\(across)")
    for x in [0, 1, s.width - 2, s.width - 1] {
        let rgb = try LinearDNGWriter.pixel(round.url, x: x, y: s.height / 2)
        #expect(rgb[1] > 0, "column \(x) of \(s.width) is empty")
    }
    // The same with frames up to the pole: every row to the top is drawn, by the frames that see it.
    var looks: [(Double, Double)] = [(0, 80), (180, 80)]
    for k in 0..<8 { looks.append((Double(k) * 45, 0)) }
    for k in 0..<6 { looks.append((Double(k) * 60, 40)) }
    let dome = try package(looks)
    defer { try? FileManager.default.removeItem(at: dome) }
    let sphere = try Merge.panorama(dome)
    let t = try #require(sphere.solution)
    let top: Double = t.origin[1] / t.planFocal
    #expect(t.projection == .sphere && abs(top - Double.pi / 2) < 0.02, "\(top)")
    var empty = 0
    for y in 0..<8 { for x in stride(from: 0, to: t.width, by: 16) where try LinearDNGWriter.pixel(sphere.url, x: x, y: y)[1] <= 0 { empty += 1 } }
    #expect(empty == 0, "\(empty) places of the top rows are empty")
    let outlines = Merge.outlines(try Panorama.read(dome))
    let plan = Merge.panoramaPlan(outlines, as: .sphere, focal: t.planFocal, maxPixels: .max)
    #expect(Merge.leftOut(outlines, of: plan) == 0)
}

@Test func whyAProjectionIsRefusedIsSaidInNumbers() {
    #expect(Merge.Unfit(projection: .flat, leaves: 0.561).localizedDescription == "A flat picture would leave out 56 % of this panorama.")
    #expect(Merge.Unfit(projection: .cylinder, leaves: 0.7).localizedDescription == "A cylinder would leave out 70 % of this panorama.")
}
