// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// White balance, the recipe, and the develop step's reference: plain Swift, so these run on Linux too.

import ColorScience
import Develop
import Foundation
import Testing

@Suite("White balance")
struct WhiteBalanceTests {
    @Test("The locus at 2856 K is CIE illuminant A")
    func illuminantA() {
        let a = WhiteBalance.planckian(2856)
        #expect(abs(a.x - 0.44757) < 5e-4 && abs(a.y - 0.40745) < 5e-4)
    }

    @Test("D65 is about 6504 K, a little towards green: tint +9.8, as Tonalité's server reads it")
    func d65() {
        let wb = WhiteBalance(WhitePoint.d65)
        #expect(abs(wb.temperature - 6507) < 5)
        #expect(abs(wb.tint - 9.8) < 0.1)
    }

    @Test("Temperature and tint round-trip", arguments: [
        (2000.0, 0.0), (3200.0, 20.0), (5000.0, -15.0), (6500.0, 3.0), (9000.0, -40.0), (15000.0, 50.0),
    ])
    func roundTrip(temperature: Double, tint: Double) {
        let back = WhiteBalance(WhiteBalance(temperature: temperature, tint: tint).chromaticity)
        #expect(abs(back.temperature - temperature) / temperature < 1e-4)
        #expect(abs(back.tint - tint) < 0.01)
    }

    @Test("Positive tint makes the photo magenta: the white made neutral moves toward green")
    func tintSign() {
        let onLocus = WhiteBalance(temperature: 5000, tint: 0).chromaticity
        let toward = WhiteBalance(temperature: 5000, tint: 30).chromaticity
        #expect(toward.uv.v > onLocus.uv.v)
        #expect(abs(hypot(toward.uv.u - onLocus.uv.u, toward.uv.v - onLocus.uv.v) - 0.01) < 1e-9, "30 / 3000 in (u, v)")
        // A grey balanced to each: the tint's is more magenta (green lower against red and blue).
        let grey = RGB(repeating: 0.18)
        let a = ChromaticAdaptation.rebalance(in: .rec2020, asShot: WhitePoint.d65, target: onLocus) * grey
        let b = ChromaticAdaptation.rebalance(in: .rec2020, asShot: WhitePoint.d65, target: toward) * grey
        #expect(b.y / (b.x + b.z) < a.y / (a.x + a.z))
    }

    @Test("The white made neutral keeps its green, as the server balances")
    func greenHeld() {
        let target = WhiteBalance(temperature: 3200, tint: 5).chromaticity
        let space = RGBColorSpace.rec2020
        let shown = space.fromXYZ * target.xyz()  // decoded at D65, a camera whose RGB is Rec. 2020
        let out = ChromaticAdaptation.rebalance(in: space, asShot: WhitePoint.d65, target: target) * shown
        #expect(abs(out.x - shown.y) < 1e-9 && abs(out.y - shown.y) < 1e-9 && abs(out.z - shown.y) < 1e-9)
    }

    @Test("A process 1 recipe keeps its white, in Tonalité's units")
    func process1White() throws {
        let r = try EditRecipe.decoded(Data(#"{"process":1,"whiteBalance":{"temperature":5000,"tint":40}}"#.utf8))
        let was = WhiteBalance.process1(temperature: 5000, tint: 40)
        let now = try #require(r.whiteBalance).chromaticity
        #expect(r.process == 2)
        #expect(abs(now.x - was.x) < 1e-7 && abs(now.y - was.y) < 1e-7)
        #expect(try #require(r.whiteBalance).tint < -100, "its tint, turned the photo green, reads as green now")
    }

    @Test("Rebalancing to the as-shot white changes nothing")
    func identity() {
        let m = ChromaticAdaptation.rebalance(in: .rec2020, asShot: WhitePoint.d50, target: WhitePoint.d50)
        #expect(m.maxDifference(to: .identity) < 1e-12)
    }

    @Test("Rebalancing makes the target white neutral")
    func neutralises() {
        let asShot = WhitePoint.d65
        let target = WhiteBalance(temperature: 3200, tint: 5).chromaticity
        let m = ChromaticAdaptation.rebalance(in: .rec2020, asShot: asShot, target: target)
        // The decoded image shows `target` as Rec. 2020 coordinates of target adapted from asShot to D65.
        let space = RGBColorSpace.rec2020
        let shown = space.fromXYZ * ChromaticAdaptation.matrix(from: asShot, to: space.white) * target.xyz()
        let out = m * shown
        #expect(abs(out.x - out.y) < 1e-9 && abs(out.z - out.y) < 1e-9)
    }
}

@Suite("Edit recipe")
struct EditRecipeTests {
    @Test("A recipe round-trips through its stored form, byte for byte")
    func roundTrip() throws {
        var r = EditRecipe()
        r.exposure = 1.25
        r.whiteBalance = WhiteBalance(temperature: 4100, tint: -7)
        r.shadows = 50
        r.curve = [CurvePoint(0, 0), CurvePoint(0.4, 0.45), CurvePoint(1, 1)]
        r.mixer.bands[2] = MixerBand(hue: 10, saturation: -20, luminance: 5)
        r.grading.midtones = GradeWheel(hue: 200, saturation: 20, luminance: 0)
        let data = try r.encoded()
        let back = try EditRecipe.decoded(data)
        #expect(back == r)
        #expect(try back.encoded() == data)
    }

    @Test("Missing fields take their defaults; unknown processes are refused")
    func tolerant() throws {
        let r = try EditRecipe.decoded(Data(#"{"exposure":0.5}"#.utf8))
        #expect(r.exposure == 0.5 && r.process == 2 && r.whiteBalance == nil && r.contrast == 0)
        #expect(throws: RecipeError.self) { try EditRecipe.decoded(Data(#"{"process":99}"#.utf8)) }
        #expect(EditRecipe().isDefault && !r.isDefault)
        let partial = try EditRecipe.decoded(Data(
            #"{"mixer":{"bands":[{},{"hue":20}]},"grading":{"shadows":{"hue":220,"saturation":40}}}"#.utf8))
        #expect(partial.mixer.bands[1] == MixerBand(hue: 20) && partial.mixer.bands[0].isZero)
        #expect(partial.grading.shadows == GradeWheel(hue: 220, saturation: 40) && partial.grading.blending == 50)
    }
}

@Suite("Develop, process 1")
struct DevelopTests {
    static let grey = RGB(repeating: 0.18)

    static func parameters(_ r: EditRecipe = EditRecipe(), headroom: Double = 1, isRAW: Bool) -> DevelopParameters {
        DevelopParameters(r, asShot: WhitePoint.d65, headroom: headroom, isRAW: isRAW)
    }

    @Test("The default recipe keeps grey, RAW or not, at any headroom", arguments: [1.0, 2.0, 8.0])
    func greyKept(headroom: Double) {
        for isRAW in [true, false] {
            let out = Develop.apply(Self.grey, Self.parameters(headroom: headroom, isRAW: isRAW))
            #expect(out.distance(to: Self.grey) < 1e-6, "isRAW \(isRAW): \(out)")
        }
    }

    @Test("The base curve puts grey on its encoded value, whatever Blacks and Whites", arguments: [-100.0, 0, 100])
    func pivot(blacks: Double) {
        for whites in [-100.0, 0, 100] {
            var r = EditRecipe()
            r.blacks = blacks
            r.whites = whites
            #expect(abs(Develop.rawCurve(0, Self.parameters(r, isRAW: true)) - Tone.greyEncoded) < 1e-9)
        }
    }

    @Test("A developed file at the defaults is unchanged, within Display P3")
    func developedIdentity() {
        let p = Self.parameters(isRAW: false)
        for d in [RGB(0.5, 0.2, 0.1), RGB(0.05, 0.6, 0.9), RGB(0.9, 0.9, 0.2), RGB(0.01, 0.01, 0.02)] {
            let c = p.fromDisplay * d
            #expect(Develop.apply(c, p).distance(to: c) < 1e-6, "\(d)")
        }
    }

    @Test("Black stays black, and nothing exceeds the headroom", arguments: [1.0, 2.5])
    func bounds(headroom: Double) {
        var r = EditRecipe()
        r.exposure = 3
        r.saturation = 100
        r.vibrance = 100
        for isRAW in [true, false] {
            let p = Self.parameters(r, headroom: headroom, isRAW: isRAW)
            #expect(Develop.apply(.zero, p).max() < 1e-9)
            for v in [0.5, 4.0, 100.0, 1e6] {
                let out = p.toDisplay * Develop.apply(RGB(v, v * 0.3, v * 0.01), p)
                #expect(out.max() <= headroom + 1e-9 && out.min() >= -1e-9, "isRAW \(isRAW), \(v): \(out)")
            }
        }
    }

    @Test("Saturation −100 gives grey")
    func desaturate() {
        var r = EditRecipe()
        r.saturation = -100
        for isRAW in [true, false] {
            let out = Develop.apply(RGB(0.3, 0.1, 0.05), Self.parameters(r, isRAW: isRAW))
            // OKLab's neutral axis: Tonalité's Rec. 2020 matrix rows sum to 1 within 5e-4, so equal channels within that.
            let lab = OKLab.from(out)
            #expect(abs(lab.y) < 1e-7 && abs(lab.z) < 1e-7, "isRAW \(isRAW): \(lab)")
            #expect(abs(out.x - out.y) < 1e-3 * out.y && abs(out.z - out.y) < 1e-3 * out.y, "isRAW \(isRAW): \(out)")
        }
    }

    @Test("Every light setting keeps the light increasing")
    func lightMonotone() {
        for k in [-70.0, 0, 100] {
            for h in [-100.0, 0, 100] {
                for s in [-100.0, 0, 100] {
                    var r = EditRecipe()
                    r.contrast = k
                    r.highlights = h
                    r.shadows = s
                    let p = Self.parameters(r, isRAW: true)
                    var last = -Double.infinity
                    for i in 0...200 {
                        let u = -10 + Double(i) * 0.1
                        let v = Tone.lightStops(u, h: p.lightH, s: p.lightS, k: p.lightK)
                        #expect(v > last, "contrast \(k), highlights \(h), shadows \(s) at \(u)")
                        last = v
                    }
                    #expect(abs(Tone.lightStops(0, h: p.lightH, s: p.lightS, k: p.lightK)) < 1e-12)
                }
            }
        }
    }

    @Test("The base curve rises, from 0, at any headroom", arguments: [1.0, 4.0])
    func baseCurveMonotone(headroom: Double) {
        for blacks in [-100.0, 0, 100] {
            for whites in [-100.0, 0, 100] {
                var r = EditRecipe()
                r.blacks = blacks
                r.whites = whites
                let p = Self.parameters(r, headroom: headroom, isRAW: true)
                var last = -1e-12
                for i in 0...240 {
                    let v = Develop.rawCurve(-12 + Double(i) * 0.1, p)
                    #expect(v >= last, "blacks \(blacks), whites \(whites)")
                    last = v
                }
                #expect(abs(Tone.decode(last) - headroom) < 1e-6)
            }
        }
    }

    @Test("The monotone cubic never overshoots its points")
    func monotoneCubic() throws {
        let spline = try #require(MonotoneCubic([
            CurvePoint(0, 0), CurvePoint(0.2, 0.05), CurvePoint(0.25, 0.6), CurvePoint(0.7, 0.62), CurvePoint(1, 1),
        ]))
        var last = 0.0
        for i in 0...1000 {
            let v = spline.value(Double(i) / 1000)
            #expect(v >= last - 1e-12)
            last = v
        }
        #expect(Tone.curveLUT([CurvePoint(0, 0), CurvePoint(1, 1)]).enumerated().allSatisfy {
            abs($0.element - Double($0.offset) / Double(Tone.lutSize - 1)) < 1e-12
        })
    }

    @Test("OKLab and JMh round-trip")
    func roundTrips() {
        for c in [RGB(0.18, 0.18, 0.18), RGB(0.6, 0.1, 0.05), RGB(0.02, 0.3, 0.7), RGB(2, 1.5, 0.3)] {
            #expect(OKLab.to(OKLab.from(c)).distance(to: c) < 1e-6, "OKLab \(c)")
            #expect(JMh.to(JMh.from(c)).distance(to: c) < 1e-6, "JMh \(c)")
        }
    }
}
