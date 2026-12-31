// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The print's dots following the camera (docs/PRINT.md, "The dots follow"): a camera moved by a hand over a made-up print,
// thirty frames a second, a finding every quarter of a second and as late: where the follower has the camera in every frame
// against where it is, how evenly it moves there, and what it does when the picture is another altogether.

import Foundation
import Testing
@testable import Still
@testable import Stitch

private func printed(_ x: Double, _ y: Double) -> (Double, Double, Double) {
    let l = (x * x * 0.36 + y * y * 0.36 + 1).squareRoot()
    return TestWorld.colour((x * 0.6 / l, y * 0.6 / l, 1 / l))
}

private let lens = Intrinsics(focal: 600, cx: 240, cy: 180)
private let flat = PrintSolve.Surface.flat((-2, -2), (2, 2))

private func over(_ x: Double, _ y: Double, distance: Double = 1, lean: (Double, Double, Double) = (0, 0, 0)) -> PrintSolve.Pose {
    PrintSolve.Pose(r: [1, 0, 0, 0, 1, 0, 0, 0, 1], t: (-x, -y, distance)).moved(lean, (0, 0, 0))
}

/// What the camera sees from `pose`, `k` times 480 pixels wide.
private func seen(_ pose: PrintSolve.Pose, times k: Int = 1, gain: Double = 1) -> Glimpse {
    let (w, h, d) = (480 * k, 360 * k, Double(k))
    var out = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            guard let m = flat.met(pose, (Double(x) + 0.5 - lens.cx * d) / (lens.focal * d), (Double(y) + 0.5 - lens.cy * d) / (lens.focal * d)) else { continue }
            let c = printed(m.0, m.1)
            out[y * w + x] = Float(min((c.0 + 2 * c.1 + c.2) / 4 * 0.5 * gain, 1)).squareRoot()
        }
    }
    return Glimpse(width: w, height: h, values: out)
}

/// Where the middle of what `pose` sees is on the first photo, taken from 2.2 away.
private func middle(_ pose: PrintSolve.Pose) -> (x: Double, y: Double) {
    let m = flat.met(pose, 0, 0)!
    return ((240 + 600 * m.0 / 2.2) / 480, (180 + 600 * m.1 / 2.2) / 360)
}

/// A hand's way over the print: across it, not evenly, trembling, a little nearer and further, leaning a little.
private func hand(_ n: Int) -> PrintSolve.Pose {
    let t = Double(n) / 30
    return over(-0.35 + 0.28 * t + 0.02 * sin(t * 5), -0.2 + 0.1 * sin(t * 1.7) + 0.004 * sin(t * 31), distance: 1 + 0.06 * sin(t * 1.3),
                lean: (0.03 * sin(t * 2.1), 0.04 * sin(t * 1.1), 0.05 * sin(t * 0.9)))
}

private let guide = PrintGuide(overview: PrintFollower.frame(seen(over(0, 0, distance: 2.2), times: 3), focal: 600.0 / 480))

@Test func theDotsFollowEveryFrameOfAHandOverThePrint() throws {
    let follower = PrintFollower(guide: guide, focal: 600.0 / 480)
    var off: [Double] = [], uneven: [Double] = [], before: (x: Double, y: Double, tx: Double, ty: Double)?
    var spent = 0.0, finds = 0
    for n in 0..<75 {
        let pose = hand(n), g = seen(pose, gain: 1 + 0.1 * sin(Double(n)))
        let t = Date()
        follower.saw(g)
        spent += Date().timeIntervalSince(t)
        // A finding every eighth frame.
        if n % 8 == 0 { #expect(follower.search()); finds += 1 }
        let at = try #require(follower.now, "nothing is known at frame \(n)"), true_ = middle(pose)
        off.append(((at.middle.x - true_.x) * (at.middle.x - true_.x) + (at.middle.y - true_.y) * (at.middle.y - true_.y)).squareRoot())
        if let b = before {
            // How far this step is from the step the camera made.
            let (dx, dy) = (at.middle.x - b.x - (true_.x - b.tx), at.middle.y - b.y - (true_.y - b.ty))
            uneven.append((dx * dx + dy * dy).squareRoot())
        }
        before = (at.middle.x, at.middle.y, true_.x, true_.y)
    }
    off.sort()
    uneven.sort()
    print(String(format: "followed 75 frames, %d findings: off by %.4f in the middle, %.4f at most (of the first photo's width); a step off by %.4f, %.4f at most; %.1f ms a frame",
                 finds, off[off.count / 2], off[off.count - 1], uneven[uneven.count / 2], uneven[uneven.count - 1], spent / 75 * 1000))
    #expect(off[off.count - 1] < 0.012)
    // On the screen, where a close-up's width is 1 / 2.2 of the first photo's, a hundredth of the width at most between two frames.
    #expect(uneven[uneven.count * 9 / 10] < 0.002 && uneven[uneven.count - 1] < 0.0045)
}

@Test func aFindingComesLateAndIsRightForNow() throws {
    let follower = PrintFollower(guide: guide, focal: 600.0 / 480)
    follower.saw(seen(hand(0)))
    #expect(follower.now == nil, "nothing is known before the first finding")
    // The finding for frame 0 ends when the camera is at frame 9: what it says is brought to there.
    let done = DispatchSemaphore(value: 0)
    let began = DispatchSemaphore(value: 0)
    DispatchQueue(label: "find").async { began.signal(); follower.search(); done.signal() }
    began.wait()
    var n = 0
    while done.wait(timeout: .now()) != .success { if n < 9 { n += 1; follower.saw(seen(hand(n))) } else { Thread.sleep(forTimeInterval: 0.005) } }
    follower.saw(seen(hand(n + 1)))
    let at = try #require(follower.now), t = middle(hand(n + 1))
    #expect(abs(at.middle.x - t.x) < 0.012 && abs(at.middle.y - t.y) < 0.012, "\(at.middle) is not \(t), \(n + 1) frames on")
}

@Test func anotherPictureAltogetherIsNotFollowed() throws {
    let follower = PrintFollower(guide: guide, focal: 600.0 / 480)
    follower.saw(seen(hand(0)))
    #expect(follower.search() && follower.now != nil)
    // Carried across in one frame: what was known is of no use.
    let far = over(0.5, 0.35, distance: 1.1)
    follower.saw(seen(far))
    #expect(follower.now == nil, "it is drawn where it is not")
    #expect(follower.search())
    let at = try #require(follower.now), t = middle(far)
    #expect(abs(at.middle.x - t.x) < 0.012 && abs(at.middle.y - t.y) < 0.012)
    // The lens covered.
    follower.saw(Glimpse(width: 480, height: 360, values: [Float](repeating: 0.05, count: 480 * 360)))
    #expect(follower.now == nil && !follower.search())
}
