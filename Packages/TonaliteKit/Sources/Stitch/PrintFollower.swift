// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the camera is over a print in every frame it gives (docs/PRINT.md, "The dots follow"; the owner, 2026-12-31: "the
// guide for the printed photo scan stutters quite a bit"). Finding a picture on the first photo (PrintGuide.find) is sure and
// slow: a few times a second, and late by as much. Following it from one frame to the next (PlaneTrack) is quick and
// drifts. Here every frame is followed, and each finding, for a frame gone by, puts right what the following had come to
// for that same frame: a little at a time where they nearly agree, at once where nothing was known. A finding that says
// something else altogether is believed when a second says it too. Plain Swift, tested on Linux.

import Foundation
import Still

public final class PrintFollower: @unchecked Sendable {
    /// The lens's focal length in parts of the picture's width.
    private let focal: Double
    private let lock = NSLock()

    // Of the thread that follows (`saw`).
    private var track: PlaneTrack?
    private var keyFromStart = PlaneTrack.same

    // Under `lock`.
    private var guide: PrintGuide
    /// The first photo to the frame the following began at (its "start"); nil until found.
    private var base: [Double]?
    /// The start to the newest frame.
    private var newest = PlaneTrack.same
    private var picture: Glimpse?
    /// Counted up each time the following is lost and begins again: a finding for a frame before is of no use then.
    private var run = 0
    private var found: PrintGuide.Found?
    /// The frames followed since a finding last agreed.
    private var since = 0
    /// A finding that said something else altogether, waiting for a second: the base it gives.
    private var doubt: [Double]?
    /// The picture's height over its width.
    private var tall = 0.75

    /// `focal`: of the lens, in parts of the picture's width.
    public init(guide: PrintGuide, focal: Double) { (self.guide, self.focal) = (guide, focal) }

    /// How many frames it goes on without a finding: about four seconds.
    static let patience = 120

    /// Where the newest frame is on the first photo; nil while that is not known.
    public var now: PrintGuide.Found? { lock.withLock { found } }

    // MARK: Every frame

    /// The next frame, on one thread and in their order.
    public func saw(_ g: Glimpse) {
        // At about 260 pixels across: finer says no more, and takes longer.
        var small = g
        while small.width > 300 { small = small.halved() }
        let sizes = PlaneTrack.Sizes(small)
        let before = lock.withLock { newest }
        var start = PlaneTrack.same, lost = true
        if let track, let toKey = PlaneTrack.inverse(keyFromStart) {
            // From where the last frame was.
            if let m = track.map(to: sizes, from: PlaneTrack.times(before, toKey)), m.alike > 0.5 {
                start = PlaneTrack.times(m.map, keyFromStart)
                lost = false
                if m.seen < 0.7 || m.alike < 0.75 {
                    // Little of the key is left in the picture: this frame is the key from now on.
                    self.track = PlaneTrack(sizes)
                    keyFromStart = start
                }
            }
        }
        if lost {
            track = PlaneTrack(sizes)
            keyFromStart = PlaneTrack.same
        }
        lock.withLock {
            tall = Double(g.height) / Double(g.width)
            picture = g
            newest = start
            if lost {
                run += 1
                (base, doubt, found) = (nil, nil, nil)
            } else {
                since += 1
                if since > Self.patience { base = nil }
                place()
            }
        }
    }

    // MARK: A finding

    /// Looks for the newest frame on the first photo, for as long as that takes: on a thread of its own, again and again.
    /// False where it is not found, or no frame has come since.
    @discardableResult
    public func search() -> Bool {
        guard let (g, at, run, guide) = lock.withLock({ () -> (Glimpse, [Double], Int, PrintGuide)? in
            guard let picture else { return nil }
            defer { self.picture = nil }
            return (picture, newest, self.run, self.guide)
        }) else { return false }
        guard let f = guide.find(Self.frame(g, focal: focal)), let back = f.back, let toStart = PlaneTrack.inverse(at) else { return false }
        // The first photo to the frame that was searched, from its middle in halves of its width, then to the start.
        let new = PlaneTrack.times(toStart, PlaneTrack.times(Self.fromCorner(Double(g.height) / Double(g.width)), back))
        lock.withLock {
            last = (f.closer, Self.span(f.corners))
            agree = f.agree
            guard run == self.run else { return }
            guard let base else {
                (self.base, since, doubt) = (new, 0, nil)
                return place()
            }
            if let mixed = mix(base, new) {
                (self.base, since, doubt) = (mixed, 0, nil)
            } else if let doubt, mix(doubt, new) != nil {
                (self.base, since, self.doubt) = (new, 0, nil)
            } else {
                doubt = new
            }
            place()
        }
        return true
    }

    /// A finding's own words: how much closer, for how wide a picture on the first photo.
    private var last: (closer: Double, span: Double) = (1, 1)
    private var agree = 0

    /// `old` brought a third of the way to `new`, by where each puts the corners of the newest picture; nil where they are not
    /// speaking of the same place.
    private func mix(_ old: [Double], _ new: [Double]) -> [Double]? {
        let (a, b) = (PlaneTrack.times(newest, old), PlaneTrack.times(newest, new))
        guard let toPhoto = PlaneTrack.inverse(a), let toStart = PlaneTrack.inverse(newest) else { return nil }
        let corners = [(-1.0, -tall), (1.0, -tall), (1.0, tall), (-1.0, tall)]
        var from: [(Double, Double)] = [], to: [(Double, Double)] = []
        for c in corners {
            let q = PrintSolve.apply(toPhoto, c), p = PrintSolve.apply(b, q)
            guard abs(p.0 - c.0) < 0.12, abs(p.1 - c.1) < 0.12 else { return nil }
            from.append(q)
            to.append((c.0 + 0.3 * (p.0 - c.0), c.1 + 0.3 * (p.1 - c.1)))
        }
        return PrintSolve.map(from, to).map { PlaneTrack.times(toStart, $0) }
    }

    /// `found` from what is known now. Under `lock`.
    private func place() {
        guard let base, let toCorner = PlaneTrack.inverse(Self.fromCorner(tall)) else { found = nil; return }
        let back = PlaneTrack.times(toCorner, PlaneTrack.times(newest, base))
        guard let there = PlaneTrack.inverse(back) else { found = nil; return }
        let corners = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)].map { c -> PrintGuide.Place in
            let p = PrintSolve.apply(there, c)
            return PrintGuide.Place(x: p.0, y: p.1)
        }
        let m = PrintSolve.apply(there, (0.5, 0.5)), span = Self.span(corners)
        guard span > 0.02, span < 3 else { found = nil; return }
        var f = PrintGuide.Found(corners: corners, middle: PrintGuide.Place(x: m.0, y: m.1), closer: last.closer * last.span / span, agree: agree)
        f.back = back
        found = f
    }

    private static func span(_ corners: [PrintGuide.Place]) -> Double {
        let (x, y) = (corners[1].x - corners[0].x, corners[1].y - corners[0].y)
        return max((x * x + y * y).squareRoot(), 1e-6)
    }

    /// A picture's places from its top left corner, 0 to 1 across it and down it, to those from its middle in halves of its width.
    private static func fromCorner(_ tall: Double) -> [Double] { [2, 0, -1, 0, 2 * tall, -tall, 0, 0, 1] }

    /// The small picture as the guide reads one: its light brought to a middle grey.
    static func frame(_ g: Glimpse, focal: Double) -> Frame {
        var mean: Float = 0
        for v in g.values { mean += v * v }
        let gain = 0.18 / max(mean / Float(max(g.values.count, 1)), 1e-5)
        var rgb = [UInt16](repeating: 0, count: g.values.count * 3)
        for (i, v) in g.values.enumerated() {
            let c = Picture.code(min(v * v * gain, 1))
            (rgb[3 * i], rgb[3 * i + 1], rgb[3 * i + 2]) = (c, c, c)
        }
        let camera = Intrinsics(focal: focal * Double(g.width), cx: Double(g.width) / 2, cy: Double(g.height) / 2)
        return Frame(name: "frame", lens: "follow", picture: Picture(width: g.width, height: g.height, rgb: rgb), rotation: .identity, camera: camera)
    }
}
