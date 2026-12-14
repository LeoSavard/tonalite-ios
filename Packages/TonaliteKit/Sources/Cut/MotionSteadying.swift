// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take steadied by the phone's own motion (docs/VIDEO-EDITOR.md, "Steadying by the phone's motion"): the camera
// writes, beside each take, Core Motion's attitude a hundred times a second (`motion.csv`) and each frame's capture
// time, its time in the movie and the camera's intrinsics (`frames.csv`), on one clock (Capture's Motion.swift). From
// them, where the camera looked at each frame; that path smoothed; and each frame turned from where it looked to where
// the smooth path looks: a homography of the picture, which undoes turns and tilts about all three axes, the roll
// included, as a shift measured on the picture cannot. Plain Swift, tested on Linux.
//
// The phone's axes to the picture's were fitted on two of the owner's takes (2026-12-13): the picture's x is the
// phone's -y, its y the phone's -x, the lens looking out of the back (-z): the sensor's own landscape, the phone's top
// to the left. Vision's shifts between frames matched the motion's prediction within 1.6 pixels a frame (a sharp take
// at 60 fps), the motion's samples best taken at the frames' own times (0 ms; -7 ms on a dark one).

import Foundation

/// A rotation as a unit quaternion (w, x, y, z).
public struct Quaternion: Equatable, Sendable {
    public var w, x, y, z: Double

    public init(w: Double, x: Double, y: Double, z: Double) { (self.w, self.x, self.y, self.z) = (w, x, y, z) }

    public static let identity = Quaternion(w: 1, x: 0, y: 0, z: 0)

    var normalised: Quaternion {
        let n = (w * w + x * x + y * y + z * z).squareRoot()
        return n > 0 ? Quaternion(w: w / n, x: x / n, y: y / n, z: z / n) : .identity
    }

    func dot(_ o: Quaternion) -> Double { w * o.w + x * o.x + y * o.y + z * o.z }

    /// Between `a` and `b`, `t` of the way, along the shorter arc.
    static func slerp(_ a: Quaternion, _ b0: Quaternion, _ t: Double) -> Quaternion {
        var b = b0
        var c = a.dot(b)
        if c < 0 { b = Quaternion(w: -b.w, x: -b.x, y: -b.y, z: -b.z); c = -c }
        if c > 0.9995 {
            return Quaternion(w: a.w + (b.w - a.w) * t, x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, z: a.z + (b.z - a.z) * t).normalised
        }
        let theta = acos(c), s = sin(theta)
        let ka = sin((1 - t) * theta) / s, kb = sin(t * theta) / s
        return Quaternion(w: ka * a.w + kb * b.w, x: ka * a.x + kb * b.x, y: ka * a.y + kb * b.y, z: ka * a.z + kb * b.z)
    }

    /// The rotation's matrix, row-major: v' = M v.
    public var matrix: [Double] {
        let (w, x, y, z) = (self.w, self.x, self.y, self.z)
        return [1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y),
                2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x),
                2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)]
    }

    /// The rotation of a matrix (row-major, a rotation).
    public init(matrix m: [Double]) {
        let trace = m[0] + m[4] + m[8]
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            self.init(w: s / 4, x: (m[7] - m[5]) / s, y: (m[2] - m[6]) / s, z: (m[3] - m[1]) / s)
        } else if m[0] > m[4] && m[0] > m[8] {
            let s = (1 + m[0] - m[4] - m[8]).squareRoot() * 2
            self.init(w: (m[7] - m[5]) / s, x: s / 4, y: (m[1] + m[3]) / s, z: (m[2] + m[6]) / s)
        } else if m[4] > m[8] {
            let s = (1 + m[4] - m[0] - m[8]).squareRoot() * 2
            self.init(w: (m[2] - m[6]) / s, x: (m[1] + m[3]) / s, y: s / 4, z: (m[5] + m[7]) / s)
        } else {
            let s = (1 + m[8] - m[0] - m[4]).squareRoot() * 2
            self.init(w: (m[3] - m[1]) / s, x: (m[2] + m[6]) / s, y: (m[5] + m[7]) / s, z: s / 4)
        }
        self = normalised
    }
}

/// 3 × 3 matrices, row-major.
enum M3 {
    static func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        var c = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { c[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j] } }
        return c
    }

    static func transpose(_ a: [Double]) -> [Double] { [a[0], a[3], a[6], a[1], a[4], a[7], a[2], a[5], a[8]] }

    static func apply(_ a: [Double], _ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (a[0] * v.0 + a[1] * v.1 + a[2] * v.2, a[3] * v.0 + a[4] * v.1 + a[5] * v.2, a[6] * v.0 + a[7] * v.1 + a[8] * v.2)
    }
}

/// A take's motion and frames, as the camera wrote them.
public struct TakeMotion: Sendable {
    /// Core Motion's samples: host time, the phone's attitude (world ← phone).
    public var times: [Double]
    public var attitudes: [Quaternion]
    /// Each frame written: its time in the movie and its capture time on the host clock.
    public var movieTimes: [Double]
    public var hostTimes: [Double]
    /// The camera's intrinsics in the sensor's pixels (the median of the frames'), and the sensor's size.
    public var focal: Double
    public var centre: (Double, Double)
    public var sensor: (Int, Int)

    public enum Failure: Error, CustomStringConvertible {
        case unreadable(String)
        public var description: String { switch self { case .unreadable(let s): "the take's motion can't be read: \(s)" } }
    }

    /// From the texts of `motion.csv` and `frames.csv`, and the sensor's size (`stats.json`'s `captureSize`).
    public init(motion: String, frames: String, sensor: (Int, Int)) throws {
        func table(_ text: String) -> (header: [String], rows: [[Substring]]) {
            let lines = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") && !$0.isEmpty }
            guard let head = lines.first else { return ([], []) }
            return (head.split(separator: ",").map(String.init), lines.dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) })
        }
        let m = table(motion), f = table(frames)
        func column(_ h: [String], _ name: String) throws -> Int {
            guard let i = h.firstIndex(of: name) else { throw Failure.unreadable("no column \(name)") }
            return i
        }
        let (t, qw, qx, qy, qz) = (try column(m.header, "t"), try column(m.header, "qw"), try column(m.header, "qx"),
                                   try column(m.header, "qy"), try column(m.header, "qz"))
        var times: [Double] = [], attitudes: [Quaternion] = []
        for r in m.rows where r.count > qz {
            guard let a = Double(r[t]), let w = Double(r[qw]), let x = Double(r[qx]), let y = Double(r[qy]), let z = Double(r[qz]) else { continue }
            times.append(a); attitudes.append(Quaternion(w: w, x: x, y: y, z: z).normalised)
        }
        let (ft, fm, fx, cx, cy) = (try column(f.header, "t"), try column(f.header, "movie"), try column(f.header, "fx"),
                                    try column(f.header, "cx"), try column(f.header, "cy"))
        var movie: [Double] = [], host: [Double] = [], focals: [Double] = [], cxs: [Double] = [], cys: [Double] = []
        for r in f.rows where r.count > max(fm, cy) {
            guard let mt = Double(r[fm]), let ht = Double(r[ft]) else { continue }
            movie.append(mt); host.append(ht)
            if let a = Double(r[fx]), let b = Double(r[cx]), let c = Double(r[cy]) { focals.append(a); cxs.append(b); cys.append(c) }
        }
        guard times.count >= 2 else { throw Failure.unreadable("fewer than two motion samples") }
        guard movie.count >= 2 else { throw Failure.unreadable("fewer than two frames") }
        guard !focals.isEmpty else { throw Failure.unreadable("no intrinsics") }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let order = movie.indices.sorted { movie[$0] < movie[$1] }
        self.times = times
        self.attitudes = attitudes
        movieTimes = order.map { movie[$0] }
        hostTimes = order.map { host[$0] }
        focal = median(focals)
        centre = (median(cxs), median(cys))
        self.sensor = sensor
    }

    /// The host time of a time in the movie, between the frames' in proportion.
    public func host(_ movie: Double) -> Double {
        let n = movieTimes.count
        if movie <= movieTimes[0] { return hostTimes[0] + movie - movieTimes[0] }
        if movie >= movieTimes[n - 1] { return hostTimes[n - 1] + movie - movieTimes[n - 1] }
        var lo = 0, hi = n - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if movieTimes[mid] <= movie { lo = mid } else { hi = mid } }
        return hostTimes[lo] + (movie - movieTimes[lo]) / (movieTimes[hi] - movieTimes[lo]) * (hostTimes[hi] - hostTimes[lo])
    }

    /// The phone's attitude at a host time, between samples along the shorter arc.
    public func attitude(_ t: Double) -> Quaternion {
        let n = times.count
        if t <= times[0] { return attitudes[0] }
        if t >= times[n - 1] { return attitudes[n - 1] }
        var lo = 0, hi = n - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if times[mid] <= t { lo = mid } else { hi = mid } }
        return Quaternion.slerp(attitudes[lo], attitudes[hi], (t - times[lo]) / (times[hi] - times[lo]))
    }

    /// The picture's axes from the phone's (camera ← phone): x the phone's -y, y its -x, the lens along -z.
    public static let cameraFromPhone: [Double] = [0, -1, 0, -1, 0, 0, 0, 0, -1]

    /// Where the camera looked at a time in the movie (world ← camera).
    public func camera(atMovie t: Double, offset: Double = 0) -> [Double] {
        M3.mul(attitude(host(t) + offset).matrix, M3.transpose(Self.cameraFromPhone))
    }
}

extension Steadying {
    /// A take steadied by its motion, for a film of `width` × `height` pixels: the sensor's picture cropped about its
    /// middle, or scaled where the film is smaller by half or more (a half-size develop). Each frame of the movie (at
    /// `movieTimes`) turned to the camera's path smoothed over `seconds` (a Gaussian's sigma), the picture enlarged so
    /// that the turned frames cover it for nine frames in ten, up to `Steadying.margin`; a frame turned further is
    /// turned only as far as covers it.
    public static func from(motion: TakeMotion, movieTimes: [Double], width: Int, height: Int, seconds: Double = 0.6,
                            offset: Double = 0) -> Steadying {
        let n = movieTimes.count
        guard n > 1 else { return Steadying(times: movieTimes, dx: [Float](repeating: 0, count: n), dy: [Float](repeating: 0, count: n), zoom: 1) }
        // The film's pixels from the sensor's.
        let ratio = Double(width) / Double(motion.sensor.0)
        let scale = ratio < 0.75 ? ratio : 1
        let ox = (Double(motion.sensor.0) * scale - Double(width)) / 2, oy = (Double(motion.sensor.1) * scale - Double(height)) / 2
        let f = motion.focal * scale
        let c = (motion.centre.0 * scale - ox, motion.centre.1 * scale - oy)
        // Where the camera looked, and that path smoothed (the mean of the nearby, weighed, along one hemisphere).
        let looked = movieTimes.map { Quaternion(matrix: motion.camera(atMovie: $0, offset: offset)) }
        let rate = Double(n - 1) / max(movieTimes[n - 1] - movieTimes[0], 1e-6)
        let sigma = max(0.5, seconds * rate), reach = Int((3 * sigma).rounded(.up))
        // Near either end the window narrows to stay even about the frame, so that a pan keeps its course there.
        let smooth: [Quaternion] = (0..<n).map { i in
            var s = Quaternion(w: 0, x: 0, y: 0, z: 0)
            let r = min(reach, i, n - 1 - i)
            for k in (i - r)...(i + r) {
                let wgt = exp(-Double((k - i) * (k - i)) / (2 * sigma * sigma))
                var q = looked[k]
                if q.dot(looked[i]) < 0 { q = Quaternion(w: -q.w, x: -q.x, y: -q.y, z: -q.z) }
                s = Quaternion(w: s.w + wgt * q.w, x: s.x + wgt * q.x, y: s.y + wgt * q.y, z: s.z + wgt * q.z)
            }
            return s.normalised
        }
        // Each frame's turn, in the camera's axes: from where it looked to where the smooth path looks.
        let turns = (0..<n).map { M3.mul(M3.transpose(looked[$0].matrix), smooth[$0].matrix) }
        let w = Double(width), h = Double(height)
        /// The homography from a pixel of the steadied picture (enlarged by `zoom`) to the frame's, for a turn.
        func homography(_ turn: [Double], zoom: Double) -> [Double] {
            // Steadied pixel → its direction (through the enlargement about the middle) → turned → the frame's pixel.
            let kinv: [Double] = [1 / (f * zoom), 0, -(w / 2) / (f * zoom) - (c.0 - w / 2) / f,
                                  0, 1 / (f * zoom), -(h / 2) / (f * zoom) - (c.1 - h / 2) / f,
                                  0, 0, 1]
            let k: [Double] = [f, 0, c.0, 0, f, c.1, 0, 0, 1]
            return M3.mul(k, M3.mul(turn, kinv))
        }
        func covers(_ hm: [Double]) -> Bool {
            for (x, y) in [(0.0, 0.0), (w, 0), (0, h), (w, h), (w / 2, 0), (w / 2, h), (0, h / 2), (w, h / 2)] {
                let p = M3.apply(hm, (x, y, 1))
                guard p.2 > 0 else { return false }
                let u = p.0 / p.2, v = p.1 / p.2
                let slack = 1e-6 * w
                if u < -slack || v < -slack || u > w + slack || v > h + slack { return false }
            }
            return true
        }
        /// The least enlargement that covers a frame's whole turn.
        func needed(_ turn: [Double]) -> Double {
            var lo = 1.0, hi = 1 + 2 * Double(margin)
            if covers(homography(turn, zoom: lo)) { return lo }
            if !covers(homography(turn, zoom: hi)) { return hi + 1 }
            for _ in 0..<20 { let mid = (lo + hi) / 2; if covers(homography(turn, zoom: mid)) { hi = mid } else { lo = mid } }
            return hi
        }
        let needs = turns.map(needed).sorted()
        let zoom = min(1 + 2 * Double(margin), max(1, needs[min(n - 1, n * 9 / 10)]))
        // Each frame's turn, as far as the enlargement allows.
        var homographies: [Float] = []
        homographies.reserveCapacity(n * 9)
        for turn in turns {
            var hm = homography(turn, zoom: zoom)
            if !covers(hm) {
                let q = Quaternion(matrix: turn)
                var lo = 0.0, hi = 1.0
                for _ in 0..<20 {
                    let mid = (lo + hi) / 2
                    if covers(homography(Quaternion.slerp(.identity, q, mid).matrix, zoom: zoom)) { lo = mid } else { hi = mid }
                }
                hm = homography(Quaternion.slerp(.identity, q, lo).matrix, zoom: zoom)
            }
            homographies += hm.map { Float($0) }
        }
        var s = Steadying(times: movieTimes, dx: [Float](repeating: 0, count: n), dy: [Float](repeating: 0, count: n), zoom: Float(zoom))
        s.homographies = homographies
        s.size = [width, height]
        return s
    }

    /// The homography at a time in the clip (the nearest analysed frame's): from a pixel of the steadied picture to
    /// the frame's, both y down, in the film's pixels; nil for a steadying by shifts.
    public func homography(at time: Double) -> [Float]? {
        guard let hs = homographies, !times.isEmpty, hs.count == times.count * 9 else { return nil }
        var lo = 0, hi = times.count - 1
        if time <= times[0] { hi = 0 } else if time >= times[hi] { lo = hi } else {
            while hi - lo > 1 { let mid = (lo + hi) / 2; if times[mid] <= time { lo = mid } else { hi = mid } }
        }
        let k = abs(times[lo] - time) <= abs(times[hi] - time) ? lo : hi
        return Array(hs[k * 9..<(k * 9 + 9)])
    }
}
