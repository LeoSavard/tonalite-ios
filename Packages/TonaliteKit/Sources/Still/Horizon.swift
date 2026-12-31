// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The virtual horizon's numbers (docs/PHOTO-MODE.md, "The virtual horizon"; the owner, 2026-12-31: "I like the Nikon D5's virtual
// horizon that shows a plane ahead of the camera if it pitches forward and back, and that is held in a compass that shows
// angle on the roll axis"): from where the phone's motion says the camera looks, how the world's level lies across the picture
// as the phone is held, and how far up or down the camera points. Straight down or up there is no horizon to show: there
// it is how the phone leans from flat, as over a print (PrintLevel.swift). Plain Swift, tested on Linux.

import Foundation

public struct Horizon: Sendable, Equatable {
    /// How the screen's top is turned from the phone's own.
    public enum Held: Sendable { case upright, topAtLeft, topAtRight, upsideDown }

    /// Degrees, clockwise: how the world's level lies across the screen. 0, level as the phone is held.
    public let roll: Double
    /// Degrees over the horizon the camera looks; under it, less than 0.
    public let pitch: Double
    /// The world's up on the screen, right and up: how the phone leans from flat, where the camera looks nearly straight down or up.
    public let lean: (right: Double, up: Double)?

    /// Beyond this many degrees up or down there is no horizon in reach: within 20 of straight down or up (the owner, 2026-12-31:
    /// "the threshold angle should be 20° rather than 25°, possibly less, but time will tell").
    public static let steep = 70.0
    /// Level to a hand's best: within half a degree or so.
    public static let level = 0.7

    /// `camera`: world (z up) → the back camera, as `MotionTrack` has it. `front`: the front camera takes the picture.
    public init(_ camera: Rotation, held: Held = .upright, front: Bool = false) {
        // The world's up in the camera's axes (x along the sensor's rows, which run down the phone; y from its right to its left;
        // z away), then on the phone's face (x right, y to its top), then as the screen is held.
        let c = camera.apply((0, 0, 1)), (x, y) = (-c.1, -c.0)
        let (right, up) = switch held {
        case .upright: (x, y)
        case .topAtLeft: (-y, x)
        case .topAtRight: (y, -x)
        case .upsideDown: (-x, -y)
        }
        pitch = asin(min(max(front ? -c.2 : c.2, -1), 1)) * 180 / .pi
        roll = atan2(right, up) * 180 / .pi
        lean = abs(pitch) > Horizon.steep ? (right, up) : nil
    }

    /// What a test or the simulator says.
    public init(roll: Double, pitch: Double, lean: (right: Double, up: Double)? = nil) { (self.roll, self.pitch, self.lean) = (roll, pitch, lean) }

    /// The nearest way of holding the phone square is this far off, whichever that is: a phone held sideways with its screen
    /// locked upright is as level as it would be turned.
    public var offLevel: Double {
        let a = roll / 90
        return abs(a - a.rounded()) * 90
    }
    public var rollIsLevel: Bool { lean == nil && offLevel < Horizon.level }
    public var pitchIsLevel: Bool { lean == nil && abs(pitch) < Horizon.level }
    /// Flat, looking straight down or up.
    public var isFlat: Bool { lean.map { ($0.right * $0.right + $0.up * $0.up).squareRoot() < sin(Horizon.level * .pi / 180) } ?? false }

    public static func == (a: Horizon, b: Horizon) -> Bool {
        a.roll == b.roll && a.pitch == b.pitch && a.lean?.right == b.lean?.right && a.lean?.up == b.lean?.up
    }

    /// Where the horizon stands in a dial of radius 1, from its middle down: under the middle for a camera that looks up, as in the
    /// picture. 1 or more, out of the dial.
    public var drop: Double { tan(min(max(pitch, -80), 80) * .pi / 180) / tan(Horizon.reach * .pi / 180) }
    /// The pitch that takes the horizon to the dial's edge.
    static let reach = 35.0

    /// The rows of the plane ahead, from the horizon to the camera's foot: how far under the horizon each is, in the dial's
    /// radii. The plane is the level ground, seen in perspective: each row is a step nearer.
    public static let rows: [Double] = [12.0, 6, 4, 3, 2.25, 1.7, 1.3, 1, 0.75].map { 0.75 / $0 }
}
