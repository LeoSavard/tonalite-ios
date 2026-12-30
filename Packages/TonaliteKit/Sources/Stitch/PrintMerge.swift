// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A paper print from close-ups of it (docs/PRINT.md): photos of parts of a print, taken from close with a hand's
// width between them, into one picture of the print seen square, flat and without the light it threw back. The
// cameras and the print's curl are found from the details the photos share (PrintSolve.swift); each photo is then
// brought to the others to a fraction of a pixel, its own glare taken off, and every place of the print takes what
// most of the photos that saw it agree on, the sparkle of its surface in one photo left out. Plain Swift, tested on
// Linux.

import Foundation
import Still

public enum PrintMerge {
    public struct Options: Sendable {
        /// Each photo's own veil of light thrown back by the paper taken off, down to the least veiled photo's.
        public var glare = true
        /// The print's curl looked for; off, the print is taken for flat.
        public var curl = true
        /// The lens's distortion found with the cameras, one for all the photos: for frames as a sensor gave them (the
        /// app's own camera). A photo the phone developed comes straightened: off.
        public var lens = false
        public var maxPixels = 150_000_000

        public init() {}
    }

    /// The method's name and number, the last of the notes: a change to what the merge computes is a new number.
    static let method = "Tonalité print 1"

    /// How far a photo's shift is looked for, in pixels of the picture reduced by `quarter`.
    static let quarter = 4
    static let eighth = 8

    /// A photo placed on the print.
    struct Placed {
        var frame: Frame
        var pose: PrintSolve.Pose
        /// Where it is on the picture, its edges included.
        var box: (x0: Int, y0: Int, x1: Int, y1: Int) = (0, 0, 0, 0)
        /// What is left after the camera and the curl: a shift in pixels of the picture on a grid of `Shift.cell`.
        var shift = Shift()
        var gain: (Float, Float, Float) = (1, 1, 1)
        var veil = Veil()
    }

    struct Shift {
        static let cell = 96.0
        var across = 0
        var down = 0
        var dx: [Float] = []
        var dy: [Float] = []

        @inline(__always)
        func at(_ x: Double, _ y: Double) -> (Double, Double) {
            guard across > 1, down > 1 else { return (0, 0) }
            let u = min(max(x / Shift.cell, 0), Double(across - 1) - 1e-6), v = min(max(y / Shift.cell, 0), Double(down - 1) - 1e-6)
            let (i, j) = (Int(u), Int(v)), (a, b) = (Float(u - Double(Int(u))), Float(v - Double(Int(v))))
            let k = j * across + i
            func mix(_ g: [Float]) -> Float { (g[k] * (1 - a) + g[k + 1] * a) * (1 - b) + (g[k + across] * (1 - a) + g[k + across + 1] * a) * b }
            return (Double(mix(dx)), Double(mix(dy)))
        }
    }

    /// A photo's veil on the picture reduced by `eighth`: what to take from its red, green and blue at each place.
    struct Veil {
        var width = 0
        var height = 0
        var values: [Float] = []

        @inline(__always)
        func at(_ x: Double, _ y: Double) -> (Float, Float, Float) {
            guard width > 1, height > 1 else { return (0, 0, 0) }
            let u = min(max(x / Double(PrintMerge.eighth) - 0.5, 0), Double(width - 1) - 1e-6), v = min(max(y / Double(PrintMerge.eighth) - 0.5, 0), Double(height - 1) - 1e-6)
            let (i, j) = (Int(u), Int(v)), (a, b) = (Float(u - Double(Int(u))), Float(v - Double(Int(v))))
            let k = (j * width + i) * 3, row = width * 3
            func mix(_ c: Int) -> Float {
                (values[k + c] * (1 - a) + values[k + 3 + c] * a) * (1 - b) + (values[k + row + c] * (1 - a) + values[k + row + 3 + c] * a) * b
            }
            return (mix(0), mix(1), mix(2))
        }
    }

    /// The picture: the print's plane from `lo`, `scale` pixels to one of its units.
    struct Sheet {
        var width: Int
        var height: Int
        var lo: (Double, Double)
        var scale: Double
        var surface: PrintSolve.Surface
    }

    // MARK: The merge

    /// `frames` of one print into a linear DNG at `url`. A photo that shares nothing with the others is left out and
    /// named (`Merge.Outcome.leftOut`).
    public static func merge(_ frames: [Frame], to url: URL, date: Date, options: Options = Options(), notes: [String] = [], make: String? = nil,
                             model: String = "Tonalite merge", progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        let ready = try prepare(frames, options: options, notes: notes, progress: progress)
        let result = try draw(ready.placed, ready.sheet, to: url, date: date, notes: ready.lines, make: make, model: model) { progress("Merging", $0) }
        var out = Merge.Outcome(url: url, result: result, notes: ready.lines)
        out.leftOut = ready.leftOut
        return out
    }

    /// Everything before the drawing: the photos placed, brought together and their light matched.
    static func prepare(_ frames: [Frame], options: Options = Options(), notes: [String] = [],
                        progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> (placed: [Placed], sheet: Sheet, lines: [String], leftOut: [String]) {
        guard frames.count >= 2 else { throw MosaicDNG.Failure.shape("a print needs two photos") }
        progress("Placing", 0)
        var frames = frames
        let share = options.lens ? 0.5 : 1
        var found = pairs(frames) { progress("Placing", 0.6 * share * $0) }
        let reach = frames.map { f in (Double(f.picture.width) / 2 / f.camera.focal, Double(f.picture.height) / 2 / f.camera.focal) }
        var solved = PrintSolve.solve(found.pairs, count: frames.count, reach: reach, unit: found.unit, curl: options.curl, lens: options.lens) {
            progress("Placing", (0.6 + 0.4 * $0) * share)
        }
        if options.lens, !solved.lens.isNone {
            // Again with the lens found: the details it bent away from one plane's map, near the photos' edges, agree now.
            for i in frames.indices { frames[i].distortion = solved.lens }
            found = pairs(frames) { progress("Placing", 0.5 + 0.3 * $0) }
            solved = PrintSolve.solve(found.pairs, count: frames.count, reach: reach, unit: found.unit, curl: options.curl, lens: true, from: solved.lens) {
                progress("Placing", 0.8 + 0.2 * $0)
            }
            for i in frames.indices { frames[i].distortion = solved.lens }
        }
        let leftOut = frames.indices.filter { solved.poses[$0] == nil }.map { frames[$0].name }
        var placed = frames.indices.compactMap { i in solved.poses[i].map { Placed(frame: frames[i], pose: $0) } }
        guard placed.count >= 2 else { throw MosaicDNG.Failure.shape("these photos share no detail: not one print") }
        let sheet = sheet(&placed, solved.surface, maxPixels: options.maxPixels)
        var lines = notes + [String(format: "%d photos placed over one print by the details %d pairs of them share, %.2f px left", placed.count, solved.pairs, solved.left)]
        if !leftOut.isEmpty { lines.append("found nowhere, left out: " + leftOut.joined(separator: ", ")) }
        if options.lens { lines.append(String(format: "the lens's distortion found with them: %.4f, %.4f", solved.lens.k1, solved.lens.k2)) }
        if options.curl {
            // In thousandths of the distance the nearest photo was taken from.
            let near = placed.map { $0.pose.t.2 }.min() ?? 1
            // The middle eight tenths of its heights: its outermost points lie past what any photo saw.
            let h = solved.surface.heights.map { $0 / near * 1000 }.sorted()
            lines.append(String(format: "the print's curl %.0f to %.0f thousandths of the camera's distance", h[h.count / 10], h[h.count - 1 - h.count / 10]))
        }
        // Twice: each photo's shift against what the others show, then again from where that put it.
        for pass in 0..<2 {
            let moved = settle(&placed, sheet) { progress("Aligning", (Double(pass) + $0) / 2) }
            lines.append(String(format: "brought together, pass %d: %.2f px moved", pass + 1, moved))
        }
        progress("Matching the light", 0)
        light(&placed, sheet, glare: options.glare)
        lines.append(options.glare ? "each photo's glare taken off" : "glare kept")
        lines.append(method)
        return (placed, sheet, lines, leftOut)
    }

    // MARK: What the photos share

    /// The pairs of photos that see the same part of the print, and the pixel their details were found on (x / z).
    static func pairs(_ frames: [Frame], progress: (Double) -> Void = { _ in }) -> (pairs: [PrintSolve.Pair], unit: Double) {
        let count = frames.count
        // Each photo at about 1600 pixels on its long side, and at half that for a photo taken from further.
        let angles = frames.map { f in max(f.levels.first?.scale ?? 1, Double(max(f.picture.width, f.picture.height)) / 1600) * f.pixelAngle }
        var fine = [Details](repeating: Details(), count: count), coarse = fine
        fine.withUnsafeMutableBufferPointer { a in
            coarse.withUnsafeMutableBufferPointer { b in
                Parallel.each(count * 2) { k in
                    let i = k / 2
                    if k % 2 == 0 { a[i] = Details.of(frames[i], angle: angles[i], most: 2500) } else { b[i] = Details.of(frames[i], angle: 2 * angles[i], most: 800) }
                }
            }
        }
        progress(0.2)
        let unit = angles.sorted()[count / 2]
        var all: [(Int, Int)] = []
        for i in 0..<count { for j in (i + 1)..<count { all.append((i, j)) } }
        var out = [PrintSolve.Pair?](repeating: nil, count: all.count)
        let (f, c) = (fine, coarse)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.each(all.count) { k in
                let (i, j) = all[k]
                func tried(_ a: Details, _ b: Details, _ near: Double) -> PrintSolve.Pair? {
                    let m: [PrintSolve.Match] = Details.shared(a, b).map { p in
                        let (u, v) = (a.rays[p.0], b.rays[p.1])
                        return ((u.0 / u.2, u.1 / u.2), (v.0 / v.2, v.1 / v.2))
                    }
                    guard let kept = PrintSolve.agreeing(m, near: near), kept.kept.count >= 16 else { return nil }
                    return PrintSolve.Pair(a: i, b: j, matches: kept.kept, map: kept.map)
                }
                // Loose: the curl moves a detail by several pixels between two photos.
                let near = 8 * max(angles[i], angles[j])
                var best = tried(f[i], f[j], near)
                if (best?.matches.count ?? 0) < 40 {
                    // One of the two from further away: its fine details beside the other's coarse ones.
                    for other in [tried(f[i], c[j], 2 * near), tried(c[i], f[j], 2 * near)] {
                        if let other, other.matches.count > (best?.matches.count ?? 0) { best = other }
                    }
                }
                o[k] = best
            }
        }
        progress(1)
        return (out.compactMap { $0 }, unit)
    }

    // MARK: The picture

    /// The picture's size and each photo's place on it. As fine as the photos taken from nearest; it reaches as far as
    /// those do (one of the whole print from further adds no margin of what lies around it).
    static func sheet(_ placed: inout [Placed], _ surface: PrintSolve.Surface, maxPixels: Int) -> Sheet {
        func corners(_ p: Placed) -> [(Double, Double)] {
            let f = p.frame
            let (w, h) = (Double(f.picture.width), Double(f.picture.height))
            return [(0.0, 0.0), (w, 0), (w, h), (0, h), (w / 2, 0), (w, h / 2), (w / 2, h), (0, h / 2)].compactMap { c in
                let u = f.distortion.undistort((c.0 - f.camera.cx) / f.camera.focal, (c.1 - f.camera.cy) / f.camera.focal)
                return surface.met(p.pose, u.0, u.1).map { ($0.0, $0.1) }
            }
        }
        let fineness = placed.map { $0.frame.camera.focal / $0.pose.t.2 }
        let sorted = fineness.sorted()
        var scale = sorted[sorted.count / 2]
        var lo = (Double.infinity, Double.infinity), hi = (-Double.infinity, -Double.infinity)
        for (i, p) in placed.enumerated() where fineness[i] >= 0.7 * scale {
            for c in corners(p) { lo = (min(lo.0, c.0), min(lo.1, c.1)); hi = (max(hi.0, c.0), max(hi.1, c.1)) }
        }
        let area = (hi.0 - lo.0) * (hi.1 - lo.1) * scale * scale
        if area > Double(maxPixels) { scale *= (Double(maxPixels) / area).squareRoot() }
        let sheet = Sheet(width: max(16, Int((hi.0 - lo.0) * scale)), height: max(16, Int((hi.1 - lo.1) * scale)), lo: lo, scale: scale, surface: surface)
        for i in placed.indices {
            let c = corners(placed[i]).map { (($0.0 - lo.0) * scale, ($0.1 - lo.1) * scale) }
            let margin = 8.0
            placed[i].box = (max(0, Int((c.map(\.0).min() ?? 0) - margin)), max(0, Int((c.map(\.1).min() ?? 0) - margin)),
                             min(sheet.width, Int((c.map(\.0).max() ?? 0) + margin) + 1), min(sheet.height, Int((c.map(\.1).max() ?? 0) + margin) + 1))
        }
        return sheet
    }

    /// Where the picture's place (x, y), in its pixels, is on a photo, in the photo's pixels, and how fine the photo
    /// is there against the picture.
    @inline(__always)
    static func seen(_ p: Placed, _ sheet: Sheet, _ x: Double, _ y: Double) -> (x: Double, y: Double, fine: Double)? {
        let d = p.shift.at(x, y)
        let px = sheet.lo.0 + (x + 0.5) / sheet.scale, py = sheet.lo.1 + (y + 0.5) / sheet.scale
        let h = sheet.surface.height(px, py)
        let (qx, qy) = (px + d.0 / sheet.scale, py + d.1 / sheet.scale)
        let r = p.pose.r
        let z = r[6] * qx + r[7] * qy + r[8] * h + p.pose.t.2
        guard z > 1e-6 else { return nil }
        let f = p.frame.camera
        guard let d = p.frame.distortion.distort((r[0] * qx + r[1] * qy + r[2] * h + p.pose.t.0) / z, (r[3] * qx + r[4] * qy + r[5] * h + p.pose.t.1) / z) else { return nil }
        return (d.0 * f.focal + f.cx - 0.5, d.1 * f.focal + f.cy - 0.5, f.focal / z / sheet.scale)
    }

    /// What a photo counts at a place of it: less towards its edges, where a lens is at its worst and where a photo
    /// must fade out rather than end, and less the coarser it is than the picture.
    @inline(__always)
    static func counts(_ f: Frame, _ x: Double, _ y: Double, fine: Double) -> Float {
        let (w, h) = (Double(f.picture.width), Double(f.picture.height))
        let edge = min(x, y, w - 1 - x, h - 1 - y) - Frame.edge
        guard edge > 0 else { return 0 }
        let fade = min(1, edge / (0.08 * max(w, h)))
        let (dx, dy) = ((x - w / 2) / (w / 2), (y - h / 2) / (h / 2))
        let middle = max(0.05, 1 - (dx * dx + dy * dy) / 2)
        let k = min(1, fine)
        return Float(fade * fade * middle * k * k * k * k) + 1e-6
    }

    /// A photo on the picture reduced by `by`: its light at each place it saw (NaN elsewhere), `channels` numbers a
    /// place (1: the square root of its luminance; 3: red, green, blue), and what it counts there.
    struct Small {
        var x0 = 0
        var y0 = 0
        var width = 0
        var height = 0
        var values: [Float] = []
        var counts: [Float] = []
    }

    static func small(_ p: Placed, _ sheet: Sheet, by: Int, channels: Int) -> Small {
        var s = Small()
        (s.x0, s.y0) = (p.box.x0 / by, p.box.y0 / by)
        (s.width, s.height) = (max(1, (p.box.x1 + by - 1) / by - s.x0), max(1, (p.box.y1 + by - 1) / by - s.y0))
        s.values = [Float](repeating: .nan, count: s.width * s.height * channels)
        s.counts = [Float](repeating: 0, count: s.width * s.height)
        let view = p.frame.picture.view
        let (w, h) = (s.width, s.height), (x0, y0) = (s.x0, s.y0)
        s.values.withUnsafeMutableBufferPointer { values in
            s.counts.withUnsafeMutableBufferPointer { counts in
                let (values, counts) = (Pointer(values.baseAddress!), Pointer(counts.baseAddress!))
                Parallel.each(h) { y in
                    for x in 0..<w {
                        // Four places of the cell, each the mean of what is around it on the photo.
                        var sum: (Float, Float, Float) = (0, 0, 0), n: Float = 0, weight: Float = 0
                        for (a, b) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                            let cx = (Double(x0 + x) + a) * Double(by) - 0.5, cy = (Double(y0 + y) + b) * Double(by) - 0.5
                            guard let at = seen(p, sheet, cx, cy) else { continue }
                            let c = PrintMerge.counts(p.frame, at.x, at.y, fine: at.fine)
                            guard c > 0 else { continue }
                            let reach = Double(by) / 4 * at.fine
                            for (u, v) in [(-reach, -reach), (reach, -reach), (-reach, reach), (reach, reach)] {
                                if let v = view.sample(at.x + u, at.y + v) { sum = (sum.0 + v.0, sum.1 + v.1, sum.2 + v.2); n += 1 }
                            }
                            weight += c
                        }
                        guard n >= 16 else { continue }
                        let i = y * w + x
                        counts.p[i] = weight / 4
                        if channels == 1 {
                            values.p[i] = max(0, (Picture.luma.0 * sum.0 + Picture.luma.1 * sum.1 + Picture.luma.2 * sum.2) / n).squareRoot()
                        } else {
                            (values.p[i * 3], values.p[i * 3 + 1], values.p[i * 3 + 2]) = (sum.0 / n, sum.1 / n, sum.2 / n)
                        }
                    }
                }
            }
        }
        return s
    }

    struct Pointer<T>: @unchecked Sendable {
        let p: UnsafeMutablePointer<T>
        init(_ p: UnsafeMutablePointer<T>) { self.p = p }
    }

    // MARK: Brought together

    /// Each photo's shift against what all of them show, on the picture reduced by `quarter`: at each point of the
    /// shift's grid the move that best lays the photo's light over the others' (Lucas and Kanade's way, each window
    /// about its own mean), believed by how much there is to see there and smoothed across the photo. Added to the
    /// shift it has. The mean move, in pixels of the picture.
    static func settle(_ placed: inout [Placed], _ sheet: Sheet, progress: (Double) -> Void = { _ in }) -> Double {
        let q = quarter
        let (w, h) = ((sheet.width + q - 1) / q, (sheet.height + q - 1) / q)
        var smalls = [Small](repeating: Small(), count: placed.count)
        for i in placed.indices { smalls[i] = small(placed[i], sheet, by: q, channels: 1); progress(0.5 * Double(i + 1) / Double(placed.count)) }
        // What all of them show: their mean by what each counts.
        var mean = [Float](repeating: 0, count: w * h), total = mean
        for s in smalls {
            for y in 0..<s.height where s.y0 + y < h {
                for x in 0..<s.width where s.x0 + x < w {
                    let v = s.values[y * s.width + x], c = s.counts[y * s.width + x]
                    if v.isFinite { mean[(s.y0 + y) * w + s.x0 + x] += v * c; total[(s.y0 + y) * w + s.x0 + x] += c }
                }
            }
        }
        for i in mean.indices { mean[i] = total[i] > 0 ? mean[i] / total[i] : .nan }
        let across = Int((Double(sheet.width) / Shift.cell).rounded(.up)) + 1, down = Int((Double(sheet.height) / Shift.cell).rounded(.up)) + 1
        let step = Shift.cell / Double(q), half = Int(step * 0.75)
        var moved = 0.0, movedCount = 0.0
        let results: [(dx: [Float], dy: [Float], sure: [Float])] = {
            var out = [(dx: [Float], dy: [Float], sure: [Float])](repeating: ([], [], []), count: placed.count)
            out.withUnsafeMutableBufferPointer { o in
                Parallel.each(placed.count) { k in
                    let s = smalls[k]
                    var dx = [Float](repeating: 0, count: across * down), dy = dx, sure = dx
                    func own(_ x: Double, _ y: Double) -> Float? {
                        let (u, v) = (x - Double(s.x0), y - Double(s.y0))
                        guard u >= 0, v >= 0, u < Double(s.width - 1), v < Double(s.height - 1) else { return nil }
                        let (i, j) = (Int(u), Int(v)), (a, b) = (Float(u - Double(Int(u))), Float(v - Double(Int(v))))
                        let at = j * s.width + i
                        let r = (s.values[at] * (1 - a) + s.values[at + 1] * a) * (1 - b) + (s.values[at + s.width] * (1 - a) + s.values[at + s.width + 1] * a) * b
                        return r.isFinite ? r : nil
                    }
                    for gy in 0..<down {
                        for gx in 0..<across {
                            let (cx, cy) = (Int(Double(gx) * step), Int(Double(gy) * step))
                            guard cx - half >= 1, cy - half >= 1, cx + half < w - 1, cy + half < h - 1 else { continue }
                            var d = (0.0, 0.0)
                            var fine = true
                            var least: Float = 0
                            for _ in 0..<4 {
                                var sxx: Float = 0, sxy: Float = 0, syy: Float = 0, sxt: Float = 0, syt: Float = 0
                                var sx: Float = 0, sy: Float = 0, st: Float = 0, n: Float = 0
                                for y in (cy - half)...(cy + half) {
                                    for x in (cx - half)...(cx + half) {
                                        let i = y * w + x
                                        let m = mean[i]
                                        guard m.isFinite, mean[i - 1].isFinite, mean[i + 1].isFinite, mean[i - w].isFinite, mean[i + w].isFinite,
                                              let f = own(Double(x) + d.0, Double(y) + d.1) else { continue }
                                        let ix = (mean[i + 1] - mean[i - 1]) / 2, iy = (mean[i + w] - mean[i - w]) / 2, it = f - m
                                        sxx += ix * ix; sxy += ix * iy; syy += iy * iy; sxt += ix * it; syt += iy * it
                                        sx += ix; sy += iy; st += it; n += 1
                                    }
                                }
                                guard n > Float((2 * half + 1) * (2 * half + 1)) * 0.8 else { fine = false; break }
                                // About the window's means: a photo lighter or darker there is not a photo moved.
                                sxx -= sx * sx / n; sxy -= sx * sy / n; syy -= sy * sy / n; sxt -= sx * st / n; syt -= sy * st / n
                                let det = sxx * syy - sxy * sxy, trace = sxx + syy
                                least = trace / 2 - ((trace * trace / 4 - det).squareRoot().isFinite ? (trace * trace / 4 - det).squareRoot() : 0)
                                guard det > 1e-12, least / n > 2e-6 else { fine = false; break }
                                // The photo is at `mean`'s place plus d: its light there less the mean's, down the mean's slope.
                                d.0 -= Double((syy * sxt - sxy * syt) / det)
                                d.1 -= Double((sxx * syt - sxy * sxt) / det)
                                if abs(d.0) > 3 || abs(d.1) > 3 { fine = false; break }
                            }
                            guard fine else { continue }
                            let i = gy * across + gx
                            (dx[i], dy[i], sure[i]) = (Float(d.0) * Float(q), Float(d.1) * Float(q), min(least, 0.05))
                        }
                    }
                    o[k] = (dx, dy, sure)
                }
            }
            return out
        }()
        for (k, r) in results.enumerated() {
            // Smoothed by how sure each point is; a point with nothing to see takes its neighbours'.
            var (dx, dy, sure) = (r.dx, r.dy, r.sure)
            for i in dx.indices { dx[i] *= sure[i]; dy[i] *= sure[i] }
            for _ in 0..<3 {
                (dx, dy, sure) = (spread(dx, across, down), spread(dy, across, down), spread(sure, across, down))
            }
            var shift = placed[k].shift
            if shift.dx.isEmpty { shift = Shift(across: across, down: down, dx: [Float](repeating: 0, count: across * down), dy: [Float](repeating: 0, count: across * down)) }
            for i in dx.indices where sure[i] > 1e-9 {
                let (a, b) = (dx[i] / sure[i], dy[i] / sure[i])
                shift.dx[i] += a; shift.dy[i] += b
                if r.sure[i] > 0 { moved += Double((a * a + b * b).squareRoot()); movedCount += 1 }
            }
            placed[k].shift = shift
        }
        progress(1)
        return movedCount > 0 ? moved / movedCount : 0
    }

    /// Each point and its eight neighbours, the nearer the more.
    static func spread(_ g: [Float], _ w: Int, _ h: Int) -> [Float] {
        var out = [Float](repeating: 0, count: g.count)
        for y in 0..<h {
            for x in 0..<w {
                var sum: Float = 0
                for b in -1...1 {
                    for a in -1...1 {
                        let (u, v) = (min(max(x + a, 0), w - 1), min(max(y + b, 0), h - 1))
                        sum += g[v * w + u] * (a == 0 ? 2 : 1) * (b == 0 ? 2 : 1)
                    }
                }
                out[y * w + x] = sum / 16
            }
        }
        return out
    }

    // MARK: The light

    /// Each photo's gain for red, green and blue, and its veil. The gains bring the photos to one another where the
    /// print is light (a phone exposes and balances each photo by itself). The veil is what a photo still has over
    /// the others' mean, smooth across it: light the paper threw back at the camera, which adds the same to dark and
    /// light. Every photo's is then lowered by the least of them at each place, so that the least veiled photo is the
    /// one believed. On the picture reduced by `eighth`.
    static func light(_ placed: inout [Placed], _ sheet: Sheet, glare: Bool) {
        let q = eighth
        let (w, h) = ((sheet.width + q - 1) / q, (sheet.height + q - 1) / q)
        let smalls = placed.map { small($0, sheet, by: q, channels: 3) }
        var gains = [(Float, Float, Float)](repeating: (1, 1, 1), count: placed.count)
        var veils = smalls.map { [Float](repeating: 0, count: $0.width * $0.height * 3) }
        func mean() -> [Float] {
            var sum = [Float](repeating: 0, count: w * h * 3), total = [Float](repeating: 0, count: w * h)
            for (k, s) in smalls.enumerated() {
                let g = [gains[k].0, gains[k].1, gains[k].2]
                for y in 0..<s.height where s.y0 + y < h {
                    for x in 0..<s.width where s.x0 + x < w {
                        let i = y * s.width + x, j = (s.y0 + y) * w + s.x0 + x
                        guard s.values[i * 3].isFinite else { continue }
                        let c = s.counts[i]
                        for ch in 0..<3 { sum[j * 3 + ch] += (s.values[i * 3 + ch] * g[ch] - veils[k][i * 3 + ch]) * c }
                        total[j] += c
                    }
                }
            }
            for j in 0..<(w * h) { for ch in 0..<3 { sum[j * 3 + ch] = total[j] > 0 ? sum[j * 3 + ch] / total[j] : .nan } }
            return sum
        }
        // The gains, where the print is light: the middle of what the others' mean is over each photo's own.
        for _ in 0..<3 {
            let m = mean()
            var lights = (0..<(w * h)).compactMap { m[$0 * 3].isFinite ? m[$0 * 3 + 1] : nil }
            lights.sort()
            let light = lights.isEmpty ? 0 : lights[lights.count * 6 / 10]
            for (k, s) in smalls.enumerated() {
                var ratios: [[Float]] = [[], [], []]
                for y in 0..<s.height where s.y0 + y < h {
                    for x in 0..<s.width where s.x0 + x < w {
                        let i = y * s.width + x, j = (s.y0 + y) * w + s.x0 + x
                        guard s.values[i * 3].isFinite, s.counts[i] > 0.1, m[j * 3 + 1] > light else { continue }
                        let g = [gains[k].0, gains[k].1, gains[k].2]
                        for ch in 0..<3 where s.values[i * 3 + ch] > 1e-5 { ratios[ch].append(m[j * 3 + ch] / (s.values[i * 3 + ch] * g[ch])) }
                    }
                }
                guard ratios.allSatisfy({ $0.count >= 50 }) else { continue }
                let r = ratios.map { v -> Float in let s = v.sorted(); return min(2, max(0.5, s[s.count / 2])) }
                gains[k] = (gains[k].0 * r[0], gains[k].1 * r[1], gains[k].2 * r[2])
            }
        }
        for k in placed.indices { placed[k].gain = gains[k] }
        guard glare else { return }
        // The veils, against the mean with them taken off, over and over: together they come to nothing, so nothing drifts.
        let radius = 9
        for _ in 0..<8 {
            let m = mean()
            for (k, s) in smalls.enumerated() {
                let g = [gains[k].0, gains[k].1, gains[k].2]
                var over = [Float](repeating: 0, count: s.width * s.height * 3), there = [Float](repeating: 0, count: s.width * s.height)
                for y in 0..<s.height where s.y0 + y < h {
                    for x in 0..<s.width where s.x0 + x < w {
                        let i = y * s.width + x, j = (s.y0 + y) * w + s.x0 + x
                        guard s.values[i * 3].isFinite, m[j * 3].isFinite else { continue }
                        there[i] = 1
                        // A sparkle is not a veil: what is far over counts as a little over.
                        for ch in 0..<3 { over[i * 3 + ch] = min(0.1, max(-0.1, s.values[i * 3 + ch] * g[ch] - m[j * 3 + ch])) }
                    }
                }
                let weight = blurred(there, s.width, s.height, 1, radius)
                var smooth = blurred(over, s.width, s.height, 3, radius)
                for i in 0..<(s.width * s.height) { for ch in 0..<3 { smooth[i * 3 + ch] = there[i] > 0 ? smooth[i * 3 + ch] / max(weight[i], 1e-3) : 0 } }
                veils[k] = smooth
            }
        }
        // The least veiled photo at each place is believed: every photo's veil is counted from the lowest there,
        // softly (a photo that begins at a place counts for nothing yet), and smoothed.
        var low = [Float](repeating: 0, count: w * h * 3), total = [Float](repeating: 0, count: w * h)
        var least = [Float](repeating: .infinity, count: w * h)
        func each(_ body: (Int, Small, Int, Int) -> Void) {
            for (k, s) in smalls.enumerated() {
                for y in 0..<s.height where s.y0 + y < h {
                    for x in 0..<s.width where s.x0 + x < w {
                        let i = y * s.width + x
                        if s.values[i * 3].isFinite, s.counts[i] > 0 { body(k, s, i, (s.y0 + y) * w + s.x0 + x) }
                    }
                }
            }
        }
        func level(_ k: Int, _ i: Int) -> Float { (veils[k][i * 3] + veils[k][i * 3 + 1] + veils[k][i * 3 + 2]) / 3 }
        each { k, _, i, j in least[j] = min(least[j], level(k, i)) }
        each { k, s, i, j in
            let c = s.counts[i] * Float(exp(-Double(min(1, max(0, level(k, i) - least[j]))) / 0.02))
            for ch in 0..<3 { low[j * 3 + ch] += veils[k][i * 3 + ch] * c }
            total[j] += c
        }
        for j in 0..<(w * h) { for ch in 0..<3 { low[j * 3 + ch] = total[j] > 0 ? low[j * 3 + ch] / total[j] : 0 } }
        let seen = total.map { $0 > 0 ? Float(1) : 0 }
        let weight = blurred(seen, w, h, 1, radius)
        low = blurred(low, w, h, 3, radius)
        for j in 0..<(w * h) { for ch in 0..<3 { low[j * 3 + ch] /= max(weight[j], 1e-3) } }
        for (k, s) in smalls.enumerated() {
            var v = veils[k]
            for y in 0..<s.height where s.y0 + y < h {
                for x in 0..<s.width where s.x0 + x < w {
                    let i = y * s.width + x, j = (s.y0 + y) * w + s.x0 + x
                    for ch in 0..<3 { v[i * 3 + ch] -= low[j * 3 + ch] }
                }
            }
            // On the whole picture's grid, so that a place of the picture asks for it by its own pixels.
            var whole = Veil(width: w, height: h, values: [Float](repeating: 0, count: w * h * 3))
            for y in 0..<h {
                for x in 0..<w {
                    // Past the photo's own, its nearest.
                    let sx = min(max(x - s.x0, 0), s.width - 1), sy = min(max(y - s.y0, 0), s.height - 1)
                    for ch in 0..<3 { whole.values[(y * w + x) * 3 + ch] = v[(sy * s.width + sx) * 3 + ch] }
                }
            }
            placed[k].veil = whole
        }
    }

    /// `v` (`channels` numbers a place) blurred: three times the mean of each place's square of `radius` around it.
    static func blurred(_ v: [Float], _ w: Int, _ h: Int, _ channels: Int, _ radius: Int) -> [Float] {
        var a = v, b = v
        for _ in 0..<3 {
            for c in 0..<channels {
                for y in 0..<h {
                    var sum: Float = 0
                    for x in -radius...radius { sum += a[(y * w + min(max(x, 0), w - 1)) * channels + c] }
                    for x in 0..<w {
                        b[(y * w + x) * channels + c] = sum / Float(2 * radius + 1)
                        sum += a[(y * w + min(x + radius + 1, w - 1)) * channels + c] - a[(y * w + max(x - radius, 0)) * channels + c]
                    }
                }
                for x in 0..<w {
                    var sum: Float = 0
                    for y in -radius...radius { sum += b[(min(max(y, 0), h - 1) * w + x) * channels + c] }
                    for y in 0..<h {
                        a[(y * w + x) * channels + c] = sum / Float(2 * radius + 1)
                        sum += b[(min(y + radius + 1, h - 1) * w + x) * channels + c] - b[(max(y - radius, 0) * w + x) * channels + c]
                    }
                }
            }
        }
        return a
    }

    // MARK: Drawing

    /// Every place of the picture from the photos that saw it: those whose light is well over what the lower third of
    /// them shows are left out (the paper's surface sparkles in one photo and not in the next), the rest averaged by
    /// what each counts.
    static func draw(_ placed: [Placed], _ sheet: Sheet, to url: URL, date: Date, notes: [String], make: String?, model: String,
                     progress: (Double) -> Void) throws -> Stitcher.Result {
        var peak: Float = 0
        for p in placed { peak = max(peak, p.frame.picture.peak * max(p.gain.0, p.gain.1, p.gain.2)) }
        let headroom = max(peak * 1.02, 1e-3)
        let opens = Merge.opens(placed.map(\.frame))
        let writer = try LinearDNGWriter(url: url, width: sheet.width, height: sheet.height, baselineExposure: opens + Steady.log2(headroom),
                                         make: make, model: model, dateTime: ISO8601DateFormatter().string(from: date), notes: notes.joined(separator: "; "))
        let empty = try rows(placed, sheet, headroom: headroom, progress: progress) { try writer.append($0, rows: $1) }
        try writer.finish()
        var result = Stitcher.Result(width: sheet.width, height: sheet.height, projection: .flat, baselineExposure: opens + Steady.log2(headroom),
                                     empty: Double(empty) / Double(sheet.width * sheet.height))
        result.headroom = headroom
        return result
    }

    /// The picture's rows, `headroom` taken from their values, handed to `write` a band at a time; how many places no photo saw.
    static func rows(_ placed: [Placed], _ sheet: Sheet, headroom: Float, progress: (Double) -> Void = { _ in },
                     write: (UnsafeBufferPointer<Float>, Int) throws -> Void) throws -> Int {
        let band = 32
        let (width, height) = (sheet.width, sheet.height)
        var rows = [Float](repeating: 0, count: width * band * 3)
        var empty = 0
        let views = placed.map { $0.frame.picture.view }
        let most = 24
        for y0 in stride(from: 0, to: height, by: band) {
            let n = min(band, height - y0)
            var emptyRows = [Int](repeating: 0, count: n)
            let near = placed.indices.filter { placed[$0].box.y0 < y0 + n && placed[$0].box.y1 > y0 }
            rows.withUnsafeMutableBufferPointer { out in
                emptyRows.withUnsafeMutableBufferPointer { emptyRows in
                    let (out, emptyRows) = (Pointer(out.baseAddress!), Pointer(emptyRows.baseAddress!))
                    Parallel.each(n) { r in
                        let y = y0 + r
                        var lum = [Float](repeating: 0, count: most), count = lum
                        var colour = [(Float, Float, Float)](repeating: (0, 0, 0), count: most)
                        var order = [Int](repeating: 0, count: most)
                        for x in 0..<width {
                            var m = 0
                            for k in near where m < most {
                                let p = placed[k]
                                guard x >= p.box.x0, x < p.box.x1, y >= p.box.y0, y < p.box.y1,
                                      let at = seen(p, sheet, Double(x), Double(y)) else { continue }
                                let c = counts(p.frame, at.x, at.y, fine: at.fine)
                                guard c > 0, let v = views[k].sampleCubic(at.x, at.y) else { continue }
                                let veil = p.veil.at(Double(x), Double(y))
                                let rgb = (v.0 * p.gain.0 - veil.0, v.1 * p.gain.1 - veil.1, v.2 * p.gain.2 - veil.2)
                                (colour[m], count[m]) = (rgb, c)
                                lum[m] = Picture.luma.0 * rgb.0 + Picture.luma.1 * rgb.1 + Picture.luma.2 * rgb.2
                                // In order of their light, the darkest first.
                                var i = m
                                while i > 0, lum[order[i - 1]] > lum[m] { order[i] = order[i - 1]; i -= 1 }
                                order[i] = m
                                m += 1
                            }
                            let o = (r * width + x) * 3
                            guard m > 0 else {
                                (out.p[o], out.p[o + 1], out.p[o + 2]) = (0, 0, 0)
                                emptyRows.p[r] += 1
                                continue
                            }
                            // The light three tenths of them, by what they count, are under.
                            var all: Float = 0
                            for i in 0..<m { all += count[i] }
                            var under: Float = 0, low = lum[order[m - 1]]
                            for i in 0..<m {
                                under += count[order[i]]
                                if under >= 0.3 * all { low = lum[order[i]]; break }
                            }
                            let noise = 0.003 + 0.04 * max(low, 0)
                            var sum: (Float, Float, Float) = (0, 0, 0), total: Float = 0
                            for i in 0..<m {
                                let over = max(0, (lum[i] - low) / noise - 1.5)
                                let c = count[i] * Float(exp(-Double(over * over)))
                                sum = (sum.0 + colour[i].0 * c, sum.1 + colour[i].1 * c, sum.2 + colour[i].2 * c)
                                total += c
                            }
                            let k = 1 / (max(total, 1e-12) * headroom)
                            (out.p[o], out.p[o + 1], out.p[o + 2]) = (max(0, sum.0 * k), max(0, sum.1 * k), max(0, sum.2 * k))
                        }
                    }
                }
            }
            empty += emptyRows.reduce(0, +)
            try rows.withUnsafeBufferPointer { try write($0, n) }
            progress(Double(y0 + n) / Double(height))
        }
        return empty
    }
}
