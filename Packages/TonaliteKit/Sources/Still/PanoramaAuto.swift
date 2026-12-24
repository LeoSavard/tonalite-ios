// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// When a panorama's direction is taken by itself (docs/PANORAMA.md, "Auto"): the camera on a point of the guide and
// turning slowly enough for the exposure, and what it still waits for, to say so on the screen. Plain Swift, tested on
// Linux; the app gives it the motion's samples.
//
// How slowly: a pixel of blur over one frame's exposure to begin with, and more, the longer the camera has been on the
// point. A hand held still turns by some hundredths of a radian a second, so a limit that stays at a pixel may never be
// met: read from the motion of five captures taken by hand (2026-12-23 and 24, 110 directions), a pixel's limit asked
// for a third of a second was met on none of the 105 points after the first ones. The rule here takes 97 of them before
// the hand did, with less blur than the frames taken by hand in each of the five.

import Foundation

public struct PanoramaAuto: Sendable, Equatable {
    /// What a direction still waits for.
    public enum State: Sendable, Equatable {
        /// The camera is not on a point.
        case away
        /// On a point, for too short a time to say anything yet.
        case settling
        /// On a point for a moment, and turning too fast.
        case unsteady
        /// Take it now.
        case due
    }

    /// The camera on a point, and slow enough, for this long: seconds.
    public static let hold = 0.15
    /// The limit doubles for every this many seconds on the point.
    public static let doubling = 0.25
    /// No stiller is ever asked, and no faster ever let: radians a second.
    public static let stillest = 0.004
    public static let loosest = 0.06
    /// Seconds on a point, too fast, before the screen says so.
    public static let patience = 0.5

    private var aimedSince: Double?
    private var steadySince: Double?
    public private(set) var state = State.away
    /// How fast the camera may turn now, radians a second.
    public private(set) var limit = loosest

    public init() {}

    /// How fast the camera may turn after `aimed` seconds on a point, frames of `seconds` through a lens of `focal`
    /// pixels: radians a second.
    public static func limit(seconds: Double, focal: Double, aimed: Double) -> Double {
        let sharp = max(stillest, PanoramaSurvey.gate(seconds: seconds, focal: focal))
        return min(loosest, sharp * pow(2, max(0, aimed) / doubling))
    }

    /// A sample of the motion: its time (seconds, one clock), how fast the camera turns (radians a second), whether it
    /// looks at a point, and the exposure its frames have.
    public mutating func sees(time: Double, speed: Double, aimed: Bool, seconds: Double, focal: Double) {
        guard aimed else {
            (aimedSince, steadySince, state, limit) = (nil, nil, .away, Self.loosest)
            return
        }
        let since = aimedSince ?? time
        aimedSince = since
        limit = Self.limit(seconds: seconds, focal: focal, aimed: time - since)
        steadySince = speed < limit ? (steadySince ?? time) : nil
        if let steadySince, time - steadySince >= Self.hold {
            state = .due
        } else {
            state = time - since > Self.patience && steadySince == nil ? .unsteady : .settling
        }
    }

    /// A direction was taken: the next begins from nothing.
    public mutating func taken() { self = PanoramaAuto() }
}
