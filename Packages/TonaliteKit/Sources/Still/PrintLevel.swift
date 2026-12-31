// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How far the phone leans over a print (docs/PRINT.md, "The plane"; the owner, 2026-12-31: "It's also hard to tell when the
// orientation is the reason a dot is misaligned, maybe we could add a plane within a rectangle and the plane becomes clear
// if it's well aligned. It becomes an increasingly opaque blue the further off axis the phone is"). From the phone's motion,
// which knows it at every moment and whatever the picture shows: a print on a table lies level, one on a wall stands, facing
// where the first photo was taken from; on anything between, the first photo is taken for straight. Plain Swift, tested on Linux.

import Foundation

public struct PrintLevel: Sendable, Equatable {
    /// Into the paper, in the world's axes (z up); nil until the first photo: then by where the camera looks now.
    private var into: [Double]?

    public init() {}

    /// The first photo was taken looking so (world → camera): the paper is held to lie as this says from now on.
    public mutating func took(_ camera: Rotation) { into = PrintLevel.paper(camera) }

    /// Level or upright within this many degrees, the paper is taken to be so.
    static let near = 35.0

    /// Which way is into the paper, for a camera that looks at it so.
    static func paper(_ camera: Rotation) -> [Double] {
        let axis = camera.back((0, 0, 1))
        let down = acos(min(max(-axis.2, -1), 1)) * 180 / .pi
        if down < near { return [0, 0, -1] }
        if abs(down - 90) < near {
            let l = (axis.0 * axis.0 + axis.1 * axis.1).squareRoot()
            return [axis.0 / l, axis.1 / l, 0]
        }
        return [axis.0, axis.1, axis.2]
    }

    /// How the camera leans, looking so.
    public func lean(_ camera: Rotation) -> Lean {
        let n = into ?? PrintLevel.paper(camera)
        let v = camera.apply((n[0], n[1], n[2]))
        return Lean(x: v.0, y: v.1, z: v.2)
    }

    /// Into the paper, in the camera's axes (x along the sensor's rows, y down them, z away): (0, 0, 1) is square to it.
    public struct Lean: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var z: Double
        public init(x: Double, y: Double, z: Double) { (self.x, self.y, self.z) = (x, y, z) }

        public var degrees: Double { atan2((x * x + y * y).squareRoot(), z) * 180 / .pi }

        /// How much the plane shows: not at all while the phone is square to the paper within a hand's own shake, all of it from
        /// `most` degrees on.
        public var shows: Double { min(max((degrees - Lean.square) / (Lean.most - Lean.square), 0), 1) }
        public static let square = 2.0, most = 15.0

        /// The four corners, in the picture (0 to 1 across it and down it, from its top left, clockwise), of a rectangle around
        /// the picture's middle, `across` and `down` of the picture wide and high, drawn on the paper: the rectangle itself for a
        /// camera square to it. The lean is drawn larger than it is, by `more`, or a few degrees would not be seen.
        public func rectangle(across: Double, down: Double, tall: Double = 0.75, more: Double = 2.5) -> [(x: Double, y: Double)] {
            let side = (x * x + y * y).squareRoot()
            let angle = min(degrees * more, 55) * .pi / 180
            // Which way the paper comes nearer, and the lean's own two numbers.
            let (ux, uy) = side > 1e-9 ? (x / side, y / side) : (0, 0), (cosine, sine) = (cos(angle), sin(angle))
            return [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)].map { c in
                // The corner on the paper, from the middle, in picture widths; then as the camera sees it from 1.2 of them off.
                let (px, py) = (c.0 * across / 2, c.1 * down * tall / 2), along = px * ux + py * uy
                let (qx, qy) = (px + ux * along * (cosine - 1), py + uy * along * (cosine - 1)), by = 1 / max(1 - along * sine / 1.2, 0.35)
                return (0.5 + qx * by, 0.5 + qy * by / tall)
            }
        }
    }
}
