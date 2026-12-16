// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A model mask's band (tonality-editor, crates/color/src/params.rs's `MaskRange::uniform` and
// shaders/client/brush_composite.wgsl's `in_range`): a depth layer's band of distance.

import Develop
import Testing

@Suite("A mask's band")
struct MaskRangeTests {
    @Test("Inside the band the mask is kept, beyond the feather it is gone, either end given first")
    func theBand() {
        let r = MaskRange(from: 60, to: 30, feather: 10)
        #expect(r.uniform == SIMD3(0.3, 0.6, 0.1))
        #expect(r.weight(0.45) == 1 && r.weight(0.3) == 1 && r.weight(0.6) == 1)
        #expect(r.weight(0.15) == 0 && r.weight(0.75) == 0)
        #expect(r.weight(0.25) > 0 && r.weight(0.25) < 1 && abs(r.weight(0.25) - r.weight(0.65)) < 1e-12)
        // No feather is a hard edge.
        let hard = MaskRange(from: 30, to: 60, feather: 0)
        #expect(hard.weight(0.2999) < 0.01 && hard.weight(0.3) == 1 && hard.weight(0.6001) < 0.01)
    }

    @Test("A depth layer reads the photo's map through its band, before the strokes")
    func aDepthLayer() {
        // Nearness rising left to right.
        let (w, h) = (16, 4)
        let map = DepthMap(width: w, height: h, nearness: (0..<(w * h)).map { Float($0 % w) / Float(w - 1) })
        var layer = MaskLayer(mask: "depth")
        #expect(layer.renders(models: ["depth"]) && !layer.renders(models: []))
        layer.range = MaskRange(from: 0, to: 40, feather: 0)
        let out = MaskRaster.render(layer, width: w, height: h, model: ModelMask(depth: map))
        #expect(out[0] == 1 && out[w - 1] == 0)
        // A stroke paints over what the band left out.
        layer.strokes = [Stroke(erase: false, radius: 0.2, feather: 0, flow: 1, points: [[0.95, 0.5]])]
        let painted = MaskRaster.render(layer, width: w, height: h, model: ModelMask(depth: map))
        #expect(painted[w + w - 1] > 0.9)
    }
}
