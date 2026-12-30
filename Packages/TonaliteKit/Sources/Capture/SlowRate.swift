// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Takes of 1 to 10 frames a second (the owner, 2026-12-29: "1fps is still causing a bit of a headache"). The camera is not run
// that slowly: it runs at 24 frames a second or a little more, or as fast as a longer shutter lets it, and the take keeps the
// frames its rate asks for. Run at 1 frame a second, the owner's phone took five seconds over every change of exposure (the
// camera shows one about five frames after it is asked), showed a picture a second, and never took an exposure held by hand as
// it opened (docs/SENSORS.md, "Slow rates").

import Foundation

/// How fast the camera runs for a take of `fps` frames a second.
struct SlowRate: Equatable {
    let fps: Int
    /// The most the camera's format gives.
    var limit = 60

    /// Under 12 frames a second. From there up the camera runs at the take's own rate: its five frames are under half a second.
    var applies: Bool { fps < 12 }

    /// The camera's rate with a shutter of `shutter` seconds held; nil, the camera's own. A whole number of times the take's, so
    /// that the frames kept are evenly spaced; its frame no shorter than the shutter.
    func camera(shutter: Double?) -> Int {
        guard applies, fps > 0 else { return fps }
        var times = (24 + fps - 1) / fps
        if let shutter, shutter > 0 { times = min(times, Int((1 / shutter / Double(fps) + 0.01).rounded(.down))) }
        times = min(times, limit / fps)
        return max(times, 1) * fps
    }
}

/// Which of the camera's frames a slow take keeps: the first, then the nearest to each step of its rate after it.
struct FramePicker {
    let fps: Int
    private var due: Double?

    init(fps: Int) { self.fps = fps }

    /// Whether the frame at `t` seconds is kept, the camera running at `rate` frames a second.
    mutating func takes(at t: Double, rate: Int) -> Bool {
        let step = 1 / Double(max(fps, 1))
        guard let next = due else {
            due = t + step
            return true
        }
        // Half a camera frame early is nearer than half a frame late.
        guard t >= next - 0.5 / Double(max(rate, 1)) else { return false }
        // On the first frame's own steps; after a stretch without frames, from this one.
        due = t - next > step ? t + step : next + step
        return true
    }
}
