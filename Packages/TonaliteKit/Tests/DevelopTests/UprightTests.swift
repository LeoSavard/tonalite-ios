// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Upright, held to the server's own tests (tonality-editor, crates/color/src/upright.rs).

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("Upright")
struct UprightTests {
    /// A picture of a known geometry's inverse: a grid of vertical and horizontal edges on a facade, seen through
    /// `g`'s own map backwards, so the true answer is `g`.
    static func facade(_ g: Geometry, _ w: Int, _ h: Int) -> [Float] {
        let a = Double(w) / Double(h)
        let toPlane = g.planeToPicture(a).inverse
        let iso = Geometry.toIso(a)
        let isoInverse = iso.inverse
        // Supersampled 4 × 4, as a lens and a sensor's pixels average: unaliased edges, whose angles a detector can
        // measure without the staircase pulling them toward the pixel grid.
        func shade(_ p: SIMD2<Double>) -> Double {
            let q = Geometry.map(isoInverse, Geometry.map(toPlane, Geometry.map(iso, p)))
            // Windows: bright panels on a darker wall, in plane coordinates.
            let u = (q.x * 9).truncatingRemainder(dividingBy: 1), v = (q.y * 7).truncatingRemainder(dividingBy: 1)
            let (uu, vv) = (u < 0 ? u + 1 : u, v < 0 ? v + 1 : v)
            return (0.2..<0.8).contains(uu) && (0.25..<0.75).contains(vv) ? 0.6 : 0.08
        }
        return (0..<w * h).map { i in
            var s = 0.0
            for j in 0..<4 {
                for k in 0..<4 {
                    s += shade(SIMD2((Double(i % w) + (Double(k) + 0.5) / 4) / Double(w), (Double(i / w) + (Double(j) + 0.5) / 4) / Double(h)))
                }
            }
            return Float(s / 16)
        }
    }

    @Test("A tilted facade is stood up")
    func aTiltedFacade() throws {
        let (w, h) = (900, 600)
        let a = Double(w) / Double(h)
        var truth = Geometry()
        truth.angle = 3
        truth.vertical = 35
        truth.horizontal = -15
        let lum = Self.facade(truth, w, h)
        let segs = Upright.segments(lum, width: w, height: h)
        let (v, hz) = Upright.families(segs, aspect: a)
        #expect(v.count > 10 && hz.count > 10, "\(segs.count) segments: \(v.count) vertical, \(hz.count) horizontal")
        let vert = try #require(Upright.solve(Geometry(), aspect: a, segments: segs, mode: .vertical, focal: nil))
        let full = try #require(Upright.solve(Geometry(), aspect: a, segments: segs, mode: .full, focal: nil))
        _ = try #require(Upright.solve(Geometry(), aspect: a, segments: segs, mode: .level, focal: nil))
        #expect(abs(full.angle - truth.angle) < 0.3, "\(full)")
        #expect(abs(full.vertical - truth.vertical) < 2, "\(full)")
        #expect(abs(full.horizontal - truth.horizontal) < 2, "\(full)")
        // Vertical alone makes the verticals true: its cost on them is near nothing.
        #expect(Upright.cost(vert, a, v, []) < 1e-3 * Double(v.count))
        // Every facade line agrees with its family's vanishing point.
        #expect(Double(Upright.consensus(v, aspect: a).count) > 0.9 * Double(v.count))
        // And the crop was refitted inside the corrected picture.
        #expect(full.crop != Geometry().crop)
    }

    /// Near-vertical edges that share no vanishing point — strands of fur, at random leans — are not verticals: a
    /// facade's lines among them are found, and alone they give no answer.
    @Test("Stray lines are left out")
    func strayLines() throws {
        let a = 1.5
        var truth = Geometry()
        truth.vertical = 30
        let (w, h) = (900, 600)
        let facadeLines = Upright.families(Upright.segments(Self.facade(truth, w, h), width: w, height: h), aspect: a).verticals
        var s: UInt64 = 99
        func r() -> Double {
            s ^= s << 13
            s ^= s >> 7
            s ^= s << 17
            return Double(s % 10_000) / 10_000
        }
        let strays: [Segment] = (0..<60).map { _ in
            let (x, y, lean, len) = (r(), r(), (r() - 0.5) * 0.6, 0.05 + 0.1 * r())
            return Segment(a: SIMD2(x, y), b: SIMD2(x + lean * len / a, y + len))
        }
        #expect(Upright.consensus(strays, aspect: a).isEmpty, "strays alone share no vanishing point")
        let mixed = facadeLines + strays
        let kept = Upright.consensus(mixed, aspect: a)
        let fromFacade = kept.filter { facadeLines.contains($0) }.count
        #expect(Double(fromFacade) > 0.9 * Double(facadeLines.count), "kept \(kept.count) of \(mixed.count), \(fromFacade) from the facade")
        #expect(kept.count - fromFacade < 6, "few strays agree by chance")
        let solved = try #require(Upright.solve(Geometry(), aspect: a, segments: mixed, mode: .vertical, focal: nil))
        #expect(abs(solved.vertical - truth.vertical) < 2, "\(solved)")
    }

    /// A photo with no lines to speak of gives no answer rather than a wrong one.
    @Test("No lines, no answer")
    func noLines() {
        let (w, h) = (300, 200)
        let lum: [Float] = (0..<w * h).map { i in 0.2 + 0.05 * Float((i * 7919) % 13) / 13 }
        let segs = Upright.segments(lum, width: w, height: h)
        #expect(Upright.solve(Geometry(), aspect: 1.5, segments: segs, mode: .vertical, focal: nil) == nil)
    }

    /// With the real lens longer than the virtual camera's, the same vertical correction needs the picture made
    /// taller (the real tilt was smaller, so less foreshortening to undo) — Aspect positive — and shorter for a wider
    /// lens.
    @Test("Aspect follows the real lens")
    func aspectFollowsTheLens() throws {
        var g = Geometry()
        g.vertical = 40
        let long = try #require(Upright.aspect(for: g, focal: 2))
        let wide = try #require(Upright.aspect(for: g, focal: 0.5))
        let same = try #require(Upright.aspect(for: g, focal: Geometry.focalDiagonals))
        #expect(abs(same) < 1e-9)
        #expect(long > 0 && wide < 0, "long \(long), wide \(wide)")
    }
}
