// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where each frame is taken from (docs/PANORAMA.md, "Seams"): blended everywhere they overlap, frames of moving
// things (branches in the wind, water, people) show them twice, as ghosts. Instead each place of the picture comes from
// one frame, and the seams between frames are cut where the frames agree (V. Kwatra, A. Schödl, I. Essa, G. Turk,
// A. Bobick, "Graphcut Textures", SIGGRAPH 2003; the cut by MaxFlow.swift). On a coarse grid over the plan, each frame
// is seen as the log of its luminance (its exposure corrected); the frames are laid one after another, each cut
// against what is already laid, along the path where the two differ least; then each grid cell's frame is softened
// over a cell or two each way, so that a seam is a narrow blend rather than a step. Plain Swift, tested on Linux.

import Foundation
import Still

public struct Seams: Sendable {
    /// Pixels of the plan a cell is wide and high.
    public let cell: Int
    public let width: Int
    public let height: Int
    /// The frame each cell comes from; -1 none.
    public var labels: [Int16]
    /// Each cell's softened frames: `kept` frames and their shares a cell, -1 for none.
    static let kept = 4
    var softFrames: [Int16]
    var softShares: [Float]
    /// What the cut cost, the cells cut through disagreement, and how many cells two frames or more saw.
    public var notes: String = ""

    /// The plan's pixel (x, y)'s share for frame `i`: the softened shares of the four cells around it, bilinear.
    public func share(_ i: Int, x: Int, y: Int) -> Float { shares { $0.share(i, x: x, y: y) } }

    /// The shares as a loop over a merge's pixels reads them: where the arrays are, held by whoever loops (`shares`).
    struct Shares {
        let cell: Int
        let width: Int
        let height: Int
        let frames: UnsafePointer<Int16>
        let values: UnsafePointer<Float>

        /// `Seams.share`.
        @inline(__always)
        func share(_ i: Int, x: Int, y: Int) -> Float {
            let fx = (Double(x) + 0.5) / Double(cell) - 0.5, fy = (Double(y) + 0.5) / Double(cell) - 0.5
            let x0 = max(0, min(width - 1, Int(fx.rounded(.down)))), y0 = max(0, min(height - 1, Int(fy.rounded(.down))))
            let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
            let tx = Float(max(0, min(1, fx - Double(x0)))), ty = Float(max(0, min(1, fy - Double(y0))))
            let label = Int16(i)
            @inline(__always) func at(_ cx: Int, _ cy: Int) -> Float {
                let base = (cy * width + cx) * Seams.kept
                for k in 0..<Seams.kept where frames[base + k] == label { return values[base + k] }
                return 0
            }
            let top = at(x0, y0) * (1 - tx) + at(x1, y0) * tx
            let bottom = at(x0, y1) * (1 - tx) + at(x1, y1) * tx
            return top * (1 - ty) + bottom * ty
        }
    }

    func shares<R>(_ body: (Shares) throws -> R) rethrows -> R {
        try softFrames.withUnsafeBufferPointer { frames in
            try softShares.withUnsafeBufferPointer { values in
                try body(Shares(cell: cell, width: width, height: height, frames: frames.baseAddress!, values: values.baseAddress!))
            }
        }
    }

    /// Each frame as the grid sees it: where it covers, the log of its corrected luminance and how far from its edges.
    struct Look {
        var x0 = 0, y0 = 0, w = 0, h = 0
        var value: [Float] = []
        /// From 0 at its edge to 1 a half of its short side in; -1 outside.
        var inner: [Float] = []
        /// How much fine detail it has there: the log of the mean size of its luminance's Laplacian (of the log) at
        /// its finest level, over the cell and the cells around. Where two frames see the same, the one with less is
        /// blurred: shaken, or out of focus.
        var detail: [Float] = []
        /// How far that is to be believed, up to 1: in the dark the noise is what is fine, and the frame with more of
        /// it is the worse one.
        var light: [Float] = []
        /// How far its light there is lost, 0 to 1: a channel at the sensor's white or next to it.
        var blown: [Float] = []
        /// The light its frame was given (`Frame.exposure`).
        var exposure = 0.0

        @inline(__always) func index(_ x: Int, _ y: Int) -> Int? {
            let u = x - x0, v = y - y0
            guard u >= 0, v >= 0, u < w, v < h else { return nil }
            let i = v * w + u
            return inner[i] >= 0 ? i : nil
        }
    }

    /// What a frame costs a cell for each unit of the log of detail it lacks against the other (`Look.detail`).
    static let sharpness = 0.1
    /// The level, of white 1, where the detail is believed by half (`Look.light`).
    static let dim: Float = 0.01
    /// How far from its frame's edge a detail is claimed whole (`Look.inner`): nearer, by the share of the way there. The
    /// first and last of the sensor's rows have two to four times the noise of the middle ones, at any light, and a cut
    /// that took it for detail ran along the frames' ends, and gave whole places to the noisier frame.
    static let claimed: Float = 0.25
    /// What a frame given twice the other's light, or more, costs a cell where its own is lost and the other's is not
    /// (`Look.blown`); less where it was given less than twice, and nothing between frames of one exposure, which lose
    /// the same but for their shading.
    static let lost = 1.0

    /// The seams for `frames` through `plan`, on a grid of at most `cells` cells. `order` is the order the frames are
    /// laid in (each cut against those before); by default, the frame the others overlap most first, then each the
    /// frame that overlaps those laid most. `blend` is how many cells a seam is softened over, each way.
    public static func cut(_ frames: [Frame], plan: Plan, photometric: Photometric, cells: Int = 2_000_000,
                           blend: Int = 1, progress: (Double) -> Void = { _ in }) -> Seams {
        let cell = max(1, Int((Double(plan.width * plan.height) / Double(cells)).squareRoot().rounded(.up)))
        let gw = (plan.width + cell - 1) / cell, gh = (plan.height + cell - 1) / cell
        // Each frame's look, over the cells its outline covers.
        var looks = [Look](repeating: Look(), count: frames.count)
        looks.withUnsafeMutableBufferPointer { out in
            Parallel.each(frames.count) { i in
                out[i] = Self.look(frames[i], i, plan: plan, cell: cell, gw: gw, gh: gh, photometric: photometric)
            }
        }
        progress(0.1)
        // The overlaps, in cells, for the order.
        var overlap = [[Int]](repeating: [Int](repeating: 0, count: frames.count), count: frames.count)
        for i in frames.indices {
            for j in frames.indices where j > i {
                let a = looks[i], b = looks[j]
                let x0 = max(a.x0, b.x0), x1 = min(a.x0 + a.w, b.x0 + b.w)
                let y0 = max(a.y0, b.y0), y1 = min(a.y0 + a.h, b.y0 + b.h)
                guard x0 < x1, y0 < y1 else { continue }
                var n = 0
                for y in y0..<y1 { for x in x0..<x1 where a.index(x, y) != nil && b.index(x, y) != nil { n += 1 } }
                overlap[i][j] = n; overlap[j][i] = n
            }
        }
        var order: [Int] = []
        var laid = Set<Int>()
        if let start = frames.indices.max(by: { overlap[$0].reduce(0, +) < overlap[$1].reduce(0, +) }) {
            order.append(start); laid.insert(start)
        }
        while order.count < frames.count {
            let next = frames.indices.filter { !laid.contains($0) }
                .max { a, b in laid.reduce(0) { $0 + overlap[a][$1] } < laid.reduce(0) { $0 + overlap[b][$1] } }!
            order.append(next); laid.insert(next)
        }

        var labels = [Int16](repeating: -1, count: gw * gh)
        var laidValue = [Float](repeating: 0, count: gw * gh)
        var laidInner = [Float](repeating: 0, count: gw * gh)
        var laidDetail = [Float](repeating: 0, count: gw * gh)
        var laidLight = [Float](repeating: 0, count: gw * gh)
        var laidBlown = [Float](repeating: 0, count: gw * gh)
        var cost: Int64 = 0
        var shared = 0
        for (step, k) in order.enumerated() {
            let look = looks[k]
            // The cells this frame covers: those already laid are cut between the laid and this frame.
            var node = [Int32](repeating: -1, count: look.w * look.h)
            var cells: [(Int, Int)] = []
            for v in 0..<look.h {
                for u in 0..<look.w where look.inner[v * look.w + u] >= 0 {
                    let x = look.x0 + u, y = look.y0 + v, g = y * gw + x
                    if labels[g] < 0 {
                        labels[g] = Int16(k); laidValue[g] = look.value[v * look.w + u]; laidInner[g] = look.inner[v * look.w + u]
                        laidDetail[g] = look.detail[v * look.w + u]; laidLight[g] = look.light[v * look.w + u]
                        laidBlown[g] = look.blown[v * look.w + u]
                    } else {
                        node[v * look.w + u] = Int32(cells.count)
                        cells.append((x, y))
                    }
                }
            }
            shared += cells.count
            guard !cells.isEmpty else { progress(0.1 + 0.8 * Double(step + 1) / Double(order.count)); continue }
            // The graph: the source keeps what is laid, the sink takes this frame. Costs in thousandths of a log unit.
            var graph = MaxFlow(nodes: cells.count)
            let scale = 1000.0
            /// How much the laid frame and this one differ at a cell: their logs apart, at most 1 (a moving thing is
            /// as bad as can be wherever it is).
            func differ(_ x: Int, _ y: Int) -> Double {
                guard let i = look.index(x, y) else { return 1 }
                return Double(min(1, abs(laidValue[y * gw + x] - look.value[i])))
            }
            let floor = 0.02
            for (n, (x, y)) in cells.enumerated() {
                let i = look.index(x, y)!, g = y * gw + x
                // A frame near its own edge is a little worse (its fall-off, its lens's softness).
                var keep = 0.05 * Double(1 - laidInner[g])
                var take = 0.05 * Double(1 - look.inner[i])
                // A frame blurred where the other is sharp is worse, by how much detail it lacks (the trees' set
                // has five photos shaken all over; without this, the cut took whole regions from them). Only where
                // there is light: in a dark scene the cut ran along the frames' very ends, where their noise is most
                // (the owner's capture of 2026-12-24); and less near the end of the frame that claims it, where at any
                // light the noise is more.
                let more = max(-2, min(2, look.detail[i] - laidDetail[g]))
                let claim = min(1, (more > 0 ? look.inner[i] : laidInner[g]) / Self.claimed)
                let sharper = Double(more * min(look.light[i], laidLight[g]) * claim)
                if sharper > 0 { keep += Self.sharpness * sharper } else { take -= Self.sharpness * sharper }
                // A frame that lost its light there gives way to one that was given less and has it.
                let gone = Double(laidBlown[g] - look.blown[i])
                let given = (looks[Int(labels[g])].exposure - look.exposure) / M_LN2
                if gone > 0 { keep += Self.lost * gone * min(1, max(0, given)) } else { take -= Self.lost * gone * min(1, max(0, -given)) }
                // Neighbours not in the graph: the laid alone (the cut must not take this frame beside it without
                // paying) or this frame alone (the same, the other way).
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let qx = x + dx, qy = y + dy
                    guard qx >= 0, qy >= 0, qx < gw, qy < gh else { continue }
                    let inFrame = look.index(qx, qy)
                    if let j = inFrame, node[j] >= 0 { continue }
                    let laidThere = labels[qy * gw + qx] >= 0 && labels[qy * gw + qx] != Int16(k)
                    let d = 2 * differ(x, y) + floor
                    if inFrame == nil, laidThere { take += d }       // beside the laid only
                    else if inFrame != nil, !laidThere { keep += d } // beside this frame only
                }
                graph.setTerminals(n, source: Int64(take * scale), sink: Int64(keep * scale))
                // Edges to the right and below, within the graph.
                for (dx, dy) in [(1, 0), (0, 1)] {
                    let qx = x + dx, qy = y + dy
                    guard let j = look.index(qx, qy), node[j] >= 0 else { continue }
                    let c = Int64((differ(x, y) + differ(qx, qy) + floor) * scale)
                    graph.addEdge(n, Int(node[j]), c, c)
                }
            }
            cost += graph.solve()
            for (n, (x, y)) in cells.enumerated() where !graph.onSourceSide(n) {
                let i = look.index(x, y)!, g = y * gw + x
                labels[g] = Int16(k); laidValue[g] = look.value[i]; laidInner[g] = look.inner[i]
                laidDetail[g] = look.detail[i]; laidLight[g] = look.light[i]; laidBlown[g] = look.blown[i]
            }
            progress(0.1 + 0.8 * Double(step + 1) / Double(order.count))
        }

        let (softFrames, softShares) = soften(labels, looks: looks, gw: gw, gh: gh, blend: blend)
        progress(1)
        var out = Seams(cell: cell, width: gw, height: gh, labels: labels, softFrames: softFrames, softShares: softShares)
        out.notes = String(format: "seams cut on a grid of %d × %d (%d px a cell), %d cells seen twice or more, cost %.1f",
                           gw, gh, cell, shared, Double(cost) / 1000)
        return out
    }

    /// Softened: each cell's share of each frame, the mean over the cells `blend` around it of those whose frame
    /// covers this cell (a frame never given where it does not see).
    private static func soften(_ labels: [Int16], looks: [Look], gw: Int, gh: Int, blend: Int) -> ([Int16], [Float]) {
        var softFrames = [Int16](repeating: -1, count: gw * gh * kept)
        var softShares = [Float](repeating: 0, count: gw * gh * kept)
        softFrames.withUnsafeMutableBufferPointer { sf in
            softShares.withUnsafeMutableBufferPointer { ss in
                Parallel.each(gh) { y in
                    var counts: [Int16: Float] = [:]
                    for x in 0..<gw {
                        counts.removeAll(keepingCapacity: true)
                        for dy in -blend...blend {
                            for dx in -blend...blend {
                                let qx = x + dx, qy = y + dy
                                guard qx >= 0, qy >= 0, qx < gw, qy < gh else { continue }
                                let l = labels[qy * gw + qx]
                                guard l >= 0, looks[Int(l)].index(x, y) != nil else { continue }
                                counts[l, default: 0] += 1
                            }
                        }
                        // Of frames with as many cells, the first: a dictionary's own order changes from one run to
                        // the next, and with it which of five frames about a cell were the four kept.
                        let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(kept)
                        let sum = top.reduce(Float(0)) { $0 + $1.value }
                        for (k, e) in top.enumerated() {
                            sf[(y * gw + x) * kept + k] = e.key
                            ss[(y * gw + x) * kept + k] = e.value / max(sum, 1e-6)
                        }
                    }
                }
            }
        }
        return (softFrames, softShares)
    }

    /// Seams already cut, here or elsewhere (`Merge.Decided`): `labels` is the frame each cell of the grid was
    /// given, and the softening is made again from them. nil when they are not a grid of that size for these frames.
    public static func decided(_ frames: [Frame], plan: Plan, photometric: Photometric, cell: Int, width gw: Int, height gh: Int,
                               labels: [Int16], blend: Int = 1) -> Seams? {
        guard cell > 0, gw == (plan.width + cell - 1) / cell, gh == (plan.height + cell - 1) / cell, labels.count == gw * gh,
              labels.allSatisfy({ $0 >= -1 && $0 < frames.count }) else { return nil }
        var looks = [Look](repeating: Look(), count: frames.count)
        looks.withUnsafeMutableBufferPointer { out in
            Parallel.each(frames.count) { i in
                out[i] = Self.look(frames[i], i, plan: plan, cell: cell, gw: gw, gh: gh, photometric: photometric)
            }
        }
        let (softFrames, softShares) = soften(labels, looks: looks, gw: gw, gh: gh, blend: blend)
        return Seams(cell: cell, width: gw, height: gh, labels: labels, softFrames: softFrames, softShares: softShares)
    }

    /// The labels as runs, row after row: a frame (-1 none), then how many cells in a row it has, and so on. A cut's
    /// regions are few and large, and this is how what was decided is written (`Merge.Solution.Cut.runs`).
    public var runs: [Int] {
        var out: [Int] = []
        var i = 0
        while i < labels.count {
            var j = i + 1
            while j < labels.count, labels[j] == labels[i] { j += 1 }
            out.append(Int(labels[i])); out.append(j - i)
            i = j
        }
        return out
    }

    /// The labels of `runs`; nil when they are not `count` cells' worth.
    public static func labels(runs: [Int], count: Int) -> [Int16]? {
        guard runs.count % 2 == 0 else { return nil }
        var out: [Int16] = []
        out.reserveCapacity(count)
        for k in stride(from: 0, to: runs.count, by: 2) {
            let (label, n) = (runs[k], runs[k + 1])
            guard label >= -1, label <= Int(Int16.max), n > 0, out.count + n <= count else { return nil }
            out.append(contentsOf: repeatElement(Int16(label), count: n))
        }
        return out.count == count ? out : nil
    }

    /// How far the light is lost about `p`: the brightest of the three channels at nine places up to `reach` pixels
    /// away (`Picture.lost`), their mean.
    private static func blown(_ picture: Picture, around p: (Double, Double), reach: Double) -> Float {
        var sum: Float = 0
        for dy in -1...1 {
            for dx in -1...1 {
                let x = Int((p.0 + Double(dx) * reach).rounded()), y = Int((p.1 + Double(dy) * reach).rounded())
                guard let c = picture.sample(Double(min(max(x, 0), picture.width - 1)), Double(min(max(y, 0), picture.height - 1)))
                else { continue }
                sum += Picture.lost(max(c.0, c.1, c.2))
            }
        }
        return sum / 9
    }

    /// Frame `i` on the grid: for each cell its outline covers, the log of its luminance (corrected by its exposure,
    /// from the luminance level nearest the cell's size) and how far in from its edges.
    static func look(_ v: Frame, _ i: Int, plan: Plan, cell: Int, gw: Int, gh: Int, photometric: Photometric) -> Look {
        var lo = (Int.max, Int.max), hi = (Int.min, Int.min)
        let w = Double(v.picture.width), h = Double(v.picture.height), n = 32
        for k in 0...n {
            let t = Double(k) / Double(n)
            for (x, y) in [(t * w, 0.0), (t * w, h), (0, t * h), (w, t * h)] {
                guard let p = plan.projection.place(plan.middle.apply(v.direction(x - 0.5, y - 0.5))) else { continue }
                let px = Int((p.0 * plan.focal + plan.origin.x) / Double(cell)), py = Int((p.1 * plan.focal + plan.origin.y) / Double(cell))
                lo = (min(lo.0, px), min(lo.1, py)); hi = (max(hi.0, px), max(hi.1, py))
            }
        }
        guard lo.0 <= hi.0 else { return Look() }
        let x0 = max(0, lo.0 - 1), y0 = max(0, lo.1 - 1)
        let x1 = min(gw - 1, hi.0 + 1), y1 = min(gh - 1, hi.1 + 1)
        guard x0 <= x1, y0 <= y1 else { return Look() }
        var look = Look(x0: x0, y0: y0, w: x1 - x0 + 1, h: y1 - y0 + 1)
        look.value = Array(repeating: 0, count: look.w * look.h)
        look.inner = Array(repeating: -1, count: look.w * look.h)
        look.light = Array(repeating: 0, count: look.w * look.h)
        look.blown = Array(repeating: 0, count: look.w * look.h)
        look.exposure = v.exposure
        // What the frame was given beyond the reference is not counted as light: it may be the sensor's gain, which
        // makes the noise brighter with the rest.
        let less = Float(Steady.exp(-max(0, v.exposure)))
        // The level whose pixels are nearest a cell's size in the frame: the frame's pixels a plan pixel, at its middle.
        let ratio = v.camera.focal / plan.focal * Double(cell)
        var level = 0
        for (k, l) in v.levels.enumerated() where l.scale <= max(1, ratio) { level = k }
        let lum = v.levels[level]
        let fine = v.levels[0]
        var raw = [Float](repeating: -1, count: look.w * look.h)
        let half = 0.5 * min(w, h)
        for cy in y0...y1 {
            for cx in x0...x1 {
                let px = cx * cell + cell / 2, py = cy * cell + cell / 2
                guard let d = plan.direction(min(px, plan.width - 1), min(py, plan.height - 1)), let p = v.project(d) else { continue }
                let edge = min(p.0 + 0.5, w - 0.5 - p.0, p.1 + 0.5, h - 0.5 - p.1) - Frame.edge
                guard edge > 0, let l = lum.sample((p.0 + 0.5) / lum.scale - 0.5, (p.1 + 0.5) / lum.scale - 0.5) else { continue }
                let k = (cy - y0) * look.w + (cx - x0)
                look.value[k] = Steady.log(max(l, 1e-4) / photometric.factor(i, v, x: p.0, y: p.1))
                look.inner[k] = Float(min(1, edge / half))
                let least = l * less
                look.light[k] = least * least / (least * least + Self.dim * Self.dim)
                look.blown[k] = Self.blown(v.picture, around: p, reach: ratio / 2)
                // The detail: the Laplacian at the finest level, at points a pixel or more apart across the cell.
                let fx = (p.0 + 0.5) / fine.scale - 0.5, fy = (p.1 + 0.5) / fine.scale - 0.5
                let reach = max(1, Int((ratio / fine.scale / 2).rounded()))
                let stride = max(1, reach / 2)
                var sum: Float = 0, count: Float = 0
                for dy in Swift.stride(from: -reach, through: reach, by: stride) {
                    for dx in Swift.stride(from: -reach, through: reach, by: stride) {
                        let x = Int(fx.rounded()) + dx, y = Int(fy.rounded()) + dy
                        guard x >= 1, y >= 1, x < fine.width - 1, y < fine.height - 1 else { continue }
                        let c = y * fine.width + x
                        func lg(_ j: Int) -> Float { Steady.log(max(fine.values[j], 1e-4)) }
                        sum += abs(4 * lg(c) - lg(c - 1) - lg(c + 1) - lg(c - fine.width) - lg(c + fine.width))
                        count += 1
                    }
                }
                raw[k] = count > 0 ? sum / count : -1
            }
        }
        // Smoothed over the cells around (two each way), where the frame covers.
        look.detail = Array(repeating: 0, count: look.w * look.h)
        for v in 0..<look.h {
            for u in 0..<look.w where look.inner[v * look.w + u] >= 0 {
                var sum: Float = 0, count: Float = 0
                for dv in -2...2 {
                    for du in -2...2 {
                        let a = u + du, b = v + dv
                        guard a >= 0, b >= 0, a < look.w, b < look.h, raw[b * look.w + a] >= 0 else { continue }
                        sum += raw[b * look.w + a]; count += 1
                    }
                }
                look.detail[v * look.w + u] = Steady.log(0.01 + (count > 0 ? sum / count : 0))
            }
        }
        return look
    }
}
