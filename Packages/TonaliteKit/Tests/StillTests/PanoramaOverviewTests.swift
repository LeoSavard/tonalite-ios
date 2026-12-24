// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The overview of the frames taken (docs/PANORAMA.md, "Taking one"): each where it was taken, all of them fitted.

import Foundation
import Testing
@testable import Still

/// The main lens's frame, as the sensor reads it: 0.93 rad along its rows, 0.71 down.
private let camera = Intrinsics(focal: 3000, cx: 1512, cy: 1134)

private func overview(_ frames: [Rotation], within: (Double, Double) = (240, 56)) -> PanoramaOverview {
    PanoramaOverview(frames: frames, camera: camera, width: 3024, height: 2268, within: (within.0, within.1))
}

/// A phone held upright: the sensor's rows run down the picture.
private func upright(_ yaw: Double, _ pitch: Double = 0) -> Rotation { .camera(yaw: yaw, pitch: pitch, roll: .pi / 2) }

private func close(_ a: (x: Double, y: Double), _ b: (Double, Double), _ by: Double = 1e-6) -> Bool {
    abs(a.x - b.0) < by && abs(a.y - b.1) < by
}

@Test func oneFrameFillsTheOverview() {
    // Level, wider than it is high: its first row runs to the right, its first column down.
    let level = overview([.camera(yaw: 2, pitch: 0)], within: (240, 60))
    let shape = atan(1512.0 / 3000) / atan(1134.0 / 3000)
    #expect(abs(level.height - 60) < 1e-6 && abs(level.width - 60 * shape) < 1e-6)
    #expect(close(level.places[0].corner, (0, 0)) && close(level.places[0].along, (60 * shape, 0)) && close(level.places[0].down, (0, 60)))
    // Upright: its rows run down, from the top right corner.
    let tall = overview([upright(-1)], within: (240, 60))
    #expect(abs(tall.width - 60 / shape) < 1e-6 && close(tall.places[0].along, (0, 60)) && close(tall.places[0].down, (-60 / shape, 0)))
    #expect(close(tall.places[0].corner, (60 / shape, 0)))
    #expect(overview([]).places.isEmpty && overview([]).width == 0)
}

@Test func framesAreWhereTheyWereTaken() {
    // To the left, and above: to the left, and above; all of them inside, touching the sides that bind.
    let o = overview([upright(0), upright(0.5), upright(0.5, 0.6)])
    let (first, left, above) = (o.places[0].middle, o.places[1].middle, o.places[2].middle)
    #expect(left.x < first.x && abs(left.y - first.y) < 1e-6 && abs(above.x - left.x) < 1e-6 && above.y < left.y)
    #expect(abs(o.height - 56) < 1e-6 && o.width < 240)
    for p in o.places {
        #expect(p.middle.x - p.reach.x > -1e-6 && p.middle.x + p.reach.x < o.width + 1e-6)
        #expect(p.middle.y - p.reach.y > -1e-6 && p.middle.y + p.reach.y < o.height + 1e-6)
    }
    // A frame's own place is what is asked for where the camera looks.
    #expect(o.place(upright(0.5)) == o.places[1])
}

@Test func theOverviewIsCutWhereNothingWasTaken() {
    // Taken from one heading round to the right, three quarters of the way: in that order from left to right,
    // whatever the heading it began at and where the yaws turn over.
    for start in [0.0, 3.0, -2.5] {
        let o = overview((0..<10).map { upright(start - Double($0) * 0.5) })
        let x = o.places.map(\.middle.x)
        #expect(zip(x, x.dropFirst()).allSatisfy { $0 < $1 }, "\(x)")
        #expect(abs(o.width - 240) < 1e-6)
    }
    // All the way round: the first frame in the middle.
    let ring = overview((0..<12).map { upright(1 + Double($0) * .pi / 6) })
    #expect(abs(ring.places[0].middle.x - ring.width / 2) < ring.width / 12)
}

@Test func aFrameStraightUpIsNoWiderThanThree() {
    // Off the horizon a frame sees more of the way round, and is drawn as much wider: its row has no gaps.
    let high = overview([upright(0), upright(0, 1)])
    #expect(abs(high.places[1].reach.x / high.places[0].reach.x - 1 / cos(1)) < 1e-6)
    let pole = overview([upright(0), upright(0, .pi / 2)])
    #expect(pole.places[1].reach.x / pole.places[0].reach.x < 3.0001 && pole.width.isFinite && pole.height <= 56 + 1e-6)
}
