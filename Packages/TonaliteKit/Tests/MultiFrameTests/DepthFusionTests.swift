// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth of a series from the LiDAR's map and the hand's shake, on made-up places of known distance.

import Foundation
import RawDecode
import Testing
@testable import MultiFrame
@testable import Still

private let w = 704, h = 528, focal = 470.0      // half a frame's pixels

/// Three upright things before a wall: how far, and where (shares of the picture). The wall is past the LiDAR's range.
private let things: [(z: Double, x0: Double, y0: Double, x1: Double, y1: Double)] = [
    (1.2, 0.06, 0.45, 0.36, 1), (2.2, 0.42, 0.35, 0.62, 1), (3.6, 0.7, 0.15, 0.93, 0.8)]
private let wall = 12.0

/// A texture without end: smooth noise at three sizes.
private func texture(_ seed: UInt64) -> [Float] {
    var rng = seed, out = [Float](repeating: 0, count: 512 * 512)
    for (cells, gain) in [(256, Float(0.05)), (96, 0.05), (24, 0.05)] {
        let grid = (0..<(cells * cells)).map { _ -> Float in
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float(rng >> 40) / Float(1 << 24) * 2 - 1
        }
        for y in 0..<512 { for x in 0..<512 {
            let (u, v) = (Float(x) * Float(cells) / 512, Float(y) * Float(cells) / 512), (i, j) = (Int(u), Int(v))
            func s(_ t: Float) -> Float { t * t * (3 - 2 * t) }
            let (a, b) = (s(u - Float(i)), s(v - Float(j)))
            func g(_ i: Int, _ j: Int) -> Float { grid[(j % cells) * cells + i % cells] }
            out[y * 512 + x] += gain * ((g(i, j) * (1 - a) + g(i + 1, j) * a) * (1 - b) + (g(i, j + 1) * (1 - a) + g(i + 1, j + 1) * a) * b)
        } }
    }
    return out
}

private let textures = (0..<4).map { texture(UInt64(11 + 7 * $0)) }

/// What thing the ray through (`x`, `y`) of the reference meets first.
private func thing(_ x: Double, _ y: Double) -> Int? {
    things.firstIndex { x / Double(w) >= $0.x0 && x / Double(w) < $0.x1 && y / Double(h) >= $0.y0 && y / Double(h) < $0.y1 }
}

/// A frame from `move` (metres) with the phone turned by `turn` (radians), which changes a little as the rows are read.
private func frame(move: (Double, Double, Double), turn: (Double, Double, Double), seed: UInt64) -> MosaicDNG {
    var green = [Float](repeating: 0, count: w * h), rng = seed
    for y in 0..<h {
        let r = Double(y) / Double(h) * 2 - 1, (a, b, c) = (turn.0 * (1 + 0.2 * r), turn.1 * (1 + 0.2 * r), turn.2)
        for x in 0..<w {
            let u = (Double(x) + 0.5 - Double(w) / 2) / focal, v = (Double(y) + 0.5 - Double(h) / 2) / focal
            // The ray in the reference's axes.
            let d = (u - c * v + b, c * u + v - a, -b * u + a * v + 1)
            var hit = (z: wall, k: 3)
            for (k, t) in things.enumerated() {
                let s = (t.z - move.2) / d.2, px = ((move.0 + s * d.0) / t.z * focal + Double(w) / 2) / Double(w), py = ((move.1 + s * d.1) / t.z * focal + Double(h) / 2) / Double(h)
                if px >= t.x0, px < t.x1, py >= t.y0, py < t.y1 { hit = (t.z, k); break }
            }
            let s = (hit.z - move.2) / d.2, size = focal / hit.z
            let (tu, tv) = ((move.0 + s * d.0) * size + 5120, (move.1 + s * d.1) * size + 5120), (i, j) = (Int(tu), Int(tv)), (p, q) = (Float(tu - Double(i)), Float(tv - Double(j)))
            let t = textures[hit.k]
            func g(_ i: Int, _ j: Int) -> Float { t[(j % 512) * 512 + i % 512] }
            let value = [Float(0.45), 0.2, 0.32, 0.6][hit.k] + (g(i, j) * (1 - p) + g(i + 1, j) * p) * (1 - q) + (g(i, j + 1) * (1 - p) + g(i + 1, j + 1) * p) * q
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            green[y * w + x] = value * value + (Float(rng >> 40) / Float(1 << 24) - 0.5) * 0.004
        }
    }
    var sensels = [UInt16](repeating: 0, count: 4 * w * h)
    for y in 0..<(2 * h) { for x in 0..<(2 * w) { sensels[y * 2 * w + x] = UInt16(max(0, min(4095, 256 + green[(y / 2) * w + x / 2] * 3839))) } }
    return MosaicDNG(width: 2 * w, height: 2 * h, sensels: sensels, pattern: [2, 1, 1, 0], black: 256, white: 4095, cameraToXYZ: LinearDNGWriter.rec2020ToXYZ)
}

/// The LiDAR's map: coarse, its steps blurred, and past its range saying nearer than it is. `ghost`: something near that
/// came to stand before the wall after the frames.
private func lidar(ghost: Bool = false) -> DepthMap {
    let (lw, lh) = (107, 80)
    var inverse = Field(lw, lh) { y, out in
        for x in 0..<lw {
            let k = thing((Double(x) + 0.5) / Double(lw) * Double(w), (Double(y) + 0.5) / Double(lh) * Double(h))
            out[x] = Float(1 / (k.map { things[$0].z } ?? 5.8))
            if ghost, (40..<62).contains(x), y < 24 { out[x] = 0.5 }
        }
    }
    inverse = inverse.blurred(1)
    return DepthMap(width: lw, height: lh, metres: inverse.v.map { 1 / $0 })
}

/// The median distance found for the wall and for each thing, away from their edges; and the share of the places within
/// four of an edge that are within a sixth of their own distance.
private func found(_ m: DepthMap) -> (wall: Double, things: [Double], edges: Double) {
    var all = [[Double]](repeating: [], count: 4), (right, n) = (0, 0)
    for y in 0..<m.height { for x in 0..<m.width {
        func at(_ dx: Int, _ dy: Int) -> Int { thing((Double(x + dx) + 0.5) * 2, (Double(y + dy) + 0.5) * 2) ?? 3 }
        let k = at(0, 0), z = Double(m.metres[y * m.width + x])
        if [(-8, 0), (8, 0), (0, -8), (0, 8)].allSatisfy({ at($0.0, $0.1) == k }) { all[k].append(z) }
        if [(-4, 0), (4, 0)].contains(where: { at($0.0, $0.1) != k }), k != 3 { n += 1; if abs(z / things[k].z - 1) < 1.0 / 6 { right += 1 } }
    } }
    let mid = all.map { a -> Double in let s = a.sorted(); return s[s.count / 2] }
    return (mid[3], Array(mid[0..<3]), Double(right) / Double(max(n, 1)))
}

private func hand(_ k: Int) -> (move: (Double, Double, Double), turn: (Double, Double, Double)) {
    let t = Double(k) / 5
    return ((-0.003 * t, 0.0012 * t, 0.001 * t * t), (0.004 * t, -0.003 * t + 0.002 * t * t, 0.001 * t))
}

private func fused(_ frames: [MosaicDNG], _ map: DepthMap) -> DepthFusion.Fused {
    DepthFusion.fuse(count: frames.count, reference: 0, focal: 2 * focal, cx: Double(w), cy: Double(h),
                     lidar: .init(map: map, cell: Double(2 * w) / Double(map.width))) { frames[$0] }
}

/// The wall is twice as far as the LiDAR can say: three millimetres of a hand's shake say it, whether or not something
/// came before it after the frames; what is near stays as the LiDAR has it, and edges go where the picture has them.
@Test(arguments: [false, true]) func aHandsShakeSaysHowFarTheLidarCannot(_ ghost: Bool) throws {
    let frames = (0..<6).map { frame(move: hand($0).move, turn: hand($0).turn, seed: UInt64(100 + $0)) }, map = lidar(ghost: ghost)
    let alone = fused([frames[0]], map), both = fused(frames, map), (a, b) = (found(alone.map), found(both.map))
    print(alone.note, a, "\n" + both.note, b)
    #expect(both.map.width == w / 2 && both.map.height == h / 2)
    #expect(both.note.contains("the hand's shake: it moved 3."))
    #expect(a.wall < 6.5 && b.wall > 9 && b.wall < 17, "the wall at \(b.wall) m")
    for (k, t) in things.enumerated() { #expect(abs(b.things[k] / t.z - 1) < 0.03, "\(b.things[k]) m of \(t.z)") }
    #expect(b.edges > 0.9 && b.edges >= a.edges - 0.02)
}

/// A phone on a tripod says nothing by its shake, and the map is the LiDAR's own.
@Test func aPhoneThatStandsStillLeavesTheLidarAsItIs() throws {
    let frames = (0..<4).map { frame(move: (0, 0, 0), turn: (0, 0, 0), seed: UInt64(200 + $0)) }, map = lidar()
    let alone = fused([frames[0]], map), both = fused(frames, map)
    #expect(both.note == alone.note && both.map == alone.map)
}

/// A photo written with its depth made better by itself: a map of a quarter of its pixels each way whose edges are the
/// picture's, a note, and beside it the LiDAR's own reading, which still says where nothing came back.
@Test func aSinglePhotosDepthHasThePicturesEdges() throws {
    let photo = frame(move: (0, 0, 0), turn: (0, 0, 0), seed: 300)
    var map = lidar()
    for x in 80..<100 { map.metres[3 * map.width + x] = 0 }
    var camera = Shot.Camera(name: "main", file: "", width: photo.width, height: photo.height, time: 0)
    camera.intrinsics = [2 * focal, 0, Double(w), 0, 2 * focal, Double(h), 0, 0, 1]
    var depth = ShotWriter.Depth(map: map, time: 0.6)
    // The LiDAR's camera sees what the photo does, said in pixels of a picture half its size.
    (depth.intrinsics, depth.referenceWidth, depth.referenceHeight) = ([focal, 0, Double(w) / 2, 0, focal, Double(h) / 2, 0, 0, 1], w, h)
    let packed = ShotWriter.Frame(camera: camera, packed: Data(Btp2.pack(photo.sensels, width: photo.width, height: photo.height)), bytesPerRow: photo.width * 3 / 2,
                                  pattern: photo.pattern, black: photo.black, white: photo.white, cameraToXYZ: photo.cameraToXYZ, gain: 1)
    func written(_ refine: ShotWriter.Refine?) throws -> (shot: Shot, folder: URL, map: DepthMap) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("depth-\(UUID().uuidString)")
        let shot = try ShotWriter.write([packed], depth: depth, into: folder, date: Date(), orientation: 1, together: .single, refine: refine)
        let file = try Data(contentsOf: folder.appendingPathComponent(shot.cameras[0].file))
        let d = try #require(DNGDepth(file, asStored: true))
        return (shot, folder, DepthMap(width: d.width, height: d.height, metres: d.metres))
    }
    let plain = try written(nil), better = try written { PhotoDepth.refined($0, $1, $2, $3) }
    defer { for f in [plain.folder, better.folder] { try? FileManager.default.removeItem(at: f) } }
    #expect(plain.map.height == map.height && plain.shot.notes.isEmpty)
    #expect(better.map.width == photo.width / 4 && better.map.height == photo.height / 4)
    #expect(better.shot.notes.contains { $0.hasPrefix("depth from the LiDAR alone") })
    let large = Field(plain.map.width, plain.map.height, plain.map.metres).resized(better.map.width, better.map.height)
    let (a, b) = (found(DepthMap(width: large.w, height: large.h, metres: large.v)), found(better.map))
    #expect(b.edges > a.edges + 0.2, "beside edges: \(a.edges), then \(b.edges)")
    for (k, t) in things.enumerated() { #expect(abs(b.things[k] / t.z - 1) < 0.03, "\(t.z) m: \(b.things[k])") }

    let said = try #require(better.shot.depth), name = try #require(said.reading)
    let reading = [UInt8](try Data(contentsOf: better.folder.appendingPathComponent(name)))
    #expect(said.width == map.width && said.height == map.height && reading.count == 2 * map.metres.count)
    func half(_ i: Int) -> UInt16 { UInt16(reading[2 * i]) | UInt16(reading[2 * i + 1]) << 8 }
    #expect(map.metres.indices.allSatisfy { half($0) == FloatTiles.half(map.metres[$0]) })
    #expect(half(3 * map.width + 90) == 0 && half(3 * map.width + 70) != 0)

    // Without what places the lens, the map stays the LiDAR's.
    camera.intrinsics = nil
    #expect(PhotoDepth.refined(photo, map, camera, depth) == nil)
}
