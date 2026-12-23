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

/// A frame's picture of a world given as a brightness for every direction: its value at each pixel's middle, no
/// mosaic between (the brightness must change over no less than a few pixels). `said`: where the frame says it looks.
private func drawn(_ name: String, rotation: Rotation, said: Rotation? = nil, camera k: Intrinsics, width: Int, height: Int,
                   world: @Sendable ((Double, Double, Double)) -> Double) -> Frame {
    let blank = Frame(name: name, lens: "test", picture: Picture(width: 64, height: 64, rgb: [UInt16](repeating: 0, count: 64 * 64 * 3)),
                      rotation: rotation, camera: k)
    var rgb = [UInt16](repeating: 0, count: width * height * 3)
    rgb.withUnsafeMutableBufferPointer { o in
        Parallel.each(height) { y in
            for x in 0..<width {
                let v = Picture.code(Float(world(blank.direction(Double(x), Double(y)))))
                for c in 0..<3 { o[(y * width + x) * 3 + c] = v }
            }
        }
    }
    return Frame(name: name, lens: "test", picture: Picture(width: width, height: height, rgb: rgb), rotation: said ?? rotation, camera: k)
}

@Test func anEdgeSaysWhereItIsAcrossItselfAndNothingOfWhereAlong() {
    // A wall of two tones that meet along one level line, and nothing else to see: the second frame said to look
    // 1.7 px from where it does across the line, and 2.2 px along it.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let wall: @Sendable ((Double, Double, Double)) -> Double = { d in
        let pitch = asin(d.2 / (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot())
        return 0.3 + 0.2 * tanh((pitch - 0.03) / 0.006)
    }
    let truth = [Rotation.camera(yaw: 0.1, pitch: 0.02), .camera(yaw: 0.1 - 20 * deg, pitch: 0.01)]
    let said = [truth[0], Rotation.turn((0.006, 0.008, 0)) * truth[1]]
    var frames = (0..<2).map { drawn("\($0)", rotation: truth[$0], said: said[$0], camera: k, width: 320, height: 240, world: wall) }
    let matches = Matches.pair(frames[0], frames[1], ia: 0, ib: 1, corners: Matches.corners(frames[0]))
    #expect(matches.count >= 8, "\(matches.count) places of the line matched")
    #expect(matches.allSatisfy { $0.sure.across == 0 && !$0.fine }, "a place on a line is said to be known along it")
    #expect(matches.allSatisfy { abs($0.axis.y) > 0.95 }, "a level line's place is known some other way than up and down")
    var real = frames
    real[1].rotation = truth[1]
    let across = matches.compactMap { m -> Double? in
        guard let q = real[1].project(real[0].direction(m.pa.x, m.pa.y)) else { return nil }
        return abs((q.0 - m.pb.x) * m.axis.x + (q.1 - m.pb.y) * m.axis.y)
    }.sorted()
    #expect(across[across.count / 2] < 0.25, "the median place is \(across[across.count / 2]) px off across the line")
    // The frames adjusted on these: the line meets itself, and the frame has moved along it no farther than the
    // motion's word allows (nothing in the pictures says where along it is).
    var options = Adjust.Options()
    options.lens = false
    options.warp = false
    let report = Adjust.run(&frames, root: 0, said: said, options: options)
    print(report.notes)
    #expect(report.used >= 8, "\(report.used) matches used")
    var up: [Double] = [], along: [Double] = []
    for x in stride(from: 170.0, to: 310, by: 20) {
        // A point of the line in the first frame: where it is in the second, and where the frames now say.
        let y = 120.0
        guard let q = real[1].project(real[0].direction(x, y)), let p = frames[1].project(frames[0].direction(x, y)) else { continue }
        up.append(abs(p.1 - q.1)); along.append(abs(p.0 - q.0))
    }
    #expect(!up.isEmpty && up.max()! < 0.3, "the line is \(up.max() ?? -1) px from itself")
    #expect(along.max()! < 3.5, "the frame was moved \(along.max() ?? -1) px along the line, which nothing says")
}

/// A brightness for every direction with things of every size in it, the same nowhere twice: soft spots on lattices
/// of many steps, from a fifth of a radian down to `finest` radians, each spot its own brightness.
private func rough(finest: Double) -> @Sendable ((Double, Double, Double)) -> Double {
    var steps: [(step: Double, weight: Double, seed: Int)] = []
    var step = 0.2
    while step >= finest {
        steps.append((step, pow(step / 0.2, 0.3), steps.count * 7919))
        step /= 1.7
    }
    let total = steps.reduce(0) { $0 + $1.weight }
    return { [steps] d in
        let yaw = atan2(d.1, d.0), pitch = asin(d.2 / (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot())
        var v = 0.0
        for s in steps {
            // The lattice's four points around, each one's brightness, smoothly between them.
            let (u, w) = (yaw / s.step, pitch / s.step)
            let (i, j) = (u.rounded(.down), w.rounded(.down))
            let (fu, fw) = (u - i, w - j)
            let (su, sw) = (fu * fu * (3 - 2 * fu), fw * fw * (3 - 2 * fw))
            func spot(_ a: Int, _ b: Int) -> Double { TestWorld.hash(Int(i) + a + s.seed, Int(j) + b - s.seed) }
            let top = spot(0, 0) + (spot(1, 0) - spot(0, 0)) * su
            let bottom = spot(0, 1) + (spot(1, 1) - spot(0, 1)) * su
            v += s.weight * (top + (bottom - top) * sw - 0.5)
        }
        return 0.35 + 0.5 * v / total
    }
}

@Test func aFrameFarFromWhereItWasSaidToLookIsMatchedAllTheSame() {
    // Two frames of 1280 × 960, the second said to look 40 px from where it does: farther than the places are looked
    // for at first (16 px here), within what the far look reaches (64 px).
    let k = Intrinsics(fieldOfView: 60, width: 1280, height: 960)
    let world = rough(finest: 6 / k.focal)
    let truth = [Rotation.camera(yaw: 0, pitch: 0), .camera(yaw: -15 * deg, pitch: 0.01, roll: 1 * deg)]
    let said = [truth[0], Rotation.turn((0.02, -0.03, 0)) * truth[1]]
    let frames = (0..<2).map { drawn("\($0)", rotation: truth[$0], said: said[$0], camera: k, width: 1280, height: 960, world: world) }
    var real = frames
    real[1].rotation = truth[1]
    let places = Matches.corners(frames[0])
    // The same frames said to be where they are, for how many places there are to find.
    let near = Matches.pair(real[0], real[1], ia: 0, ib: 1, corners: places)
    let matches = Matches.pair(frames[0], frames[1], ia: 0, ib: 1, corners: places)
    #expect(near.count >= 60, "\(near.count) matches between the frames where they are")
    #expect(matches.count >= near.count * 7 / 10, "\(matches.count) matches from 40 px off, \(near.count) from where the frames are")
    let errors = matches.compactMap { m -> Double? in
        guard let q = real[1].project(real[0].direction(m.pa.x, m.pa.y)) else { return nil }
        return ((q.0 - m.pb.x) * (q.0 - m.pb.x) + (q.1 - m.pb.y) * (q.1 - m.pb.y)).squareRoot()
    }.sorted()
    print("far look: \(matches.count) matches (\(near.count) near), \(errors.filter { $0 > 3 }.count) more than 3 px off, median \(errors.isEmpty ? -1 : errors[errors.count / 2])")
    #expect(!errors.isEmpty && errors[errors.count / 2] < 0.3, "the median match is \(errors.isEmpty ? -1 : errors[errors.count / 2]) px off")
    #expect(!errors.isEmpty && errors[errors.count * 9 / 10] < 1.5, "a tenth of the matches are more than \(errors.isEmpty ? -1 : errors[errors.count * 9 / 10]) px off")
}

@Test func aWarpFollowsAnEdgeAcrossItAndStaysWhereItIsAlongIt() {
    // Places all over a frame, each on an upright edge: wanted 1.5 px across the edge, and 5 px along it by a guess
    // that counts for nothing.
    var pulls: [Adjust.Pull] = []
    for y in stride(from: 20.0, to: 240, by: 40) {
        for x in stride(from: 20.0, to: 320, by: 40) {
            pulls.append(Adjust.Pull(x: x, y: y, dx: 1.5, dy: 5, axis: (1, 0), along: 1, across: 0))
        }
    }
    guard let warp = Adjust.warp(pulls, width: 320, height: 240, cap: 8) else { Issue.record("no warp from \(pulls.count) edges"); return }
    for (x, y) in [(60.0, 60.0), (160, 120), (260, 180)] {
        let w = warp.at(x, y)
        #expect(abs(w.0 - 1.5) < 0.2 && abs(w.1) < 0.1, "at (\(x), \(y)) the warp is \(w)")
    }
    // The same places known both ways are followed both ways.
    for i in pulls.indices { pulls[i].across = 1 }
    guard let both = Adjust.warp(pulls, width: 320, height: 240, cap: 8) else { Issue.record("no warp from \(pulls.count) corners"); return }
    let w = both.at(160, 120)
    #expect(abs(w.0 - 1.5) < 0.2 && abs(w.1 - 5) < 0.4, "the warp is \(w) at the middle")
}

/// Six frames in two rows of a flat wall 2 m ahead (or, `far`, 200 m), the camera 15 cm farther along the wall for
/// each column and 10 cm lower for the second row; the frames as they were adjusted, and the report. The motion is
/// right. (Aligned over `Align`'s own five degrees: these small frames have no pictures small enough for the matches
/// to look far on, as a phone's have, and a frame's things are 20 px from where a turn alone puts them.)
private func wallFrames(far: Bool, stand: Bool) -> (frames: [Frame], truth: [Rotation], places: [(Double, Double, Double)], report: Adjust.Report) {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let distance = far ? 200.0 : 2.0
    let depth: @Sendable ((Double, Double, Double)) -> Double = { d in
        let n = max(1e-12, (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot())
        return distance / max(0.2, d.0 / n)
    }
    var truth: [Rotation] = [], places: [(Double, Double, Double)] = []
    for (row, pitch) in [8.0, -12.0].enumerated() {
        for column in 0..<3 {
            truth.append(.camera(yaw: Double(column - 1) * -22 * deg, pitch: pitch * deg))
            places.append((0, Double(column - 1) * -0.15, Double(row) * -0.10))
        }
    }
    var frames = truth.indices.map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240, position: places[i], depth: depth)
        return Frame(name: "\(i)", lens: "main", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: truth[i], camera: k)
    }
    let aligned = Align.refine(&frames, root: 1)
    var options = Adjust.Options()
    options.warp = false
    options.stand = stand
    let report = Adjust.run(&frames, root: aligned.root, said: truth, options: options)
    print(report.notes)
    return (frames, truth, places, report)
}

/// How far the adjusted frames put the wall's points from where they are in each other frame, pixels, sorted.
private func wallErrors(_ frames: [Frame], _ truth: [Rotation], _ places: [(Double, Double, Double)], distance: Double) -> [Double] {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    var out: [Double] = []
    for i in frames.indices {
        for j in frames.indices where j != i {
            for y in stride(from: 20.0, to: 240, by: 40) {
                for x in stride(from: 20.0, to: 320, by: 40) {
                    // The wall's point the pixel of frame i shows, and the pixel of frame j that shows it.
                    let ray = truth[i].transposed.apply(((x + 0.5 - k.cx) / k.focal, (y + 0.5 - k.cy) / k.focal, 1))
                    guard ray.0 > 0.05 else { continue }
                    let t = (distance - places[i].0) / ray.0
                    let point = (places[i].0 + t * ray.0, places[i].1 + t * ray.1, places[i].2 + t * ray.2)
                    let seen = truth[j].apply((point.0 - places[j].0, point.1 - places[j].1, point.2 - places[j].2))
                    guard seen.2 > 0 else { continue }
                    let q = (k.focal * seen.0 / seen.2 + k.cx - 0.5, k.focal * seen.1 / seen.2 + k.cy - 0.5)
                    guard q.0 > 10, q.1 > 10, q.0 < 309, q.1 < 229, let p = frames[j].project(frames[i].direction(x, y)) else { continue }
                    out.append(((p.0 - q.0) * (p.0 - q.0) + (p.1 - q.1) * (p.1 - q.1)).squareRoot())
                }
            }
        }
    }
    return out.sorted()
}

@Test func aCameraThatMovedBeforeANearWallIsPlacedByWhereItStood() {
    // A turn alone cannot say what a camera that moved along a near wall saw; where it stood before one surface can.
    let turned = wallFrames(far: false, stand: false)
    let stood = wallFrames(far: false, stand: true)
    #expect(turned.report.surface == nil)
    guard let surface = stood.report.surface, let tried = stood.report.tried else {
        Issue.record("where the camera stood was not found: \(stood.report.notes)")
        return
    }
    #expect(tried.move < tried.turn * 0.7)
    // A flat wall has next to nothing of a sphere's share.
    #expect(abs(surface.round) < 0.35, "the wall's surface is \(surface)")
    #expect(stood.frames.allSatisfy { $0.stand != nil })
    let (before, after) = (wallErrors(turned.frames, turned.truth, turned.places, distance: 2), wallErrors(stood.frames, stood.truth, stood.places, distance: 2))
    #expect(before.count > 200 && after.count > 200)
    #expect(before[before.count / 2] > 0.5, "a turn alone left only \(before[before.count / 2]) px: the test shows nothing")
    #expect(after[after.count / 2] < 0.3, "the median place is \(after[after.count / 2]) px off with where the camera stood")
    #expect(after[after.count * 9 / 10] < before[before.count * 9 / 10] * 0.5,
            "a tenth of the places more than \(after[after.count * 9 / 10]) px off, \(before[before.count * 9 / 10]) with a turn alone")
}

@Test func aCameraBeforeAFarWallIsPlacedByItsTurnAlone() {
    // The same moves before a wall a hundred times as far: nothing a turn does not say, and no surface is looked for.
    let far = wallFrames(far: true, stand: true)
    #expect(far.report.surface == nil && far.report.tried == nil, "\(far.report.notes)")
    #expect(far.frames.allSatisfy { $0.stand == nil })
    let errors = wallErrors(far.frames, far.truth, far.places, distance: 200)
    #expect(errors.count > 200 && errors[errors.count / 2] < 0.3, "the median place is \(errors[errors.count / 2]) px off")
}
