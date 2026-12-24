// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The frames of a panorama laid out small, where each was taken, to see where the camera has been (docs/PANORAMA.md,
// "Taking one"): as a map of the world is, the way round across and the height up, all of them scaled to fit. Plain
// Swift, tested on Linux; the app draws it.

import Foundation

public struct PanoramaOverview: Sendable, Equatable {
    /// Where a frame's picture goes, in the overview's own points, y down: its middle, and what its first row and its
    /// first column span (as the sensor reads it: a phone held upright has its rows run down).
    public struct Place: Sendable, Equatable {
        public var middle: (x: Double, y: Double)
        public var along: (x: Double, y: Double)
        public var down: (x: Double, y: Double)

        /// Where the picture's first corner goes.
        public var corner: (x: Double, y: Double) {
            (middle.x - (along.x + down.x) / 2, middle.y - (along.y + down.y) / 2)
        }

        /// How far the picture goes from its middle, across and down.
        var reach: (x: Double, y: Double) { ((abs(along.x) + abs(down.x)) / 2, (abs(along.y) + abs(down.y)) / 2) }

        public static func == (a: Place, b: Place) -> Bool {
            a.middle == b.middle && a.along == b.along && a.down == b.down
        }
    }

    /// As large as the frames need, no larger than was asked for.
    public private(set) var width = 0.0
    public private(set) var height = 0.0
    /// Each frame's, in their order.
    public private(set) var places: [Place] = []

    /// The heading in its middle, points a radian, and what is added to a place to begin at nothing.
    private var heading = 0.0
    private var scale = 1.0
    private var from = (x: 0.0, y: 0.0)
    /// What a frame spans across and down, radians.
    private let span: (across: Double, down: Double)

    /// `frames` laid out in at most `within` points, each `width` × `height` pixels of `camera`.
    public init(frames: [Rotation], camera: Intrinsics, width: Int, height: Int, within: (width: Double, height: Double)) {
        span = (2 * Steady.atan(Double(width) / 2 / camera.focal), 2 * Steady.atan(Double(height) / 2 / camera.focal))
        guard !frames.isEmpty else { return }
        heading = Self.heading(frames)
        let raw = frames.map(place)
        let (left, right) = (raw.map { $0.middle.x - $0.reach.x }.min()!, raw.map { $0.middle.x + $0.reach.x }.max()!)
        let (top, bottom) = (raw.map { $0.middle.y - $0.reach.y }.min()!, raw.map { $0.middle.y + $0.reach.y }.max()!)
        scale = min(within.width / (right - left), within.height / (bottom - top))
        from = (-left * scale, -top * scale)
        (self.width, self.height) = ((right - left) * scale, (bottom - top) * scale)
        places = frames.map(place)
    }

    public static func == (a: PanoramaOverview, b: PanoramaOverview) -> Bool {
        (a.width, a.height) == (b.width, b.height) && a.places == b.places
    }

    /// Where a frame taken looking along `r` would go: a frame's own place, or outside the overview.
    public func place(_ r: Rotation) -> Place {
        let (yaw, pitch) = r.yawPitch
        // A yaw grows to the left.
        let across = -(yaw - heading).remainder(dividingBy: 2 * .pi)
        // A map's way round is as long at any height, and a frame off the horizon sees more of it: drawn as much
        // wider, so that a row of frames has no gaps; three times at most (straight up, a frame sees all the way round).
        let wider = 1 / max(Steady.cos(pitch), 1.0 / 3)
        let (cy, sy, cp, sp) = (Steady.cos(yaw), Steady.sin(yaw), Steady.cos(pitch), Steady.sin(pitch))
        // The world's right and up where the frame looks, and what the camera's own axes are of them.
        func drawn(_ axis: ArraySlice<Double>, _ span: Double) -> (x: Double, y: Double) {
            let a = Array(axis)
            return ((a[0] * sy - a[1] * cy) * span * wider * scale, (a[0] * sp * cy + a[1] * sp * sy - a[2] * cp) * span * scale)
        }
        return Place(middle: (across * scale + from.x, -pitch * scale + from.y), along: drawn(r.m[0..<3], span.across), down: drawn(r.m[3..<6], span.down))
    }

    /// The heading to have in the middle: opposite the widest way round no frame looks, so that the overview is cut
    /// where nothing was taken; of ways as wide, the one farthest from where the first frame looked.
    static func heading(_ frames: [Rotation]) -> Double {
        // Straight up or down has no heading to speak of.
        let level = frames.filter { abs($0.forward.2) < 0.97 }
        guard let first = (level.first ?? frames.first)?.yawPitch.yaw else { return 0 }
        let around = level.map { ($0.yawPitch.yaw - first).remainder(dividingBy: 2 * .pi) }.sorted()
        guard let least = around.first, let most = around.last else { return first }
        var best = (middle: (least + most) / 2, score: -Double.infinity)
        for (k, a) in around.enumerated() {
            let next = k + 1 < around.count ? around[k + 1] : least + 2 * .pi
            let opposite = ((a + next) / 2 + .pi).remainder(dividingBy: 2 * .pi)
            let score = (next - a) - 0.1 * abs(opposite)
            if score > best.score { best = (opposite, score) }
        }
        return first + best.middle
    }
}
