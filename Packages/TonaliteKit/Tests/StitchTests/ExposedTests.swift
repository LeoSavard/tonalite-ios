// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Frames each exposed on its own (docs/PANORAMA.md, "Each direction exposed on its own"): brought to the first's
// brightness by what their record says, and what one of them lost taken from another that has it.

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180
private let camera = Intrinsics(fieldOfView: 60, width: 320, height: 240)
private let yaws = [33.0, 11, -11, -33]

/// A panorama's folder of four directions in a row, 22° apart: `light`, each one's exposure against the first's, which
/// has the world's white at `white` of the sensor's; its record says it where `said`, with an ISO `gains` times what its
/// sensor was given, the rest stated in its DNG.
private func package(light: [Double], white: Double, said: Bool = true, gains: [Double] = [1, 1, 1, 1]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("exposed-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var pano = Panorama(taken: "2026-12-24T12:00:00Z", lens: "main", exposureHeld: false)
    for (i, yaw) in yaws.enumerated() {
        let rotation = Rotation.camera(yaw: yaw * deg, pitch: 0.02)
        var f = TestWorld.frame(name: "main", rotation: rotation, camera: camera, width: 320, height: 240, exposure: white * light[i])
        var frame = Panorama.Frame(file: Panorama.fileName(i + 1, lens: "main"), width: 320, height: 240, time: Double(i), rotation: rotation)
        frame.intrinsics = f.camera.intrinsics
        if said { (frame.exposureSeconds, frame.iso) = (1.0 / 60, 100 * light[i] * gains[i]) }
        f.gain = Float(gains[i])
        try ShotWriter.dng(f, orientation: 1, date: Date()).write(to: dir.appendingPathComponent(frame.file))
        pano.frames.append(frame)
    }
    try pano.write(dir)
    return dir
}

/// Red, green and blue of a merge in each of many directions, brought to one exposure by its `BaselineExposure`.
private func read(_ out: Merge.Outcome) throws -> [Int: [Double]] {
    let s = try #require(out.solution)
    let plan = Plan(projection: s.projection, middle: Rotation(s.middle), focal: s.planFocal, origin: (s.origin[0], s.origin[1]),
                    width: s.width, height: s.height)
    var all: [Int: [Double]] = [:]
    for (i, yaw) in stride(from: -50.0, through: 50, by: 1.7).enumerated() {
        for (j, pitch) in stride(from: -15.0, through: 15, by: 1.3).enumerated() {
            let (y, p) = (yaw * deg, pitch * deg)
            guard let at = plan.projection.place(plan.middle.apply((cos(p) * cos(y), cos(p) * sin(y), sin(p)))) else { continue }
            let x = Int(at.0 * plan.focal + plan.origin.x), v = Int(at.1 * plan.focal + plan.origin.y)
            guard x >= 2, v >= 2, x < plan.width - 2, v < plan.height - 2 else { continue }
            let rgb = try LinearDNGWriter.pixel(out.url, x: x, y: v).map { Double($0) * pow(2, Double(out.result.baselineExposure)) }
            if rgb.min()! > 0 { all[i * 1000 + j] = rgb }
        }
    }
    return all
}

@Test func directionsEachExposedOnItsOwnMergeAsOneExposureWould() throws {
    let (one, each) = (try package(light: [1, 1, 1, 1], white: 0.2), try package(light: [1, 4, 2, 0.5], white: 0.2))
    defer { for d in [one, each] { try? FileManager.default.removeItem(at: d) } }
    let (a, b) = (try Merge.panorama(one), try Merge.panorama(each))
    print(b.notes.joined(separator: "\n"))
    #expect(b.notes.contains("each direction exposed on its own, -1.0 to +2.0 stops from the first"), "\(b.notes)")
    #expect(!a.notes.contains { $0.contains("exposed on its own") })
    // The gains are the exposures, from the first's: not levelled on the middle one's.
    for (f, light) in zip(try #require(b.solution).frames, [1.0, 4, 2, 0.5]) {
        #expect(abs(f.gain + (f.colour?[1] ?? 0) - log(light)) < 0.05, "\(f.name): \(f.gain)")
    }
    let (p, q) = (try read(a), try read(b))
    // Each opens as bright as the middle one of its frames: of 1, 4, 2 and 0.5 times the first's light, half a stop over it.
    let brighter = log(2.0) / 2
    let apart = p.compactMap { k, x in q[k].map { y in (0..<3).map { abs(log(y[$0] / x[$0]) - brighter) }.max()! } }.sorted()
    print(String(format: "one exposure and each its own: %.3f apart at the middle place of %d, %.3f at 95 %%",
                 apart[apart.count / 2], apart.count, apart[apart.count * 95 / 100]))
    #expect(apart.count > 500 && apart[apart.count / 2] < 0.03 && apart[apart.count * 95 / 100] < 0.15)
}

/// An iPhone gives a frame's sensor a part of its ISO and states the rest: what a frame recorded is the one over the other.
@Test func aGainStatedInAFramesFileIsNoLight() throws {
    let dir = try package(light: [1, 4, 2, 0.5], white: 0.2, gains: [4, 1.5, 2.5, 4])
    defer { try? FileManager.default.removeItem(at: dir) }
    let frames = try Merge.develop(dir).frames
    for (f, light) in zip(frames, [1.0, 4, 2, 0.5]) { #expect(abs(f.exposure - log(light)) < 1e-5, "\(f.name): \(f.exposure)") }
    let merged = try Merge.panorama(dir)
    #expect(merged.notes.contains("each direction exposed on its own, -1.0 to +2.0 stops from the first"), "\(merged.notes)")
    for (f, light) in zip(try #require(merged.solution).frames, [1.0, 4, 2, 0.5]) {
        #expect(abs(f.gain + (f.colour?[1] ?? 0) - log(light)) < 0.05, "\(f.name): \(f.gain)")
    }
    // It opens as bright as the middle one of its frames does by itself: 4, 6, 5 and 2 times the first's values.
    let solution = try #require(merged.solution)
    #expect(abs(Double(solution.baselineExposure - log2(solution.headroom)) - (log2(4.0) + log2(5.0)) / 2) < 1e-4, "\(solution.baselineExposure)")
}

/// Frames of one exposure whose files state a gain, their record saying their exposures or not: a place is as bright in the
/// panorama, opened, as in its frame.
@Test func aPanoramaOpensAsBrightAsItsFrames() throws {
    for said in [true, false] {
        let dir = try package(light: [1, 1, 1, 1], white: 0.2, said: said, gains: [5, 5, 5, 5])
        defer { try? FileManager.default.removeItem(at: dir) }
        let merged = try Merge.panorama(dir)
        let solution = try #require(merged.solution)
        #expect(abs(solution.baselineExposure - log2(solution.headroom) - log2(5)) < 1e-4, "said \(said): \(solution.baselineExposure)")
        // The world has its white at a fifth of the sensor's, five times that where a frame opens.
        let seen = try read(merged).map { k, rgb -> Double in
            let (yaw, pitch) = (-50 + 1.7 * Double(k / 1000), -15 + 1.3 * Double(k % 1000))
            let d = (cos(pitch * deg) * cos(yaw * deg), cos(pitch * deg) * sin(yaw * deg), sin(pitch * deg))
            return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2] - worldLuminance(d)
        }.map(abs).sorted()
        #expect(seen.count > 500 && seen[seen.count / 2] < 0.03, "\(seen[seen.count / 2])")
    }
}

@Test func whatAFrameLostIsTakenFromAnotherThatHasIt() throws {
    // The second frame has four times the light the world's white fits in: most of what it sees is lost.
    let dir = try package(light: [1, 4, 1, 1], white: 0.8)
    defer { try? FileManager.default.removeItem(at: dir) }
    let frames = try Merge.develop(dir).frames
    #expect(frames.map { ($0.exposure * 100).rounded() } == [0, 139, 0, 0])
    let fit = Photometric.fit(frames, reference: 0, level: true)
    let shape = Merge.panoramaShape(frames)
    let plan = Plan.covering(frames, projection: shape.0, middle: shape.1, focal: camera.focal)
    let seams = Seams.cut(frames, plan: plan, photometric: fit, cells: 40_000)
    let looks = frames.enumerated().map { Seams.look($1, $0, plan: plan, cell: seams.cell, gw: seams.width, gh: seams.height, photometric: fit) }
    var (kept, could) = (0, 0)
    for y in 0..<seams.height {
        for x in 0..<seams.width {
            let label = Int(seams.labels[y * seams.width + x])
            guard label >= 0, let mine = looks[1].index(x, y), looks[1].blown[mine] > 0.9,
                  looks.enumerated().contains(where: { k, l in k != 1 && l.index(x, y).map { l.inner[$0] >= 0 && l.blown[$0] < 0.1 } ?? false })
            else { continue }
            could += 1
            if label == 1 { kept += 1 }
        }
    }
    print("lost in the second frame and whole in another: \(could) cells, \(kept) of them the second's")
    #expect(could > 1000 && Double(kept) < 0.02 * Double(could), "\(kept) of \(could)")
}

@Test func aFrameThatSharesNothingHasTheGainItsExposureGaveIt() {
    let frames = [0.0, 90].enumerated().map { i, yaw -> Frame in
        let f = TestWorld.frame(name: "main", rotation: .camera(yaw: yaw * deg, pitch: 0), camera: camera, width: 320, height: 240, exposure: 0.4)
        var frame = Frame(name: "\(i)", lens: "main", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                          rotation: .camera(yaw: yaw * deg, pitch: 0), camera: camera)
        frame.exposure = i == 0 ? 0 : 1.25
        return frame
    }
    #expect(Photometric.fit(frames, reference: 0, level: true).gains == [0, 1.25])
}

@Test func lostLightIsTheReferencesWhite() {
    // White in all three: brought to four times. Lost in one alone (a red thing), or bright and whole: as it was.
    let rgb: [Float] = [1, 1, 1, 1, 0.3, 0.1, 0.7, 0.7, 0.7, 0.9, 0.9, 0.9]
    let picture = Picture(width: 4, height: 1, rgb: rgb.map(Picture.code))
    picture.whiten(by: 1)
    #expect(picture.rgb == rgb.map(Picture.code))
    picture.whiten(by: 4)
    let now = picture.rgb.map(Picture.value)
    for k in 0..<3 { #expect(abs(now[k] - 4) < 0.001) }
    for k in 3..<9 { #expect(abs(now[k] - rgb[k]) < 0.001) }
    #expect(now[9] > 0.9 * 2 && now[9] < 0.9 * 4)
}
