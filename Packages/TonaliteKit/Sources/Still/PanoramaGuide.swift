// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The guided panorama's arithmetic (docs/PANORAMA.md, "Taking one"): where the camera looks from the phone's motion,
// how far its picture leans, and where the next frames go: points on the inside of a sphere around the phone, in rings
// around the first frame's height, each a frame's width less the overlap from the next where the ring's frames are
// narrowest (their edge nearest the horizon), the rings a frame's height less the overlap apart, and one frame at a
// pole the last ring leaves open. The lens's focal length sets the frame's width and height, and so how far apart the
// points are. Plain Swift, tested on Linux; the app feeds it the motion (CoreMotion) and draws it.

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
    /// The part of the sphere to take, from a survey (PanoramaSurvey); nil, all of it.
    public var extent: Extent?

    /// A part of the sphere: `halfAcross` either side of `yaw`, from `low` to `high` in pitch (radians).
    public struct Extent: Sendable, Equatable, Codable {
        public var yaw: Double
        public var halfAcross: Double
        public var low: Double
        public var high: Double

        public init(yaw: Double, halfAcross: Double, low: Double, high: Double) {
            (self.yaw, self.halfAcross, self.low, self.high) = (yaw, halfAcross, low, high)
        }

        /// True for a direction inside, or within `margin` of it.
        public func contains(yaw y: Double, pitch p: Double, margin: Double = 0) -> Bool {
            guard p >= low - margin, p <= high + margin else { return false }
            // Near a pole every yaw is the same place.
            if abs(p) > .pi / 2 - 0.02 || halfAcross + margin >= .pi { return true }
            return abs(remainder(y - yaw, 2 * .pi)) <= halfAcross + margin / max(cos(p), 0.15)
        }

        /// This part grown to hold a frame, `across` by `up`, looking at (yaw, pitch): the first photo of a panorama
        /// may look beside what its survey saw.
        public func including(yaw y: Double, pitch p: Double, across: Double, up: Double) -> Extent {
            var out = self
            (out.low, out.high) = (min(low, p - up / 2), max(high, p + up / 2))
            let away = remainder(y - yaw, 2 * .pi), half = across / 2 / max(cos(p), 0.15)
            // Either edge moved out as far as the frame's, the other left where it is.
            let left = max(halfAcross, away + half), right = max(halfAcross, half - away)
            out.halfAcross = min(.pi, (left + right) / 2)
            out.yaw = remainder(yaw + (left - right) / 2, 2 * .pi)
            return out
        }
    }

    public init(across: Double, up: Double, start: Target, overlap: Double = 0.3, extent: Extent? = nil) {
        (self.across, self.up, self.start, self.overlap, self.extent) = (across, up, start, overlap, extent)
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

    /// The points of the sphere to take: the ring at the first frame's height, and every ring above and below it
    /// while they stay off the poles (or `rings` of them each way); each ring all the way around; and a frame at a
    /// pole the last ring does not reach. One ring each way was all there was until 2026-12-18, when the owner wanted
    /// more rows than the guide would give: a panorama is as tall as the person turns the phone, as it is as wide.
    /// With an `extent`, only the points inside it (or within a third of a frame of it).
    ///
    /// A ring's frames are spaced by their edge nearest the horizon: a frame spans the least yaw there. Spaced by
    /// their middle (as until 2026-12-22), the rings off the horizon left gaps between frames at that edge, 7 % of the
    /// sphere uncovered for the main lens.
    public func targets(rings: Int? = nil) -> [Target] {
        let stepUp = up * (1 - overlap)
        let all = rings == nil
        let rings = rings ?? Int((.pi / stepUp).rounded(.up))
        var out: [Target] = []
        var top = -Double.infinity, bottom = Double.infinity
        for k in -rings...rings {
            let pitch = start.pitch + Double(k) * stepUp
            guard abs(pitch) < .pi / 2 - up / 4 else { continue }
            (top, bottom) = (max(top, pitch), min(bottom, pitch))
            let count = around(pitch)
            let step = 2 * .pi / Double(count)
            for i in 0..<count {
                out.append(Target(yaw: remainder(start.yaw + Double(i) * step, 2 * .pi), pitch: pitch, ring: k))
            }
        }
        if all {
            // A pole the last ring's frames do not reach with a tenth of a frame to spare: one frame straight at it.
            if top + up / 2 < .pi / 2 + up * 0.1 { out.append(Target(yaw: start.yaw, pitch: .pi / 2, ring: rings + 1)) }
            if bottom - up / 2 > -.pi / 2 - up * 0.1 { out.append(Target(yaw: start.yaw, pitch: -.pi / 2, ring: -rings - 1)) }
        }
        guard let extent else { return out }
        let margin = min(across, up) / 3
        return out.filter { extent.contains(yaw: $0.yaw, pitch: $0.pitch, margin: margin) }
    }

    /// How many points go round the ring at `pitch`; one at a pole.
    func around(_ pitch: Double) -> Int {
        guard abs(pitch) < .pi / 2 - 1e-9 else { return 1 }
        let edge = max(0, abs(pitch) - up / 2)
        let span = across * (1 - overlap) / max(cos(edge), 0.15)
        return max(1, Int((2 * .pi / span).rounded(.up)))
    }

    /// True when an upright frame at `t` sees the direction (yaw, pitch) inside its picture shrunk by `shrink` of its
    /// width and height (0, the whole frame).
    public func sees(_ t: Target, yaw: Double, pitch: Double, shrink: Double = 0) -> Bool {
        let v = Rotation.camera(yaw: t.yaw, pitch: t.pitch).apply((cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)))
        guard v.2 > 1e-6 else { return false }
        return abs(v.0 / v.2) <= tan(across / 2) * (1 - shrink) && abs(v.1 / v.2) <= tan(up / 2) * (1 - shrink)
    }

    /// True when a frame looked near enough to `t` (within a fifth of a frame's width).
    public func taken(_ t: Target, by frames: [Rotation]) -> Bool {
        frames.contains { Self.angle($0.forward, t.direction) < across * 0.2 }
    }

    /// Those of `targets` left out between points that were taken ("surrounded by points that have had their photo
    /// taken", the owner, 2026-12-24): the points on either side of it round its ring taken, or the ones above and
    /// below it. Of two left out side by side in a ring, both. A point at a pole, once the ring next to it is taken all
    /// the way round. Neither a point that a frame looked at within half the way to the next one (the frames are where
    /// a hand took them) is left out, nor a row's end or a corner, where the panorama may stop.
    func holes(_ targets: [Target], frames: [Rotation]) -> [Target] {
        guard frames.count > 1 else { return [] }
        let near = across * max(0.2, (1 - overlap) / 2)
        let looked = frames.map(\.forward)
        let filled = targets.map { t in looked.contains { Self.angle($0, t.direction) < near } }
        let rings = Dictionary(grouping: targets.indices) { targets[$0].ring }
        let order = rings.keys.sorted()
        // A ring's points that are taken, and how far apart its points are.
        let taken = order.map { k in rings[k]!.filter { filled[$0] }.map { targets[$0].yaw } }
        let count = order.map { around(targets[rings[$0]![0]].pitch) }
        func away(_ a: Double, _ b: Double) -> Double { abs(remainder(a - b, 2 * .pi)) }
        func covered(_ yaw: Double, from r: Int, by other: Int) -> Bool {
            guard order.indices.contains(other) else { return false }
            if count[other] == 1 { return !taken[other].isEmpty }
            let half = .pi / Double(min(count[r], count[other])) + 1e-6
            return taken[other].contains { away($0, yaw) <= half }
        }
        var out: [Target] = []
        for (r, k) in order.enumerated() {
            for i in rings[k]! where !filled[i] {
                let t = targets[i], n = count[r]
                if n == 1 {
                    // A pole: all of the ring beside it.
                    let beside = r == 0 ? 1 : r - 1
                    if order.indices.contains(beside), count[beside] > 1, taken[beside].count == count[beside] { out.append(t) }
                    continue
                }
                // How many points to the first one taken, either way round; not the same one both ways.
                let steps = taken[r].map { Int((remainder($0 - t.yaw, 2 * .pi) / (2 * .pi) * Double(n)).rounded() + Double(n)) % n }
                if let left = steps.min(), let most = steps.max() {
                    let apart = left + n - most
                    if apart < n, apart == 2 || (apart == 3 && n >= 6) { out.append(t); continue }
                }
                if covered(t.yaw, from: r, by: r - 1), covered(t.yaw, from: r, by: r + 1) { out.append(t) }
            }
        }
        return out
    }

    /// The target to aim for: untaken, beside a frame already taken (within a frame and a half), the nearest to where
    /// the camera looks now; one left out between points taken before any other.
    public func next(looking now: Rotation, frames: [Rotation], rings: Int? = nil) -> Target? {
        Points(self, frames: frames, rings: rings).next(looking: now)
    }

    /// The points sorted by what the frames taken so far leave, worked out once when a frame or the guide changes:
    /// what is drawn over the picture at each refresh and the next point, asked for with the motion, then only look
    /// through them (a telephoto's sphere has hundreds of points, each held against every frame).
    public struct Points: Sendable, Equatable {
        public var taken: [Target]
        public var open: [Target]
        /// Those of `open` that may be next: beside a frame taken (within a frame and a half); before the first frame
        /// (a guide made from a survey), all of them.
        public var beside: [Target]
        /// Those of `open` left out between points taken: they come before the others.
        public var holes: [Target]

        public init(_ guide: PanoramaGuide, frames: [Rotation], rings: Int? = nil) {
            let reach = max(guide.across, guide.up) * 1.5
            (taken, open) = ([], [])
            let all = guide.targets(rings: rings)
            for t in all {
                if guide.taken(t, by: frames) { taken.append(t) } else { open.append(t) }
            }
            beside = frames.isEmpty ? open : open.filter { t in frames.contains { PanoramaGuide.angle($0.forward, t.direction) < reach } }
            holes = guide.holes(all, frames: frames)
        }

        /// The one to aim for: of those left out between points taken, or else of those that may be next, the nearest
        /// to where the camera looks.
        public func next(looking now: Rotation) -> Target? { Self.nearest(holes.isEmpty ? beside : holes, to: now) }

        /// The one the camera is on or nearest to, of all that may be taken now, whichever is aimed for.
        public func nearest(looking now: Rotation) -> Target? { Self.nearest(beside, to: now) }

        private static func nearest(_ targets: [Target], to now: Rotation) -> Target? {
            let f = now.forward
            return targets.min { PanoramaGuide.angle($0.direction, f) < PanoramaGuide.angle($1.direction, f) }
        }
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

    /// Where a frame taken at `frame` lies in the picture of the camera at `now`, both with `camera`'s intrinsics: the
    /// 3 × 3 (row-major) that takes a place of the frame (0 to 1 across and down it as the sensor reads it, and 1) to
    /// that place in the camera's picture, times how far it is in front of the camera: divide by the third, and a
    /// third of nothing or less is beside or behind the camera. Turning about one point, no distance is needed.
    public static func placing(frame: Rotation, now: Rotation, camera k: Intrinsics, width: Int, height: Int) -> [Double] {
        let (w, h) = (Double(width), Double(height))
        // A place of the frame to its ray; the ray turned with the camera; the ray to the picture.
        let ray = Rotation([w / k.focal, 0, -k.cx / k.focal, 0, h / k.focal, -k.cy / k.focal, 0, 0, 1])
        let picture = Rotation([k.focal / w, 0, k.cx / w, 0, k.focal / h, k.cy / h, 0, 0, 1])
        return (picture * (now * frame.transposed) * ray).m
    }

    /// Into how many tiles, across and down, a frame is cut to be drawn over the picture: none wider or higher than
    /// about thirty degrees, so that what is beside the camera of a wide lens's frame can be left out and the rest of
    /// the frame stay.
    public static func tiles(camera k: Intrinsics, width: Int, height: Int) -> (across: Int, down: Int) {
        func count(_ size: Int) -> Int { max(1, Int((2 * atan(Double(size) / 2 / k.focal) / (.pi / 6) - 0.05).rounded(.up))) }
        return (count(width), count(height))
    }

    /// The tiles of a frame taken at `frame` as they lie on the screen now, row after row: for each the 3 × 3
    /// (row-major) that takes a place of the tile (0 to 1 across and down it, and 1) to the screen, divided by its
    /// third; nil for a tile not wholly in front of the camera. `corner`, `along` and `down`: where the screen shows
    /// the first corner of the camera's picture as the sensor reads it, the end of its first row and the end of its
    /// first column.
    public static func floating(frame: Rotation, now: Rotation, camera k: Intrinsics, width: Int, height: Int,
                                corner: (Double, Double), along: (Double, Double), down: (Double, Double)) -> [[Double]?] {
        let screen = Rotation([along.0 - corner.0, down.0 - corner.0, corner.0, along.1 - corner.1, down.1 - corner.1, corner.1, 0, 0, 1])
        let whole = screen * Rotation(placing(frame: frame, now: now, camera: k, width: width, height: height))
        let (across, high) = tiles(camera: k, width: width, height: height)
        var out: [[Double]?] = []
        for j in 0..<high {
            for i in 0..<across {
                let (w, h) = (1 / Double(across), 1 / Double(high))
                let tile = whole * Rotation([w, 0, Double(i) * w, 0, h, Double(j) * h, 0, 0, 1])
                // How far in front each corner is; near nothing, the picture of it runs off without end.
                let least = [(0.0, 0.0), (1, 0), (0, 1), (1, 1)].map { tile.apply(($0.0, $0.1, 1)).2 }.min() ?? 0
                let middle = tile.apply((0.5, 0.5, 1)).2
                out.append(least > 0.15 && middle > 0 ? tile.m.map { $0 / middle } : nil)
            }
        }
        return out
    }
}
