// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How often an exposure held by hand is asked of the camera (CameraControl.swift's step). At 24 frames a second and more, a step
// a frame. Under that the camera is asked once, and asked again only when it has taken what it was asked, or has not in four
// frames: asked anew before its frame is done, it seems to begin that frame again. The owner's phone, 29 December 2026, a
// shutter held and asked 24 times a second whatever the rate: taken after 3.5 s at 4 frames a second, after 5 s at 2, and never at
// 1, where no frame came at all ("Camera failed to start at 1 fps").

import Foundation

struct ExposurePace {
    let fps: Int
    private var asked: Double?

    init(fps: Int) { self.fps = fps }

    /// Under 24 frames a second.
    var waits: Bool { fps < 24 }
    /// The time between steps: a frame's, between a sixtieth and a twenty-fourth of a second. Five a second, each of up to a stop,
    /// were seen as steps in the picture as the light changed (the owner, filming, 2026-12-27).
    var every: Double { 1 / Double(min(max(fps, 24), 60)) }
    /// The part of what the meter asks for that a step gives, and the most a step moves, in stops: three times the offset a second,
    /// three stops a second at most. The meter answers about six frames late: a larger share would overshoot and swing. Under 24
    /// frames a second a step waits for the one before to show, so half of it, and a stop at most.
    var gain: Double { waits ? 0.5 : 3 * every }
    var most: Double { waits ? 1 : 3 * every }
    /// How long an answer is waited for.
    var longest: Double { max(1, 4 / Double(max(fps, 1))) }

    /// Whether the camera may be asked at `t`.
    func mayAsk(at t: Double) -> Bool { !waits || asked.map { t - $0 > longest } ?? true }
    mutating func ask(at t: Double) { asked = t }
    /// The camera has what it was asked last.
    mutating func taken() { asked = nil }
}
