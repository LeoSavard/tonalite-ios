// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mask layers' reference (Masks.swift): plain Swift, so these run on Linux too. After the web's own cases
// (tonality-editor: `Gradient::weight`'s tests in crates/color/src/params.rs, crates/color/src/color_range.rs).

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("Masks")
struct MasksTests {
    private func parameters(_ r: EditRecipe, raw: Bool = true) -> (DevelopParameters, MaskParameters) {
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: raw)
        return (p, MaskParameters(r, global: p, asShot: WhitePoint.d65, headroom: 1, isRAW: raw))
    }

    private let colours: [RGB] = [
        RGB(0.18, 0.18, 0.18), RGB(0.02, 0.01, 0.005), RGB(0.6, 0.3, 0.1), RGB(0.05, 0.2, 0.4), RGB(1.4, 1.1, 0.8),
    ]

    private func close(_ a: RGB, _ b: RGB, _ tolerance: Double = 1e-9) -> Bool {
        let d = a - b
        return max(abs(d.x), abs(d.y), abs(d.z)) < tolerance
    }

    @Test("A linear gradient is full before its start, none past its end, and falls evenly between")
    func linear() {
        let g = MaskGradient.linear(from: [0.5, 0.2], to: [0.5, 0.6]).pixels(width: 100, height: 100)
        #expect(MaskGradient.weight(g, at: SIMD2(50, 10)) == 1)
        #expect(MaskGradient.weight(g, at: SIMD2(10, 20)) == 1)
        #expect(abs(MaskGradient.weight(g, at: SIMD2(80, 40)) - 0.5) < 1e-12)
        #expect(abs(MaskGradient.weight(g, at: SIMD2(0, 50)) - 0.25) < 1e-12)
        #expect(MaskGradient.weight(g, at: SIMD2(50, 90)) == 0)
    }

    @Test("A radial gradient is full inside, none at its outline, its axes on the long edge and turned by its angle")
    func radial() {
        // 200 × 100: the axes are fractions of the 200 px long edge, 40 and 20 px.
        let flat = MaskGradient.radial(centre: [0.5, 0.5], axes: [0.2, 0.1], angle: 0, feather: 50).pixels(width: 200, height: 100)
        #expect(MaskGradient.weight(flat, at: SIMD2(100, 50)) == 1)
        #expect(MaskGradient.weight(flat, at: SIMD2(119, 50)) == 1)  // inside half the radius
        #expect(abs(MaskGradient.weight(flat, at: SIMD2(130, 50)) - 0.5) < 1e-12)  // ¾ of the way out
        #expect(MaskGradient.weight(flat, at: SIMD2(140, 50)) == 0)
        #expect(abs(MaskGradient.weight(flat, at: SIMD2(100, 65)) - 0.5) < 1e-12)  // the short axis, 20 px
        // Turned a right angle, the long axis is upright.
        let turned = MaskGradient.radial(centre: [0.5, 0.5], axes: [0.2, 0.1], angle: 90, feather: 50).pixels(width: 200, height: 100)
        #expect(abs(MaskGradient.weight(turned, at: SIMD2(100, 80)) - 0.5) < 1e-9)
        #expect(abs(MaskGradient.weight(turned, at: SIMD2(115, 50)) - 0.5) < 1e-9)
        // No feather: a hard edge.
        let hard = MaskGradient.radial(centre: [0.5, 0.5], axes: [0.2, 0.1], angle: 0, feather: 0).pixels(width: 200, height: 100)
        #expect(MaskGradient.weight(hard, at: SIMD2(139, 50)) == 1)
        #expect(MaskGradient.weight(hard, at: SIMD2(141, 50)) == 0)
    }

    @Test("A stroke lays down its flow once, fading over its edge; painting adds to the mask and erasing takes away")
    func brush() {
        var layer = MaskLayer.new(.brush)
        let stroke = Stroke(radius: 0.1, feather: 0.5, flow: 0.6, points: [[0.3, 0.5], [0.7, 0.5]])
        layer.strokes = [stroke]
        let (w, h) = (100, 50)
        var m = MaskRaster.render(layer, width: w, height: h)
        // On the path, a radius of 10 px: the flow, once, where the segments meet too.
        #expect(abs(m[25 * w + 50] - 0.6) < 1e-12)
        #expect(abs(m[25 * w + 30] - 0.6) < 1e-12)
        #expect(m[25 * w + 10] == 0)
        #expect(m[16 * w + 50] < 0.3 && m[16 * w + 50] > 0)  // in the feathered edge, 8.5 px off the path
        #expect(m[45 * w + 50] == 0)
        // A second stroke over it: b + (1 − b)·c.
        layer.strokes.append(stroke)
        m = MaskRaster.render(layer, width: w, height: h)
        #expect(abs(m[25 * w + 50] - 0.84) < 1e-12)
        // Erased at full flow: none left.
        layer.strokes.append(Stroke(erase: true, radius: 0.1, feather: 0, flow: 1, points: [[0.5, 0.5]]))
        m = MaskRaster.render(layer, width: w, height: h)
        #expect(m[25 * w + 50] == 0)
        #expect(abs(m[25 * w + 30] - 0.84) < 1e-12)
    }

    @Test("A colour range selects skin's hues at moderate saturation, not blue, grey or what is too dark to judge")
    func colourRange() {
        let range = ColorRange()
        // A skin tone: warm, moderately saturated.
        let skin = RGBColorSpace.sRGB.conversion(to: .rec2020) * RGB(0.6, 0.38, 0.28)
        let lch = ColorRange.lch(skin)
        #expect(range.weight(lch) == 1, "\(lch)")
        #expect(range.weight(ColorRange.lch(RGB(0.05, 0.15, 0.6))) == 0)
        #expect(range.weight(ColorRange.lch(RGB(0.3, 0.3, 0.3))) == 0)
        #expect(range.weight(ColorRange.lch(skin * 0.002)) == 0)
        // The raster reads the photo's colour at each pixel.
        let layer = MaskLayer.new(.color)
        let m = MaskRaster.render(layer, width: 2, height: 1) { x, _ in x == 0 ? skin : RGB(0.05, 0.15, 0.6) }
        #expect(m == [1, 0])
    }

    @Test("A layer at full weight renders as the global edit with its exposure, whites, blacks and white balance added")
    func fullWeight() {
        for raw in [true, false] {
            var r = EditRecipe()
            r.exposure = 0.3
            r.whites = 10
            var layer = MaskLayer.new(.brush)
            layer.exposure = 1
            layer.whites = -30
            layer.blacks = 20
            layer.temperature = 40
            layer.tint = -25
            r.masks = [layer]
            let (p, masks) = parameters(r, raw: raw)
            var e = r
            e.masks = []
            e.exposure = 1.3
            e.whites = -20
            e.blacks = 20
            let mired = 1e6 / WhiteBalance(WhitePoint.d65).temperature - 0.4 * 40
            e.whiteBalance = WhiteBalance(temperature: 1e6 / mired, tint: WhiteBalance(WhitePoint.d65).tint - 7.5)
            let (q, _) = parameters(e, raw: raw)
            for c in colours {
                let local = Develop.apply(c, p, masks: masks.mix([1]))
                let alone = Develop.apply(c, q)
                #expect(close(local, alone, 1e-6), "\(raw ? "RAW" : "developed") \(c): \(local) against \(alone)")
                // Nothing where the mask is not.
                #expect(close(Develop.apply(c, p, masks: masks.mix([0])), Develop.apply(c, p)))
            }
        }
    }

    @Test("Inverted, the layer is where the mask is not; its amount scales it; a half weight is half the stops")
    func weights() {
        var r = EditRecipe()
        var layer = MaskLayer.new(.brush)
        layer.exposure = 1
        layer.invert = true
        r.masks = [layer]
        let (p, masks) = parameters(r)
        var half = EditRecipe()
        half.exposure = 0.5
        let (h, _) = parameters(half)
        let c = RGB(0.1, 0.12, 0.08)
        #expect(close(Develop.apply(c, p, masks: masks.mix([1])), Develop.apply(c, p)))
        #expect(close(Develop.apply(c, p, masks: masks.mix([0.5])), Develop.apply(c, h)))
        r.masks[0].invert = false
        r.masks[0].amount = 50
        let (p2, m2) = parameters(r)
        #expect(close(Develop.apply(c, p2, masks: m2.mix([1])), Develop.apply(c, h)))
    }

    @Test("Contrast steepens around grey and keeps grey; saturation adds to the global saturation")
    func contrastAndSaturation() {
        var r = EditRecipe()
        var layer = MaskLayer.new(.brush)
        layer.contrast = 50
        r.masks = [layer]
        let (p, masks) = parameters(r, raw: false)
        let grey = RGB(repeating: Tone.decode(Tone.greyEncoded))
        #expect(close(Develop.apply(grey, p, masks: masks.mix([1])), Develop.apply(grey, p), 1e-9))
        let dark = RGB(repeating: 0.05)
        #expect(Develop.apply(dark, p, masks: masks.mix([1])).y < Develop.apply(dark, p).y)
        r.masks[0].contrast = 0
        r.masks[0].saturation = 30
        r.saturation = 10
        let (p2, m2) = parameters(r, raw: false)
        var global = EditRecipe()
        global.saturation = 40
        let (g, _) = parameters(global, raw: false)
        let c = RGB(0.5, 0.2, 0.1)
        #expect(close(Develop.apply(c, p2, masks: m2.mix([1])), Develop.apply(c, g), 1e-9))
    }

    @Test("Uniformity pulls a colour range's hues toward its centre, lightness kept")
    func uniformity() {
        var r = EditRecipe()
        var layer = MaskLayer.new(.color)
        layer.color?.uniformityHue = 100
        r.masks = [layer]
        let (p, masks) = parameters(r, raw: false)
        let c = RGB(0.5, 0.2, 0.25)  // a pink, some way from the range's 55°
        let out = Develop.apply(c, p, masks: masks.mix([1]))
        let before = OKLab.from(Develop.apply(c, p)), after = OKLab.from(out)
        #expect(abs(before.x - after.x) < 1e-7)
        let hue = atan2(after.z, after.y) * 180 / .pi
        #expect(abs(hue - 55) < 1e-4, "\(hue)")
    }

    @Test("A recipe's layers come back as they were stored, and a layer it doesn't render is kept, weighing nothing")
    func roundTrip() throws {
        var r = EditRecipe()
        var a = MaskLayer.new(.radial)
        a.exposure = -0.7
        a.strokes = [Stroke(erase: true, radius: 0.02, feather: 0.3, flow: 0.8, points: [[0.1, 0.2], [0.3, 0.4]])]
        var b = MaskLayer.new(.color)
        b.color?.uniformitySaturation = 20
        r.masks = [a, b, MaskLayer(mask: "sky")]
        let back = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(r))
        #expect(back.masks == r.masks)
        let (_, masks) = parameters(r)
        #expect(masks.layers.count == 3)
        #expect(masks.layers[2] == nil)
        // A recipe stored before masks: none.
        let old = try JSONDecoder().decode(EditRecipe.self, from: Data("{}".utf8))
        #expect(old.masks.isEmpty)
    }

    @Test func savedStrokeIsSimplifiedAndRounded() {
        // A straight line of many points keeps its ends; a corner stays.
        var line = Stroke(erase: false, size: 50, feather: 50, flow: 100)
        line.points = (0...20).map { [Double($0) / 40, 0.25] } + [[0.5, 0.123456789]]
        let saved = line.saved(width: 1000, height: 1000)
        #expect(saved.points == [[0, 0.25], [0.5, 0.25], [0.5, 0.1235]])
        #expect(saved.radius == (Stroke.radius(size: 50) * 1e4).rounded() / 1e4)
        #expect(saved.feather == 0.5 && saved.flow == 1)
    }

    @Test func modelLayerReadsThePhotosMask() {
        // A 2 × 1 mask, black then white, read at 4 × 1: the outer texels clamp, the inner ones fall between.
        let model = ModelMask(width: 2, height: 1, values: [0, 255])
        let layer = MaskLayer(mask: "subject")
        #expect(!layer.renders && !layer.renders(models: []) && layer.renders(models: ["subject"]))
        #expect(!MaskLayer(mask: "depth").renders(models: ["depth"]))
        let m = MaskRaster.render(layer, width: 4, height: 1, model: model)
        #expect(m == [0, 0.25, 0.75, 1])
        #expect(MaskRaster.render(layer, width: 4, height: 1) == [0, 0, 0, 0])
        // Without the photo's mask the layer adds nothing; with it, it does.
        let global = DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        var r = EditRecipe()
        r.masks = [layer]
        r.masks[0].exposure = 1
        #expect(MaskParameters(r, global: global, asShot: WhitePoint.d65, headroom: 1, isRAW: true).isEmpty)
        #expect(!MaskParameters(r, global: global, asShot: WhitePoint.d65, headroom: 1, isRAW: true, models: ["subject"]).isEmpty)
    }

    /// A barrel correction that pulls the corners in by a tenth, as the evidence's.
    private func barrel(width: Int, height: Int, lens: Lens = Lens()) -> LensModel.Params? {
        let profile = LensProfile(
            id: "test", label: "test", center: SIMD2(0.48, 0.52),
            distortion: LensCurve([SIMD2(0, 1), SIMD2(0.5, 0.97), SIMD2(1, 0.9)]),
            vignetting: LensCurve([SIMD2(0, 1), SIMD2(1, 4)]))
        let e = LensModel.effective(profile, lens, aspect: Double(width) / Double(height))
        return MaskRaster.lens(e, center: profile.center, frameWidth: width, frameHeight: height)
    }

    @Test("Through the lens correction a mask stays on what it was drawn over")
    func lensMovesTheMask() throws {
        let (w, h) = (160, 120)
        let lens = try #require(barrel(width: w, height: h))
        // A dab near a corner, a steep gradient at an edge, and a model's mask with an edge near the right side.
        var brush = MaskLayer.new(.brush)
        brush.strokes = [Stroke(erase: false, radius: 0.08, feather: 1, flow: 1, points: [[0.9, 0.1], [0.92, 0.12]])]
        var gradient = MaskLayer.new(.linear)
        gradient.gradient = .linear(from: [0.05, 0.5], to: [0.15, 0.5])
        let subject = MaskLayer(mask: "subject")
        let model = ModelMask(width: 16, height: 1, values: (0..<16).map { $0 < 14 ? 0 : 255 })
        for layer in [brush, gradient, subject] {
            let m = layer.mask == "subject" ? model : nil
            let drawn = MaskRaster.render(layer, width: w, height: h, model: m)
            let moved = MaskRaster.render(layer, width: w, height: h, model: m, lens: lens)
            // Each pixel of the corrected frame holds the mask where the lens reads the picture (bilinear here,
            // exact there: a fraction of a step of the steepest of them apart).
            var worst = 0.0, unmoved = 0.0
            for y in 0..<h {
                for x in 0..<w {
                    let q = lens.sources(SIMD2(Double(x) + 0.5, Double(y) + 0.5)).green
                    let there = MaskRaster.sample(drawn, width: w, height: h, at: SIMD2(q.x / Double(w), q.y / Double(h)))
                    worst = max(worst, abs(moved[y * w + x] - there))
                    unmoved = max(unmoved, abs(moved[y * w + x] - drawn[y * w + x]))
                }
            }
            #expect(worst < 0.05, "\(layer.mask): \(worst)")
            // And it did move: left where it was drawn, it would be far off.
            #expect(unmoved > 0.2, "\(layer.mask): \(unmoved)")
        }
    }

    @Test("A colour range is judged on the frame developed and not moved; strokes on it are")
    func lensLeavesTheColourRange() throws {
        let (w, h) = (160, 120)
        let lens = try #require(barrel(width: w, height: h))
        let skin = RGB(0.5, 0.3, 0.2)
        let frame = { (x: Int, _: Int) in x < w / 4 ? skin : RGB(0.05, 0.15, 0.6) }
        var layer = MaskLayer.new(.color)
        let judged = MaskRaster.render(layer, width: w, height: h, colour: frame)
        #expect(judged[0] == 1 && judged[w - 1] == 0)
        #expect(MaskRaster.render(layer, width: w, height: h, colour: frame, lens: lens) == judged)
        layer.strokes = [Stroke(erase: false, radius: 0.03, feather: 0.5, flow: 1, points: [[0.9, 0.1], [0.92, 0.12]])]
        let moved = MaskRaster.render(layer, width: w, height: h, colour: frame, lens: lens)
        var brush = MaskLayer.new(.brush)
        brush.strokes = layer.strokes
        let dab = MaskRaster.render(brush, width: w, height: h, lens: lens)
        // Right of the skin the range selects nothing: the layer is its stroke, moved.
        for y in 0..<h { for x in (w / 2)..<w { #expect(moved[y * w + x] == dab[y * w + x]) } }
    }

    @Test("A correction that leaves the picture in place leaves the masks: none, or vignetting alone")
    func lensThatMovesNothing() {
        #expect(barrel(width: 160, height: 120, lens: Lens(distortion: 0, lateralCa: 0, vignetting: 100)) == nil)
        #expect(MaskRaster.lens(nil, center: SIMD2(0.5, 0.5), frameWidth: 160, frameHeight: 120) == nil)
        #expect(MaskRaster.lens(.identity, center: SIMD2(0.5, 0.5), frameWidth: 160, frameHeight: 120) == nil)
        // The parameters are in the masks' pixels, not the frame's.
        let big = barrel(width: 8000, height: 6000)
        #expect(big?.halfDiag == 1280)  // 2048 × 1536
    }
}
