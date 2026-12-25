// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth of three cameras merged (the owner, 2026-12-25: "the individual pictures have a depth map, but as soon as they are
// merged, the depth editor is no longer available"). The LiDAR's map is the main camera's: where the merge shows what the main
// camera saw, it is that map, moved to where the merge has each of its places. The ultra wide's rim around it was measured
// by nothing: there the map goes on from its own edge, across what looks alike in the picture and not across its edges, an
// estimate (docs/MERGES.md, "The depth of three cameras"). Plain Swift, tested on Linux.

import Foundation
import Still

enum MergedDepth {
    /// `map`, of all of frame `main` as the sensor lies, as `plan` shows it; and the share of it that is an estimate.
    static func drawn(_ map: DepthMap, main: Int, frames: [Frame], plan: Plan) -> (map: DepthMap, estimated: Double)? {
        guard frames.indices.contains(main), let whole = map.filled(), map.width > 1, map.height > 1 else { return nil }
        let frame = frames[main], size = (w: Double(frame.picture.width), h: Double(frame.picture.height))
        // As fine as the map is in its own frame.
        let cell = size.w / Double(map.width) * plan.focal / frame.camera.focal
        let w = max(2, Int((Double(plan.width) / cell).rounded())), h = max(2, Int((Double(plan.height) / cell).rounded()))
        let (sx, sy) = (Double(plan.width) / Double(w), Double(plan.height) / Double(h))
        func direction(_ x: Int, _ y: Int) -> (Double, Double, Double)? {
            plan.projection.direction(((Double(x) + 0.5) * sx - plan.origin.x) / plan.focal, ((Double(y) + 0.5) * sy - plan.origin.y) / plan.focal)
                .map { plan.middle.back($0) }
        }
        // How near each place is (1 / m), where the map says it; and what the widest lens sees there, for the rest.
        let near = whole.metres.map { 1 / max($0, 1e-3) }
        var says = [Float](repeating: 0, count: w * h), looks = [Float](repeating: 0, count: w * h)
        let widest = frames.min { $0.camera.focal < $1.camera.focal } ?? frame
        let seen = widest.levels.last { Double($0.width) >= Double(w) / 2 } ?? widest.levels.first
        says.withUnsafeMutableBufferPointer { says in
            looks.withUnsafeMutableBufferPointer { looks in
                let (says, looks) = (says, looks)
                Parallel.each(h) { y in
                    for x in 0..<w {
                        guard let d = direction(x, y) else { continue }
                        if let p = frame.project(d), p.0 >= 0, p.1 >= 0, p.0 <= size.w - 1, p.1 <= size.h - 1 {
                            let u = min(max((p.0 + 0.5) / size.w * Double(map.width) - 0.5, 0), Double(map.width - 1))
                            let v = min(max((p.1 + 0.5) / size.h * Double(map.height) - 0.5, 0), Double(map.height - 1))
                            let (i, j) = (min(Int(u), map.width - 2), min(Int(v), map.height - 2))
                            let (a, b) = (Float(u - Double(i)), Float(v - Double(j))), k = j * map.width + i
                            let top = near[k] + (near[k + 1] - near[k]) * a, foot = near[k + map.width] + (near[k + map.width + 1] - near[k + map.width]) * a
                            says[y * w + x] = top + (foot - top) * b
                        }
                        if let seen, let p = widest.project(d), let l = seen.sample((p.0 + 0.5) / seen.scale - 0.5, (p.1 + 0.5) / seen.scale - 0.5) {
                            looks[y * w + x] = Steady.log2(max(l, 0) + 0.002)
                        }
                    }
                }
            }
        }
        let unknown = says.reduce(0) { $0 + ($1 > 0 ? 0 : 1) }
        guard unknown < w * h else { return nil }
        if unknown > 0 { spread(&says, looks, w, h) }
        return (DepthMap(width: w, height: h, metres: says.map { 1 / max($0, 1e-4) }), Double(unknown) / Double(w * h))
    }

    /// Fills the zeros of `v` from what is around them: the middle of the neighbours', each counted by how alike the two
    /// places look, until it no longer moves. On a grid of at most 480 places a side, where it goes far in few steps.
    private static func spread(_ v: inout [Float], _ looks: [Float], _ w: Int, _ h: Int) {
        let f = max(1, Int((Double(max(w, h)) / 480).rounded(.up)))
        let (cw, ch) = ((w + f - 1) / f, (h + f - 1) / f)
        var c = [Float](repeating: 0, count: cw * ch), g = [Float](repeating: 0, count: cw * ch)
        for y in 0..<ch {
            for x in 0..<cw {
                var (sum, n, light, m) = (Float(0), Float(0), Float(0), Float(0))
                for yy in (y * f)..<min((y + 1) * f, h) { for xx in (x * f)..<min((x + 1) * f, w) {
                    let i = yy * w + xx
                    if v[i] > 0 { sum += v[i]; n += 1 }
                    light += looks[i]; m += 1
                } }
                (c[y * cw + x], g[y * cw + x]) = (n > 0 ? sum / n : 0, light / max(m, 1))
            }
        }
        let free = c.indices.filter { c[$0] == 0 }
        // Begun from a smooth guess (what fills the LiDAR's own holes), then over the picture's likeness.
        guard var d = DepthMap(width: cw, height: ch, metres: c).filled()?.metres else { return }
        func link(_ i: Int, _ j: Int) -> Float { let a = (g[i] - g[j]) / 0.25; return 1 / (1 + a * a * a * a) + 0.003 }
        for _ in 0..<300 {
            var most: Float = 0
            for red in 0..<2 {
                for i in free {
                    let (x, y) = (i % cw, i / cw)
                    guard (x + y) & 1 == red else { continue }
                    var (sum, weight) = (Float(0), Float(0))
                    if x > 0 { let k = link(i, i - 1); sum += k * d[i - 1]; weight += k }
                    if x < cw - 1 { let k = link(i, i + 1); sum += k * d[i + 1]; weight += k }
                    if y > 0 { let k = link(i, i - cw); sum += k * d[i - cw]; weight += k }
                    if y < ch - 1 { let k = link(i, i + cw); sum += k * d[i + cw]; weight += k }
                    let step = (sum / weight - d[i]) * 1.85
                    d[i] = max(d[i] + step, 1e-4)
                    most = max(most, abs(step))
                }
            }
            if most < 1e-4 { break }
        }
        for y in 0..<h {
            for x in 0..<w where v[y * w + x] <= 0 {
                let u = min(max((Float(x) + 0.5) / Float(f) - 0.5, 0), Float(cw - 1)), t = min(max((Float(y) + 0.5) / Float(f) - 0.5, 0), Float(ch - 1))
                let (i, j) = (min(Int(u), max(cw - 2, 0)), min(Int(t), max(ch - 2, 0))), (a, b) = (u - Float(i), t - Float(j))
                let k = j * cw + i, right = cw > 1 ? 1 : 0, down = ch > 1 ? cw : 0
                let top = d[k] + (d[k + right] - d[k]) * a, foot = d[k + down] + (d[k + down + right] - d[k + down]) * a
                v[y * w + x] = top + (foot - top) * b
            }
        }
    }
}
