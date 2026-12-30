// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How far the hand moved a burst's picture while each frame was exposed, by the gyroscope (docs/MERGES.md, "Low
// light"): the steadiest frame is the merge's reference, and a frame much more shaken than it is left out. The
// camera's low light mode chooses its frames' time by it (LowLightPlan.swift). Plain Swift, tested on Linux.

import Foundation

public enum Shake {
    /// The phone's rotation rate at a time: radians a second about its own x (towards the right of the screen) and y
    /// (towards its top), on the clock the frames' times are on. A turn about z, the lens's axis, moves the middle
    /// of the picture nothing and is not counted.
    public struct Sample: Sendable, Equatable {
        public var t: Double
        public var x: Double
        public var y: Double

        public init(t: Double, x: Double, y: Double) { (self.t, self.x, self.y) = (t, x, y) }
    }

    /// The file beside a burst that holds them.
    public static let fileName = "motion.csv"

    /// The share of the hand's turn that still moves the picture, the lens's stabiliser at work: about 0.4 on the
    /// telephoto, from the pictures' own moves between frames (2.9 sensels in 1/15 s) against the turn in as long of
    /// the same hand at another time (7.6). Not measured on one burst: none has had both until now.
    public static let stabiliserLeaves = 0.4

    /// Which moment of its exposure a frame's time is. Taken as its start (the camera's own code takes it so); not
    /// checked on the phone: a burst by a hand that jolts once will say. Changed here, it changes for the merge and
    /// for the camera, and a shot's notes say which was taken.
    public enum Moment: String, Sendable { case start, middle }
    public static let frameTimeIs = Moment.start

    /// When a frame of `seconds` whose time is `time` was exposed.
    public static func exposed(time: Double, seconds: Double, timeIs: Moment = frameTimeIs) -> (from: Double, to: Double) {
        timeIs == .start ? (time, time + seconds) : (time - seconds / 2, time + seconds / 2)
    }

    /// A frame is kept while the square of its blur is over the reference's by no more than this one's: at 1.5
    /// sensels a frame shows a pattern eight sensels wide at half the strength the reference does, and adds more
    /// noise than picture below that.
    public static let most = 1.5

    /// The samples of a motion file: lines of numbers under a line that names the columns, `t`, `rot_x` and `rot_y`
    /// among them; lines that begin with # are notes.
    public static func samples(_ text: String) -> [Sample] {
        var (t, x, y): (Int?, Int?, Int?) = (nil, nil, nil)
        var out: [Sample] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let cells = line.split(separator: ",", omittingEmptySubsequences: false)
            guard let t, let x, let y else {
                let names = cells.map { $0.trimmingCharacters(in: .whitespaces) }
                (t, x, y) = (names.firstIndex(of: "t"), names.firstIndex(of: "rot_x"), names.firstIndex(of: "rot_y"))
                if t == nil || x == nil || y == nil { return [] }
                continue
            }
            guard cells.count > max(t, x, y), let a = Double(cells[t]), let b = Double(cells[x]), let c = Double(cells[y]), a.isFinite, b.isFinite, c.isFinite else { continue }
            if let last = out.last, a <= last.t { continue }
            out.append(Sample(t: a, x: b, y: c))
        }
        return out
    }

    /// How far the picture went while a frame was exposed from `from` to `to`: the spread of its path about its
    /// middle (root mean square, both ways together), in sensels of a lens whose focal length is `focal` sensels.
    /// Nil where the samples do not cover the frame, or lie more than `gap` seconds apart in it.
    public static func blur(_ samples: [Sample], from: Double, to: Double, focal: Double, leaves: Double = stabiliserLeaves, gap: Double = 0.05) -> Double? {
        guard to > from, focal > 0, let first = samples.firstIndex(where: { $0.t >= from }), first > 0,
              let last = samples.firstIndex(where: { $0.t >= to }) else { return nil }
        // The angle turned since the sample before the frame, at each sample and at the frame's two ends.
        var (ax, ay, times, xs, ys) = (0.0, 0.0, [samples[first - 1].t], [0.0], [0.0])
        for i in first...last {
            let (a, b) = (samples[i - 1], samples[i])
            guard b.t - a.t <= gap else { return nil }
            ax += 0.5 * (a.x + b.x) * (b.t - a.t)
            ay += 0.5 * (a.y + b.y) * (b.t - a.t)
            times.append(b.t); xs.append(ax); ys.append(ay)
        }
        func at(_ t: Double) -> (Double, Double) {
            let i = min(max(times.firstIndex(where: { $0 >= t }) ?? times.count - 1, 1), times.count - 1)
            let u = min(max((t - times[i - 1]) / (times[i] - times[i - 1]), 0), 1)
            return (xs[i - 1] + u * (xs[i] - xs[i - 1]), ys[i - 1] + u * (ys[i] - ys[i - 1]))
        }
        let steps = max(Int(((to - from) / 0.001).rounded(.up)), 8)
        var (sx, sy, sxx, syy) = (0.0, 0.0, 0.0, 0.0)
        for k in 0...steps {
            let p = at(from + (to - from) * Double(k) / Double(steps))
            sx += p.0; sy += p.1; sxx += p.0 * p.0; syy += p.1 * p.1
        }
        let n = Double(steps + 1)
        return (max(sxx / n - sx * sx / (n * n), 0) + max(syy / n - sy * sy / (n * n), 0)).squareRoot() * focal * leaves
    }

    /// However shaken, this many of the steadiest frames are merged: under it a frame left out costs more in noise
    /// than its blur does (made-up bursts of eight at 1/4 s: four kept of eight lost 0.4 dB).
    public static let least = 8

    /// Which of a burst's frames are merged, their blurs known: the steadiest is the reference; with it the frames
    /// within `most` of it, and the steadiest `least` whatever their blur.
    public static func kept(_ blur: [Double], least: Int = least) -> (reference: Int, kept: [Bool])? {
        // A blur that is no number is the worst there is.
        let blur = blur.map { $0.isFinite ? $0 : Double.infinity }
        let order = blur.indices.sorted { blur[$0] < blur[$1] }
        guard let reference = order.first else { return nil }
        let limit = blur[reference] * blur[reference] + most * most
        var kept = blur.map { $0 * $0 <= limit }
        for i in order.prefix(least) { kept[i] = true }
        return (reference, kept)
    }

    /// Whether a burst has gathered enough: `wanted` frames within `most` of the steadiest, or `limit` frames shot.
    public static func enough(_ blur: [Double], wanted: Int, limit: Int) -> Bool {
        guard blur.count < limit else { return true }
        return (kept(blur, least: 0)?.kept.filter { $0 }.count ?? 0) >= wanted
    }
}
