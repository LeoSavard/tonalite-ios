// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The merge's picture (docs/PANORAMA.md, "The merge"): every pixel a direction of the world, through a projection
// (flat for a view narrow enough, a cylinder around the vertical for a wide one, a sphere for a tall one); each frame
// that sees the direction gives its colour, divided by its exposure's correction, weighed by how far it is from its
// own edges (squared, so that seams fade) and by its priority (a finer lens counts more); or, given seams (Seams.swift),
// from the frame the seams give each place, blended only across the seams; written row by row into a linear DNG.
// Plain Swift, tested on Linux.

import Foundation
import Still

public enum Projection: String, Sendable, Codable, CaseIterable {
    /// A pinhole's, around the middle: straight lines stay straight, for up to about 120°.
    case flat
    /// Around the vertical: verticals stay vertical, as wide as wanted, not too tall.
    case cylinder
    /// Longitude and latitude: anything, verticals vertical, the poles stretched.
    case sphere

    /// The direction (in the middle camera's axes) at (u, v), in units of the focal length from the middle.
    @inline(__always)
    func direction(_ u: Double, _ v: Double) -> (Double, Double, Double)? {
        switch self {
        case .flat: return (u, v, 1)
        case .cylinder: return (Steady.sin(u), v, Steady.cos(u))
        case .sphere:
            guard abs(v) <= .pi / 2 else { return nil }
            return (Steady.cos(v) * Steady.sin(u), Steady.sin(v), Steady.cos(v) * Steady.cos(u))
        }
    }

    /// The other way; nil where the projection has no place for it.
    @inline(__always)
    func place(_ d: (Double, Double, Double)) -> (Double, Double)? {
        switch self {
        case .flat:
            guard d.2 > 1e-3 else { return nil }
            return (d.0 / d.2, d.1 / d.2)
        case .cylinder:
            let r = (d.0 * d.0 + d.2 * d.2).squareRoot()
            guard r > 1e-6 else { return nil }
            return (Steady.atan2(d.0, d.2), d.1 / r)
        case .sphere:
            let n = (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
            return (Steady.atan2(d.0, d.2), Steady.asin(max(-1, min(1, d.1 / n))))
        }
    }
}

public struct Plan: Sendable {
    public var projection: Projection
    /// World → the middle camera's axes (x right, y down, z ahead).
    public var middle: Rotation
    /// Pixels per unit of the projection (a focal length).
    public var focal: Double
    /// Where (u, v) = (0, 0) is, in pixels of the picture.
    public var origin: (x: Double, y: Double)
    public var width: Int
    public var height: Int
    /// TIFF's orientation for the result.
    public var orientation: UInt16 = 1

    /// How its picture lies around the camera.
    public var place: PanoramaPlace? {
        PanoramaPlace(projection: projection.rawValue, focal: focal, origin: origin, width: width, height: height)
    }

    /// The world direction of a pixel's centre.
    @inline(__always)
    func direction(_ x: Int, _ y: Int) -> (Double, Double, Double)? {
        guard let d = projection.direction((Double(x) + 0.5 - origin.x) / focal, (Double(y) + 0.5 - origin.y) / focal) else { return nil }
        return middle.back(d)
    }

    /// The rectangle frame `v` is in, in units of the focal length from the middle, from its outline read at `steps`
    /// places a side; nil for one a flat picture has no place for. Three things an outline's points alone do not say:
    /// a frame across the direction opposite the middle is at both ends of a cylinder or a sphere, and so all the way
    /// from one to the other; one with straight up or straight down in it reaches it, whatever its outline does, and
    /// has every heading; and one partly beside or behind the middle has no end in a flat picture.
    static func bounds(_ v: Frame, projection: Projection, middle: Rotation, steps n: Int) -> (lo: (Double, Double), hi: (Double, Double))? {
        var lo = (Double.infinity, Double.infinity), hi = (-Double.infinity, -Double.infinity)
        func add(_ p: (Double, Double)) { lo = (min(lo.0, p.0), min(lo.1, p.1)); hi = (max(hi.0, p.0), max(hi.1, p.1)) }
        func round() { lo.0 = -.pi; hi.0 = .pi }
        let w = Double(v.picture.width), h = Double(v.picture.height)
        for side in 0..<4 {
            var before: ((Double, Double, Double), (Double, Double)?)?
            for k in 0...n {
                let t = Double(k) / Double(n)
                let (x, y) = [(t * w, 0.0), (t * w, h), (0, t * h), (w, t * h)][side]
                let d = middle.apply(v.direction(x - 0.5, y - 0.5))
                let p = projection.place(d)
                if let p { add(p) }
                if let before {
                    if projection == .flat {
                        // From before the middle's plane to beside it: where it crosses, all but.
                        if (p == nil) != (before.1 == nil) {
                            let near = 2e-3, s = (near - before.0.2) / (d.2 - before.0.2)
                            if s >= 0, s <= 1, let q = projection.place((before.0.0 + s * (d.0 - before.0.0), before.0.1 + s * (d.1 - before.0.1), near)) { add(q) }
                        }
                    } else if let p, let q = before.1, abs(p.0 - q.0) > .pi {
                        round()
                    }
                }
                before = (d, p)
            }
        }
        if let p = projection.place(middle.apply(v.direction(w / 2 - 0.5, h / 2 - 0.5))) { add(p) }
        if projection != .flat {
            for end in [-1.0, 1] {
                guard v.sees(middle.back((0, end, 0))) else { continue }
                round()
                add((0, end * (projection == .sphere ? .pi / 2 : 1e6)))
            }
        }
        return lo.0 <= hi.0 ? (lo, hi) : nil
    }

    /// The plan that holds every frame: `middle` the view's middle and up, `focal` the pixels per radian wanted,
    /// at most `maxPixels` (the focal smaller if more), nothing drawn farther than `limit` from the middle, across and
    /// up, in units of the focal length.
    public static func covering(_ frames: [Frame], projection: Projection, middle: Rotation, focal: Double,
                                maxPixels: Int = 150_000_000, limit: (x: Double, y: Double) = (.pi, 3)) -> Plan {
        var lo = (Double.infinity, Double.infinity), hi = (-Double.infinity, -Double.infinity)
        for v in frames {
            guard let b = bounds(v, projection: projection, middle: middle, steps: 24) else { continue }
            for p in [b.lo, b.hi] {
                let q = (max(-limit.x, min(limit.x, p.0)), max(-limit.y, min(limit.y, p.1)))
                lo = (min(lo.0, q.0), min(lo.1, q.1)); hi = (max(hi.0, q.0), max(hi.1, q.1))
            }
        }
        guard lo.0 < hi.0, lo.1 < hi.1 else { return Plan(projection: projection, middle: middle, focal: focal, origin: (0, 0), width: 1, height: 1) }
        var f = focal
        let area = (hi.0 - lo.0) * (hi.1 - lo.1) * f * f
        if area > Double(maxPixels) { f *= (Double(maxPixels) / area).squareRoot() }
        let width = max(2, Int(((hi.0 - lo.0) * f).rounded()) / 2 * 2)
        let height = max(2, Int(((hi.1 - lo.1) * f).rounded()) / 2 * 2)
        return Plan(projection: projection, middle: middle, focal: f, origin: (-lo.0 * f, -lo.1 * f), width: width, height: height)
    }
}

public enum Stitcher {
    /// What a render says, for the notes.
    public struct Result: Sendable {
        public var width: Int
        public var height: Int
        public var projection: Projection
        public var baselineExposure: Float
        /// The share of the picture no frame saw (black).
        public var empty: Double
        /// What the frames' values were divided by to fit under the file's white: the brightest a corrected frame
        /// could be, and a little more. 1 for a merge that says nothing of it.
        public var headroom: Float = 1
        /// Where the picture is whole: the largest rectangle every pixel of which a frame saw (`Whole`), which the
        /// file says as the crop an editor starts with. nil where that is all of the picture, or none of it.
        public var whole: Rectangle?

        public init(width: Int, height: Int, projection: Projection, baselineExposure: Float, empty: Double) {
            (self.width, self.height, self.projection) = (width, height, projection)
            (self.baselineExposure, self.empty) = (baselineExposure, empty)
        }
    }

    /// Renders `frames` through `plan` into a linear DNG at `url`. `baselineExposure` is the reference frame's; the
    /// result's is that plus the stops its brightest possible value needs. `progress` gets the share of rows done.
    /// `headroom`: what a merge already decided to divide the frames' values by (`Merge.Decided`); nil, found here.
    @discardableResult
    public static func render(_ frames: [Frame], plan: Plan, photometric: Photometric, baselineExposure: Float, to url: URL,
                              make: String? = "Apple", model: String = "iPhone", dateTime: String? = nil, notes: String? = nil,
                              seams: Seams? = nil, headroom decided: Float? = nil, depth: DepthMap? = nil,
                              progress: (Double) -> Void = { _ in }) throws -> Result {
        // The brightest a corrected frame can be: its brightest pixel (the sensor's white, or a decoded photo's
        // highlights) over its smallest correction.
        var brightest: Float = 0.05
        for (i, v) in frames.enumerated() {
            let peak = v.picture.peak
            for (x, y) in [(0.0, 0.0), (Double(v.picture.width) / 2, Double(v.picture.height) / 2)] {
                let f = photometric.factors(i, v, x: x, y: y)
                brightest = max(brightest, peak / min(f.0, f.1, f.2))
            }
        }
        let headroom = decided ?? brightest * 1.02
        // The file says how it lies around the camera, for whoever looks around in it (`PanoramaPlace`).
        let lies = plan.orientation == 1 ? plan.place?.said : nil
        let writer = try LinearDNGWriter(url: url, width: plan.width, height: plan.height,
                                         baselineExposure: baselineExposure + Steady.log2(headroom), orientation: plan.orientation,
                                         make: make, model: model, dateTime: dateTime,
                                         notes: [notes, lies].compactMap { $0 }.joined(separator: "; "), userCrop: true, depth: depth)
        // Each frame's rows of the result, from its outline.
        let spans: [(Int, Int)] = frames.map { v in
            guard let b = Plan.bounds(v, projection: plan.projection, middle: plan.middle, steps: 32) else { return (Int.max, Int.min) }
            return (Int(b.lo.1 * plan.focal + plan.origin.y) - 2, Int(b.hi.1 * plan.focal + plan.origin.y) + 2)
        }
        let (curves, tones) = photometric.curves(frames)
        let band = 32
        var rows = [Float](repeating: 0, count: plan.width * band * 3)
        var emptyCount = 0
        var emptyRows = [Int](repeating: 0, count: band)
        // Whether a frame saw each pixel of the band, for where the picture is whole.
        var seenRows = [UInt8](repeating: 0, count: plan.width * band)
        var whole = Whole(width: plan.width)
        // Everything a pixel asks for, as plain numbers and pointers (`Frame.Eye`): nothing counted in the loop.
        let (projection, focal, origin, width) = (plan.projection, plan.focal, plan.origin, plan.width)
        let middle = Adjust.M3(plan.middle)
        func draw(_ eyes: UnsafeBufferPointer<Frame.Eye>, _ shares: Seams.Shares?) throws {
            try curves.withUnsafeBufferPointer { curves in
                try tones.withUnsafeBufferPointer { tones in
                    var y0 = 0
                    while y0 < plan.height {
                        let n = min(band, plan.height - y0)
                        let near = frames.indices.filter { spans[$0].0 <= y0 + n && spans[$0].1 >= y0 }
                        near.withUnsafeBufferPointer { near in
                            rows.withUnsafeMutableBufferPointer { out in
                                emptyRows.withUnsafeMutableBufferPointer { emptyOut in
                                    seenRows.withUnsafeMutableBufferPointer { seenOut in
                                        Parallel.each(n) { r in
                                            let y = y0 + r
                                            var empty = 0
                                            for x in 0..<width {
                                                var sum: (Float, Float, Float) = (0, 0, 0), weights: Float = 0
                                                // The seams' shares, kept apart: used where they give this place to a
                                                // frame that sees it.
                                                var cutSum: (Float, Float, Float) = (0, 0, 0), cutWeights: Float = 0
                                                if let flat = projection.direction((Double(x) + 0.5 - origin.x) / focal, (Double(y) + 0.5 - origin.y) / focal) {
                                                    let d = middle.back(flat)
                                                    for i in near {
                                                        let v = eyes[i]
                                                        guard let p = v.project(d) else { continue }
                                                        let w = Double(v.pixels.width), h = Double(v.pixels.height)
                                                        // From the frame's edge, less its outermost pixels (`Frame.edge`).
                                                        let edge = min(p.0 + 0.5, w - 0.5 - p.0, p.1 + 0.5, h - 0.5 - p.1) - Frame.edge
                                                        // Cubic between the frame's pixels: bilinear softens what falls
                                                        // between them, and softens it differently from one place to the next.
                                                        guard edge > 0, let c = v.pixels.sampleCubic(p.0, p.1) else { continue }
                                                        let feather = Float(min(1, edge / (0.5 * min(w, h))))
                                                        let weight = feather * feather * v.priority
                                                        let factor = curves[i].factors(x: p.0, y: p.1, tones: tones)
                                                        sum.0 += c.0 * (weight / factor.0); sum.1 += c.1 * (weight / factor.1)
                                                        sum.2 += c.2 * (weight / factor.2)
                                                        weights += weight
                                                        if let shares {
                                                            let share = shares.share(i, x: x, y: y)
                                                            if share > 0 {
                                                                cutSum.0 += c.0 * (share / factor.0); cutSum.1 += c.1 * (share / factor.1)
                                                                cutSum.2 += c.2 * (share / factor.2)
                                                                cutWeights += share
                                                            }
                                                        }
                                                    }
                                                }
                                                if cutWeights > 1e-3 { (sum, weights) = (cutSum, cutWeights) }
                                                let o = (r * width + x) * 3
                                                seenOut[r * width + x] = weights > 0 ? 1 : 0
                                                if weights > 0 {
                                                    // Within the file's white (1.0, where DNG clips), as floats: no shadow
                                                    // lost to rounding.
                                                    let s = 1 / (weights * headroom)
                                                    out[o] = max(0, min(1, sum.0 * s))
                                                    out[o + 1] = max(0, min(1, sum.1 * s))
                                                    out[o + 2] = max(0, min(1, sum.2 * s))
                                                } else {
                                                    (out[o], out[o + 1], out[o + 2]) = (0, 0, 0)
                                                    empty += 1
                                                }
                                            }
                                            emptyOut[r] = empty
                                        }
                                    }
                                }
                            }
                        }
                        emptyCount += emptyRows[0..<n].reduce(0, +)
                        seenRows.withUnsafeBufferPointer { seen in
                            for r in 0..<n { whole.add(UnsafeBufferPointer(rebasing: seen[(r * width)..<((r + 1) * width)])) }
                        }
                        try rows.withUnsafeBufferPointer { try writer.append($0, rows: n) }
                        y0 += n
                        progress(Double(y0) / Double(plan.height))
                    }
                }
            }
        }
        try Frame.eyes(frames) { eyes in
            if let seams { try seams.shares { try draw(eyes, $0) } } else { try draw(eyes, nil) }
        }
        let kept = whole.rectangle
        try writer.finish(userCrop: kept.map { ($0.x0, $0.y0, $0.x1, $0.y1) })
        var result = Result(width: plan.width, height: plan.height, projection: plan.projection,
                            baselineExposure: baselineExposure + Steady.log2(headroom),
                            empty: Double(emptyCount) / Double(plan.width * plan.height))
        result.headroom = headroom
        result.whole = kept
        return result
    }
}
