// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

/// How far frame `i` is from where it truly looked, against frame `root`, degrees.
private func off(_ frames: [Frame], _ truth: [Rotation], _ i: Int, root: Int) -> Double {
    (frames[i].rotation * frames[root].rotation.transposed * (truth[i] * truth[root].transposed).transposed).angle / deg
}

@Test func aLensDrawsAndUndrawsTheSamePointAndStopsWhereItWouldFold() {
    let lens = Distortion(k1: -0.12, k2: 0.02)
    for (x, y) in [(0.0, 0.0), (0.3, -0.2), (-0.55, 0.4), (0.7, 0.5)] {
        guard let d = lens.distort(x, y) else { Issue.record("(\(x), \(y)) not drawn"); continue }
        let back = lens.undistort(d.0, d.1)
        #expect(abs(back.0 - x) < 1e-9 && abs(back.1 - y) < 1e-9, "(\(x), \(y)) came back \(back)")
    }
    // A barrel's drawn distance grows up to 1 / sqrt(−3 k1) and no farther: beyond, nothing.
    let barrel = Distortion(k1: -0.3, k2: 0)
    #expect(barrel.distort(1.0, 0) != nil)
    #expect(barrel.distort(1.2, 0) == nil)
    #expect(Distortion.none.isNone && !lens.isNone)
}

@Test func aFramesWarpIsUndoneByItsDirection() {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let picture = Picture(width: 320, height: 240, rgb: [UInt16](repeating: 100, count: 320 * 240 * 3))
    var f = Frame(name: "a", lens: "test", picture: picture, rotation: .camera(yaw: 0.3, pitch: 0.1, roll: 0.05), camera: k)
    f.distortion = Distortion(k1: -0.08, k2: 0.01)
    var dx = [Float](repeating: 0, count: 64), dy = dx
    for i in 0..<64 { dx[i] = Float(i % 8) * 0.4 - 1; dy[i] = Float(i / 8) * -0.3 + 0.5 }
    f.warp = Warp(width: 320, height: 240, dx: dx, dy: dy)
    for (x, y) in [(10.0, 10.0), (160, 120), (300, 20), (33.3, 222.2)] {
        guard let p = f.project(f.direction(x, y)) else { Issue.record("(\(x), \(y)) is seen nowhere"); continue }
        #expect(abs(p.0 - x) < 0.01 && abs(p.1 - y) < 0.01, "(\(x), \(y)) came back \(p)")
    }
    // The frame read smaller keeps the same directions.
    let small = f.reduced(by: 2, mapped: false)
    let (a, b) = (f.direction(100.5, 60.5), small.direction(50, 30))
    #expect(abs(a.0 - b.0) < 1e-3 && abs(a.1 - b.1) < 1e-3 && abs(a.2 - b.2) < 1e-3)
}

@Test func thingsAreMatchedBetweenTwoFramesToAFractionOfAPixel() {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 0.2, pitch: 0.05), .camera(yaw: 0.2 - 22 * deg, pitch: 0.02, roll: 2 * deg)]
    // The second frame said to look a few pixels from where it does.
    let said = [truth[0], Rotation.turn((0.004, -0.006, 0.002)) * truth[1]]
    let frames = (0..<2).map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240)
        return Frame(name: "\(i)", lens: "test", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: said[i], camera: k)
    }
    let matches = Matches.pair(frames[0], frames[1], ia: 0, ib: 1, corners: Matches.corners(frames[0]))
    #expect(matches.count >= 25, "\(matches.count) matches")
    // Where each truly is in the second frame.
    var real = frames
    real[1].rotation = truth[1]
    let errors = matches.compactMap { m -> Double? in
        guard let q = real[1].project(real[0].direction(m.pa.x, m.pa.y)) else { return nil }
        return ((q.0 - m.pb.x) * (q.0 - m.pb.x) + (q.1 - m.pb.y) * (q.1 - m.pb.y)).squareRoot()
    }.sorted()
    #expect(errors[errors.count / 2] < 0.25, "the median match is \(errors[errors.count / 2]) px off")
    #expect(errors[errors.count * 9 / 10] < 0.8, "a tenth of the matches are more than \(errors[errors.count * 9 / 10]) px off")
}

@Test func theFramesTheirLensAndItsFocalLengthAreFoundTogether() {
    // Six frames in two rows through a lens that bends (a barrel of 6 % at the corner) and is 1.5 % longer than its
    // frames say; the motion off by up to a degree.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let real = Intrinsics(focal: k.focal * 1.015, cx: k.cx, cy: k.cy)
    let lens = Distortion(k1: -0.15, k2: 0.03)
    var truth: [Rotation] = [], said: [Rotation] = []
    for (row, pitch) in [8.0, -14.0].enumerated() {
        for column in 0..<3 {
            truth.append(.camera(yaw: Double(column - 1) * -24 * deg, pitch: pitch * deg, roll: Double(row) * deg))
            let n = Double(truth.count)
            said.append(Rotation.turn((0.006 * sin(n * 2.1), 0.007 * cos(n * 1.3), 0.004 * sin(n * 0.7))) * truth[truth.count - 1])
        }
    }
    var frames = truth.indices.map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: real, width: 320, height: 240,
                                lens: { lens.undistort($0.0, $0.1) })
        return Frame(name: "\(i)", lens: "main", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: said[i], camera: k)
    }
    let aligned = Align.refine(&frames, root: 1)
    let report = Adjust.run(&frames, root: aligned.root, said: said)
    print(report.notes)
    #expect(report.used >= 150, "\(report.used) matches used")
    #expect(report.after < 0.3, "\(report.after) px left")
    guard let found = report.lenses["main"] else { Issue.record("the lens was not fitted"); return }
    // The focal length and the turns between the frames trade off (frames a little farther apart through a lens a
    // little longer show nearly the same), so each is found to a few parts in a thousand: what the merge needs is
    // where one frame's things are in the next, and that is found to a fraction of a pixel.
    #expect(abs(found.focal - 1.015) < 0.008, "focal × \(found.focal)")
    #expect(abs(found.k1 - lens.k1) < 0.02, "k1 \(found.k1)")
    var exact = frames
    for i in exact.indices {
        exact[i].rotation = truth[i]
        exact[i].camera = real
        exact[i].distortion = lens
        exact[i].warp = nil
    }
    var apart: [Double] = []
    for (i, j) in [(0, 1), (1, 2), (3, 4), (4, 5), (0, 3), (1, 4), (2, 5)] {
        for y in stride(from: 12.0, to: 240, by: 24) {
            for x in stride(from: 12.0, to: 320, by: 24) {
                guard let q = exact[j].project(exact[i].direction(x, y)), q.0 > 0, q.1 > 0, q.0 < 319, q.1 < 239,
                      let p = frames[j].project(frames[i].direction(x, y)) else { continue }
                apart.append(((p.0 - q.0) * (p.0 - q.0) + (p.1 - q.1) * (p.1 - q.1)).squareRoot())
            }
        }
    }
    apart.sort()
    #expect(apart.count > 300)
    #expect(apart[apart.count / 2] < 0.15, "the median place is \(apart[apart.count / 2]) px off")
    #expect(apart[apart.count - 1] < 0.6, "a place is \(apart[apart.count - 1]) px off")
    for i in frames.indices where i != aligned.root {
        #expect(off(frames, truth, i, root: aligned.root) < 0.2, "frame \(i) off by \(off(frames, truth, i, root: aligned.root))°")
    }
}

@Test func aFrameWithNothingInItStaysWhereTheMotionPutItAgainstItsNeighbours() {
    // Three frames, the middle one black (a wall in the dark); the motion's start is 0.8° off for all of them (a
    // compass that drifted), and right between one frame and the next. The first frame is the root.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 0, pitch: 0.2), .camera(yaw: -50 * deg, pitch: 0.2), .camera(yaw: -25 * deg, pitch: 0.2)]
    let drift = Rotation.turn((0, 0, 0.8 * deg))
    // The frames in the order taken: 0, the black one, 2; the black one sees neither texture nor its neighbours.
    let order = [0, 2, 1]
    let said = order.map { truth[$0] * drift }
    var frames = order.enumerated().map { n, i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240, exposure: n == 1 ? 0 : 0.8)
        return Frame(name: "\(n)", lens: "main", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: said[n], camera: k)
    }
    // The last frame said to look half a degree from where it does against the others: the pictures cannot say (it
    // and the first do not overlap enough), the motion between the frames does.
    frames[2].rotation = Rotation.turn((0, 0.5 * deg, 0)) * frames[2].rotation
    let report = Adjust.run(&frames, root: 0, said: said, options: {
        var o = Adjust.Options()
        o.lens = false
        return o
    }())
    print(report.notes)
    let between = (frames[1].rotation * frames[0].rotation.transposed * (said[1] * said[0].transposed).transposed).angle / deg
    #expect(between < 0.05, "the black frame moved \(between)° against the first")
    let last = (frames[2].rotation * frames[1].rotation.transposed * (said[2] * said[1].transposed).transposed).angle / deg
    #expect(last < 0.2, "the last frame is \(last)° from where the motion put it against the black one")
}

@Test func whatACameraThatMovedLeavesIsTakenUpByTheWarps() {
    // A phone turned about a point 25 cm behind its lens (at arm's length), in a room whose floor is near and whose walls
    // are far: the floor sits elsewhere against the walls from one frame to the next, which no rotation says.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 12 * deg, pitch: -12 * deg), .camera(yaw: -12 * deg, pitch: -12 * deg)]
    func depth(_ d: (Double, Double, Double)) -> Double {
        let n = max(1e-12, (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot())
        let pitch = asin(max(-1, min(1, d.2 / n)))
        // Far walls above; from 10° under the horizon down, the floor comes near.
        let near = max(0, min(1, (-pitch - 0.1) / 0.35))
        return 30 * (1 - near) + 1.2 * near
    }
    var frames = truth.indices.map { i in
        let ahead = truth[i].forward
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240,
                                position: (0.25 * ahead.0, 0.25 * ahead.1, 0.25 * ahead.2), depth: depth)
        return Frame(name: "\(i)", lens: "main", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: truth[i], camera: k)
    }
    var plain = Adjust.Options()
    plain.warp = false
    var unwarped = frames
    let before = Adjust.run(&unwarped, root: 0, options: plain)
    let report = Adjust.run(&frames, root: 0)
    print(before.notes)
    print(report.notes)
    #expect(before.after > 0.4, "the camera's move left only \(before.after) px: the test shows nothing")
    #expect(report.warped.max() ?? 0 > 0.5)
    #expect(report.remaining < before.after * 0.5, "\(report.remaining) px left of \(before.after)")
}
