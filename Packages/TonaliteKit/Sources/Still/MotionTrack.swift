// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's motion over a panorama (docs/PANORAMA.md, "The motion"): Core Motion's attitude a hundred times a
// second, as `motion.csv` keeps it beside the frames (Capture's MotionLog writes it), and from it where the back camera
// looked at any time and how fast it turned. The app reads it while the panorama is taken; the merge, here or on the
// server, may read it again from the file: the frames' rotations in `panorama.json` are these, at each frame's time.
// Plain Swift, tested on Linux.

import Foundation

public struct MotionTrack: Sendable {
    public struct Sample: Sendable, Equatable {
        /// Seconds on the host clock, the frames' own.
        public var time: Double
        /// World → the back camera (Rotation.swift).
        public var rotation: Rotation
        /// How fast the phone turns, radians a second.
        public var speed: Double

        public init(time: Double, rotation: Rotation, speed: Double) { (self.time, self.rotation, self.speed) = (time, rotation, speed) }
    }

    public private(set) var samples: [Sample] = []
    /// The most samples kept, the oldest dropped first: a minute of them while a panorama is taken.
    public var capacity: Int

    public init(capacity: Int = 6000) { self.capacity = capacity }

    public var isEmpty: Bool { samples.isEmpty }

    /// A sample as Core Motion gives it: the attitude's quaternion, gravity in the phone's axes (which says which way
    /// round the attitude reads: `PanoramaGuide.worldToPhone`), and the rotation rate (radians a second).
    public mutating func add(time: Double, quaternion q: (w: Double, x: Double, y: Double, z: Double),
                             gravity: (Double, Double, Double), rate: (Double, Double, Double)) {
        let phone = PanoramaGuide.worldToPhone(attitude: Rotation(quaternion: q).m, gravity: gravity)
        add(Sample(time: time, rotation: PanoramaGuide.camera(worldToPhone: phone),
                   speed: (rate.0 * rate.0 + rate.1 * rate.1 + rate.2 * rate.2).squareRoot()))
    }

    public mutating func add(_ s: Sample) {
        // In order: a sample older than the last is dropped (Core Motion's are in order; a file's may repeat a row).
        if let last = samples.last, s.time <= last.time { return }
        samples.append(s)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    /// The first sample at or after `time`.
    private func index(after time: Double) -> Int {
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Where the back camera looked at `time`: between the two samples around it, along the shortest turn; the
    /// nearest sample's within `reach` seconds beyond either end; else nil.
    public func rotation(at time: Double, reach: Double = 0.1) -> Rotation? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if time <= first.time { return first.time - time <= reach ? first.rotation : nil }
        if time >= last.time { return time - last.time <= reach ? last.rotation : nil }
        let i = index(after: time)
        let a = samples[i - 1], b = samples[i]
        // A gap in the samples (the app in the background) is not bridged.
        guard b.time - a.time <= max(reach, 0.05) else { return abs(time - a.time) < abs(time - b.time) ? a.rotation : b.rotation }
        return a.rotation.towards(b.rotation, (time - a.time) / max(b.time - a.time, 1e-9))
    }

    /// The moment to draw over the camera's preview for, at `now` (the host clock): the middle of the exposure of the
    /// newest frame the camera handed over (`frame`: when its exposure began and how long it lasted), since the preview
    /// shows that frame about then. What is drawn for the motion's newest reading instead runs ahead of the picture as
    /// the phone turns, by the camera's delay, and falls back when it stops. With no frame, or one older than a quarter
    /// of a second (the camera busy or stopped while the preview goes on), `usual` seconds before `now`. `later` moves
    /// the moment (seconds; set on a phone by eye, if the points lead or trail the picture).
    public static func shownMoment(now: Double, frame: (time: Double, exposureSeconds: Double)?, later: Double = 0,
                                   usual: Double = 0.07) -> Double {
        if let frame {
            let middle = frame.time + max(0, frame.exposureSeconds) / 2
            if middle <= now, now - middle < 0.25 { return middle + later }
        }
        return now - usual + later
    }

    /// The fastest the phone turned from `start` to `end` (radians a second), by its gyroscope; nil with no sample
    /// within a twentieth of a second of the span.
    public func speed(from start: Double, to end: Double) -> Double? {
        var fastest: Double?
        var i = max(0, index(after: start) - 1)
        while i < samples.count, samples[i].time <= end + 0.05 {
            if samples[i].time >= start - 0.05 { fastest = max(fastest ?? 0, samples[i].speed) }
            i += 1
        }
        return fastest
    }

    /// How far the camera turned from `start` to `end`, radians: what a frame exposed over that span is blurred by.
    public func turned(from start: Double, to end: Double) -> Double? {
        guard let a = rotation(at: start), let b = rotation(at: end) else { return nil }
        return (b * a.transposed).angle
    }

    // MARK: motion.csv

    public static let fileName = "motion.csv"

    /// The columns `motion.csv` is read by (Capture's MotionLog writes more: the attitude's angles, the acceleration).
    static let needed = ["t", "qw", "qx", "qy", "qz", "rot_x", "rot_y", "rot_z", "grav_x", "grav_y", "grav_z"]

    public static func read(_ url: URL) throws -> MotionTrack {
        parse(String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    /// `motion.csv`'s text: comment lines (`#`), the columns' names, then a row a sample. A row that does not read is
    /// skipped; a file without the columns needed gives no samples.
    public static func parse(_ text: String) -> MotionTrack {
        var track = MotionTrack(capacity: .max)
        var at: [Int]?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") { continue }
            let cells = line.split(separator: ",", omittingEmptySubsequences: false)
            guard let at else {
                let names = cells.map { $0.trimmingCharacters(in: .whitespaces) }
                let found = needed.compactMap { names.firstIndex(of: $0) }
                guard found.count == needed.count else { return track }
                at = found
                continue
            }
            let v = at.compactMap { $0 < cells.count ? Double(cells[$0].trimmingCharacters(in: .whitespaces)) : nil }
            guard v.count == needed.count else { continue }
            track.add(time: v[0], quaternion: (v[1], v[2], v[3], v[4]), gravity: (v[8], v[9], v[10]), rate: (v[5], v[6], v[7]))
        }
        return track
    }

    /// A row of `motion.csv` for a phone whose attitude (world → phone) is `phone`, turning at `rate` about its own
    /// axes: for a stand-in phone (the simulator's) and tests. The attitude is written as the quaternion of the phone's
    /// axes in the world, as Core Motion's is read here.
    public static func row(time: Double, worldToPhone phone: Rotation, rate: (Double, Double, Double) = (0, 0, 0)) -> String {
        let r = phone.transposed.m
        // The quaternion of a rotation matrix (the trace's branch, or the largest diagonal's).
        var q = (w: 1.0, x: 0.0, y: 0.0, z: 0.0)
        let trace = r[0] + r[4] + r[8]
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            q = (s / 4, (r[7] - r[5]) / s, (r[2] - r[6]) / s, (r[3] - r[1]) / s)
        } else if r[0] > r[4], r[0] > r[8] {
            let s = (1 + r[0] - r[4] - r[8]).squareRoot() * 2
            q = ((r[7] - r[5]) / s, s / 4, (r[1] + r[3]) / s, (r[2] + r[6]) / s)
        } else if r[4] > r[8] {
            let s = (1 + r[4] - r[0] - r[8]).squareRoot() * 2
            q = ((r[2] - r[6]) / s, (r[1] + r[3]) / s, s / 4, (r[5] + r[7]) / s)
        } else {
            let s = (1 + r[8] - r[0] - r[4]).squareRoot() * 2
            q = ((r[3] - r[1]) / s, (r[2] + r[6]) / s, (r[5] + r[7]) / s, s / 4)
        }
        let g = phone.apply((0, 0, -1))
        let v = [q.w, q.x, q.y, q.z, 0, 0, 0, rate.0, rate.1, rate.2, g.0, g.1, g.2, 0, 0, 0]
        return String(format: "%.6f", time) + v.map { String(format: ",%.9g", $0) }.joined()
    }

    /// The names of the columns `row` writes, as Capture's MotionLog names its own.
    public static let columns = ["t", "qw", "qx", "qy", "qz", "roll", "pitch", "yaw", "rot_x", "rot_y", "rot_z",
                                 "grav_x", "grav_y", "grav_z", "acc_x", "acc_y", "acc_z"]
}
