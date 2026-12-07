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

    @Test("D65 is about 6504 K, a little towards green")
    func d65() {
        let wb = WhiteBalance(WhitePoint.d65)
        #expect(abs(wb.temperature - 6504) < 15)
        #expect(abs(wb.tint - -3.2) < 0.3)
    }

    @Test("Temperature and tint round-trip", arguments: [
        (2000.0, 0.0), (3200.0, 20.0), (5000.0, -15.0), (6500.0, 3.0), (9000.0, -40.0), (15000.0, 50.0),
    ])
    func roundTrip(temperature: Double, tint: Double) {
        let back = WhiteBalance(WhiteBalance(temperature: temperature, tint: tint).chromaticity)
        #expect(abs(back.temperature - temperature) / temperature < 1e-4)
        #expect(abs(back.tint - tint) < 0.01)
    }

    @Test("Positive tint is magenta: below the locus, less green")
    func tintSign() {
        let neutral = WhiteBalance(temperature: 5000, tint: 0).chromaticity.uv
        let magenta = WhiteBalance(temperature: 5000, tint: 30).chromaticity.uv
        #expect(magenta.v < neutral.v)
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
        r.shadows = 0.5
        let data = try r.encoded()
        let back = try EditRecipe.decoded(data)
        #expect(back == r)
        #expect(try back.encoded() == data)
    }

    @Test("Missing fields take their defaults; unknown processes are refused")
    func tolerant() throws {
        let r = try EditRecipe.decoded(Data(#"{"exposure":0.5}"#.utf8))
        #expect(r.exposure == 0.5 && r.process == 1 && r.whiteBalance == nil && r.contrast == 0)
        #expect(throws: RecipeError.self) { try EditRecipe.decoded(Data(#"{"process":99}"#.utf8)) }
        #expect(EditRecipe().isDefault && !r.isDefault)
    }
}

@Suite("Develop, process 1")
struct DevelopTests {
    static let grey = SIMD3<Double>(repeating: midGrey)

    @Test("The default recipe keeps mid-grey, at any headroom", arguments: [1.0, 2.0, 8.0])
    func midGreyKept(headroom: Double) {
        let p = DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: headroom)
        #expect(Develop.apply(Self.grey, p).distance(to: Self.grey) < 1e-12)
    }

    @Test("Black stays black, and nothing exceeds the headroom")
    func bounds() {
        var r = EditRecipe()
        r.exposure = 3
        r.saturation = 1
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 2.5)
        #expect(Develop.apply(.zero, p) == .zero)
        for v in [0.5, 4.0, 100.0, 1e6] {
            let out = Develop.apply(SIMD3(v, v * 0.3, v * 0.01), p)
            #expect(out.max() <= 2.5 && out.min() >= 0)
        }
    }

    @Test("Exposure of one stop doubles linear values below the display map")
    func exposure() {
        var r = EditRecipe()
        r.exposure = 1
        // A huge headroom makes the display map nearly the identity near mid-grey.
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1e9)
        let out = Develop.apply(SIMD3(repeating: 0.05), p)
        #expect(out.distance(to: SIMD3(repeating: 0.1)) < 1e-6)
    }

    @Test("Saturation −1 gives grey of the same luminance")
    func desaturate() {
        var r = EditRecipe()
        r.saturation = -1
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1e9)
        let out = Develop.apply(SIMD3(0.3, 0.1, 0.05), p)
        #expect(abs(out.x - out.y) < 1e-12 && abs(out.z - out.y) < 1e-12)
    }

    @Test("Every tone setting keeps the curve increasing")
    func monotonic() {
        for c in [-1.0, 0, 1] {
            for h in [-1.0, 0, 1] {
                for s in [-1.0, 0, 1] {
                    var r = EditRecipe()
                    r.contrast = c
                    r.highlights = h
                    r.shadows = s
                    let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 4)
                    var last = -Double.infinity
                    for i in 0...200 {
                        let t = -10 + Double(i) * 0.1
                        let v = Develop.toneStops(t, p)
                        #expect(v > last, "contrast \(c), highlights \(h), shadows \(s) at \(t)")
                        last = v
                    }
                }
            }
        }
    }

    @Test("Highlights and shadows leave mid-grey alone")
    func anchors() {
        var r = EditRecipe()
        r.highlights = 1
        r.shadows = -1
        r.contrast = 0.5
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1)
        #expect(Develop.apply(Self.grey, p).distance(to: Self.grey) < 1e-12)
    }
}
