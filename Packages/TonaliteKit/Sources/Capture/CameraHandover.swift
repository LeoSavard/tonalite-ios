// SPDX-License-Identifier: Apache-2.0
//
// One camera at a time. The photo camera lets go of its session a moment after its screen has gone, on a queue of its
// own, and the video camera, opened from it, was already asking for the same lens: with the front camera the phone
// then held the video camera's start for nine seconds, each time (the owner's report, 2026-12-28: "simply failed to
// open"). The video camera waits here until the photo camera has let go, for a moment at most; and since 2026-12-31 the photo
// camera for the video camera too, whose session was still stopping when it was opened from there.

import Foundation

public enum CameraHandover {
    private static let state = NSCondition()
    nonisolated(unsafe) private static var held = 0

    /// Kept by a camera from before its session starts until it has stopped; letting go of it is the release.
    public final class Hold: @unchecked Sendable {
        public init() {
            state.lock()
            held += 1
            state.unlock()
        }

        deinit {
            state.lock()
            held -= 1
            state.broadcast()
            state.unlock()
        }
    }

    /// The cameras not let go of: on Home there is none (the app's diary says when there is).
    public static var open: Int {
        state.lock()
        defer { state.unlock() }
        return held
    }

    /// Waits until no camera holds on, `longest` seconds at most. The seconds waited, and whether one still holds.
    public static func waitUntilFree(longest: Double = 3) -> (waited: Double, free: Bool) {
        let began = Date(), until = began.addingTimeInterval(longest)
        state.lock()
        defer { state.unlock() }
        while held > 0, state.wait(until: until) {}
        return (Date().timeIntervalSince(began), held == 0)
    }
}
