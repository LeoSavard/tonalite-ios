// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// `SessionRestart` brings a camera back, or says plainly that it did not: a stand-in camera on a made-up clock that
// comes back at once, late, only at the second start, never, or runs without giving frames.

import Testing
@testable import Still

/// A camera on a made-up clock: start number `k` (from 1) runs after `runsAfter[k]` seconds and gives frames from
/// `framesAfter[k]` seconds on (nil: never).
private final class StandIn {
    var now = 0.0
    var starts = 0, stops = 0
    var runsAfter: [Int: Double] = [:]
    var framesAfter: [Int: Double] = [:]
    private var startedAt: Double?

    var running: Bool {
        guard let s = startedAt, let r = runsAfter[starts] else { return false }
        return now - s >= r
    }
    var frames: Int {
        guard running, let s = startedAt, let f = framesAfter[starts], now - s >= f else { return 0 }
        return 1 + Int((now - s - f) * 30)
    }

    var hooks: SessionRestart.Hooks {
        .init(start: { self.starts += 1; self.startedAt = self.now },
              stop: { self.stops += 1; self.startedAt = nil },
              isRunning: { self.running }, frames: { self.frames },
              clock: { self.now }, sleep: { self.now += $0 })
    }
}

@Test func aCameraThatComesBackAtOnceIsStartedOnce() {
    let cam = StandIn()
    cam.runsAfter = [1: 0.1]
    cam.framesAfter = [1: 0.15]
    let out = SessionRestart.run(cam.hooks)
    #expect(out.back && out.tries == 1 && cam.starts == 1 && cam.stops == 0)
    #expect(out.seconds < 0.25)
    #expect(out.note.hasPrefix("the cameras back in "))
}

@Test func aCameraWithNoFrameIsStoppedAndStartedAgain() {
    let cam = StandIn()
    cam.runsAfter = [1: 0.1, 2: 0.1]
    cam.framesAfter = [2: 0.2]  // the first start runs but gives nothing
    let out = SessionRestart.run(cam.hooks, wait: 1.5, pause: 0.3)
    #expect(out.back && out.tries == 2 && cam.starts == 2 && cam.stops == 1)
    #expect(out.seconds > 1.5 + 0.3 && out.seconds < 1.5 + 0.3 + 0.4)
    #expect(out.note.contains("start 1: running, but no frame in 1.5 s") && out.note.contains("at start 2"))
}

@Test func aCameraThatNeverComesBackIsSaidPlainly() {
    let cam = StandIn()
    let out = SessionRestart.run(cam.hooks, wait: 1.5, pause: 0.3, tries: 2)
    #expect(!out.back && out.tries == 2 && cam.starts == 2)
    #expect(out.note == "the cameras did not come back: start 1: not running in 1.5 s; start 2: not running in 1.5 s")
    // Bounded: two waits and one pause, give or take a poll.
    #expect(out.seconds < 1.5 * 2 + 0.3 + 0.1)
}

@Test func aFrameBeforeTheStartDoesNotCountAsBack() {
    // The count only went up before: what matters is a frame after this start.
    let cam = StandIn()
    cam.runsAfter = [1: 0, 2: 0]
    cam.framesAfter = [1: 0, 2: 0.05]
    var extra = 5
    var hooks = cam.hooks
    let frames = hooks.frames
    hooks.frames = { extra + frames() }
    hooks.start = { cam.starts += 1; extra = 5 }  // a start that does nothing: frames stay as they were
    let out = SessionRestart.run(hooks, wait: 0.5, pause: 0.1, tries: 1)
    #expect(!out.back)
}

@Test func aCameraIsStalledWhenItsNewestFrameIsOld() {
    #expect(SessionRestart.stalled(newest: nil, now: 10, stale: 1))
    #expect(SessionRestart.stalled(newest: 8.5, now: 10, stale: 1))
    #expect(!SessionRestart.stalled(newest: 9.5, now: 10, stale: 1))
}
