// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where each frame looked, refined on the pictures themselves (docs/PANORAMA.md, "Alignment"). The phone's motion (or
// the lenses' calibration) says roughly; each frame is then turned, a fraction of a degree at a time, until its
// luminance matches the frames already placed where they overlap (their normalised correlation in small tiles, which a
// frame's own brightness and its corners' fall-off barely move: the fall-off is nearly flat across a tile). From the frame the others overlap most, outwards. Small pictures
// first, then larger ones. Plain Swift, tested on Linux.

import Foundation
import Still

/// A frame to merge.
public struct Frame: Sendable {
    public var name: String
    /// The lens, for its corners' fall-off: frames of one lens share it.
    public var lens: String
    public var picture: Picture
    /// World → camera (Rotation.swift); refined by `Align`.
    public var rotation: Rotation
    public var camera: Intrinsics
    /// How much this frame counts where frames overlap: a finer one more.
    public var priority: Float = 1
    /// The light it recorded against the reference frame's (seconds × ISO, over the gain its file states), as a log, where it is known: its
    /// picture is as its own exposure made it, 1 the sensor's white, and its gain begins from this. 0, the
    /// reference's own, or a picture brought to it already.
    public var exposure = 0.0
    /// The stops over its picture's values the editor opens it at, by itself: what its file states of its gain (`Merge.opens`).
    public var opens = Merge.editorExposure
    /// Its luminance, smaller and smaller, for the alignment and the exposure fit.
    public var levels: [Luminance]

    /// The lens's distortion and what is left after it (Lens.swift): none until `Adjust` finds them.
    public var distortion = Distortion.none
    public var warp: Warp?
    /// Where the camera stood for this frame, if `Adjust` found that it moved between frames (Lens.swift): nil, where
    /// it stood for the others.
    public var stand: Stand?

    /// A frame's outermost pixels are left out of every merge: the develop has no neighbours to make their colours
    /// from, and they come out fringed (a thin yellow line along the frames' edges of a real panorama, 2026-12-22).
    public static let edge = 2.0

    public init(name: String, lens: String, picture: Picture, rotation: Rotation, camera: Intrinsics) {
        (self.name, self.lens, self.picture, self.rotation, self.camera) = (name, lens, picture, rotation, camera)
        levels = Luminance.levels(picture)
    }

    /// A frame with no picture in it, only its size: where it looks and where its corners are can be asked of it, and
    /// nothing that reads a pixel.
    init(outline name: String, lens: String, width: Int, height: Int, rotation: Rotation, camera: Intrinsics) {
        (self.name, self.lens, self.rotation, self.camera) = (name, lens, rotation, camera)
        picture = Picture(outline: width, height)
        levels = []
    }

    /// Matched on `small`, the same picture read smaller (its own decode, filtered as the decoder filters): its levels
    /// in this picture's pixels. A merge read large places best matched at about the size it was designed for: the
    /// trees' 39 photos read at 56 % matched on their own levels left nine of them misplaced, and read at 25 % none.
    public mutating func match(on small: Picture) {
        let k = Double(picture.width) / Double(small.width)
        levels = Luminance.levels(small).map { Luminance(width: $0.width, height: $0.height, scale: $0.scale * k, values: $0.values) }
    }

    /// The same frame with its picture `factor` times smaller each way (`Picture.reduced`), for a merge written that
    /// much smaller than its frames: its camera, its warp and where it looks unchanged. It keeps no luminance levels:
    /// it is for rendering alone.
    func reduced(by factor: Int, mapped: Bool) -> Frame {
        guard factor > 1, picture.width / factor >= 2, picture.height / factor >= 2 else { return self }
        var out = self
        out.picture = picture.reduced(by: factor, mapped: mapped)
        out.camera = camera.scaled(1 / Double(factor))
        out.warp = warp?.reduced(by: Double(factor))
        out.levels = []
        return out
    }

    /// The pixel a world direction falls on, in the full picture; nil behind the camera or beyond what its lens draws.
    @inline(__always)
    func project(_ d: (Double, Double, Double), rotation r: Rotation? = nil) -> (Double, Double)? {
        guard let from = Frame.seen(d, from: stand) else { return nil }
        // The frame's own rotation read where it is: a copy of it is a count kept on its array, for every pixel.
        let v: (Double, Double, Double)
        if let r { v = r.apply(from) } else { v = rotation.apply(from) }
        guard var p = Frame.drawn(v, camera: camera, lens: distortion) else { return nil }
        if let warp {
            let w = warp.at(p.0, p.1)
            p = (p.0 - w.0, p.1 - w.1)
        }
        return p
    }

    /// Whether a world direction falls on the frame.
    func sees(_ d: (Double, Double, Double)) -> Bool {
        guard let p = project(d) else { return false }
        return p.0 >= 0 && p.1 >= 0 && p.0 <= Double(picture.width - 1) && p.1 <= Double(picture.height - 1)
    }

    /// A world direction as a camera that stood at `stand` sees the surface's point along it: (d / nearness − centre),
    /// times the nearness; `d` itself for a camera that stood where the others did. Nil where the surface has no point.
    @inline(__always)
    static func seen(_ d: (Double, Double, Double), from stand: Stand?) -> (Double, Double, Double)? {
        guard let stand else { return d }
        let k = stand.surface.nearness(d)
        guard k > 1e-9 else { return nil }
        return (d.0 - k * stand.x, d.1 - k * stand.y, d.2 - k * stand.z)
    }

    /// The pixel a direction in the camera's own axes is drawn at, before the frame's warp; nil behind the camera or
    /// beyond what its lens draws.
    @inline(__always)
    static func drawn(_ v: (Double, Double, Double), camera: Intrinsics, lens: Distortion) -> (Double, Double)? {
        guard v.2 > 1e-6 else { return nil }
        var x = v.0 / v.2, y = v.1 / v.2
        if !lens.isNone {
            guard let drawn = lens.distort(x, y) else { return nil }
            (x, y) = drawn
        }
        return (camera.focal * x + camera.cx - 0.5, camera.focal * y + camera.cy - 0.5)
    }

    /// A frame as a loop over a merge's pixels reads it: plain numbers and where its arrays are, with nothing that is
    /// counted. A frame holds its rotation, its picture and its warp through references, and a loop that reads them
    /// for every pixel from every thread at once spends most of its time keeping count of who holds them (a merge
    /// of 100 megapixels was drawn in a quarter of the time without, 2026-12-22). Good inside `Frame.eyes` alone.
    struct Eye {
        let turn: Adjust.M3
        let camera: Intrinsics
        let lens: Distortion
        let stand: Stand?
        let warp: (dx: UnsafePointer<Float>, dy: UnsafePointer<Float>, width: Double, height: Double, side: Int)?
        let pixels: Picture.Pixels
        let priority: Float

        /// `Frame.project`.
        @inline(__always)
        func project(_ d: (Double, Double, Double)) -> (Double, Double)? {
            guard let from = Frame.seen(d, from: stand), var p = Frame.drawn(turn.apply(from), camera: camera, lens: lens) else { return nil }
            if let warp {
                let w = Warp.at(p.0, p.1, dx: warp.dx, dy: warp.dy, width: warp.width, height: warp.height, side: warp.side)
                p = (p.0 - w.0, p.1 - w.1)
            }
            return p
        }
    }

    /// `frames` as a loop reads them, for as long as `body` runs.
    static func eyes<R>(_ frames: [Frame], _ body: (UnsafeBufferPointer<Eye>) throws -> R) rethrows -> R {
        // Every warp's grid in one array, one after the other (a grid is as fine as whoever fitted it made it): the
        // eyes point into it.
        var starts: [Int] = []
        var grids: [Float] = []
        for f in frames {
            starts.append(grids.count)
            if let w = f.warp { grids += w.dx; grids += w.dy }
        }
        if grids.isEmpty { grids = [0] }
        return try grids.withUnsafeBufferPointer { grids in
            let eyes = frames.enumerated().map { i, f in
                Eye(turn: Adjust.M3(f.rotation), camera: f.camera, lens: f.distortion, stand: f.stand,
                    warp: f.warp.map { (grids.baseAddress! + starts[i], grids.baseAddress! + starts[i] + $0.side * $0.side, $0.width, $0.height, $0.side) },
                    pixels: f.picture.view, priority: f.priority)
            }
            return try eyes.withUnsafeBufferPointer(body)
        }
    }

    /// The world direction of a pixel of the full picture.
    @inline(__always)
    func direction(_ x: Double, _ y: Double) -> (Double, Double, Double) {
        var (px, py) = (x, y)
        if let warp {
            // Where the pinhole has what the picture shows at (x, y): the displacement there, looked up twice.
            var w = warp.at(px, py)
            w = warp.at(x + w.0, y + w.1)
            (px, py) = (x + w.0, y + w.1)
        }
        var xn = (px + 0.5 - camera.cx) / camera.focal, yn = (py + 0.5 - camera.cy) / camera.focal
        if !distortion.isNone { (xn, yn) = distortion.undistort(xn, yn) }
        let ray = rotation.back((xn, yn, 1))
        // From where the camera stood, the surface's point along the ray: its direction from the panorama's middle.
        if let stand, let point = stand.surface.point(from: stand.centre, along: ray) { return point }
        return ray
    }

    /// The direction the frame's middle looks, of length one (with the camera where it stood).
    var forward: (Double, Double, Double) {
        let d = direction(Double(picture.width) / 2 - 0.5, Double(picture.height) / 2 - 0.5)
        let n = (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
        return n > 0 ? (d.0 / n, d.1 / n, d.2 / n) : rotation.forward
    }

    /// Radians a pixel spans at the middle.
    var pixelAngle: Double { 1 / camera.focal }
}

public enum Align {
    /// A small rotation about the camera's own axes (radians), exactly (Rodrigues).
    static func turn(_ a: (Double, Double, Double)) -> Rotation { Rotation.turn(a) }

    typealias Sample = (d: (Double, Double, Double), v: Float, tile: Int)

    /// Points of `a`'s luminance at `level` where `b` sees them: the world direction, `a`'s value and the tile of
    /// `tile` × `tile` points it falls in.
    static func samples(_ a: Frame, level: Int, into b: Frame, tile: Int = 8) -> [Sample] {
        let l = a.levels[min(level, a.levels.count - 1)]
        // Every other point, or fewer on a large level: some 30 000 at most.
        let step = max(2, Int((Double(l.width * l.height) / 30_000).squareRoot().rounded(.up)))
        var out: [Sample] = []
        let across = l.width / (step * tile) + 1
        let margin = 0.08
        for y in stride(from: step / 2, to: l.height, by: step) {
            for x in stride(from: step / 2, to: l.width, by: step) {
                let px = (Double(x) + 0.5) * l.scale - 0.5, py = (Double(y) + 0.5) * l.scale - 0.5
                let d = a.direction(px, py)
                guard let p = b.project(d), p.0 > Double(b.picture.width) * margin, p.1 > Double(b.picture.height) * margin,
                      p.0 < Double(b.picture.width) * (1 - margin), p.1 < Double(b.picture.height) * (1 - margin) else { continue }
                out.append((d, l.values[y * l.width + x], (y / (step * tile)) * across + x / (step * tile)))
            }
        }
        return out
    }

    /// The level of `v` whose pixels span about `angle` radians.
    static func level(_ v: Frame, angle: Double) -> Int {
        var best = 0
        for (i, l) in v.levels.enumerated() where l.scale * v.pixelAngle <= angle * 1.5 { best = i }
        return best
    }

    /// How well `child`, turned so, matches the samples: the correlation in each tile, weighted by its samples.
    static func score(_ child: Frame, level: Int, rotation: Rotation, against sets: [[Sample]]) -> Double {
        scoreAndCount(child, level: level, rotation: rotation, against: sets).score
    }

    /// The score, and how many samples it counted.
    static func scoreAndCount(_ child: Frame, level: Int, rotation: Rotation, against sets: [[Sample]]) -> (score: Double, count: Int) {
        let l = child.levels[level]
        var total = 0.0, weight = 0.0
        // Each tile's sums, six a tile: n, a, b, aa, bb, ab.
        var sums: [Double] = []
        for set in sets {
            let tiles = (set.map(\.tile).max() ?? -1) + 1
            sums.removeAll(keepingCapacity: true)
            sums.append(contentsOf: repeatElement(0, count: tiles * 6))
            sums.withUnsafeMutableBufferPointer { t in
                for s in set {
                    guard let p = child.project(s.d, rotation: rotation),
                          let b = l.sample((p.0 + 0.5) / l.scale - 0.5, (p.1 + 0.5) / l.scale - 0.5) else { continue }
                    let a = Double(s.v), bb = Double(b), k = s.tile * 6
                    t[k] += 1; t[k + 1] += a; t[k + 2] += bb; t[k + 3] += a * a; t[k + 4] += bb * bb; t[k + 5] += a * bb
                }
            }
            for k in stride(from: 0, to: sums.count, by: 6) where sums[k] >= 16 {
                let n = sums[k]
                let ma = sums[k + 1] / n, mb = sums[k + 2] / n
                let cov = sums[k + 5] / n - ma * mb
                let va = sums[k + 3] / n - ma * ma, vb = sums[k + 4] / n - mb * mb
                guard va > 1e-10, vb > 1e-10 else { continue }
                total += cov / (va * vb).squareRoot() * n
                weight += n
            }
        }
        return (weight >= 30 ? total / weight : -2, Int(weight))
    }

    /// The share of `a`'s picture that `b` sees, roughly.
    static func overlap(_ a: Frame, _ b: Frame) -> Double {
        let l = a.levels.last!
        var seen = 0, all = 0
        for y in stride(from: 0, to: l.height, by: 2) {
            for x in stride(from: 0, to: l.width, by: 2) {
                all += 1
                let d = a.direction((Double(x) + 0.5) * l.scale, (Double(y) + 0.5) * l.scale)
                if let p = b.project(d), p.0 >= 0, p.1 >= 0, p.0 < Double(b.picture.width), p.1 < Double(b.picture.height) { seen += 1 }
            }
        }
        return Double(seen) / Double(max(all, 1))
    }

    /// What the alignment did to each frame.
    public struct Report: Sendable {
        public var turned: [Double] = []     // degrees each frame was turned
        public var score: [Double] = []      // its correlation with the frames placed before it
        /// Frames left where the motion (or calibration) said: too little in them to match (a correlation under `trust`).
        public var kept: [Bool] = []
        public var root = 0
    }

    /// Refines every frame's rotation but the root's (the frame overlapping the others most, or `root`), each within
    /// `range` radians of where it was said to look. A frame whose best match correlates under `trust` (a plain wall,
    /// the dark) stays where it was said to look.
    public static func refine(_ frames: inout [Frame], root: Int? = nil, range: Double = 5 * .pi / 180, trust: Double = 0.5) -> Report {
        var report = Report()
        report.turned = Array(repeating: 0, count: frames.count)
        report.score = Array(repeating: 1, count: frames.count)
        report.kept = Array(repeating: false, count: frames.count)
        guard frames.count > 1 else { return report }
        let overlaps = overlaps(frames)
        let first = root ?? middle(overlaps)
        report.root = first
        var placed: [Int] = [first]
        var left = Set(frames.indices).subtracting([first])
        while !left.isEmpty {
            // The frame that overlaps the placed ones most; of two that overlap them alike (frames in the dark, which
            // see nothing of each other), the first: a set's own order changes from one run to the next.
            guard let next = left.sorted().max(by: { a, b in
                placed.reduce(0) { $0 + overlaps[a][$1] + overlaps[$1][a] } < placed.reduce(0) { $0 + overlaps[b][$1] + overlaps[$1][b] }
            }) else { break }
            left.remove(next)
            let neighbours = placed.filter { overlaps[next][$0] + overlaps[$0][next] > 0.02 }
            if !neighbours.isEmpty {
                let (rotation, score) = refine(frames[next], against: neighbours.map { frames[$0] }, range: range)
                report.score[next] = score
                if score >= trust {
                    report.turned[next] = (rotation * frames[next].rotation.transposed).angle * 180 / .pi
                    frames[next].rotation = rotation
                } else {
                    report.kept[next] = true
                }
            }
            placed.append(next)
        }
        return report
    }

    /// How much of each frame each other one sees (`overlap`).
    static func overlaps(_ frames: [Frame]) -> [[Double]] {
        frames.indices.map { i in frames.indices.map { j in i == j ? 0 : overlap(frames[i], frames[j]) } }
    }

    /// The frame the others overlap most.
    static func middle(_ overlaps: [[Double]]) -> Int {
        overlaps.indices.max { overlaps[$0].reduce(0, +) < overlaps[$1].reduce(0, +) } ?? 0
    }

    // MARK: Photos taken beforehand

    /// How photos with no motion were placed (`photos`).
    struct Photos: Sendable {
        /// The pairs that share details.
        var pairs = 0
        /// Found nowhere.
        var nowhere: [Int] = []
        /// None shares details with another: placed one after the other (`chain`), and those found nowhere beside the
        /// one before.
        var chained = false
    }

    /// Places photos that come with no rotation, whatever their order: by the details they share (`Details`). One that
    /// shares none is found nowhere, and not looked for by how it looks as a whole: of 28 photos put among photos of
    /// another place, one correlated at 0.78 somewhere, where two that belonged, blurred until they shared no detail,
    /// did at 0.65 and 0.70. Photos of which no two share a detail are placed as `chain` does.
    static func photos(_ frames: inout [Frame], progress: (Double) -> Void = { _ in }) -> Photos {
        let found = Details.place(frames, progress: progress)
        var out = Photos(pairs: found.pairs.count)
        guard !found.pairs.isEmpty else {
            let report = chain(&frames, progress: progress)
            out.nowhere = report.kept.indices.filter { report.kept[$0] }
            out.chained = true
            return out
        }
        for i in frames.indices {
            if let r = found.rotations[i] { frames[i].rotation = r } else { out.nowhere.append(i) }
        }
        progress(1)
        return out
    }

    /// Places frames that come with no rotation (photos chosen afterwards), in their order: the first looks ahead and
    /// level; each next one is looked for anywhere it would still overlap one of the last `anchors` frames placed
    /// (`search`), and the best place refined; failing that, anywhere it would overlap any frame placed. A frame found
    /// nowhere still (a correlation under `trust`) is put a frame's width less a third to the right of the one before,
    /// and `kept` says so. `Merge.photos` then refines them all
    /// together, as a panorama's.
    public static func chain(_ frames: inout [Frame], anchors: Int = 3, trust: Double = 0.4,
                             progress: (Double) -> Void = { _ in }) -> Report {
        var report = Report()
        report.turned = Array(repeating: 0, count: frames.count)
        report.score = Array(repeating: 1, count: frames.count)
        report.kept = Array(repeating: false, count: frames.count)
        guard !frames.isEmpty else { return report }
        frames[0].rotation = Rotation.camera(yaw: 0, pitch: 0)
        for i in 1..<max(1, frames.count) {
            progress(Double(i - 1) / Double(frames.count - 1))
            var best = place(frames[i], against: (max(0, i - anchors)..<i).reversed().map { frames[$0] }, keep: 3, refining: 6)
            if (best?.1 ?? -2) < trust {
                // Not beside the last few: against every frame placed so far (those found nowhere aside), more places
                // each (the photos of a panorama taken back and forth overlap ones taken long before).
                // Many more places tried, so more chances of a false one: it must correlate better (a photo turned a
                // quarter, which no roll tried can match, was placed at 0.4 somewhere wrong).
                let placed = (0..<i).filter { !report.kept[$0] }
                if let again = place(frames[i], against: placed.map { frames[$0] }, keep: 6, refining: 12), again.1 >= max(trust, 0.55) { best = again }
            }
            if let best, best.1 >= trust {
                frames[i].rotation = best.0
                report.score[i] = best.1
            } else {
                // Nowhere: beside the one before, to the right, as a panorama is usually taken.
                let across = 2 * Steady.atan(Double(frames[i - 1].picture.width) / 2 / frames[i - 1].camera.focal)
                frames[i].rotation = turn((0, -across * 2 / 3, 0)) * frames[i - 1].rotation
                report.score[i] = best?.1 ?? -2
                report.kept[i] = true
            }
        }
        progress(1)
        return report
    }

    /// Where `child` looks, by its picture alone, against any of `anchors`: the best few places against each (`search`),
    /// then the best of all those refined (six: three were too few for a photo of the trees read at half its size, whose
    /// place was the search's fourth); and how well it correlates there.
    static func place(_ child: Frame, against anchors: [Frame], keep: Int, refining: Int) -> (Rotation, Double)? {
        var candidates: [(rotation: Rotation, score: Double, anchor: Int)] = []
        for (j, anchor) in anchors.enumerated() { candidates += search(child, from: anchor, keep: keep).map { ($0.0, $0.1, j) } }
        candidates.sort { $0.score > $1.score }
        var best: (Rotation, Double)?
        for c in candidates.prefix(refining) {
            var there = child
            there.rotation = c.rotation
            let refined = refine(there, against: [anchors[c.anchor]], range: 2 * coarse(child), grid: false)
            if refined.1 > (best?.1 ?? -2) { best = refined }
        }
        return best
    }

    /// The angle a pixel of a frame's smallest picture spans.
    static func coarse(_ f: Frame) -> Double { f.levels.last!.scale * f.pixelAngle }

    /// Where `child` may look, against `anchor`: every turn of the anchor's camera that keeps a tenth of the anchor
    /// in view, two of the smallest pictures' pixels apart across and up, rolled −4°, 0 or 4°; scored on the smallest
    /// pictures; the best few, apart from each other.
    static func search(_ child: Frame, from anchor: Frame, keep: Int = 3) -> [(Rotation, Double)] {
        let lc = child.levels.count - 1
        let seen = child.levels[lc].scale * child.pixelAngle
        let la = level(anchor, angle: seen)
        let all = samples(anchor, level: la, step: 4)
        guard all.count >= 30 else { return [] }
        func half(_ f: Frame, _ size: Int) -> Double { Steady.atan(Double(size) / 2 / f.camera.focal) }
        let reachX = (half(child, child.picture.width) + half(anchor, anchor.picture.width)) * 0.9
        let reachY = (half(child, child.picture.height) + half(anchor, anchor.picture.height)) * 0.9
        let step = 2 * seen
        let nx = Int(reachX / step), ny = Int(reachY / step)
        var found: [(a: (Double, Double, Double), score: Double)] = []
        let least = max(30, all.count / 10)
        for roll in [-4.0, 0, 4].map({ $0 * .pi / 180 }) {
            for iy in -ny...ny {
                for ix in -nx...nx {
                    // About the camera's y, the picture moves across; about its x, up and down.
                    let a = (Double(iy) * step, Double(ix) * step, roll)
                    let (score, n) = scoreAndCount(child, level: lc, rotation: turn(a) * anchor.rotation, against: [all])
                    guard n >= least else { continue }
                    found.append((a, score))
                }
            }
        }
        found.sort { $0.score > $1.score }
        var kept: [(a: (Double, Double, Double), score: Double)] = []
        for f in found where kept.count < keep {
            let apart = kept.allSatisfy { k in
                max(abs(k.a.0 - f.a.0), abs(k.a.1 - f.a.1)) > 3 * step || abs(k.a.2 - f.a.2) > 0.01
            }
            if apart { kept.append(f) }
        }
        return kept.map { (turn($0.a) * anchor.rotation, $0.score) }
    }

    /// Every point of `a`'s luminance at `level`, `step` apart, wherever another frame may see it.
    static func samples(_ a: Frame, level: Int, step: Int, tile: Int = 8) -> [Sample] {
        let l = a.levels[min(level, a.levels.count - 1)]
        var out: [Sample] = []
        let across = l.width / (step * tile) + 1
        for y in stride(from: step / 2, to: l.height, by: step) {
            for x in stride(from: step / 2, to: l.width, by: step) {
                let d = a.direction((Double(x) + 0.5) * l.scale - 0.5, (Double(y) + 0.5) * l.scale - 0.5)
                out.append((d, l.values[y * l.width + x], (y / (step * tile)) * across + x / (step * tile)))
            }
        }
        return out
    }

    /// One frame against those placed: a grid over the range on small pictures, then a finer search on larger ones.
    static func refine(_ child: Frame, against placed: [Frame], range: Double, grid: Bool = true) -> (Rotation, Double) {
        let start = child.rotation
        var best = (0.0, 0.0, 0.0)
        var bestScore = -2.0
        // Coarse to fine: the grid over the range, if asked; then climbs, each finer than the one before.
        // The climbs' angles from the coarsest: after the grid, half its step; without it, half the range (the
        // search's own step, as uncertain as the place it found); each next half the one before, the last at the
        // picture's own pixels: the same steps in angle however large the photos were read. (Before, a fixed list [range/48, 4 px, 1 px], unsorted: a photo read at
        // half its size or more had range/48 above its pixel, its climbs began at its finest level, where a place the
        // search found a few pixels off scores nothing in foliage, and it was found nowhere: 14 of the trees' 39.)
        var passes: [(angle: Double, grid: Bool)] = grid ? [(range / 12, true)] : []
        var angle = grid ? range / 24 : range / 2
        while angle > child.pixelAngle * 1.5 {
            passes.append((angle, false))
            angle /= 2
        }
        passes.append((child.pixelAngle, false))
        for pass in passes {
            let lc = level(child, angle: pass.angle)
            // The frames placed at pixels as large as the child's: a sharp picture against a blurred one leans.
            let seen = child.levels[lc].scale * child.pixelAngle
            let sets = placed.map { p in samples(p, level: level(p, angle: seen), into: child) }
            func s(_ a: (Double, Double, Double)) -> Double {
                score(child, level: lc, rotation: turn(a) * start, against: sets)
            }
            bestScore = s(best)
            if pass.grid {
                let n = 12
                for i in -n...n {
                    for j in -n...n {
                        let a = (Double(i) * range / Double(n), Double(j) * range / Double(n), best.2)
                        let v = s(a)
                        if v > bestScore { (best, bestScore) = (a, v) }
                    }
                }
            }
            (best, bestScore) = climb(s, from: best, score: bestScore, step: pass.angle, smallest: pass.angle / 8)
        }
        return (turn(best) * start, bestScore)
    }

    /// The top of `f` near `start`: the 27 points of a cube `step` across fitted with a quadratic, whose top is tried
    /// (the three axes together, as a turn about the line of sight and a tilt often trade off); the best point of the
    /// cube kept when that is no better; the cube halved when its middle is best, down to `smallest`.
    static func climb(_ f: ((Double, Double, Double)) -> Double, from start: (Double, Double, Double), score: Double,
                      step: Double, smallest: Double) -> ((Double, Double, Double), Double) {
        var best = start, bestScore = score, h = step
        var rounds = 0
        while h >= smallest, rounds < 40 {
            rounds += 1
            var v = [Double](repeating: 0, count: 27)
            var top = (13, bestScore)
            for i in 0..<27 {
                let o = (i % 3 - 1, i / 3 % 3 - 1, i / 9 - 1)
                v[i] = i == 13 ? bestScore : f((best.0 + Double(o.0) * h, best.1 + Double(o.1) * h, best.2 + Double(o.2) * h))
                if v[i] > top.1 { top = (i, v[i]) }
            }
            // The quadratic: gradient and curvature from the cube's faces and edges (in steps of h).
            func at(_ i: Int, _ axis: Int) -> Int { axis == 0 ? i % 3 - 1 : axis == 1 ? i / 3 % 3 - 1 : i / 9 - 1 }
            var g = [0.0, 0.0, 0.0], H = [[Double]](repeating: [0, 0, 0], count: 3)
            for a in 0..<3 {
                var plus = 0.0, minus = 0.0, middle = 0.0
                for i in 0..<27 {
                    switch at(i, a) { case 1: plus += v[i]; case -1: minus += v[i]; default: middle += v[i] }
                }
                g[a] = (plus - minus) / 18
                H[a][a] = (plus + minus - 2 * middle) / 9
                for b in (a + 1)..<3 where b < 3 {
                    var sum = 0.0
                    for i in 0..<27 { sum += v[i] * Double(at(i, a) * at(i, b)) }
                    H[a][b] = sum / 12; H[b][a] = H[a][b]
                }
            }
            var moved = false
            if let d = solve3(H, g.map { -$0 }) {
                let length = (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]).squareRoot()
                let k = length > 2 ? 2 / length : 1
                let a = (best.0 + d[0] * k * h, best.1 + d[1] * k * h, best.2 + d[2] * k * h)
                let value = f(a)
                if value > top.1 + 1e-12 { (best, bestScore, moved) = (a, value, true) }
            }
            if !moved, top.0 != 13 {
                let o = (top.0 % 3 - 1, top.0 / 3 % 3 - 1, top.0 / 9 - 1)
                best = (best.0 + Double(o.0) * h, best.1 + Double(o.1) * h, best.2 + Double(o.2) * h)
                bestScore = top.1
                moved = true
            }
            if !moved { h /= 2 }
        }
        return (best, bestScore)
    }

    /// x with A x = b for a 3 × 3 A (Cramer); nil when A is nearly singular.
    static func solve3(_ A: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let d = det(A)
        let size = A.flatMap { $0 }.map(abs).max() ?? 0
        guard abs(d) > 1e-12 * size * size * size, size > 0 else { return nil }
        return (0..<3).map { c in
            var m = A
            for r in 0..<3 { m[r][c] = b[r] }
            return det(m) / d
        }
    }
}
