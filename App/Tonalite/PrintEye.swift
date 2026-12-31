// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the print's camera knows of where it is, moment by moment (docs/PRINT.md, "The dots follow", "The plane"): each frame
// the camera gives, made small and followed over the first photo (Stitch's PrintFollower), with a finding on that photo
// going on beside it to put the following right; and how the phone leans over the paper, from its motion (Still's
// PrintLevel). The screen asks `place` and `lean` at each refresh. No web counterpart.

import Capture
import CoreVideo
import Foundation
import Still
import Stitch

final class PrintEye: @unchecked Sendable {
    /// Over the paper, or square to it: past this many degrees the screen's words say so, and no more under the second.
    private static let leaning = (from: 8.0, until: 5.0)

    private let motion = MotionLog()
    private let box = MotionBox()
    private let lock = NSLock()
    // Under `lock`.
    private var follower: PrintFollower?
    private var level = PrintLevel()
    private var busy = false
    private var open = true
    private var known = false
    private var leans = false
    private var counted = (frames: 0, past: 0, finds: 0, missed: 0, followed: 0.0, found: 0.0)
    private let follows = DispatchQueue(label: "print.follow", qos: .userInteractive)
    private let finds = DispatchQueue(label: "print.find", qos: .userInitiated)
    /// Told on any thread when either changes: whether it is known where the camera is, and whether the phone leans.
    private let told: @Sendable (_ known: Bool, _ leans: Bool) -> Void

    init(told: @escaping @Sendable (Bool, Bool) -> Void) {
        self.told = told
        guard motion.available else { return }
        motion.watch { [weak self] time, quaternion, gravity, rate in
            guard let self else { return }
            _ = box.add(time: time, quaternion: quaternion, gravity: gravity, rate: rate)
            guard let now = lean?.degrees else { return }
            let change = lock.withLock { () -> (Bool, Bool)? in
                let does = leans ? now > Self.leaning.until : now > Self.leaning.from
                guard does != leans, open else { return nil }
                leans = does
                return (known, does)
            }
            if let change { told(change.0, change.1) }
        }
        motion.start()
    }

    /// Where the newest frame is on the first photo.
    var place: PrintGuide.Found? { lock.withLock { follower }?.now }

    /// How the phone leans over the paper now; nil where its motion is not known.
    var lean: PrintLevel.Lean? {
        guard let r = box.last?.rotation else { return nil }
        return lock.withLock { level }.lean(r)
    }

    /// The first photo is taken, at `time`: what is found from now on is found on it. `focal`: the lens's, in parts of the picture's width.
    func took(_ guide: PrintGuide, focal: Double, at time: Double) {
        let r = box.rotation(at: time) ?? box.last?.rotation
        lock.withLock {
            follower = PrintFollower(guide: guide, focal: focal)
            if let r { level.took(r) }
        }
        find()
    }

    /// A frame of the camera's, on the frames' queue: made small there, followed on a queue of its own. One that comes while
    /// the last is still followed is let go: the next is further on, and as good.
    func saw(_ pb: CVPixelBuffer) {
        guard let follower = lock.withLock({ () -> PrintFollower? in
            guard open, let follower else { return nil }
            counted.frames += 1
            if busy { counted.past += 1; return nil }
            busy = true
            return follower
        }) else { return }
        guard let g = StillGlimpse.read(pb) else { return lock.withLock { busy = false } }
        follows.async { [self] in
            let began = CFAbsoluteTimeGetCurrent()
            follower.saw(g)
            let took = CFAbsoluteTimeGetCurrent() - began, has = follower.now != nil
            let change = lock.withLock { () -> (Bool, Bool)? in
                busy = false
                counted.followed += took
                guard has != known, open else { return nil }
                known = has
                return (has, leans)
            }
            if let change { told(change.0, change.1) }
        }
    }

    /// One finding after another, for as long as the camera is open, a moment between two: the phone stays cooler for it.
    private func find() {
        finds.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, let follower = lock.withLock({ open ? self.follower : nil }) else { return }
            let began = CFAbsoluteTimeGetCurrent(), did = follower.search(), took = CFAbsoluteTimeGetCurrent() - began
            // Under a hundredth: there was no frame to look for.
            if took > 0.01 {
                lock.withLock {
                    counted.finds += 1
                    counted.found += took
                    if !did { counted.missed += 1 }
                }
            }
            find()
        }
    }

    /// The camera closes: nothing is followed any more, the motion let go. What it did, for the diary.
    func close() -> String? {
        let c = lock.withLock { () -> (frames: Int, past: Int, finds: Int, missed: Int, followed: Double, found: Double)? in
            guard open else { return nil }
            open = false
            return counted
        }
        guard let c else { return nil }
        motion.watch(nil)
        motion.stop()
        guard c.frames > 0 else { return nil }
        return String(format: "followed %d frames, %d let go, %.1f ms each; %d findings, %d without the print, %.0f ms each", c.frames - c.past, c.past,
                      c.followed / Double(max(c.frames - c.past, 1)) * 1000, c.finds, c.missed, c.found / Double(max(c.finds, 1)) * 1000)
    }
}
