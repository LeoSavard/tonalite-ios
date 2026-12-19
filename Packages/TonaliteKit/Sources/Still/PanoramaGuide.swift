// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The guided panorama's arithmetic (docs/PANORAMA.md, "Taking one"): where the camera looks from the phone's motion,
// how far its picture leans, and where the next frames go: rings of targets around the first frame's height, each a
// frame's width less the overlap from the next, the rings a frame's height less the overlap apart. Plain Swift,
// tested on Linux; the app feeds it the motion (CoreMotion) and draws it.

import Foundation

public struct PanoramaGuide: Sendable, Equatable {
    /// A direction to take a frame at: yaw about the world's vertical, pitch up from level (radians).
    public struct Target: Sendable, Equatable, Hashable {
        public var yaw: Double
        public var pitch: Double
        public var ring: Int

        public init(yaw: Double, pitch: Double, ring: Int = 0) { (self.yaw, self.pitch, self.ring) = (yaw, pitch, ring) }

        public var direction: (Double, Double, Double) { (cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)) }
    }

    /// The field of view across the picture as it stands upright, and up it (radians).
    public var across: Double
    public var up: Double
    /// The share of a frame the next one sees too.
    public var overlap: Double
    /// Where the first frame looked.
    public var start: Target

    public init(across: Double, up: Double, start: Target, overlap: Double = 0.3) {
        (self.across, self.up, self.start, self.overlap) = (across, up, start, overlap)
    }

    /// A guide from the first frame: its rotation, and the lens's fields of view along the sensor's rows and columns
    /// (radians); held upright or on its side as the frame was.
    public init(first: Rotation, rows: Double, columns: Double, overlap: Double = 0.3) {
        let sideways = abs(sin(Self.roll(first))) > 0.7
        let yp = first.yawPitch
        self.init(across: sideways ? columns : rows, up: sideways ? rows : columns,
                  start: Target(yaw: yp.yaw, pitch: yp.pitch), overlap: overlap)
    }

    // MARK: The phone's motion

    /// World → phone, from CoreMotion's attitude matrix (row-major) whichever way round it reads: the one that takes
    /// the world's down (−z) to where the phone measures gravity (`gravity`, in the phone's axes).
    public static func worldToPhone(attitude m: [Double], gravity g: (Double, Double, Double)) -> Rotation {
        let r = Rotation.nearest(m) ?? .identity
        func fit(_ r: Rotation) -> Double {
            let d = r.apply((0, 0, -1))
            return d.0 * g.0 + d.1 * g.1 + d.2 * g.2
        }
        return fit(r) >= fit(r.transposed) ? r : r.transposed
    }

    /// The back camera's rotation (world → camera) from the phone's.
    public static func camera(worldToPhone p: Rotation) -> Rotation { Rotation.phoneToBackCamera * p }

    /// How far the picture as the sensor reads it must turn clockwise to stand upright (radians): from where the
    /// world's up falls in it.
    public static func roll(_ r: Rotation) -> Double {
        let u = r.apply((0, 0, 1))
        return atan2(-u.0, -u.1)
    }

    // MARK: Targets

    /// The angle between two directions (radians).
    public static func angle(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        acos(max(-1, min(1, a.0 * b.0 + a.1 * b.1 + a.2 * b.2)))
    }

    /// The rings of targets: the first frame's height, and every ring above and below it while they stay off the
    /// poles (or `rings` of them each way); each ring all the way around. One ring each way was all there was until
    /// 2026-12-18, when the owner wanted more rows than the guide would give: a panorama is as tall as the person
    /// turns the phone, as it is as wide.
    public func targets(rings: Int? = nil) -> [Target] {
        let stepUp = up * (1 - overlap)
        let rings = rings ?? Int((.pi / stepUp).rounded(.up))
        var out: [Target] = []
        for k in -rings...rings {
            let pitch = start.pitch + Double(k) * stepUp
            guard abs(pitch) < .pi / 2 - up / 4 else { continue }
            // Across a ring, a frame spans more yaw the higher it looks.
            let span = across * (1 - overlap) / max(cos(pitch), 0.2)
            let count = max(1, Int((2 * .pi / span).rounded(.up)))
            let step = 2 * .pi / Double(count)
            for i in 0..<count {
                out.append(Target(yaw: remainder(start.yaw + Double(i) * step, 2 * .pi), pitch: pitch, ring: k))
            }
        }
        return out
    }

    /// True when a frame looked near enough to `t` (within a fifth of a frame's width).
    public func taken(_ t: Target, by frames: [Rotation]) -> Bool {
        frames.contains { Self.angle($0.forward, t.direction) < across * 0.2 }
    }

    /// The target to aim for: untaken, beside a frame already taken (within a frame and a half), the nearest to where
    /// the camera looks now.
    public func next(looking now: Rotation, frames: [Rotation], rings: Int? = nil) -> Target? {
        let reach = max(across, up) * 1.5
        let f = now.forward
        return targets(rings: rings)
            .filter { t in !taken(t, by: frames) && frames.contains { Self.angle($0.forward, t.direction) < reach } }
            .min { Self.angle($0.direction, f) < Self.angle($1.direction, f) }
    }

    /// True when the camera looks at `t`, closer than `share` of a frame's width.
    public func aimed(_ now: Rotation, at t: Target, share: Double = 0.04) -> Bool {
        Self.angle(now.forward, t.direction) < across * share
    }

    /// Where `t` falls in the picture of a camera at `rotation` with `camera`'s intrinsics: 0 to 1 across and down the
    /// frame as the sensor reads it (a capture device's point); nil behind it.
    public static func point(_ t: Target, rotation: Rotation, camera k: Intrinsics, width: Int, height: Int) -> (Double, Double)? {
        let v = rotation.apply(t.direction)
        guard v.2 > 0.05 else { return nil }
        return ((k.focal * v.0 / v.2 + k.cx) / Double(width), (k.focal * v.1 / v.2 + k.cy) / Double(height))
    }
}
