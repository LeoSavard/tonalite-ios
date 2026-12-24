// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

/// A brightness for every direction, with things of every size from seven degrees down to a quarter of one, the same
/// nowhere twice (`ContractWorld`'s lattices, by the direction's yaw and pitch).
private func textured(_ d: (Double, Double, Double)) -> Double {
    let yaw = atan2(d.1, d.0), pitch = asin(d.2 / (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot())
    var (sum, weights, cells) = (0.0, 0.0, 8.0)
    for seed in 1...6 {
        let weight = 1 / Double(seed)
        sum += weight * ContractWorld.smooth(yaw * cells, pitch * cells, UInt64(seed))
        weights += weight
        cells *= 2
    }
    return 0.1 + 0.6 * sum / weights
}

/// A frame's picture of `textured`, its value at each pixel's middle. `moved`: how far from its own place each pixel
/// reads the world, pixels (what a near thing does against a far one when the camera moved, and no turn says).
private func pictured(_ name: String, rotation: Rotation, camera k: Intrinsics, width: Int, height: Int,
                      moved: @Sendable (Double, Double) -> (Double, Double) = { _, _ in (0, 0) }) -> Frame {
    let blank = Frame(name: name, lens: "test", picture: Picture(width: 64, height: 64, rgb: [UInt16](repeating: 0, count: 64 * 64 * 3)),
                      rotation: rotation, camera: k)
    var rgb = [UInt16](repeating: 0, count: width * height * 3)
    rgb.withUnsafeMutableBufferPointer { o in
        Parallel.each(height) { y in
            for x in 0..<width {
                let by = moved(Double(x), Double(y))
                let v = Picture.code(Float(textured(blank.direction(Double(x) + by.0, Double(y) + by.1))))
                for c in 0..<3 { o[(y * width + x) * 3 + c] = v }
            }
        }
    }
    return Frame(name: name, lens: "test", picture: Picture(width: width, height: height, rgb: rgb), rotation: rotation, camera: k)
}

/// Two frames side by side, the second's picture moved by `moved`, their seam cut and the two made to meet along it.
private func met(moved: @escaping @Sendable (Double, Double) -> (Double, Double)) -> (frames: [Frame], report: Meet.Report) {
    let (w, h) = (800, 600)
    let k = Intrinsics(fieldOfView: 60, width: w, height: h)
    var frames = [pictured("0", rotation: .camera(yaw: 10 * deg, pitch: 0), camera: k, width: w, height: h),
                  pictured("1", rotation: .camera(yaw: -10 * deg, pitch: 0), camera: k, width: w, height: h, moved: moved)]
    let (projection, middle) = Merge.panoramaShape(frames)
    let plan = Plan.covering(frames, projection: projection, middle: middle, focal: k.focal)
    let none = Photometric.none(2)
    let seams = Seams.cut(frames, plan: plan, photometric: none, cells: 200_000)
    let report = Meet.run(&frames, plan: plan, seams: seams, photometric: none)
    print(report.notes)
    return (frames, report)
}

@Test func twoFramesApartAlongTheirSeamAreMadeToMeet() {
    // The second frame shows everything three to eight pixels to the side of where its turn puts it, more towards
    // its foot, and a little up or down from one side to the other: no turn of the frame takes that up.
    let (frames, report) = met { x, y in (3 + 5 * y / 600, 3 * (x / 800 - 0.5)) }
    #expect(report.measured >= 12, "\(report.measured) places of \(report.places)")
    #expect(report.before.middle > 3 && report.before.middle < 9, "apart by \(report.before) at first")
    #expect(report.after.middle < 0.5 && report.after.most < 1.5, "apart by \(report.after) in the end")
    // Half each: both frames moved, on the fine grid, and neither by all of it.
    for f in frames {
        let warp = f.warp
        #expect(warp?.side == Meet.Options().nodes)
        #expect((warp?.largest ?? 0) > 1 && (warp?.largest ?? 0) < 7, "\(f.name) warped by \(warp?.largest ?? 0)")
    }
}

@Test func framesAlreadyTogetherStayWhereTheyAre() {
    let (frames, report) = met { _, _ in (0, 0) }
    #expect(report.measured >= 12, "\(report.measured) places of \(report.places)")
    #expect(report.before.middle < 0.2 && report.after.middle < 0.2, "apart by \(report.before), then \(report.after)")
    for f in frames { #expect((f.warp?.largest ?? 0) < 0.3, "\(f.name) warped by \(f.warp?.largest ?? 0)") }
}

@Test func aWarpFollowsItsPlacesAndLeavesTheRestOfTheFrameAlone() throws {
    // Places down the middle of a frame, each asking for six pixels to the right: the grid goes with them there, by
    // most of it at once (the seams are measured again for the rest), and stays near nothing at the sides.
    let (w, h) = (800.0, 600.0)
    func pull(_ y: Double, _ dx: Double, _ dy: Double = 0) -> Meet.Pull {
        Meet.Pull(x: 400, y: y, dx: dx, dy: dy, axis: (1, 0), along: 1, across: 1)
    }
    let line = stride(from: 60.0, through: 540, by: 30).map { pull($0, 6) }
    let options = Meet.Options()
    let n = options.nodes
    let grid = try #require(Meet.grid(line, side: n, width: w, height: h, options: options))
    let warp = Warp(width: w, height: h, dx: grid.0.map { Float($0) }, dy: grid.1.map { Float($0) })
    #expect(warp.side == n)
    let middle = warp.at(400, 300)
    #expect(middle.0 > 4.5 && middle.0 < 6.05 && abs(middle.1) < 0.05, "\(middle) at the places")
    for x in [10.0, 790] {
        let side = warp.at(x, 300)
        #expect(abs(side.0) < 0.2 * middle.0 && abs(side.1) < 0.05, "\(side) at the frame's side")
    }
    // One place among them that asks for something else altogether (a thing that moved) is barely heard.
    let odd = try #require(Meet.grid(line + [pull(300, -30, 25)], side: n, width: w, height: h, options: options))
    let with = Warp(width: w, height: h, dx: odd.0.map { Float($0) }, dy: odd.1.map { Float($0) }).at(400, 300)
    #expect(abs(with.0 - middle.0) < 0.5 && abs(with.1 - middle.1) < 0.5, "\(with) with the odd place, \(middle) without")
    // Too few places say nothing.
    #expect(Meet.grid(Array(line.prefix(5)), side: n, width: w, height: h, options: options) == nil)
}

@Test func aWarpsGridIsAsFineAsItsPointsSay() {
    #expect(Warp.side(of: 64) == 8 && Warp.side(of: 841) == 29 && Warp.side(of: 4) == 2)
    #expect(Warp.side(of: 63) == nil && Warp.side(of: 1) == nil && Warp.side(of: 0) == nil)
    // The adjustment's 8 × 8 points read on 29 × 29 are the same warp everywhere: 28 is four times 7.
    var dx = [Float](repeating: 0, count: 64), dy = dx
    for i in 0..<64 { dx[i] = Float(i % 8) * 0.4 - 1; dy[i] = Float((i / 8) * (i % 3)) * -0.3 + 0.5 }
    let coarse = Warp(width: 320, height: 240, dx: dx, dy: dy)
    var (fx, fy) = ([Float](repeating: 0, count: 841), [Float](repeating: 0, count: 841))
    for row in 0..<29 {
        for column in 0..<29 {
            let d = coarse.at(Double(column) / 28 * 320 - 0.5, Double(row) / 28 * 240 - 0.5)
            (fx[row * 29 + column], fy[row * 29 + column]) = (Float(d.0), Float(d.1))
        }
    }
    let fine = Warp(width: 320, height: 240, dx: fx, dy: fy)
    #expect(fine.side == 29 && coarse.side == 8)
    for (x, y) in [(0.0, 0.0), (17.3, 201.9), (160, 120), (319, 239), (250.5, 33.25)] {
        let (a, b) = (coarse.at(x, y), fine.at(x, y))
        #expect(abs(a.0 - b.0) < 1e-5 && abs(a.1 - b.1) < 1e-5, "(\(x), \(y)): \(a) and \(b)")
    }
}
