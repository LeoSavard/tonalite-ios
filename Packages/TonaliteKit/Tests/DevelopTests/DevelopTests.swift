// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// White balance, the recipe, and the develop step's reference: plain Swift, so these run on Linux too.

import ColorScience
@testable import Develop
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

    /// A camera of a real one's shape: two calibrations, multipliers that aren't 1 (the develop vectors' `balance`
    /// group's is the camera-profile case's; this one is of the same kind, shorter).
    static let camera = CameraColor(asShotMul: [1.9, 1, 1.6], calibrations: [
        .init(temperatureK: 2856, xyzToCamera: [[1.34, -0.59, -0.10], [-0.83, 1.98, -0.19], [0.06, -0.16, 1.13]]),
        .init(temperatureK: 6504, xyzToCamera: [[0.93, -0.23, -0.14], [-0.70, 1.66, 0.00], [0.03, -0.18, 0.74]]),
    ])

    @Test("The global white balance is the server's model with the camera that made the image, the re-adaptation without")
    func modelByCamera() {
        let camera = Self.camera
        let asShot = camera.asShot
        var r = EditRecipe()
        r.whiteBalance = WhiteBalance(temperature: 4000, tint: 10)
        let target = r.whiteBalance!.chromaticity
        let with = DevelopParameters(r, asShot: asShot, headroom: 1, isRAW: true, sensor: camera, balance: camera)
        #expect(with.whiteBalance.maxDifference(to: camera.rebalance(from: asShot, to: target)) < 1e-12)
        // The camera known for the channels' tool alone (a Core Image decode): the working image is re-adapted.
        let without = DevelopParameters(r, asShot: asShot, headroom: 1, isRAW: true, sensor: camera)
        #expect(without.whiteBalance.maxDifference(to: ChromaticAdaptation.rebalance(in: .rec2020, asShot: asShot, target: target)) < 1e-12)
        #expect(with.whiteBalance.maxDifference(to: without.whiteBalance) > 1e-3, "two models, for a camera of its own")
        // Both leave an edit at the as-shot white alone.
        let plain = EditRecipe()
        #expect(DevelopParameters(plain, asShot: asShot, headroom: 1, isRAW: true, balance: camera).whiteBalance.maxDifference(to: .identity) < 1e-12)
        #expect(DevelopParameters(plain, asShot: asShot, headroom: 1, isRAW: true).whiteBalance.maxDifference(to: .identity) < 1e-12)
    }

    @Test("For a camera whose RGB is Rec. 2020's the two models are one matrix; for sRGB's, the server's is the re-adaptation in sRGB")
    func modelsAgree() {
        let target = WhiteBalance(temperature: 4000, tint: -15).chromaticity
        // The develop vectors' camera (DevelopReferenceTests.camera): the working space itself.
        let rec2020 = DevelopParameters.whiteBalance(asShot: WhitePoint.d65, target: target, camera: CameraColor.developed(.rec2020))
        let adapted = DevelopParameters.whiteBalance(asShot: WhitePoint.d65, target: target, camera: nil)
        #expect(rec2020.maxDifference(to: adapted) < 1e-9)
        // An sRGB camera: the server holds the camera's green, so its matrix is the re-adaptation done in sRGB, carried
        // to Rec. 2020; the phone's fallback holds Rec. 2020's green instead, the two apart by that scale alone.
        let srgb = DevelopParameters.whiteBalance(asShot: WhitePoint.d65, target: target, camera: CameraColor.developed(.sRGB))
        let toRec2020 = RGBColorSpace.sRGB.conversion(to: .rec2020)
        let inSRGB = toRec2020 * ChromaticAdaptation.rebalance(in: .sRGB, asShot: WhitePoint.d65, target: target) * toRec2020.inverse
        #expect(srgb.maxDifference(to: inSRGB) < 1e-9)
        let scale = srgb[1, 1] / adapted[1, 1]
        #expect((srgb * Matrix3(diagonal: SIMD3(repeating: 1 / scale))).maxDifference(to: adapted) < 1e-9)
    }

    @Test("The film negative's starting white leaves the mean grey under the model that renders it, with the camera and without")
    func neutralisingWhite() {
        let camera = Self.camera
        let asShot = camera.asShot
        let means: [SIMD3<Double>] = [SIMD3(0.31, 0.27, 0.19), SIMD3(0.12, 0.18, 0.30), SIMD3(0.5, 0.5, 0.5), SIMD3(0.8, 0.3, 0.2)]
        for mean in means {
            for balance in [camera, nil] as [CameraColor?] {
                let white = DevelopParameters.white(neutralising: mean, asShot: asShot, camera: balance)
                let out = DevelopParameters.whiteBalance(asShot: asShot, target: white, camera: balance) * mean
                let grey = (out.x + out.y + out.z) / 3
                #expect(
                    abs(out.x - grey) < 1e-6 * grey && abs(out.y - grey) < 1e-6 * grey && abs(out.z - grey) < 1e-6 * grey,
                    "\(mean) with \(balance == nil ? "the re-adaptation" : "the camera"): \(out)")
            }
        }
        // The two picks are not one: the re-adaptation's white, rendered by the camera's model, leaves the mean a colour.
        let mean = means[0]
        let adapted = ChromaticAdaptation.white(neutralising: mean, in: .rec2020, asShot: asShot)
        let out = camera.rebalance(from: asShot, to: adapted) * mean
        #expect(abs(out.x - out.y) > 1e-4 * out.y || abs(out.z - out.y) > 1e-4 * out.y, "\(out)")
        // A grey of the working image is grey already: the as-shot white, under either.
        let grey = SIMD3<Double>(repeating: 0.18)
        let same = DevelopParameters.white(neutralising: grey, asShot: asShot, camera: camera)
        #expect(abs(same.x - asShot.x) < 1e-9 && abs(same.y - asShot.y) < 1e-9)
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
        r.film = Film(amount: 70, interlayer: 30)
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
        // No film is the neutral rendering, and left out; a film with no numbers is a new one's. A colour stock and its
        // light are read (SlideTests); halation is read, and left out at 0.
        let stored = String(decoding: try EditRecipe().encoded(), as: UTF8.self)
        #expect(r.film == nil && !stored.contains("film"))
        let film = try EditRecipe.decoded(Data(#"{"film":{"stock":"x","halation":20}}"#.utf8))
        #expect(film.film == Film(amount: 100, interlayer: 45, halation: 20, stock: "x"))
        let plain = String(decoding: try JSONEncoder().encode(Film()), as: UTF8.self)
        #expect(!plain.contains("halation") && !plain.contains("stock") && !plain.contains("light"))
        #expect(try EditRecipe.decoded(film.encoded()) == film)
    }

    @Test("The file's tone map: on for a new edit and one stored before the switch, off kept")
    func cameraToneMap() throws {
        #expect(EditRecipe().cameraToneMap)
        #expect(try EditRecipe.decoded(Data(#"{"exposure":0.5}"#.utf8)).cameraToneMap)
        var off = EditRecipe()
        off.cameraToneMap = false
        #expect(try EditRecipe.decoded(off.encoded()) == off)
        #expect(!off.isDefault)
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

    @Test("A developed file at the defaults is unchanged, within Display P3, and comes out in Display P3")
    func developedIdentity() {
        let p = Self.parameters(isRAW: false)
        #expect(p.display == .displayP3 && p.toDisplay == DisplayMatrices.rec2020ToP3)
        for d in [RGB(0.5, 0.2, 0.1), RGB(0.05, 0.6, 0.9), RGB(0.9, 0.9, 0.2), RGB(0.01, 0.01, 0.02)] {
            let c = p.fromDisplay * d
            #expect(Develop.apply(c, p).distance(to: d) < 1e-6, "\(d)")
        }
        // Asked for another space, the develop ends in it: the same picture, in its primaries.
        var r = EditRecipe()
        r.exposure = 0.3
        let p3 = Self.parameters(r, isRAW: true)
        let srgb = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, display: .srgb)
        let wide = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, display: .rec2020)
        let c = RGB(0.3, 0.25, 0.2)
        let inP3 = Develop.apply(c, p3)
        #expect((DisplayMatrices.rec2020ToSRGB * (DisplayMatrices.p3ToRec2020 * inP3)).distance(to: Develop.apply(c, srgb)) < 1e-9)
        #expect((DisplayMatrices.p3ToRec2020 * inP3).distance(to: Develop.apply(c, wide)) < 1e-9)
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
                let out = Develop.apply(RGB(v, v * 0.3, v * 0.01), p)
                #expect(out.max() <= headroom + 1e-9 && out.min() >= -1e-9, "isRAW \(isRAW), \(v): \(out)")
            }
        }
    }

    @Test("Saturation −100 gives grey")
    func desaturate() {
        var r = EditRecipe()
        r.saturation = -100
        for isRAW in [true, false] {
            let p = Self.parameters(r, isRAW: isRAW)
            let out = Develop.apply(RGB(0.3, 0.1, 0.05), p)
            // OKLab's neutral axis (OKLab reads Rec. 2020; the develop ends in Display P3): Tonalité's Rec. 2020 matrix
            // rows sum to 1 within 5e-4, so equal channels within that.
            let lab = OKLab.from(p.fromDisplay * out)
            #expect(abs(lab.y) < 1e-7 && abs(lab.z) < 1e-7, "isRAW \(isRAW): \(lab)")
            #expect(abs(out.x - out.y) < 1e-3 * out.y && abs(out.z - out.y) < 1e-3 * out.y, "isRAW \(isRAW): \(out)")
        }
    }

    @Test("Film keeps grey; a developed file has no film rendering; amount 0 is the neutral rendering")
    func filmNeutral() {
        var r = EditRecipe()
        r.film = Film()
        let out = Develop.apply(Self.grey, Self.parameters(r, isRAW: true))
        #expect(out.distance(to: Self.grey) < 1e-6, "\(out)")
        let developed = Self.parameters(r, isRAW: false)
        #expect(developed.filmAmount == 0)
        let c = RGB(0.4, 0.15, 0.05)
        r.film = Film(amount: 0, interlayer: 100)
        #expect(Develop.apply(c, Self.parameters(r, isRAW: true)) == Develop.apply(c, Self.parameters(isRAW: true)))
    }

    @Test("Interlayer effects spread a colour apart, and film's curves move it from the neutral rendering")
    func filmSpreads() {
        func chroma(_ interlayer: Double?) -> Double {
            var r = EditRecipe()
            r.film = interlayer.map { Film(amount: 100, interlayer: $0) }
            let p = Self.parameters(r, isRAW: true)
            let lab = OKLab.from(p.fromDisplay * Develop.apply(RGB(0.3, 0.18, 0.1), p))
            return (lab.y * lab.y + lab.z * lab.z).squareRoot()
        }
        #expect(chroma(100) > chroma(45))
        #expect(chroma(45) > chroma(0))
        #expect(abs(chroma(0) - chroma(nil)) > 1e-4, "film's per-channel curves differ from the neutral rendering")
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
                #expect(abs(Tone.decode(last, headroom: headroom) - headroom) < 1e-6)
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

@Suite("Highlights by region")
struct LocalMapTests {
    /// A grey frame `width` × `height`, each pixel's light from `level(x, y)`.
    static func frame(_ width: Int, _ height: Int, _ level: (Int, Int) -> Double) -> [Float] {
        (0..<(width * height)).flatMap { i -> [Float] in
            let v = Float(level(i % width, i / width))
            return [v, v, v]
        }
    }

    @Test("The map's size and window, as Tonalité's: a 36-megapixel frame averaged by 7, a 12-megapixel one by 4")
    func geometry() {
        #expect(LocalMap.scale(width: 6912, height: 5184) == 7)
        #expect(LocalMap.radius(width: 6912, height: 5184) == 25)
        #expect(LocalMap.scale(width: 4032, height: 3024) == 4 && LocalMap.radius(width: 4032, height: 3024) == 25)
        #expect(LocalMap.scale(width: 1024, height: 700) == 1 && LocalMap.radius(width: 1024, height: 700) == 26)
        #expect(LocalMap.scale(width: 64, height: 64) == 1 && LocalMap.radius(width: 64, height: 64) == 2)
        let map = LocalMap(rgb: Self.frame(30, 9, { _, _ in 0.2 }), width: 30, height: 9)
        #expect(map.width == 30 && map.height == 9)
    }

    @Test("A flat frame has no detail; a texture's detail is the texture, and an edge's is not")
    func detail() {
        let flat = Self.frame(40, 40) { _, _ in 0.3 }
        #expect(LocalMap(rgb: flat, width: 40, height: 40).detail(rgb: flat, width: 40, height: 40).allSatisfy { abs($0) < 1e-9 })
        // Left half bright, right half four stops darker; a fine checker of ±0.1 stop on both.
        let (w, h) = (200, 60)
        let image = Self.frame(w, h) { x, y in (x < w / 2 ? 2.0 : 0.125) * exp2((x + y) % 2 == 0 ? 0.1 : -0.1) }
        let d = LocalMap(rgb: image, width: w, height: h).detail(rgb: image, width: w, height: h)
        // Inside a half, the checker: ±0.1 stop about the region's level.
        for x in [20, 60, 140, 180] {
            let i = 30 * w + x
            #expect(abs(abs(d[i]) - 0.1) < 0.01, "at \(x): \(d[i])")
        }
        // At the edge, the four-stop step is not detail: the base follows it.
        for x in (w / 2 - 2)...(w / 2 + 1) {
            #expect(abs(d[30 * w + x]) < 0.5, "at the edge, \(x): \(d[30 * w + x])")
        }
    }

    @Test("Highlights −100 brings a bright region down and keeps its texture's contrast; per pixel would not")
    func keepsTexture() {
        var r = EditRecipe()
        r.highlights = -100
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(p.regional == 1)
        // A bright surface, three stops over grey, with ±0.5 stop of texture.
        let base = 0.18 * exp2(3.0)
        let (hi, lo) = (RGB(repeating: base * exp2(0.5)), RGB(repeating: base * exp2(-0.5)))
        func contrast(_ a: RGB, _ b: RGB) -> Double { log2(dot(a, luma2020) / dot(b, luma2020)) }
        let perPixel = contrast(Develop.light(hi, p, detail: 0), Develop.light(lo, p, detail: 0))
        let regional = contrast(Develop.light(hi, p, detail: 0.5), Develop.light(lo, p, detail: -0.5))
        #expect(perPixel < 0.4, "per pixel the texture flattens: \(perPixel)")
        #expect(abs(regional - 1) < 1e-9, "by region the texture keeps its stop: \(regional)")
        #expect(dot(Develop.light(hi, p, detail: 0.5), luma2020) < dot(hi, luma2020) * 0.5, "and the region comes down")
        // Highlights at 0 or above: each pixel on its own, whatever the detail.
        r.highlights = 40
        let up = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(up.regional == 0 && Develop.apply(hi, up, detail: 0.5) == Develop.apply(hi, up))
    }
}

@Suite("Texture, Clarity and Dehaze")
struct PresenceTests {
    @Test("A flat frame has no bands; a fine checker is Texture's, raised at 100 and gone at −100")
    func bands() {
        let flat = LocalMapTests.frame(40, 40) { _, _ in 0.3 }
        let flatMap = LocalMap(rgb: flat, width: 40, height: 40)
        let grey = RGB(repeating: 0.3)
        let at = LocalMap.position(x: 20, y: 20, width: 40, height: 40)
        let unchanged = LocalMap.localContrast(grey, grey, model: flatMap.model(at: at), texture: 1, clarity: -1)
        #expect(abs(unchanged.x - 0.3) < 1e-6 && abs(unchanged.z - 0.3) < 1e-6, "\(unchanged)")
        // A checker of ±0.1 stop, two pixels wide: within the texture band on a 200-pixel frame (radius 1).
        let (w, h) = (200, 60)
        let image = LocalMapTests.frame(w, h) { x, y in
            let even = (x / 2 + y / 2) % 2 == 0
            let stops: Double = even ? 0.1 : -0.1
            return 0.3 * exp2(stops)
        }
        let map = LocalMap(rgb: image, width: w, height: h)
        func stops(texture: Double) -> Double {
            let (hi, lo) = (30 * w + 100, 30 * w + 102)
            func out(_ i: Int) -> Double {
                let c = RGB(Double(image[3 * i]), Double(image[3 * i + 1]), Double(image[3 * i + 2]))
                let at = LocalMap.position(x: i % w, y: i / w, width: w, height: h)
                return dot(LocalMap.localContrast(c, c, model: map.model(at: at), texture: texture, clarity: 0), luma2020)
            }
            return abs(log2(out(hi) / out(lo)))
        }
        // The band's window is three pixels on this frame, so the checker is not the band exactly: raised, the
        // checker's contrast grows well past its 0.2 stops; removed, little of it is left.
        #expect(abs(stops(texture: 0) - 0.2) < 1e-6)
        #expect(stops(texture: 1) > 0.3, "raised: \(stops(texture: 1))")
        #expect(stops(texture: -1) < 0.1, "removed: \(stops(texture: -1))")
    }

    @Test("Dehaze finds the airlight in the sky, and +100 takes the ground away from it, −100 toward it")
    func haze() {
        // A sky of the airlight across the top; a textured ground below, seen through a transmission of 0.5.
        let (w, h) = (64, 64)
        let air = RGB(0.8, 0.85, 0.9)
        // A fixed linear congruential sequence: the test needs the same ground each run, not randomness.
        var seed: UInt64 = 7
        func unit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        var scene = [RGB](repeating: air, count: w * h)
        for y in 24..<h {
            for x in 0..<w {
                let j = RGB(0.02 + 0.5 * unit(), 0.02 + 0.4 * unit(), 0.02 + 0.3 * unit())
                scene[y * w + x] = j * 0.5 + air * 0.5
            }
        }
        let rgb = scene.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
        let map = HazeMap(rgb: rgb, width: w, height: h, whiteBalance: .identity)
        #expect((map.air - air).max() < 1e-3 && (air - map.air).max() < 1e-3, "airlight \(map.air)")
        var further = 0, nearer = 0
        for y in 30..<60 {
            for x in 4..<60 {
                let c = scene[y * w + x]
                let model = map.model(at: LocalMap.position(x: x, y: y, width: w, height: h))
                let t = HazeMap.transmission(c, model: model)
                let removed = HazeMap.apply(c, air: air, t: t, amount: 1)
                let doubled = HazeMap.apply(c, air: air, t: t, amount: -1)
                func distance(_ p: RGB) -> Double { let d = p - air; return (d * d).sum() }
                if distance(removed) > distance(c) { further += 1 }
                if distance(doubled) < distance(c) { nearer += 1 }
            }
        }
        #expect(further > 30 * 56 * 9 / 10, "away from the air: \(further) of \(30 * 56)")
        #expect(nearer > 30 * 56 * 9 / 10, "toward the air: \(nearer) of \(30 * 56)")
        // At 0, nothing moves.
        let still = HazeMap.apply(RGB(0.2, 0.3, 0.4), air: air, t: 0.5, amount: 0) - RGB(0.2, 0.3, 0.4)
        #expect(abs(still.x) < 1e-12 && abs(still.y) < 1e-12 && abs(still.z) < 1e-12)
    }
}
