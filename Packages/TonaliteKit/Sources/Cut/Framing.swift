// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take framed on its people after the fact (the owner, 2026-12-27: "record open gate, but still map the path the
// centre stage camera would have taken so it can be toggled on or off in post"). The system's own Center Stage crops
// the picture as it records and never says where (docs/SENSORS.md); here the take keeps the whole frame and the camera
// writes where the people are beside it (`people.csv`, Capture's People.swift). From that file, a window on the
// picture at each moment: around everyone found, eased, held a while when they are lost, the whole frame when nobody
// is there. Kept in the clip's edit as `framing`; the compositor (Export/VideoGrade.swift's `framed`) shows the window
// in the clip's place. Off is the take as shot: nothing of the picture is lost by having it on. The web editor has
// none yet. Plain Swift, tested on Linux.

import Foundation

/// Where the people were in a take, as the camera wrote them.
public struct TakePeople: Sendable {
    public struct Box: Equatable, Sendable {
        public var kind: String
        public var x, y, w, h: Double
        public init(kind: String, x: Double, y: Double, w: Double, h: Double) { (self.kind, self.x, self.y, self.w, self.h) = (kind, x, y, w, h) }
    }

    /// Each time the detector spoke, seconds into the movie, rising, and what it found then (none: nobody), in
    /// shares of the sensor's frame as recorded, from the top left.
    public var times: [Double]
    public var found: [[Box]]

    public enum Failure: Error, CustomStringConvertible {
        case unreadable(String)
        public var description: String { switch self { case .unreadable(let s): "the take's people can't be read: \(s)" } }
    }

    public init(times: [Double], found: [[Box]]) { (self.times, self.found) = (times, found) }

    /// From the texts of `people.csv` and `frames.csv` (whose `t` and `movie` put the detector's clock on the movie's).
    public init(people: String, frames: String) throws {
        func table(_ text: String) -> (header: [String], rows: [[Substring]]) {
            let lines = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") && !$0.isEmpty }
            guard let head = lines.first else { return ([], []) }
            return (head.split(separator: ",").map(String.init), lines.dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) })
        }
        let p = table(people), f = table(frames)
        func column(_ h: [String], _ name: String) throws -> Int {
            guard let i = h.firstIndex(of: name) else { throw Failure.unreadable("no column \(name)") }
            return i
        }
        let (ft, fm) = (try column(f.header, "t"), try column(f.header, "movie"))
        var clock: [(host: Double, movie: Double)] = []
        for r in f.rows where r.count > max(ft, fm) {
            if let h = Double(r[ft]), let m = Double(r[fm]) { clock.append((h, m)) }
        }
        clock.sort { $0.host < $1.host }
        guard clock.count >= 2 else { throw Failure.unreadable("fewer than two frames") }
        /// A host time on the movie's clock, between the frames' in proportion; nil outside the take.
        func movie(_ host: Double) -> Double? {
            guard host >= clock[0].host - 0.1, host <= clock[clock.count - 1].host + 0.1 else { return nil }
            var lo = 0, hi = clock.count - 1
            while hi - lo > 1 { let mid = (lo + hi) / 2; if clock[mid].host <= host { lo = mid } else { hi = mid } }
            let span = clock[hi].host - clock[lo].host
            return clock[lo].movie + (span > 0 ? (host - clock[lo].host) / span : 0) * (clock[hi].movie - clock[lo].movie)
        }
        let (t, kind, x, y, w, h) = (try column(p.header, "t"), try column(p.header, "kind"), try column(p.header, "x"),
                                     try column(p.header, "y"), try column(p.header, "w"), try column(p.header, "h"))
        var at: [Double: [Box]] = [:]
        for r in p.rows where r.count > max(t, kind) {
            guard let host = Double(r[t]), let m = movie(host) else { continue }
            var boxes = at[m] ?? []
            if r.count > max(x, y, w, h), !r[kind].isEmpty,
               let bx = Double(r[x]), let by = Double(r[y]), let bw = Double(r[w]), let bh = Double(r[h]), bw > 0, bh > 0 {
                boxes.append(Box(kind: String(r[kind]), x: bx, y: by, w: bw, h: bh))
            }
            at[m] = boxes
        }
        times = at.keys.sorted()
        found = times.map { at[$0] ?? [] }
    }

    /// How many of the times had someone.
    public var timesWithSomeone: Int { found.filter { !$0.isEmpty }.count }
}

/// A clip framed on its people: a window on the stored picture (before its rotation) at each sample, of the picture's
/// own shape, shown in the picture's place.
public struct Framing: Codable, Equatable, Sendable {
    /// The samples' times, seconds into the clip, rising and evenly apart.
    public var times: [Double]
    /// The window's centre, shares of the picture's width and height, from the top left.
    public var cx: [Float]
    public var cy: [Float]
    /// The window's side, a share of the picture's (the same across and down); 1 is the whole picture.
    public var size: [Float]
    /// What it was made with: how much of the window the people take (`closeness`), and the easing (`seconds`).
    public var closeness: Double
    public var seconds: Double

    /// The people take this share of the window's side unless asked otherwise; the range offered.
    public static let closenessDefault = 0.55
    public static let closenessRange = 0.3...0.85
    /// The easing, a Gaussian's sigma in seconds.
    public static let secondsDefault = 1.0
    /// The smallest window: the picture enlarged four times across, as far as its detail holds.
    public static let least = 0.25
    /// How long a window stays where its people were last seen before it opens to the whole frame.
    public static let hold = 1.5
    /// Samples a second.
    public static let rate = 15.0

    public init(times: [Double], cx: [Float], cy: [Float], size: [Float], closeness: Double = Framing.closenessDefault,
                seconds: Double = Framing.secondsDefault) {
        (self.times, self.cx, self.cy, self.size, self.closeness, self.seconds) = (times, cx, cy, size, closeness, seconds)
    }

    /// What is framed of what was found at one time: everyone, a face widened to its head and shoulders (the
    /// detector's face is the face alone), in shares of the sensor's frame. None where nobody is.
    static func subject(_ boxes: [TakePeople.Box]) -> (x0: Double, y0: Double, x1: Double, y1: Double)? {
        // People first; an animal only where no person is.
        let people = boxes.filter { ["face", "body", "fullBody"].contains($0.kind) }
        let chosen = people.isEmpty ? boxes : people
        guard !chosen.isEmpty else { return nil }
        var (x0, y0, x1, y1) = (1.0, 1.0, 0.0, 0.0)
        for b in chosen {
            // A face's box is as wide as the face: its shoulders reach about one face further each way. Which way
            // is down is not known here (the sensor's frame is not turned), so it grows the same all round.
            let grow = b.kind == "face" ? 1.0 : 0.0
            x0 = min(x0, b.x - grow * b.w); x1 = max(x1, b.x + b.w + grow * b.w)
            y0 = min(y0, b.y - grow * b.h); y1 = max(y1, b.y + b.h + grow * b.h)
        }
        return (max(x0, 0), max(y0, 0), min(x1, 1), min(y1, 1))
    }

    /// The framing of a take's film, `length` seconds long. `film` and `sensor` are the film's and the sensor's sizes
    /// in pixels: the film is the sensor's picture cropped about its middle, or scaled where it is smaller by a
    /// quarter or more (a half-size develop), as the steadying reads it (MotionSteadying.swift). Nil where the take
    /// never had anybody.
    public static func from(people: TakePeople, length: Double, film: (Int, Int), sensor: (Int, Int),
                            closeness: Double = Framing.closenessDefault, seconds: Double = Framing.secondsDefault) -> Framing? {
        guard people.timesWithSomeone > 0, length > 0 else { return nil }
        let close = min(max(closeness, closenessRange.lowerBound), closenessRange.upperBound)
        // The sensor's shares to the film's.
        let ratio = Double(film.0) / Double(max(sensor.0, 1))
        let scale = ratio < 0.75 ? ratio : 1
        let kx = Double(sensor.0) * scale / Double(max(film.0, 1)), ky = Double(sensor.1) * scale / Double(max(film.1, 1))
        func toFilm(_ v: Double, _ k: Double) -> Double { min(max((v - 0.5) * k + 0.5, 0), 1) }
        // What each of the detector's times asks for: a centre and a side.
        struct Want { var cx, cy, side: Double }
        let whole = Want(cx: 0.5, cy: 0.5, side: 1)
        let wants: [Want?] = people.found.map { boxes in
            guard let s = subject(boxes) else { return nil }
            let (x0, x1, y0, y1) = (toFilm(s.x0, kx), toFilm(s.x1, kx), toFilm(s.y0, ky), toFilm(s.y1, ky))
            // The window has the picture's shape, so its side is a share both ways: wide enough for the wider.
            let side = min(max(max(x1 - x0, y1 - y0) / close, least), 1)
            return Want(cx: (x0 + x1) / 2, cy: (y0 + y1) / 2, side: side)
        }
        // On an even clock: at each sample the latest the detector said; its people's last place for `hold` after
        // they are lost, then the whole frame. Before the detector's first word, its first.
        let n = max(Int((length * rate).rounded(.up)) + 1, 2)
        let times = (0..<n).map { Double($0) / rate }
        var cx = [Double](repeating: 0.5, count: n), cy = cx, side = [Double](repeating: 1, count: n)
        var k = 0
        var last: (want: Want, at: Double)?
        for i in 0..<n {
            while k < people.times.count, people.times[k] <= times[i] {
                if let w = wants[k] { last = (w, people.times[k]) }
                k += 1
            }
            var w = whole
            if let l = last, times[i] - l.at <= hold { w = l.want }
            else if last == nil, let first = wants.first(where: { $0 != nil }), let f = first,
                    let lead = people.times.first, lead - times[i] <= hold { w = f }
            (cx[i], cy[i], side[i]) = (w.cx, w.cy, w.side)
        }
        // Eased: the centre, and the side by its logarithm (a zoom is even in ratios).
        let sigma = max(seconds, 0) * rate
        let sx = Steadying.smooth(cx, sigma: sigma), sy = Steadying.smooth(cy, sigma: sigma)
        let ss = Steadying.smooth(side.map { log($0) }, sigma: sigma).map { min(max(exp($0), least), 1) }
        // The window stays on the picture.
        let fx = (0..<n).map { Float(min(max(sx[$0], ss[$0] / 2), 1 - ss[$0] / 2)) }
        let fy = (0..<n).map { Float(min(max(sy[$0], ss[$0] / 2), 1 - ss[$0] / 2)) }
        return Framing(times: times, cx: fx, cy: fy, size: ss.map { Float($0) }, closeness: close, seconds: seconds)
    }

    /// The window at `time` seconds into the clip, between the samples in proportion: its centre and side.
    public func window(at time: Double) -> (cx: Double, cy: Double, size: Double) {
        guard let last = times.indices.last, cx.count == times.count, cy.count == times.count, size.count == times.count else { return (0.5, 0.5, 1) }
        func at(_ i: Int) -> (Double, Double, Double) { (Double(cx[i]), Double(cy[i]), Double(size[i])) }
        if time <= times[0] { return at(0) }
        if time >= times[last] { return at(last) }
        var lo = 0, hi = last
        while hi - lo > 1 { let mid = (lo + hi) / 2; if times[mid] <= time { lo = mid } else { hi = mid } }
        let f = (time - times[lo]) / max(times[hi] - times[lo], 1e-9)
        let (a, b) = (at(lo), at(hi))
        return (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f, a.2 + (b.2 - a.2) * f)
    }

    /// The closest the window comes: the most the picture is enlarged.
    public var mostEnlarged: Double { 1 / Double(max(size.min() ?? 1, Float(Framing.least))) }
}
