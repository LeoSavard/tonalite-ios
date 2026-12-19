// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A mask layer's edge (tonality-editor, crates/color/src/params.rs's `MaskEdge::plan` and its test, and
// shaders/client/mask_edge.wgsl).

import Foundation
import Testing
@testable import Develop

struct MaskEdgeTests {
    /// `edge_plans_follow_the_mask_size`: the reach follows the mask's size, the blur's radius stays within 16 texels,
    /// shifting out lowers the threshold, an edge too narrow to see is none.
    @Test func thePlanIsTheServers() throws {
        let edge = MaskEdge(width: 100, feather: 50, shift: 100)
        let p = try #require(edge.plan(width: 4000, height: 3000))
        #expect(p.scale == 13 && p.small.width == 308 && p.small.height == 231)
        #expect(abs(p.radius - 200.0 / 13) < 1e-5)
        #expect(abs(p.threshold - 0.05) < 1e-6 && p.ramp == 0.5)
        let proxy = try #require(edge.plan(width: 1000, height: 750))
        #expect(proxy.scale == 4 && proxy.radius == 12.5, "the same edge on a proxy, in its pixels")
        #expect(MaskEdge(width: 0, feather: 50, shift: 100).plan(width: 4000, height: 3000) == nil)
        #expect(abs((MaskEdge(width: 100, feather: 50, shift: -100).plan(width: 100, height: 100)?.threshold ?? 0) - 0.95) < 1e-6)
    }

    @Test func shiftMovesTheEdgeAndFeatherSoftensIt() {
        // A hard half: the left half selected.
        let (w, h) = (200, 40)
        let half = (0..<(w * h)).map { Double($0 % w < w / 2 ? 1 : 0) }
        func crossing(_ m: [Double]) -> Int { (0..<w).first { m[(h / 2) * w + $0] < 0.5 } ?? w }
        let kept = MaskEdge(width: 50, feather: 100, shift: 0).apply(half, width: w, height: h)
        #expect(abs(crossing(kept) - w / 2) <= 1)
        let out = MaskEdge(width: 50, feather: 100, shift: 100).apply(half, width: w, height: h)
        let inward = MaskEdge(width: 50, feather: 100, shift: -100).apply(half, width: w, height: h)
        #expect(crossing(out) > w / 2 + 1 && crossing(inward) < w / 2 - 1)
        // Soft over a few pixels with feather; nearly a step without.
        func ramp(_ m: [Double]) -> Int { (0..<w).filter { let v = m[(h / 2) * w + $0]; return v > 0.05 && v < 0.95 }.count }
        let crisp = MaskEdge(width: 50, feather: 0, shift: 0).apply(half, width: w, height: h)
        #expect(ramp(kept) > ramp(crisp))
        // Too narrow to show: the mask as it was.
        #expect(MaskEdge(width: 0).apply(half, width: w, height: h) == half)
    }

    @Test func aLayersMaskTakesItsEdgeLast() {
        var layer = MaskLayer.new(.brush)
        layer.strokes = [Stroke(erase: false, radius: 0.2, feather: 0, flow: 1, points: [[0.45, 0.5], [0.55, 0.5]])]
        let plain = MaskRaster.render(layer, width: 64, height: 64)
        layer.edge = MaskEdge(width: 100, feather: 100, shift: 100)
        let grown = MaskRaster.render(layer, width: 64, height: 64)
        #expect(grown.reduce(0, +) > plain.reduce(0, +))
    }
}
