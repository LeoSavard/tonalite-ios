// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where a merged picture is whole (Whole.swift): the rectangle found a row at a time against every rectangle tried,
// and a merge's file saying it as the crop to start with.

import Foundation
import Testing
@testable import Still
@testable import Stitch

/// The rectangle `Whole` finds of a mask given by rows.
private func whole(_ mask: [[UInt8]]) -> Stitcher.Rectangle? {
    var w = Stitcher.Whole(width: mask[0].count)
    for row in mask { row.withUnsafeBufferPointer { w.add($0) } }
    return w.rectangle
}

/// The same by trying every rectangle: one of the largest, which may be another of them than `Whole` keeps.
private func tried(_ mask: [[UInt8]]) -> Stitcher.Rectangle? {
    let (h, w) = (mask.count, mask[0].count)
    var best: (Int, Stitcher.Rectangle)?
    for y1 in 1...h {
        for x1 in 1...w {
            for x0 in 0..<x1 {
                // The tallest all-seen rectangle over these columns standing on row y1 - 1.
                var y0 = y1
                while y0 > 0, (x0..<x1).allSatisfy({ mask[y0 - 1][$0] != 0 }) { y0 -= 1 }
                let area = (x1 - x0) * (y1 - y0)
                if area > (best?.0 ?? 0) { best = (area, Stitcher.Rectangle(x0: x0, y0: y0, x1: x1, y1: y1)) }
            }
        }
    }
    guard let best, best.0 < w * h else { return nil }
    return best.1
}

@Test func theLargestSeenRectangleIsFoundARowAtATime() {
    // A picture as a merge leaves it: seen but for its corners and a notch in its top edge.
    let picture: [[UInt8]] = [
        [0, 0, 1, 1, 0, 1, 1, 0],
        [0, 1, 1, 1, 1, 1, 1, 1],
        [1, 1, 1, 1, 1, 1, 1, 1],
        [1, 1, 1, 1, 1, 1, 1, 0],
        [0, 1, 1, 1, 1, 1, 0, 0],
    ]
    #expect(whole(picture) == Stitcher.Rectangle(x0: 1, y0: 1, x1: 6, y1: 5), "five across, four down: 20 of the 40")
    // All of it, or none: nothing to say.
    #expect(whole([[1, 1], [1, 1]]) == nil && whole([[0, 0], [0, 0]]) == nil)
    // Two as large: the one that ends higher; on one row, the first met.
    #expect(whole([[1, 1, 0], [0, 0, 0], [0, 1, 1]]) == Stitcher.Rectangle(x0: 0, y0: 0, x1: 2, y1: 1))
    #expect(whole([[1, 0, 1]]) == Stitcher.Rectangle(x0: 0, y0: 0, x1: 1, y1: 1))
    // Against every rectangle tried, on masks of every kind.
    var seed: UInt64 = 20261223
    func next() -> UInt64 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return seed >> 33
    }
    var sum = 0
    for _ in 0..<400 {
        let (w, h) = (1 + Int(next() % 9), 1 + Int(next() % 9))
        let share = next() % 5
        let mask = (0..<h).map { _ in (0..<w).map { _ in UInt8(next() % 5 >= share ? 1 : 0) } }
        let (found, wanted) = (whole(mask), tried(mask))
        let area = { (r: Stitcher.Rectangle?) in r.map { $0.width * $0.height } ?? 0 }
        #expect(area(found) == area(wanted), "\(mask): \(String(describing: found)), \(String(describing: wanted))")
        if let f = found {
            #expect((f.y0..<f.y1).allSatisfy { y in (f.x0..<f.x1).allSatisfy { mask[y][$0] != 0 } }, "\(mask): \(f)")
            sum += f.x0 + 3 * f.y0 + 5 * f.x1 + 7 * f.y1
        }
    }
    // Which of several as large is kept: the server's test (crates/merge/src/stitch/whole.rs) sums the same of the
    // same masks, to the same number.
    #expect(sum == 13938, "the rectangles kept are not the server's: \(sum)")
}

@Test func aMergesFileSaysWhereItsPictureIsWhole() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("whole-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let deg = Double.pi / 180
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    var pano = Panorama(taken: "2026-12-13T12:00:00Z", lens: "main", exposureHeld: true)
    // Three frames 30° apart, one higher, one leaning: the picture that holds them all has parts none saw.
    let looks = [Rotation.camera(yaw: 30 * deg, pitch: 0), .camera(yaw: 0, pitch: 6 * deg), .camera(yaw: -30 * deg, pitch: 0, roll: 3 * deg)]
    for (i, look) in looks.enumerated() {
        let f = TestWorld.frame(name: "main", rotation: look, camera: k, width: 320, height: 240, exposure: 0.8, vignette: 0)
        let name = Panorama.fileName(i + 1, lens: "main")
        try ShotWriter.dng(f, orientation: 1, date: Date()).write(to: dir.appendingPathComponent(name))
        var frame = Panorama.Frame(file: name, width: 320, height: 240, time: Double(i), rotation: look)
        frame.intrinsics = f.camera.intrinsics
        pano.frames.append(frame)
    }
    try pano.write(dir)
    let out = try Merge.panorama(dir, projection: .cylinder)
    let (w, h) = (out.result.width, out.result.height)
    let kept = try #require(out.result.whole, "\(out.notes)")
    #expect(out.result.empty > 0.02 && kept.x0 >= 0 && kept.y0 >= 0 && kept.x1 <= w && kept.y1 <= h)
    // Most of the picture, and no more than was seen.
    let share = Double(kept.width * kept.height) / Double(w * h)
    #expect(share > 0.6 && share <= 1 - out.result.empty + 1e-9, "\(kept) of \(w) × \(h), \(out.result.empty) unseen")
    // Nothing is cut: the picture is its whole size, and what no frame saw is still black outside the rectangle.
    let r = try TIFF.Reader(Data(contentsOf: out.url))
    let ifd0 = try r.directory(r.first)
    #expect(r.numbers(ifd0[256]) == [Double(w)] && r.numbers(ifd0[257]) == [Double(h)])
    let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
    #expect(try corners.contains { try LinearDNGWriter.pixel(out.url, x: $0.0, y: $0.1) == [0, 0, 0] }, "a corner no frame saw")
    // Along the rectangle's edges every pixel was seen: none is the black of the unseen.
    for t in stride(from: 0.0, through: 1.0, by: 0.05) {
        let x = kept.x0 + Int(t * Double(kept.width - 1)), y = kept.y0 + Int(t * Double(kept.height - 1))
        for (px, py) in [(x, kept.y0), (x, kept.y1 - 1), (kept.x0, y), (kept.x1 - 1, y)] {
            #expect(try LinearDNGWriter.pixel(out.url, x: px, y: py).reduce(0, +) > 0, "(\(px), \(py)) of \(kept)")
        }
    }
    // The file says it as the crop an editor starts with, in the picture's own pixels over its size.
    let crop = try #require(LinearDNGWriter.userCrop(out.url))
    #expect(crop == UserCrop(left: Double(kept.x0) / Double(w), top: Double(kept.y0) / Double(h),
                             right: Double(kept.x1) / Double(w), bottom: Double(kept.y1) / Double(h), width: w, height: h))
    // Drawn again as it was decided (what a server does with `merge.json`): the same rectangle.
    let decided = try #require(Merge.Decided.read(dir))
    let again = try Merge.panorama(try Merge.develop(dir), as: decided)
    #expect(again.result.whole == kept)
}
