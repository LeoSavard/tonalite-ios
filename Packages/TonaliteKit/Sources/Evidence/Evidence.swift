// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Evidence from tests that only a Mac can run (Metal, Vision, Core ML), in a form any machine can check.
//
// Each case has fixed inputs and a reference in plain Swift. The Mac runs the real implementation (a Metal kernel)
// on the inputs and writes its raw output; the checker, on any platform, recomputes the reference and compares.
// docs/CI.md, "Evidence from Mac-only tests".

import ColorScience
import Develop
import Foundation
import Masks
import RawDecode

/// A deterministic pseudo-random generator (SplitMix64, Steele, Lea and Flood 2014), so the inputs are the same on
/// every platform and every run. The standard library's generator is not reproducible.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A Double in [0, 1) from the top 53 bits, the same on every platform.
    public mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }
}

/// One Mac-only test case: its inputs, what the right answer is, and how close the Mac must come.
public struct EvidenceCase: Sendable {
    public let name: String
    /// How many RGB triples.
    public let count: Int
    public let seed: UInt64
    /// Inputs are drawn uniformly from 0 to this, above 1 to include HDR values.
    public let inputScale: Double
    /// The reference, in double precision: an input triple to the expected output triple.
    public let reference: @Sendable (SIMD3<Double>) -> SIMD3<Double>
    /// The linear RGB space the output is in, so the comparison can measure colour difference.
    public let outputSpace: RGBColorSpace
    /// The limits on CIEDE2000 between the Mac's output and the reference.
    public let maxMeanDeltaE: Double
    public let maxP99DeltaE: Double
    /// The inputs as an image this many pixels across, row by row (`count` / `width` rows); one row by default.
    public var width: Int? = nil
    /// For a step that reads a pixel's surroundings: the whole image's outputs from its inputs (Float32 triples),
    /// in place of `reference`.
    public var imageReference: (@Sendable ([Float]) -> [SIMD3<Double>])? = nil

    /// The inputs, as Float32 RGB triples: what the GPU receives.
    public func inputs() -> [Float] {
        var rng = SplitMix64(seed: seed)
        return (0..<(count * 3)).map { _ in Float(rng.unit() * inputScale) }
    }

    /// The expected outputs, from the same Float32 inputs the GPU saw.
    public func expected() -> [SIMD3<Double>] {
        let input = inputs()
        if let imageReference { return imageReference(input) }
        return (0..<count).map { i in reference(triple(input, i)) }
    }
}

/// The `i`th RGB triple of a flat Float32 array, in double precision.
@inline(__always) func triple(_ values: [Float], _ i: Int) -> SIMD3<Double> {
    let r: Double = Double(values[3 * i])
    let g: Double = Double(values[3 * i + 1])
    let b: Double = Double(values[3 * i + 2])
    return SIMD3(r, g, b)
}

/// Every Mac-only case. The Mac must produce an output for each one, and the checker checks each one.
public enum EvidenceCatalog {
    public static let rec2020ToDisplayP3 = EvidenceCase(
        name: "color-matrix.rec2020-to-p3",
        count: 4096, seed: 0x7AC0_2020, inputScale: 1.5,
        reference: { RGBColorSpace.rec2020.conversion(to: .displayP3) * $0 },
        outputSpace: .displayP3,
        // Float32 arithmetic against Double: anything visible is a bug.
        maxMeanDeltaE: 0.001, maxP99DeltaE: 0.005)

    /// The display kernel (Present.metal) drawing a row of pixels at their own size, half a stop up: each output pixel
    /// is the input (Display P3 already: the develop ends in the screen's space, and Present converts nothing)
    /// multiplied by 2^0.5. Bilinear sampling at pixel centres is exact.
    public static let presentStops = 0.5
    public static let present = EvidenceCase(
        name: "present.p3-half-stop",
        count: 4096, seed: 0x9E5E_17ED, inputScale: 1.5,
        reference: { $0 * Foundation.pow(2, presentStops) },
        outputSpace: .displayP3,
        maxMeanDeltaE: 0.001, maxP99DeltaE: 0.005)

    /// The same kernel told its source never went through the develop (the camera's rendering, linear Rec. 2020,
    /// `PresentSource.rec2020`): each output pixel is the input taken to Display P3 by the server's constant
    /// (`DisplayMatrices.rec2020ToP3`) and multiplied by 2^0.5.
    public static let presentRec2020 = EvidenceCase(
        name: "present.rec2020-to-p3-half-stop",
        count: 4096, seed: 0x9E5E_17ED, inputScale: 1.5,
        reference: { DisplayMatrices.rec2020ToP3 * $0 * Foundation.pow(2, presentStops) },
        outputSpace: .displayP3,
        maxMeanDeltaE: 0.001, maxP99DeltaE: 0.005)

    /// The decoder (Decode.ImageDecoder) reading an 8-bit sRGB PNG of the inputs: linear Rec. 2020 out. The PNG holds
    /// each input rounded to 8 bits; the reference rounds the same way, then applies the sRGB curve and primaries.
    public static let decodeSRGB = EvidenceCase(
        name: "decode.srgb-png-to-rec2020",
        count: 4096, seed: 0x5_26B0_0DEC, inputScale: 1,
        reference: { RGBColorSpace.sRGB.conversion(to: .rec2020) * SRGB.decode(SRGB.quantize8($0)) },
        outputSpace: .rec2020,
        // Half-float storage, and Core Image's own sRGB curve: small, invisible differences.
        maxMeanDeltaE: 0.05, maxP99DeltaE: 0.2)

    /// The develop kernel (Develop.metal) with every control moved, on a RAW-like image (white D50 as shot, values up
    /// to eight times SDR white), at SDR: Tonalité's rendering exactly.
    public static let developRecipe: EditRecipe = {
        var r = EditRecipe()
        r.exposure = 0.7
        r.whiteBalance = WhiteBalance(temperature: 4500, tint: 12)
        r.contrast = 35
        r.highlights = -60
        r.shadows = 40
        r.whites = 20
        r.blacks = -15
        r.curve = [CurvePoint(0, 0), CurvePoint(0.25, 0.2), CurvePoint(0.7, 0.78), CurvePoint(1, 1)]
        r.perChannel = 60
        r.toWhite = 40
        r.gamutMap = 100
        r.saturation = 25
        r.vibrance = 20
        r.mixer.bands[0] = MixerBand(hue: 30, saturation: -20, luminance: 10)
        r.mixer.bands[5] = MixerBand(hue: -15, saturation: 40, luminance: -20)
        r.primaries = Primaries(redHue: 30, greenSaturation: -40, blueHue: -20, blueSaturation: 25)
        r.grading.shadows = GradeWheel(hue: 220, saturation: 30, luminance: -10)
        r.grading.highlights = GradeWheel(hue: 45, saturation: 25, luminance: 5)
        return r
    }()
    public static let developRAW = DevelopParameters(developRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let developRAWHDR = DevelopParameters(developRecipe, asShot: WhitePoint.d50, headroom: 4, isRAW: true)
    public static let developDeveloped = DevelopParameters(
        developRecipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false)

    // Float32 log2, exp2 and pow against Double, through CAM16 and a bisection: still nothing visible.
    public static let develop = EvidenceCase(
        name: "develop.raw-sdr-all-controls",
        count: 4096, seed: 0xDE7E_1010, inputScale: 8,
        reference: { Develop.apply($0, developRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    public static let developHDR = EvidenceCase(
        name: "develop.raw-hdr4-all-controls",
        count: 4096, seed: 0xDE7E_1011, inputScale: 8,
        reference: { Develop.apply($0, developRAWHDR) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    public static let developFile = EvidenceCase(
        name: "develop.developed-file-all-controls",
        count: 4096, seed: 0xDE7E_1012, inputScale: 1,
        reference: { Develop.apply($0, developDeveloped) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)

    /// An older edit's RAW mixer, after the tones in OKLab (`mixerScene` false, the web's `Mixer::scene` unset).
    public static let developMixerAfterRAW: DevelopParameters = {
        var r = developRecipe
        r.mixerScene = false
        return DevelopParameters(r, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    }()
    public static let developMixerAfter = EvidenceCase(
        name: "develop.raw-mixer-after-tones",
        count: 4096, seed: 0xDE7E_1013, inputScale: 8,
        reference: { Develop.apply($0, developMixerAfterRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)

    /// Highlights by region (LocalMap.metal, then the develop kernel reading its map): the develop recipe with
    /// Highlights at −80, on an image. 64 × 64 reads the map texel for texel; 2048 × 2 averages two pixels into each
    /// texel, so it reads between them, and its window is cut at every edge.
    public static let regionRecipe: EditRecipe = {
        var r = developRecipe
        r.highlights = -80
        return r
    }()
    public static let regionRAW = DevelopParameters(regionRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    static func region(width: Int, count: Int) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let height = count / width
            let detail = LocalMap(rgb: input, width: width, height: height)
                .detail(rgb: input, width: width, height: height)
            return (0..<count).map { Develop.apply(triple(input, $0), regionRAW, detail: detail[$0]) }
        }
    }
    public static let developRegion = EvidenceCase(
        name: "develop.highlights-by-region-64x64",
        count: 4096, seed: 0xDE7E_1013, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: region(width: 64, count: 4096))
    public static let developRegionWide = EvidenceCase(
        name: "develop.highlights-by-region-2048x2",
        count: 4096, seed: 0xDE7E_1014, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 2048, imageReference: region(width: 2048, count: 4096))

    /// Texture and Clarity (LocalMap.metal's two bands, then the develop kernel reading both): the develop recipe
    /// with Texture at 60 and Clarity at −40, on an image, Highlights below zero reading the same map. 64 × 64 reads
    /// the map texel for texel; 2048 × 2 averages two pixels into each texel and reads between them.
    /// At process 2 (the server's 13 and before): Clarity as it was, which an edit from before keeps exactly.
    public static let presenceRecipe: EditRecipe = {
        var r = developRecipe
        r.process = 2
        r.presence = Presence(texture: 60, clarity: -40)
        return r
    }()
    public static let presenceRAW = DevelopParameters(presenceRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    static func presence(
        _ parameters: DevelopParameters = presenceRAW, width: Int, count: Int
    ) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let height = count / width
            let map = LocalMap(rgb: input, width: width, height: height)
            return (0..<count).map { i in
                let at = LocalMap.position(x: i % width, y: i / width, width: width, height: height)
                let model = map.model(at: at)
                let detail = LocalMap.detail(triple(input, i), a: model.z, b: model.w)
                return Develop.apply(triple(input, i), parameters, detail: detail, local: model, wide: map.wideModel(at: at))
            }
        }
    }
    public static let developPresence = EvidenceCase(
        name: "develop.texture-clarity-64x64",
        count: 4096, seed: 0xDE7E_1017, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: presence(width: 64, count: 4096))
    public static let developPresenceWide = EvidenceCase(
        name: "develop.texture-clarity-2048x2",
        count: 4096, seed: 0xDE7E_1018, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 2048, imageReference: presence(width: 2048, count: 4096))

    /// Clarity from process version 14 (the recipe's process 3): the map's third band, Clarity's gain and its midtone
    /// weight, raised (Texture 60, Clarity +50: the wide band) and lowered (Clarity −40: the edge-preserving band).
    public static let presenceCalibratedRecipe: EditRecipe = {
        var r = developRecipe
        r.process = 3
        r.presence = Presence(texture: 60, clarity: 50)
        return r
    }()
    public static let presenceCalibratedRAW = DevelopParameters(
        presenceCalibratedRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let presenceLoweredRAW: DevelopParameters = {
        var r = presenceCalibratedRecipe
        r.presence = Presence(clarity: -40)
        return DevelopParameters(r, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    }()
    public static let developPresenceCalibrated = EvidenceCase(
        name: "develop.texture-clarity-14-64x64",
        count: 4096, seed: 0xDE7E_1401, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: presence(presenceCalibratedRAW, width: 64, count: 4096))
    public static let developPresenceCalibratedWide = EvidenceCase(
        name: "develop.texture-clarity-14-2048x2",
        count: 4096, seed: 0xDE7E_1402, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 2048, imageReference: presence(presenceCalibratedRAW, width: 2048, count: 4096))
    public static let developPresenceLowered = EvidenceCase(
        name: "develop.clarity-14-lowered-64x64",
        count: 4096, seed: 0xDE7E_1403, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: presence(presenceLoweredRAW, width: 64, count: 4096))

    /// Dehaze (Haze.metal, with LocalMap.metal's guided passes, then the develop kernel reading the haze map and the
    /// airlight): the develop recipe with Dehaze at 70 and Clarity at 20, on an image, so both maps are read at once.
    public static let hazeRecipe: EditRecipe = {
        var r = developRecipe
        r.process = 2
        r.presence = Presence(clarity: 20, dehaze: 70)
        return r
    }()
    public static let hazeRAW = DevelopParameters(hazeRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    static func haze(width: Int, count: Int) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let height = count / width
            let map = LocalMap(rgb: input, width: width, height: height)
            let haze = HazeMap(rgb: input, width: width, height: height, whiteBalance: hazeRAW.whiteBalance)
            return (0..<count).map { i in
                let at = LocalMap.position(x: i % width, y: i / width, width: width, height: height)
                let model = map.model(at: at)
                let detail = LocalMap.detail(triple(input, i), a: model.z, b: model.w)
                return Develop.apply(
                    triple(input, i), hazeRAW, detail: detail, local: model, haze: (haze.model(at: at), haze.air))
            }
        }
    }
    public static let developHaze = EvidenceCase(
        name: "develop.dehaze-64x64",
        count: 4096, seed: 0xDE7E_1019, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: haze(width: 64, count: 4096))
    public static let developHazeWide = EvidenceCase(
        name: "develop.dehaze-2048x2",
        count: 4096, seed: 0xDE7E_1020, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 2048, imageReference: haze(width: 2048, count: 4096))

    /// The camera profile's pass (Develop.metal's `profilePass`, before the develop; `CameraProfilePass`): a camera of
    /// two calibrations and a profile made of formulas, so nothing of anyone's is in it. The forward matrices take
    /// the camera matrix's place; the tables turn the hue, the saturation and the value by amounts that change from
    /// one entry to the next, so reading the wrong entry or mixing the wrong pair shows.
    public static let profileCamera = CameraColor(
        asShotMul: [1.9, 1, 1.6],
        calibrations: [
            .init(temperatureK: 2856, xyzToCamera: [[1.34, -0.59, -0.10], [-0.83, 1.98, -0.19], [0.06, -0.16, 1.13]]),
            .init(temperatureK: 6504, xyzToCamera: [[0.93, -0.23, -0.14], [-0.70, 1.66, 0.00], [0.03, -0.18, 0.74]]),
        ],
        baselineExposure: 0.4)
    static func profileForward(_ k: Double) -> Matrix3 {
        Matrix3(rows: SIMD3(0.62 + k, 0.21, 0.1342 - k), SIMD3(0.27, 0.70 - k, 0.03 + k), SIMD3(0.03, 0.11 + k, 0.6849 - k))
    }
    /// A table whose entries follow their place: the hue turned up to `shift` degrees either way round the wheel,
    /// the saturation and the value scaled by up to `scale` either way, more with the saturation, and differently at
    /// each value. Grey (the first saturation division) is left as it is, as a real profile leaves it.
    static func profileTable(_ dims: [Int], shift: Double, scale: Double, phase: Double, srgb: Bool = false) -> HSVTable {
        var data: [Float] = []
        for v in 0..<dims[2] {
            for h in 0..<dims[0] {
                for s in 0..<dims[1] {
                    let turn = 2 * Double.pi * Double(h) / Double(dims[0])
                    let depth = Double(s) / Double(dims[1] - 1)
                    let level = 1 + 0.5 * Double(v) / Double(max(dims[2] - 1, 1))
                    data.append(Float(shift * depth * level * Foundation.sin(turn + phase)))
                    data.append(Float(1 + scale * depth * Foundation.cos(2 * turn + phase)))
                    data.append(Float(1 + 0.5 * scale * depth * level * Foundation.sin(3 * turn - phase)))
                }
            }
        }
        return HSVTable(dims: dims, data: data, srgb: srgb)
    }
    /// Two HueSatMaps of one value each, mixed at the white balance's temperature, and a LookTable whose values are
    /// spaced as sRGB encodes: what most cameras' profiles hold.
    public static let profileSource = CameraProfileSource(
        camera: profileCamera,
        profile: CameraProfile(
            name: "Evidence",
            forward: [.init(temperatureK: 2856, matrix: profileForward(0.015)), .init(temperatureK: 6504, matrix: profileForward(0))],
            hueSat: [
                .init(temperatureK: 2856, table: profileTable([36, 8, 1], shift: 12, scale: 0.25, phase: 0.4)),
                .init(temperatureK: 6504, table: profileTable([36, 8, 1], shift: -9, scale: 0.2, phase: 1.3)),
            ],
            look: profileTable([24, 8, 9], shift: 8, scale: 0.2, phase: 2.1, srgb: true)))
    /// One HueSatMap with values of its own, spaced linearly, and no LookTable.
    public static let profileValuesSource = CameraProfileSource(
        camera: profileCamera,
        profile: CameraProfile(
            name: "Evidence, values",
            forward: [.init(temperatureK: 6504, matrix: profileForward(0))],
            hueSat: [.init(temperatureK: 6504, table: profileTable([18, 6, 5], shift: 15, scale: 0.3, phase: 0.9))]))
    public static let profileRecipe: EditRecipe = {
        var r = developRecipe
        r.cameraProfile = EditRecipe.fileProfile
        return r
    }()
    public static let developProfileRAW = DevelopParameters(
        profileRecipe, asShot: profileCamera.asShot, headroom: 1, isRAW: true, camera: profileSource)
    // The pass reads the sensor's own scale, where 1 is its clipping point: most of the inputs below it, where the
    // tables' values are, some above, where they are held.
    public static let developProfile = EvidenceCase(
        name: "develop.raw-camera-profile",
        count: 4096, seed: 0xDE7E_1070, inputScale: 1.5,
        reference: { Develop.apply($0, developProfileRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    /// A HueSatMap with values of its own under a plain edit, half a stop down.
    public static let developProfileValuesRAW: DevelopParameters = {
        var r = EditRecipe()
        r.cameraProfile = EditRecipe.fileProfile
        r.exposure = -0.5
        return DevelopParameters(r, asShot: profileCamera.asShot, headroom: 1, isRAW: true, camera: profileValuesSource)
    }()
    public static let developProfileValues = EvidenceCase(
        name: "develop.raw-camera-profile-value-map",
        count: 4096, seed: 0xDE7E_1071, inputScale: 1.5,
        reference: { Develop.apply($0, developProfileValuesRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    /// The profile on a film negative: the pass, then the inversion, as the server orders them. The inputs are what
    /// a negative lets through, below its base; two stops up put its greys in the middle.
    public static let developProfileNegativeRAW: DevelopParameters = {
        var r = EditRecipe()
        r.cameraProfile = EditRecipe.fileProfile
        r.exposure = 2
        r.negative = Negative(base: [0.9, 0.62, 0.45], gamma: 0.6)
        return DevelopParameters(r, asShot: profileCamera.asShot, headroom: 1, isRAW: true, camera: profileSource)
    }()
    public static let developProfileNegative = EvidenceCase(
        name: "develop.raw-camera-profile-negative",
        count: 4096, seed: 0xDE7E_1073, inputScale: 0.25,
        reference: { Develop.apply($0, developProfileNegativeRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    /// The profile with Texture, Clarity and Highlights by region: the maps are of the image as decoded, and the
    /// develop reads them against the decoded pixel while it renders the profiled one.
    public static let profilePresenceRAW: DevelopParameters = {
        var r = presenceRecipe
        r.cameraProfile = EditRecipe.fileProfile
        return DevelopParameters(r, asShot: profileCamera.asShot, headroom: 1, isRAW: true, camera: profileSource)
    }()
    public static let developProfilePresence = EvidenceCase(
        name: "develop.camera-profile-texture-clarity-64x64",
        count: 4096, seed: 0xDE7E_1072, inputScale: 1.5,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: presence(profilePresenceRAW, width: 64, count: 4096))

    /// The channels' tool on the photosites: red and blue in each other's place, alpha fed by green, over a colour.
    public static let channelSitesRAW: DevelopParameters = {
        var r = developRecipe
        var c = Channels()
        c.trade(.red, .blue)
        c.trade(.alpha, .green)
        c.stage = .photosites
        c.background = Backdrop(hue: 250, saturation: 70, luminance: 40)
        r.channels = c
        return DevelopParameters(r, asShot: profileCamera.asShot, headroom: 1, isRAW: true, sensor: profileCamera)
    }()
    /// The same on the finished picture, with green off.
    public static let channelPictureRAW: DevelopParameters = {
        var r = developRecipe
        var c = Channels()
        c.trade(.red, .blue)
        c.toggle(.green)
        c.background = Backdrop(hue: 30, saturation: 50, luminance: 70)
        r.channels = c
        return DevelopParameters(r, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    }()
    private static func channels(_ c: SIMD3<Double>, _ p: DevelopParameters) -> SIMD3<Double> {
        let d = Develop.develop(c, p)
        return p.finish?.apply(d.colour, opacity: d.opacity, p).colour ?? d.colour
    }
    public static let developChannelSites = EvidenceCase(
        name: "develop.raw-channels-photosites",
        count: 4096, seed: 0xDE7E_1080, inputScale: 1.5,
        reference: { channels($0, channelSitesRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    public static let developChannelPicture = EvidenceCase(
        name: "develop.raw-channels-picture",
        count: 4096, seed: 0xDE7E_1081, inputScale: 8,
        reference: { channels($0, channelPictureRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)

    /// A colour stock of formulas (Develop's `SlideStock`): no maker's film and no standard. Sensitivities a Gaussian
    /// per layer; a response table 17 on a side whose slide darkens each channel along its own layer's log H, with
    /// some of the other layers' density in it, as dyes have, and a base that isn't white.
    public static let slideStock: SlideStock = {
        let side = 17
        let model = SlideModel(
            id: "evidence-slide", name: "Evidence slide (not a product)",
            sensitivity: [640.0, 545, 450].map { centre in
                (0..<Spectral.samples).map { i in exp(-pow((380 + 10 * Double(i) - centre) / 35, 2)) }
            },
            iso: 100, offsets: [1.19, 1.2, 1.18], scale: Float(1 / 4.8), side: side)
        func density(_ x: Double) -> Double { 0.1 + 3.2 / (1 + exp((x - 0.52) / 0.06)) }
        var response: [Float] = []
        for z in 0..<side { for y in 0..<side { for x in 0..<side {
            let n = Double(side - 1)
            let d = RGB(density(Double(x) / n), density(Double(y) / n), density(Double(z) / n))
            let mixing = Matrix3(rows: RGB(1, 0.12, 0.03), RGB(0.1, 1, 0.15), RGB(0.05, 0.2, 1))
            let seen: RGB = mixing * d
            let l: RGB = seen * -log2(10.0) - RGB(repeating: 0.08)
            response += [Float(l.x), Float(l.y), Float(l.z), 0]
        } } }
        return SlideStock(model: model, profile: SlideProfile(
            offsets: [1.19, 1.2, 1.18], scale: Float(1 / 4.8), side: side, response: response))!
    }()
    /// Every control moved, the film the stock in daylight: the stock's chain in place of the neutral rendering,
    /// graded by Blacks, Whites and the curve.
    public static let slideRAW: DevelopParameters = {
        var r = developRecipe
        r.film = Film(amount: 100, stock: slideStock.id)
        return DevelopParameters(r, asShot: WhitePoint.d50, headroom: 1, isRAW: true, slide: slideStock)
    }()
    public static let developSlide = EvidenceCase(
        name: "develop.raw-slide",
        count: 4096, seed: 0xDE7E_1080, inputScale: 8,
        reference: { Develop.apply($0, slideRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    /// Under tungsten, mixed at 60 with the neutral rendering, a stop up, on an HDR screen.
    public static let slideTungstenRAW: DevelopParameters = {
        var r = developRecipe
        r.exposure = 1
        r.film = Film(amount: 60, halation: 40, stock: slideStock.id, light: "tungsten")
        return DevelopParameters(r, asShot: WhitePoint.d50, headroom: 4, isRAW: true, slide: slideStock)
    }()
    public static let developSlideTungsten = EvidenceCase(
        name: "develop.raw-hdr-slide-tungsten",
        count: 4096, seed: 0xDE7E_1081, inputScale: 8,
        reference: { Develop.apply($0, slideTungstenRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)
    /// The white balance's light (a black body at 3,800 K), the tones at their defaults: the slide as it comes.
    public static let slideWhiteBalanceRAW: DevelopParameters = {
        var r = EditRecipe()
        r.whiteBalance = WhiteBalance(temperature: 3800, tint: 0)
        r.film = Film(amount: 100, stock: slideStock.id, light: "white-balance")
        return DevelopParameters(r, asShot: WhitePoint.d50, headroom: 1, isRAW: true, slide: slideStock)
    }()
    public static let developSlideWhiteBalance = EvidenceCase(
        name: "develop.raw-slide-white-balance",
        count: 4096, seed: 0xDE7E_1082, inputScale: 4,
        reference: { Develop.apply($0, slideWhiteBalanceRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)

    /// Sharpening and noise (Detail.metal, DetailKernel): a lit scene with the noise of a camera on it, denoised,
    /// sharpened, and both, against DetailFilter, each measuring the noise on the same picture. 128 × 128, one tile.
    public static let detailDenoise = EvidenceCase(
        name: "detail.denoise-128x128",
        count: 16384, seed: 0xDE7E_1021, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: detail(Detail(denoiseLuminance: 60, denoiseChroma: 40), width: 128, count: 16384))
    public static let detailSharpen = EvidenceCase(
        name: "detail.sharpen-128x128",
        count: 16384, seed: 0xDE7E_1022, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: detail(Detail(sharpenAmount: 70, sharpenRadius: 1.2), width: 128, count: 16384))
    public static let detailBoth = EvidenceCase(
        name: "detail.both-128x128",
        count: 16384, seed: 0xDE7E_1023, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: detail(
            Detail(sharpenAmount: 50, sharpenRadius: 0.8, denoiseLuminance: 40, denoiseChroma: 60), width: 128, count: 16384))

    /// A detail case's picture from its random inputs: a ramp of light across the frame with a soft shape on it,
    /// and on each channel the noise a camera would add, σ² = gain·level + read, so the noise model can be measured.
    /// What the GPU receives and what the reference reads.
    public static func detailScene(_ input: [Float], width: Int) -> [Float] {
        let height = input.count / 3 / width
        let (gain, read) = (0.004, 1e-5)
        var out = input
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
                let bump = exp(-((u - 0.5) * (u - 0.5) + (v - 0.5) * (v - 0.5)) / 0.02)
                let level = 0.01 + 0.8 * u + 0.15 * bump
                let sigma = (gain * level + read).squareRoot()
                let i = 3 * (y * width + x)
                for c in 0..<3 {
                    // A uniform draw has variance 1/12: scaled by √12 it has the noise's.
                    let tint = [1.0, 0.9, 0.8][c]
                    out[i + c] = Float(max(level * tint + (Double(input[i + c]) - 0.5) * 3.4641016 * sigma, 0))
                }
            }
        }
        return out
    }

    static func detail(_ d: Detail, width: Int, count: Int) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let height = count / width
            let scene = detailScene(input, width: width)
            let noise = DetailNoise(rgb: scene, width: width, height: height)
            return DetailFilter.apply(rgb: scene, width: width, height: height, d, noise: noise)
        }
    }

    /// Lens correction (Lens.metal, LensKernel): a 128 × 96 frame of random colour through a profile with barrel
    /// distortion, lateral chromatic aberration and vignetting, against LensModel's remap; then a scene with a
    /// purple fringe beside an edge, defringed, against DefringeFilter.
    public static let lensRemap = EvidenceCase(
        name: "lens.remap-128x96",
        count: 12288, seed: 0xDE7E_1024, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: { input in
            let p = lensParams(width: 128, height: 96)
            return LensModel.remap(rgb: input, inWidth: 128, inHeight: 96, params: p, outWidth: 128, outHeight: 96)
        })
    public static let lensDefringe = EvidenceCase(
        name: "lens.defringe-128x96",
        count: 12288, seed: 0xDE7E_1025, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: { input in
            DefringeFilter.apply(rgb: defringeScene(input, width: 128), width: 128, height: 96, lensDefringeSettings, longEdge: 4000)
        })

    /// The lens cases' profile: a ZV-1-like barrel pulled in by a tenth at the corner, red and blue a little
    /// outside and inside green, two stops of falloff; its parameters for a frame.
    public static let lensProfile = LensProfile(
        id: "test", label: "test", center: SIMD2(0.48, 0.52),
        distortion: LensCurve([SIMD2(0, 1), SIMD2(0.5, 0.97), SIMD2(1, 0.9)]),
        caRed: LensCurve([SIMD2(0, 1), SIMD2(1, 1.004)]), caBlue: LensCurve([SIMD2(0, 1), SIMD2(1, 0.996)]),
        vignetting: LensCurve([SIMD2(0, 1), SIMD2(1, 4)]))

    public static func lensParams(width: Int, height: Int) -> LensModel.Params {
        let e = LensModel.effective(lensProfile, Lens(), aspect: Double(width) / Double(height))
        return LensModel.Params(e, center: lensProfile.center, frame: SIMD2(width, height))
    }

    public static let lensDefringeSettings = Defringe(purple: 80, green: 60)

    /// A defringe case's picture: a bright patch on a dark field with a purple fringe along its left edge and a
    /// green one along its right, a purple field far from any edge, and the random inputs as a faint grain.
    public static func defringeScene(_ input: [Float], width: Int) -> [Float] {
        let height = input.count / 3 / width
        var out = input
        for y in 0..<height {
            for x in 0..<width {
                var c: SIMD3<Float> = x >= 48 && x < 88 && y >= 20 && y < 76 ? SIMD3(0.6, 0.6, 0.6) : SIMD3(0.02, 0.02, 0.02)
                if y >= 20 && y < 76 && x >= 45 && x < 48 { c = SIMD3(0.08, 0.02, 0.12) }
                if y >= 20 && y < 76 && x >= 88 && x < 91 { c = SIMD3(0.03, 0.10, 0.03) }
                if x < 16 { c = SIMD3(0.08, 0.02, 0.12) }
                let i = 3 * (y * width + x)
                for k in 0..<3 { out[i + k] = max(c[k] + (input[i + k] - 0.5) * 0.004, 0) }
            }
        }
        return out
    }

    /// Retouch (Retouch.metal, RetouchKernel): a textured surface under light falling off across it, with a dark
    /// blemish healed from a patch lit differently, another cloned, and a red pupil fixed, against RetouchFilter.
    public static let retouch = EvidenceCase(
        name: "retouch.spots-128x96",
        count: 12288, seed: 0xDE7E_1026, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: { input in
            RetouchFilter.apply(rgb: retouchScene(input, width: 128), width: 128, height: 96, spots: retouchSpots)
        })

    /// Mask layers (Masks.metal, MaskKernel, the develop kernel's layers): a linear gradient with a stroke erased
    /// from it, an inverted radial one, and a colour range with uniformity, over a RAW scene of greys and skin tones,
    /// against MaskRaster and Develop.apply.
    public static let masks = EvidenceCase(
        name: "masks.layers-128x96",
        count: 12288, seed: 0x3A5C_1215, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { masksImage($0, recipe: masksRecipe) })

    /// A layer's edge (Masks.metal's `mask_edge_*`, MaskKernel's edge passes): the mask layers above with an edge
    /// on each (a wide soft one, a narrow hard one shifted out, one shifted in), against MaskRaster with MaskEdge.
    public static let masksEdge = EvidenceCase(
        name: "masks.edge-128x96",
        count: 12288, seed: 0x3A5C_1216, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { masksImage($0, recipe: masksEdgeRecipe) })

    public static let masksEdgeRecipe: EditRecipe = {
        var r = masksRecipe
        r.masks[0].edge = MaskEdge(width: 100, feather: 100, shift: 0)
        r.masks[1].edge = MaskEdge(width: 40, feather: 10, shift: 60)
        r.masks[2].edge = MaskEdge(width: 70, feather: 50, shift: -40)
        return r
    }()

    static func masksImage(_ input: [Float], recipe: EditRecipe) -> [SIMD3<Double>] {
        let scene = masksScene(input, width: 128)
        let (w, h) = (128, 96)
        let rasters = recipe.masks.map { layer in
            MaskRaster.render(layer, width: w, height: h) { x, y in
                let i = 3 * (y * w + x)
                return masksRAW.whiteBalance * SIMD3(Double(scene[i]), Double(scene[i + 1]), Double(scene[i + 2]))
            }
        }
        var out = [SIMD3<Double>](repeating: .zero, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let uv = SIMD2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                let weights = rasters.map { MaskRaster.sample($0, width: w, height: h, at: uv) }
                let i = 3 * (y * w + x)
                out[y * w + x] = Develop.apply(
                    SIMD3(Double(scene[i]), Double(scene[i + 1]), Double(scene[i + 2])), masksRAW,
                    masks: masksLayers.mix(weights))
            }
        }
        return out
    }

    public static let masksRecipe: EditRecipe = {
        var r = EditRecipe()
        r.exposure = 0.3
        var a = MaskLayer.new(.linear)
        a.exposure = -1
        a.temperature = 30
        a.strokes = [Stroke(erase: true, radius: 0.08, feather: 0.5, flow: 1, points: [[0.2, 0.25], [0.6, 0.3]])]
        var b = MaskLayer.new(.radial)
        b.invert = true
        b.amount = 70
        b.contrast = 40
        b.saturation = -50
        b.whites = -30
        b.blacks = 25
        var c = MaskLayer.new(.color)
        c.exposure = 0.5
        c.tint = -40
        c.color?.uniformityHue = 60
        c.color?.uniformitySaturation = 30
        r.masks = [a, b, c]
        return r
    }()

    public static let masksRAW = DevelopParameters(masksRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let masksLayers = MaskParameters(masksRecipe, global: masksRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true)

    /// A layer's curve, colour mixer and Detail (Develop.metal's `curvesSample` and the bands a layer adds;
    /// Detail.metal's `detail_strength`): a linear gradient with a curve (Highlights down, Shadows up, a point of its
    /// own) and sharpness, and an inverted radial one with a mixer and noise reduction, over a global curve, mixer and
    /// Detail; the scene with a camera's noise through the detail kernel with the layers' masks, then the develop,
    /// against DetailFilter with `DetailStrength` and Develop.apply. A RAW, with the per-channel curves and the film
    /// rendering on, so each place the curves are read is covered.
    public static let masksTone = EvidenceCase(
        name: "masks.tone-detail-128x96",
        count: 12288, seed: 0x3A5C_1216, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            masksTone(input, recipe: masksToneRecipe, parameters: masksToneRAW, layers: masksToneLayers)
        })
    /// The same layers on a developed file: the mixer in OKLab after the tones, the curves on its own tones.
    public static let masksToneFile = EvidenceCase(
        name: "masks.tone-detail-file-128x96",
        count: 12288, seed: 0x3A5C_1217, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            masksTone(input, recipe: masksToneFileRecipe, parameters: masksToneFileParameters, layers: masksToneFileLayers)
        })

    static func masksTone(_ input: [Float], recipe: EditRecipe, parameters: DevelopParameters, layers: MaskParameters) -> [SIMD3<Double>] {
        let (w, h) = (128, 96)
        let scene = masksToneScene(input, width: w)
        let rasters = recipe.masks.map { MaskRaster.render($0, width: w, height: h) }
        func weights(_ i: Int) -> [Double] {
            let uv = SIMD2((Double(i % w) + 0.5) / Double(w), (Double(i / w) + 0.5) / Double(h))
            return rasters.map { MaskRaster.sample($0, width: w, height: h, at: uv) }
        }
        let detailed = DetailFilter.apply(
            rgb: scene, width: w, height: h, recipe.detail ?? Detail(), noise: DetailNoise(rgb: scene, width: w, height: h),
            layers: DetailStrength.layers(recipe.masks), weights: weights)
        return (0..<(w * h)).map { Develop.apply(detailed[$0], parameters, masks: layers.mix(weights($0))) }
    }

    public static let masksToneRecipe: EditRecipe = {
        var r = EditRecipe()
        r.exposure = 0.2
        r.curve = [CurvePoint(0, 0), CurvePoint(0.4, 0.45), CurvePoint(1, 1)]
        r.mixer.bands[1] = MixerBand(hue: 10, saturation: 20, luminance: 0)
        r.perChannel = 30
        r.film = Film(amount: 40, interlayer: 45)
        r.detail = Detail(sharpenAmount: 30, sharpenRadius: 0.8, denoiseLuminance: 30, denoiseChroma: 40)
        var a = MaskLayer.new(.linear)
        a.gradient = .linear(from: [0.3, 0.2], to: [0.7, 0.8])
        a.highlights = -60
        a.shadows = 40
        a.curve.append(CurvePoint(0.5, 0.56))
        a.curve.sort { $0.x < $1.x }
        a.sharpness = 60
        a.noise = -80
        var b = MaskLayer.new(.radial)
        b.invert = true
        b.amount = 80
        b.mixer.bands[0] = MixerBand(hue: 40, saturation: -30, luminance: 20)
        b.mixer.bands[1] = MixerBand(hue: -60, saturation: 50, luminance: -30)
        b.mixer.bands[5] = MixerBand(hue: 30, saturation: 60, luminance: 10)
        b.curve = [CurvePoint(0, 0.05), CurvePoint(1, 0.9)]
        b.noise = 70
        b.sharpness = -50
        r.masks = [a, b]
        return r
    }()

    public static let masksToneRAW = DevelopParameters(masksToneRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let masksToneLayers = MaskParameters(masksToneRecipe, global: masksToneRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true)

    /// On a developed file: no global mixer and no global Detail, so the layers alone turn both on.
    public static let masksToneFileRecipe: EditRecipe = {
        var r = masksToneRecipe
        r.mixer = Mixer()
        r.film = nil
        r.perChannel = 0
        r.detail = nil
        return r
    }()

    public static let masksToneFileParameters = DevelopParameters(masksToneFileRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: false)
    public static let masksToneFileLayers = MaskParameters(
        masksToneFileRecipe, global: masksToneFileParameters, asShot: WhitePoint.d50, headroom: 1, isRAW: false)

    /// The tone case's picture: the masks case's bands of grey and colour under light falling from top to bottom, with
    /// a camera's noise on each channel (σ² = gain·level + read), so the noise model can be measured.
    public static func masksToneScene(_ input: [Float], width: Int) -> [Float] {
        let height = input.count / 3 / width
        let tones: [SIMD3<Double>] = [SIMD3(0.5, 0.5, 0.5), SIMD3(0.62, 0.38, 0.27), SIMD3(0.7, 0.33, 0.3),
                                      SIMD3(0.45, 0.3, 0.22), SIMD3(0.2, 0.35, 0.6), SIMD3(0.3, 0.55, 0.25)]
        let (gain, read) = (0.004, 1e-5)
        var out = input
        for y in 0..<height {
            for x in 0..<width {
                let light = 0.9 * exp2(-3 * Double(y) / Double(height))
                let c = tones[x * tones.count / width] * light
                let i = 3 * (y * width + x)
                for k in 0..<3 {
                    let sigma = (gain * c[k] + read).squareRoot()
                    out[i + k] = Float(max(c[k] + (Double(input[i + k]) - 0.5) * 3.4641016 * sigma, 0))
                }
            }
        }
        return out
    }

    /// A layer on a model's mask (Masks.metal's kind 4, read through a linear filter from a mask of another size)
    /// with a stroke painted over it, against MaskRaster and Develop.apply.
    public static let masksModel = EvidenceCase(
        name: "masks.model-128x96",
        count: 12288, seed: 0x3A5C_1216, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            let scene = masksScene(input, width: 128)
            let (w, h) = (128, 96)
            let raster = MaskRaster.render(masksModelRecipe.masks[0], width: w, height: h, model: masksModelMask)
            var out = [SIMD3<Double>](repeating: .zero, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let uv = SIMD2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                    let i = 3 * (y * w + x)
                    out[y * w + x] = Develop.apply(
                        SIMD3(Double(scene[i]), Double(scene[i + 1]), Double(scene[i + 2])), masksModelRAW,
                        masks: masksModelLayers.mix([MaskRaster.sample(raster, width: w, height: h, at: uv)]))
                }
            }
            return out
        })

    public static let masksModelRecipe: EditRecipe = {
        var r = EditRecipe()
        var subject = MaskLayer(mask: "subject")
        subject.exposure = 0.7
        subject.saturation = 30
        subject.temperature = -20
        subject.strokes = [Stroke(erase: false, radius: 0.05, feather: 0.3, flow: 0.6, points: [[0.1, 0.8], [0.4, 0.9]])]
        r.masks = [subject]
        return r
    }()

    /// The subject's mask: a soft blob, at 50 × 40 (the frame's masks are 128 × 96).
    public static let masksModelMask: ModelMask = {
        let (w, h) = (50, 40)
        var v = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let dx = (Double(x) + 0.5) / Double(w) - 0.55, dy = (Double(y) + 0.5) / Double(h) - 0.45
                let r = (dx * dx / 0.06 + dy * dy / 0.1).squareRoot()
                v[y * w + x] = UInt8((255 * min(max(1.6 - 1.5 * r, 0), 1)).rounded())
            }
        }
        return ModelMask(width: w, height: h, values: v)
    }()

    public static let masksModelRAW = DevelopParameters(masksModelRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let masksModelLayers = MaskParameters(
        masksModelRecipe, global: masksModelRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true, models: ["subject"])

    /// A colour range kept to skin ("On skin", `ColorRange.within`; Masks.metal's kind 3 times the model's mask),
    /// the skin mask at another size, with a stroke painted over it, against MaskRaster and Develop.apply.
    public static let masksSkin = EvidenceCase(
        name: "masks.color-skin-128x96",
        count: 12288, seed: 0x3A5C_1218, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            let scene = masksScene(input, width: 128)
            let (w, h) = (128, 96)
            let colour = { (x: Int, y: Int) -> RGB in
                let i = 3 * (y * w + x)
                return masksSkinRAW.whiteBalance * SIMD3(Double(scene[i]), Double(scene[i + 1]), Double(scene[i + 2]))
            }
            let raster = MaskRaster.render(masksSkinRecipe.masks[0], width: w, height: h, colour: colour, model: masksModelMask)
            var out = [SIMD3<Double>](repeating: .zero, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let uv = SIMD2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                    let i = 3 * (y * w + x)
                    out[y * w + x] = Develop.apply(
                        SIMD3(Double(scene[i]), Double(scene[i + 1]), Double(scene[i + 2])), masksSkinRAW,
                        masks: masksSkinLayers.mix([MaskRaster.sample(raster, width: w, height: h, at: uv)]))
                }
            }
            return out
        })

    public static let masksSkinRecipe: EditRecipe = {
        var r = EditRecipe()
        var c = MaskLayer.new(.color)
        c.exposure = 0.6
        c.tint = -30
        c.color?.within = "skin"
        c.color?.uniformityHue = 40
        c.strokes = [Stroke(erase: false, radius: 0.05, feather: 0.3, flow: 0.7, points: [[0.1, 0.2], [0.25, 0.3]])]
        r.masks = [c]
        return r
    }()

    public static let masksSkinRAW = DevelopParameters(masksSkinRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let masksSkinLayers = MaskParameters(
        masksSkinRecipe, global: masksSkinRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true, models: ["skin"])

    /// A depth layer's band of distance (Masks.metal's kind 4 with a band, `MaskRange`): the photo's depth map as
    /// its mask (`ModelMask(depth:)`, from a map of another size), the band given far end first, with a stroke erased
    /// from it, against MaskRaster and Develop.apply.
    public static let masksDepth = EvidenceCase(
        name: "masks.depth-band-128x96",
        count: 12288, seed: 0x3A5C_1217, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            let scene = masksScene(input, width: 128)
            let (w, h) = (128, 96)
            let raster = MaskRaster.render(masksDepthRecipe.masks[0], width: w, height: h, model: masksDepthMask)
            var out = [SIMD3<Double>](repeating: .zero, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let uv = SIMD2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                    let i = 3 * (y * w + x)
                    out[y * w + x] = Develop.apply(
                        SIMD3(Double(scene[i]), Double(scene[i + 1]), Double(scene[i + 2])), masksDepthRAW,
                        masks: masksDepthLayers.mix([MaskRaster.sample(raster, width: w, height: h, at: uv)]))
                }
            }
            return out
        })

    public static let masksDepthRecipe: EditRecipe = {
        var r = EditRecipe()
        var depth = MaskLayer(mask: "depth")
        depth.exposure = -0.8
        depth.saturation = -40
        depth.range = MaskRange(from: 70, to: 30, feather: 12)
        depth.strokes = [Stroke(erase: true, radius: 0.06, feather: 0.4, flow: 1, points: [[0.3, 0.5], [0.6, 0.55]])]
        r.masks = [depth]
        return r
    }()

    /// Nearness rising down the frame with a near blob on the right, at 40 × 30.
    public static let masksDepthMask: ModelMask = {
        let (w, h) = (40, 30)
        var v = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let (u, t) = ((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                let blob = max(0, 1 - ((u - 0.75) * (u - 0.75) + (t - 0.4) * (t - 0.4)) / 0.03)
                v[y * w + x] = Float(min(1, t * 0.8 + blob * 0.6))
            }
        }
        return ModelMask(depth: DepthMap(width: w, height: h, nearness: v))
    }()

    public static let masksDepthRAW = DevelopParameters(masksDepthRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let masksDepthLayers = MaskParameters(
        masksDepthRecipe, global: masksDepthRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true, models: ["depth"])

    /// Mask layers through the lens correction (Masks.metal's lens part, after Lens.metal's remap): the scene
    /// corrected by the lens cases' profile, then developed under a steep gradient and a brush stroke at the frame's
    /// edges, a layer on a model's mask, and a colour range with a stroke painted on it. The gradient, the strokes
    /// and the model's mask are placed on the picture before the lens and must land where the lens takes it; the
    /// colour range is judged on the corrected frame. Against LensModel.remap, MaskRaster (with the lens) and
    /// Develop.apply. Masks left where they were drawn are off by several pixels at the corners here, and fail.
    public static let masksLens = EvidenceCase(
        name: "masks.lens-128x96",
        count: 12288, seed: 0x3A5C_1217, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            let (w, h) = (128, 96)
            let corrected = LensModel.remap(
                rgb: masksScene(input, width: w), inWidth: w, inHeight: h, params: lensParams(width: w, height: h),
                outWidth: w, outHeight: h)
            let lens = masksLensParams(width: w, height: h)
            let rasters = masksLensRecipe.masks.map { layer in
                MaskRaster.render(
                    layer, width: w, height: h, colour: { x, y in masksLensRAW.whiteBalance * corrected[y * w + x] },
                    model: layer.mask == "subject" ? masksModelMask : nil, lens: lens)
            }
            var out = [SIMD3<Double>](repeating: .zero, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let uv = SIMD2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                    let weights = rasters.map { MaskRaster.sample($0, width: w, height: h, at: uv) }
                    out[y * w + x] = Develop.apply(corrected[y * w + x], masksLensRAW, masks: masksLensLayers.mix(weights))
                }
            }
            return out
        })

    public static let masksLensRecipe: EditRecipe = {
        var r = EditRecipe()
        var edge = MaskLayer.new(.linear)
        edge.gradient = .linear(from: [0.08, 0.5], to: [0.2, 0.4])
        edge.exposure = -1.5
        edge.strokes = [Stroke(erase: false, radius: 0.04, feather: 0.4, flow: 1, points: [[0.7, 0.06], [0.95, 0.1], [0.93, 0.4]])]
        var subject = MaskLayer(mask: "subject")
        subject.exposure = 0.7
        subject.saturation = 30
        subject.strokes = [Stroke(erase: true, radius: 0.05, feather: 0.3, flow: 1, points: [[0.5, 0.3], [0.7, 0.5]])]
        var colour = MaskLayer.new(.color)
        colour.exposure = 0.5
        colour.tint = -40
        colour.strokes = [Stroke(erase: false, radius: 0.05, feather: 0.5, flow: 0.8, points: [[0.05, 0.92], [0.3, 0.95]])]
        r.masks = [edge, subject, colour]
        return r
    }()

    public static let masksLensRAW = DevelopParameters(masksLensRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let masksLensLayers = MaskParameters(
        masksLensRecipe, global: masksLensRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true, models: ["subject"])

    /// The lens cases' correction as a frame's masks take it.
    public static func masksLensParams(width: Int, height: Int) -> LensModel.Params? {
        MaskRaster.lens(
            LensModel.effective(lensProfile, Lens(), aspect: Double(width) / Double(height)), center: lensProfile.center,
            frameWidth: width, frameHeight: height)
    }

    /// The masks case's picture: light falling from top to bottom over bands of grey and skin tones (some a little
    /// red, for the uniformity), and the random inputs as a faint grain.
    public static func masksScene(_ input: [Float], width: Int) -> [Float] {
        let height = input.count / 3 / width
        let tones: [SIMD3<Double>] = [SIMD3(0.5, 0.5, 0.5), SIMD3(0.62, 0.38, 0.27), SIMD3(0.7, 0.33, 0.3),
                                      SIMD3(0.45, 0.3, 0.22), SIMD3(0.2, 0.35, 0.6), SIMD3(0.55, 0.42, 0.33)]
        var out = input
        for y in 0..<height {
            for x in 0..<width {
                let light = 0.6 * exp2(-3 * Double(y) / Double(height))
                let c = tones[x * tones.count / width] * light
                let i = 3 * (y * width + x)
                for k in 0..<3 { out[i + k] = Float(max(c[k] + (Double(input[i + k]) - 0.5) * 0.004, 0)) }
            }
        }
        return out
    }

    public static let retouchSpots = [
        PixelSpot(kind: .heal, at: SIMD2(40, 48), from: SIMD2(88, 48), radius: 10, feather: 0, opacity: 1),
        PixelSpot(kind: .clone, at: SIMD2(40, 80), from: SIMD2(70, 80), radius: 6, feather: 0.5, opacity: 0.8),
        PixelSpot(kind: .redEye, at: SIMD2(110, 20), from: SIMD2(110, 20), radius: 6, feather: 0, opacity: 1),
    ]

    /// The retouch case's picture: a texture under light falling off to the right, a dark blemish where the heal
    /// and the clone sit, a red pupil top right, and the random inputs as a faint grain.
    public static func retouchScene(_ input: [Float], width: Int) -> [Float] {
        let height = input.count / 3 / width
        var out = input
        for y in 0..<height {
            for x in 0..<width {
                let texture = 1 + 0.15 * (Double((x * 7 + y * 13) % 11) / 11 - 0.5)
                let light = 0.4 * exp2(-Double(x) / 120)
                var v = light * texture
                if hypot(Double(x) - 40, Double(y) - 48) < 6 || hypot(Double(x) - 40, Double(y) - 80) < 4 { v *= 0.2 }
                var c = SIMD3(v * 1.1, v, v * 0.9)
                if hypot(Double(x) - 110, Double(y) - 20) < 5 { c = SIMD3(0.5, 0.12, 0.1) }
                let i = 3 * (y * width + x)
                for k in 0..<3 { out[i + k] = Float(max(c[k] + (Double(input[i + k]) - 0.5) * 0.004, 0)) }
            }
        }
        return out
    }

    /// The sky's edge (SkyMatte.metal, with LocalMap.metal's window means): a matte for the image refined against
    /// it, then the image darkened by two stops where the matte says sky, as the owner judged it, so that what is
    /// compared is colour. 64 × 64 takes the statistics at full resolution; 4096 × 1 averages two pixels into each
    /// grid texel and reads the models between them.
    public static let skyEdge = EvidenceCase(
        name: "masks.sky-edge-64x64",
        count: 4096, seed: 0xDE7E_1015, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: sky(width: 64, count: 4096, seed: 0xDE7E_1015))
    public static let skyEdgeWide = EvidenceCase(
        name: "masks.sky-edge-4096x1",
        count: 4096, seed: 0xDE7E_1016, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 4096, imageReference: sky(width: 4096, count: 4096, seed: 0xDE7E_1016))

    /// The matte a sky case refines: a third of the image's size each way, its values drawn from the case's seed
    /// plus one.
    public static func skyMatte(width: Int, height: Int, seed: UInt64) -> (values: [Float], width: Int, height: Int) {
        let mw = max(1, (width + 2) / 3), mh = max(1, (height + 2) / 3)
        var rng = SplitMix64(seed: seed &+ 1)
        return ((0..<(mw * mh)).map { _ in Float(rng.unit()) }, mw, mh)
    }

    /// How much a sky case's image is kept where its matte is `matte`: a quarter (two stops down) where it is 1.
    public static func darkening(_ matte: Double) -> Double { 1 - 0.75 * matte }

    static func sky(width: Int, count: Int, seed: UInt64) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let height = count / width
            let m = skyMatte(width: width, height: height, seed: seed)
            let alpha = SkyMatte.refine(
                rgb: input, width: width, height: height, matte: m.values, matteWidth: m.width, matteHeight: m.height)
            return (0..<count).map { i in triple(input, i) * darkening(alpha[i]) }
        }
    }

    /// Film rendering (`Film`) on the develop recipe, at SDR: each channel through the curves on its own, spread
    /// apart by interlayer effects, mixed with the neutral rendering.
    public static let filmRecipe: EditRecipe = {
        var r = developRecipe
        r.film = Film(amount: 80, interlayer: 70)
        return r
    }()
    public static let developFilmRAW = DevelopParameters(filmRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let developFilm = EvidenceCase(
        name: "develop.raw-sdr-film",
        count: 4096, seed: 0xDE7E_1017, inputScale: 8,
        reference: { Develop.apply($0, developFilmRAW) },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1)

    /// Black and white on the develop recipe, at SDR, as a 64 × 64 tile of a frame 6,000 pixels across whose first
    /// pixel is at (`monoOrigin`): the film's exposure from its table, the developer, grain placed on the frame, and an
    /// alternative process. A RAW: extended-red film behind a yellow filter, a staining developer at N+1, a cyanotype.
    /// A developed file: blue-sensitive film under tungsten, a tintype.
    public static let monoRecipe: EditRecipe = {
        var r = developRecipe
        var m = Monochrome(film: "panchromatic-extended", filter: "yellow")
        m.developer = "staining"
        m.development = 1
        m.process = "cyanotype"
        r.monochrome = m
        r.grain = Grain(amount: 60, size: 30)
        return r
    }()
    public static let monoFileRecipe: EditRecipe = {
        var r = developRecipe
        var m = Monochrome(film: "blue-sensitive", filter: "none")
        m.light = "tungsten"
        m.process = "tintype"
        r.monochrome = m
        r.grain = Grain(amount: 50, size: 60)
        return r
    }()
    public static let developMonoRAW = DevelopParameters(monoRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let developMonoFile = DevelopParameters(
        monoFileRecipe, asShot: WhitePoint.d65, headroom: 1, isRAW: false)
    /// Where the mono cases' tile sits in its frame, and the frame's long edge, in pixels.
    public static let monoOrigin = SIMD2<Int32>(1234, 567)
    public static let monoFrame = 6000.0
    static func mono(_ p: DevelopParameters, width: Int, count: Int) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            (0..<count).map { i in
                let place = FramePlace(
                    x: monoOrigin.x + Int32(i % width), y: monoOrigin.y + Int32(i / width), longEdge: monoFrame)
                return Develop.apply(triple(input, i), p, at: place)
            }
        }
    }
    public static let developMono = EvidenceCase(
        name: "develop.raw-sdr-mono-64x64",
        count: 4096, seed: 0xDE7E_1018, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: mono(developMonoRAW, width: 64, count: 4096))
    public static let developMonoDeveloped = EvidenceCase(
        name: "develop.file-sdr-mono-64x64",
        count: 4096, seed: 0xDE7E_1019, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: mono(developMonoFile, width: 64, count: 4096))
    /// Colour film with a grain per dye layer (Tonalité's `grain_apply_layers`), placed on the frame as the mono
    /// cases': each channel flickering by its own noise and its own density.
    public static let filmGrainRecipe: EditRecipe = {
        var r = developRecipe
        r.film = Film(amount: 70, interlayer: 45)
        var g = Grain(amount: 70, size: 30)
        g.layered = true
        r.grain = g
        return r
    }()
    public static let developFilmGrainRAW = DevelopParameters(
        filmGrainRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    public static let developFilmGrain = EvidenceCase(
        name: "develop.raw-sdr-film-dye-grain-64x64",
        count: 4096, seed: 0xDE7E_6A1E, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: mono(developFilmGrainRAW, width: 64, count: 4096))

    /// The synthetic stock Tonalité's tests and parity case use (tonality-editor,
    /// crates/color/testdata/synthetic-stock.json, the same numbers): made for the purpose, named so nobody takes it
    /// for a product.
    public static let syntheticStock = Data(#"""
    {
     "format": "tonality-stock",
     "version": 1,
     "id": "tonality-synthetic",
     "name": "Synthetic test stock (not a product)",
     "maker": "Tonalité's tests",
     "sheet": {"title": "Made for Tonalité's tests: no datasheet, no product", "date": "2026-11"},
     "blackAndWhite": {
      "sensitivity": {"graph": "made up", "unit": "relative", "covers": [350, 750], "values": [
       0.5443, 0.6495, 0.7629, 0.873, 0.9659, 1.0281, 1.05, 1.0282, 0.9662, 0.8741, 0.7658, 0.6566,
       0.5608, 0.4903, 0.4548, 0.4611, 0.513, 0.6088, 0.7392, 0.8852, 1.0204, 1.1163, 1.1507, 1.115,
       1.017, 0.8779, 0.7246, 0.5811, 0.3474, 0.1884, 0.0799, 0.0, 0.0, 0.0, 0.0, 0.0]},
      "curve": {"graph": "made up", "developer": "none", "development": "none", "exposure": "lux-seconds", "points": [
       [-4.0, 0.2013], [-3.9, 0.2018], [-3.8, 0.2025], [-3.7, 0.2035], [-3.6, 0.2049], [-3.5, 0.2068],
       [-3.4, 0.2095], [-3.3, 0.2131], [-3.2, 0.218], [-3.1, 0.2248], [-3.0, 0.2337], [-2.9, 0.2456],
       [-2.8, 0.2611], [-2.7, 0.2808], [-2.6, 0.3054], [-2.5, 0.3352], [-2.4, 0.3704], [-2.3, 0.4108],
       [-2.2, 0.4561], [-2.1, 0.5056], [-2.0, 0.5587], [-1.9, 0.6147], [-1.8, 0.673], [-1.7, 0.7331],
       [-1.6, 0.7945], [-1.5, 0.8568], [-1.4, 0.9199], [-1.3, 0.9835], [-1.2, 1.0475], [-1.1, 1.1118],
       [-1.0, 1.1762], [-0.9, 1.2408], [-0.8, 1.3054], [-0.7, 1.3701], [-0.6, 1.4346], [-0.5, 1.4991],
       [-0.4, 1.5633], [-0.3, 1.6271], [-0.2, 1.6901], [-0.1, 1.7522], [0.0, 1.8128], [0.1, 1.8715],
       [0.2, 1.928], [0.3, 1.982], [0.4, 2.0338], [0.5, 2.0837], [0.6, 2.1321], [0.7, 2.1794],
       [0.8, 2.2261], [0.9, 2.2723], [1.0, 2.3183], [1.1, 2.3641], [1.2, 2.4097]]},
      "iso": 400},
     "notes": "Made from D = fog + G·(w·sp((E − e0)/w) − c·v·sp((E − e1)/v)) with fog 0.2, G 0.65, e0 −2.5, w 0.3, e1 0.2, v 0.2, c 0.3, sampled every 0.1 log E; the sensitivity is two Gaussian bumps on a floor, gone past 690 nm. It describes no film."
    }
    """#.utf8)
    /// What the renderer takes from it (`StockFile.model`): its sensitivity, and the curve fitted to its points.
    public static let stockModel: StockModel = {
        guard let model = try? StockFile.parsed(syntheticStock).model else { fatalError("the synthetic stock reads") }
        return model
    }()
    /// A stock from its file, on the develop recipe, at SDR, as the mono cases' tile: the synthetic stock's
    /// sensitivity behind a yellow filter, grain, then its curve, and the print's black on its fog (Tonalité's parity
    /// case `stock-synthetic`).
    public static let stockRecipe: EditRecipe = {
        var r = developRecipe
        r.monochrome = Monochrome(film: stockModel.id, filter: "yellow")
        r.grain = Grain(amount: 60, size: 30)
        return r
    }()
    public static let developStockRAW = DevelopParameters(
        stockRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true, stock: stockModel)
    public static let developStock = EvidenceCase(
        name: "develop.raw-sdr-stock-64x64",
        count: 4096, seed: 0xDE7E_105B, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: mono(developStockRAW, width: 64, count: 4096))

    /// A stock under mask layers that move Blacks and Whites (`tone_params` on `layer_edit` in Tonalité's
    /// crates/color/src/params/pack.rs; `mask_add` in shaders/develop/masks.wgsl): with a stock the toe's steepness
    /// follows the range the print's black leaves, so a layer has its own, summed under its mask with its points and
    /// pivot. A linear gradient with Blacks −40 and Whites +30, and an inverted radial one the other way, on the
    /// stock's recipe; the scene is mostly below middle grey, where the toe is.
    public static let stockMaskRecipe: EditRecipe = {
        var r = stockRecipe
        var a = MaskLayer.new(.linear)
        a.gradient = .linear(from: [0.2, 0.1], to: [0.8, 0.9])
        a.blacks = -40
        a.whites = 30
        var b = MaskLayer.new(.radial)
        b.invert = true
        b.amount = 70
        b.blacks = 25
        b.whites = -50
        r.masks = [a, b]
        return r
    }()
    public static let stockMaskRAW = DevelopParameters(
        stockMaskRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true, stock: stockModel)
    public static let stockMaskLayers = MaskParameters(
        stockMaskRecipe, global: stockMaskRAW, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    /// The case's picture: each channel from eight stops under middle grey to two over, evenly in stops.
    public static func stockMaskScene(_ input: [Float]) -> [Float] {
        input.map { Float(0.18 * exp2(-8 + 10 * Double($0))) }
    }
    public static let developStockMask = EvidenceCase(
        name: "develop.stock-mask-tones-64x64",
        count: 4096, seed: 0xDE7E_105C, inputScale: 1,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: { input in
            let (w, h) = (64, 64)
            let scene = stockMaskScene(input)
            let rasters = stockMaskRecipe.masks.map { MaskRaster.render($0, width: w, height: h) }
            return (0..<(w * h)).map { i in
                let uv = SIMD2((Double(i % w) + 0.5) / Double(w), (Double(i / w) + 0.5) / Double(h))
                let weights = rasters.map { MaskRaster.sample($0, width: w, height: h, at: uv) }
                let place = FramePlace(
                    x: monoOrigin.x + Int32(i % w), y: monoOrigin.y + Int32(i / w), longEdge: monoFrame)
                return Develop.apply(triple(scene, i), stockMaskRAW, at: place, masks: stockMaskLayers.mix(weights))
            }
        })

    /// A developer's adjacency (the density map's kernels, then the develop kernel reading the map): black and white
    /// with the compensating developer, on an image, at SDR. 64 × 64 is its own map, blurred over half a texel;
    /// 4096 × 1 averages four pixels into each texel, blurred over eight and a half.
    public static let adjacencyRecipe: EditRecipe = {
        var r = developRecipe
        var m = Monochrome()
        m.developer = "compensating"
        r.monochrome = m
        return r
    }()
    public static let developAdjacencyRAW = DevelopParameters(
        adjacencyRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    static func adjacency(width: Int, count: Int) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let p = developAdjacencyRAW
            let map = DensityMap(rgb: input, width: width, height: count / width, parameters: p)
            return (0..<count).map { i in
                Develop.apply(triple(input, i), p, around: map.around(x: i % width, y: i / width))
            }
        }
    }
    public static let developAdjacency = EvidenceCase(
        name: "develop.raw-sdr-adjacency-64x64",
        count: 4096, seed: 0xDE7E_101A, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: adjacency(width: 64, count: 4096))
    public static let developAdjacencyWide = EvidenceCase(
        name: "develop.raw-sdr-adjacency-4096x1",
        count: 4096, seed: 0xDE7E_101B, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 4096, imageReference: adjacency(width: 4096, count: 4096))

    /// Colour film's halation (the density map's kernels holding the red layer's exposure, then the develop kernel
    /// reading it): film rendering with halation at 100 on an image, at SDR, with Vibrance so the map's scene look
    /// counts. 64 × 64 is its own map, blurred over the least; 4096 × 1 averages four pixels into each texel, blurred
    /// over three and a half.
    public static let halationRecipe: EditRecipe = {
        var r = developRecipe
        r.film = Film(amount: 80, interlayer: 45, halation: 100)
        r.vibrance = 30
        return r
    }()
    public static let developHalationRAW = DevelopParameters(
        halationRecipe, asShot: WhitePoint.d50, headroom: 1, isRAW: true)
    static func halation(width: Int, count: Int) -> @Sendable ([Float]) -> [SIMD3<Double>] {
        { input in
            let p = developHalationRAW
            let map = DensityMap(rgb: input, width: width, height: count / width, parameters: p)
            return (0..<count).map { i in
                Develop.apply(triple(input, i), p, around: map.around(x: i % width, y: i / width))
            }
        }
    }
    public static let developHalation = EvidenceCase(
        name: "develop.raw-sdr-halation-64x64",
        count: 4096, seed: 0xDE7E_4A10, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 64, imageReference: halation(width: 64, count: 4096))
    public static let developHalationWide = EvidenceCase(
        name: "develop.raw-sdr-halation-4096x1",
        count: 4096, seed: 0xDE7E_4A11, inputScale: 8,
        reference: { $0 },
        outputSpace: .displayP3, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 4096, imageReference: halation(width: 4096, count: 4096))

    // MARK: Depth

    /// Lens blur and haze by distance (Depth.metal, DepthKernel) over a whole frame: the airlight read from the
    /// scene over the farthest of a 32 × 24 depth map, the map refined to the scene's edges through the lens cases'
    /// correction (taps 4 pixels apart), then haze added and a blur focused on the nearest, against Develop's
    /// `DepthMap.airlight`, `DepthRefine.refine` and `DepthEffects.apply`.
    public static let depthWhole = EvidenceCase(
        name: "depth.refine-haze-blur-128x96",
        count: 12288, seed: 0xD397_0001, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            let (w, h) = (128, 96)
            let scene = depthScene(input, width: w)
            let map = depthMap(width: 32, height: 24)
            let refined = DepthRefine.refine(
                map, photo: scene, photoWidth: w, photoHeight: h, width: w, height: h,
                lens: masksLensParams(width: w, height: h), lensFrame: SIMD2(Double(w), Double(h)))
            let params = DepthParams(
                depthWholeRecipe, airlight: map.airlight(rgb: scene, width: w, height: h), frame: SIMD2(w, h))!
            return DepthEffects.apply(rgb: scene, width: w, height: h, depth: refined, params)
        })

    public static let depthWholeRecipe: EditRecipe = {
        var r = EditRecipe()
        r.lensBlur = LensBlur(amount: 100, focus: 100, range: 10)
        r.haze = 60
        return r
    }()

    /// The same passes over a part of a larger frame, as the loupe's tile runs them: 128 × 96 at (448, 336) in a
    /// frame of 1024 × 768, whose 64 × 48 map is read as it is; a blur 25.6 pixels wide gathered at half size,
    /// focused on the ground behind the subject, which spreads over it, and haze taken away in full, down to the
    /// floor of its transmittance.
    public static let depthTile = EvidenceCase(
        name: "depth.blur-tile-128x96",
        count: 12288, seed: 0xD397_0002, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            DepthEffects.apply(
                rgb: depthScene(input, width: 128), width: 128, height: 96, depth: depthMap(width: 64, height: 48),
                depthTileParams)
        })

    public static let depthTileRecipe: EditRecipe = {
        var r = EditRecipe()
        r.lensBlur = LensBlur(amount: 100, focus: 30, range: 10)
        r.haze = -100
        return r
    }()

    /// The same part of the frame with the focus on the subject and no haze: the ground behind it is blurred up to
    /// 17 pixels wide, its bright points into discs, and none of that may come over the sharp subject (a farther
    /// sample reaches only as far as the texel's own disc).
    public static let depthFocus = EvidenceCase(
        name: "depth.focus-tile-128x96",
        count: 12288, seed: 0xD397_0003, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.05, maxP99DeltaE: 0.3,
        width: 128, imageReference: { input in
            DepthEffects.apply(
                rgb: depthScene(input, width: 128), width: 128, height: 96, depth: depthMap(width: 64, height: 48),
                depthFocusParams)
        })
    public static let depthFocusParams = DepthParams(
        lensBlur: LensBlur(amount: 100, focus: 100, range: 10), haze: 0, airlight: .zero, frame: depthTileFrame,
        offset: depthTileOffset)!
    public static let depthTileFrame = SIMD2(1024, 768)
    public static let depthTileOffset = SIMD2(448.0, 336.0)
    public static let depthTileParams = DepthParams(
        depthTileRecipe, airlight: SIMD3(0.05, 0.06, 0.08), frame: depthTileFrame, offset: depthTileOffset)!

    /// The depth cases' map: the ground falling from mid-distance at the top, where the scene is lit, to far at the
    /// bottom; right of the
    /// scene's edge a wall farther away, its step smeared as a stretched map's is (the refinement puts it back on the
    /// edge); a near post down the left side, where a lens correction moves the picture by pixels; and a near subject,
    /// an ellipse a tenth of the frame across at its middle, its edge soft.
    public static func depthMap(width: Int, height: Int) -> DepthMap {
        var n = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
                let d = (((u - 0.5) / 0.05) * ((u - 0.5) / 0.05) + ((v - 0.52) / 0.06) * ((v - 0.52) / 0.06)).squareRoot()
                let subject = min(max((1 - d) * 4 + 0.5, 0), 1)
                let wall = min(max((u - 0.5625) / 0.06 + 0.5, 0), 1)
                let post = min(max((0.1 - u) / 0.03 + 0.5, 0), 1)
                let ground = 0.6 * (1 - v) * (1 - 0.7 * wall)
                let far = ground + (0.9 - ground) * post
                n[y * width + x] = Float(far + (1 - far) * subject)
            }
        }
        return DepthMap(width: width, height: height, nearness: n)
    }

    /// The depth cases' picture: the masks case's bands under falling light, with an edge down the frame a little
    /// right of its middle (darker to its right), a bright point every sixteen pixels each way, which a lens blur
    /// spreads into discs, and a fine checker over the lower right.
    public static func depthScene(_ input: [Float], width: Int) -> [Float] {
        let height = input.count / 3 / width
        var out = masksScene(input, width: width)
        for y in 0..<height {
            for x in 0..<width {
                let i = 3 * (y * width + x)
                var gain: Float = x > width * 9 / 16 ? 0.35 : 1
                if x > width * 5 / 8, y > height / 2, (x + y) % 2 == 0 { gain *= 1.3 }
                if x % 16 == 8, y % 16 == 8 { gain = 12 }
                for k in 0..<3 { out[i + k] *= gain }
            }
        }
        return out
    }

    /// Focus peaking's measure (Focus.metal, FocusKernel): a 128 × 96 scene with a soft ramp, a hard edge, fine
    /// texture, a blurred disc and a little noise, measured in tiles of 32 pixels with their reach, against
    /// FocusMeasure.energy over the whole scene; then the same pooled to 50 × 37, where each of the mask's pixels
    /// covers about two and a half of the scene's, against FocusMeasure.maxPooled. Greys: the measure on each channel.
    public static let focusEnergy = EvidenceCase(
        name: "focus.energy-128x96",
        count: 12288, seed: 0xF0C5_1216, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 128, imageReference: { input in
            FocusMeasure.energy(rgb: focusScene(input), width: 128, height: 96).map { SIMD3(repeating: Double($0)) }
        })
    public static let focusPooled = EvidenceCase(
        name: "focus.pooled-50x37",
        count: 1850, seed: 0xF0C5_1217, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.02, maxP99DeltaE: 0.1,
        width: 50, imageReference: { input in
            let energy = FocusMeasure.energy(rgb: focusScene(input), width: 128, height: 96)
            return FocusMeasure.maxPooled(energy, width: 128, height: 96, toWidth: 50, toHeight: 37).map { SIMD3(repeating: Double($0)) }
        })

    /// The focus cases' picture, 128 × 96 whatever the number of inputs (they come round again): a ramp across the
    /// left third, a hard edge and a two-pixel texture in the middle, a blurred disc on the right, and the random
    /// inputs as a faint grain. What the GPU receives and what the reference reads.
    public static func focusScene(_ input: [Float]) -> [Float] {
        let (width, height) = (128, 96)
        var out = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                var level: Double
                if x < 42 {
                    level = 0.1 + 0.6 * Double(x) / 42
                } else if x < 86 {
                    level = x < 60 ? 0.15 : 0.75
                    if y >= 48, (x / 2 + y / 2) % 2 == 0 { level *= 0.7 }
                } else {
                    let d = (Double(x) - 107) * (Double(x) - 107) + (Double(y) - 48) * (Double(y) - 48)
                    level = 0.2 + 0.6 * exp(-d / 200)
                }
                let i = 3 * (y * width + x)
                for c in 0..<3 {
                    let grain = (Double(input[(i + c) % input.count]) - 0.5) * 0.01
                    out[i + c] = Float(max(level * [1.0, 0.95, 0.85][c] + grain, 0))
                }
            }
        }
        return out
    }

    // MARK: The RAW ingest

    /// The server's ingest on the GPU (RawIngest's MosaicIngest: the kernels translated from the server's WGSL)
    /// against the same passes in plain Swift (RawDecode's Ingest): a scene of 128 × 96 as an RGGB mosaic with a
    /// black level for each colour, the camera's white balance and a disc that clips, so the highlights'
    /// reconstruction runs. The output is the picture at full size, white-balanced for the comparison. The limits
    /// leave room for one step of a half float: a GPU may round a value where the reference cuts it (`Half.Storage`);
    /// a wrong pass is far outside them.
    public static let ingestBayer = EvidenceCase(
        name: "ingest.bayer-128x96",
        count: 12288, seed: 0x1A6E_5701, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.03, maxP99DeltaE: 0.15,
        width: 128, imageReference: { ingestExpected($0, shifted: false) })
    /// The same on a GBRG mosaic two sensels larger each way, with a crop: the phase the passes want is found, and
    /// the crop taken, by the runner.
    public static let ingestShifted = EvidenceCase(
        name: "ingest.shifted-128x96",
        count: 12288, seed: 0x1A6E_5702, inputScale: 1,
        reference: { $0 },
        outputSpace: .rec2020, maxMeanDeltaE: 0.03, maxP99DeltaE: 0.15,
        width: 128, imageReference: { ingestExpected($0, shifted: true) })

    /// The ingest cases' mosaic from their inputs: each sensel its pixel's value of its colour over a slope of
    /// light, a disc four times brighter (clipped at the white level), in 12 bits.
    public static func ingestMosaic(_ input: [Float], shifted: Bool) -> (mosaic: RawMosaic, wb: [Float]) {
        let (w, h) = (128, 96)
        let (mw, mh) = shifted ? (w + 2, h + 2) : (w, h)
        let pattern = RawMosaic.bayerPattern(shifted ? [1, 2, 0, 3] : [0, 1, 3, 2])
        let black: [Float] = [64, 64.5, 63, 65.25], white: Float = 4095
        let wb: [Float] = [1.9, 1, 1.45]
        var data = [UInt16](repeating: 0, count: mw * mh)
        for y in 0..<mh {
            for x in 0..<mw {
                let c = Int(pattern[(y % 2) * 6 + x % 2])
                let channel = c == 3 ? 1 : c
                let (px, py) = (min(x, w - 1), min(y, h - 1))
                let slope = 0.05 + 0.6 * Float(px) / Float(w) * (0.3 + 0.7 * Float(py) / Float(h))
                var v = (slope + 0.15 * input[(py * w + px) * 3 + channel]) / wb[channel]
                let (dx, dy) = (Float(px) - 80, Float(py) - 40)
                if dx * dx + dy * dy < 14 * 14 { v *= 4 }
                data[y * mw + x] = UInt16(min(max(black[c] + v * (white - black[c]), 0), white).rounded())
            }
        }
        // GBRG: the passes' phase starts on the second row, so the ingest's picture is 130 × 96; the crop keeps 128 × 96.
        let crop = shifted ? RawMosaic.Rect(x: 1, y: 1, width: w, height: h) : nil
        return (RawMosaic(width: mw, height: mh, data: data, black: black, white: white, pattern: pattern, period: 2, crop: crop), wb)
    }

    static func ingestExpected(_ input: [Float], shifted: Bool) -> [SIMD3<Double>] {
        let (m, wb) = ingestMosaic(input, shifted: shifted)
        // A mosaic of the catalog's own making: the ingest has nothing to refuse.
        let rgb = ingestTriples(try! Ingest.demosaic(m, wb: wb), wb: wb)
        return (0..<(rgb.count / 3)).map { triple(rgb, $0) }
    }

    /// An ingest's picture as the cases compare it: RGB, white-balanced.
    public static func ingestTriples(_ picture: LinearPicture, wb: [Float]) -> [Float] {
        precondition(picture.width == 128 && picture.height == 96, "the ingest's picture is \(picture.width) × \(picture.height)")
        var out = [Float](repeating: 0, count: picture.width * picture.height * 3)
        for i in 0..<(picture.width * picture.height) { for c in 0..<3 { out[i * 3 + c] = picture.data[i * 4 + c] * wb[c] } }
        return out
    }

    public static let all: [EvidenceCase] = [
        ingestBayer, ingestShifted,
        rec2020ToDisplayP3, present, presentRec2020, decodeSRGB, develop, developHDR, developFile, developMixerAfter, developRegion, developRegionWide,
        skyEdge, skyEdgeWide, developFilm, developMono, developMonoDeveloped, developStock, developStockMask, developAdjacency,
        developAdjacencyWide, developHalation, developHalationWide, developFilmGrain,
        developProfile, developProfileValues, developProfileNegative, developProfilePresence,
        developSlide, developSlideTungsten, developSlideWhiteBalance, developChannelSites, developChannelPicture,
        detailDenoise, detailSharpen, detailBoth, lensRemap, lensDefringe, retouch, masks, masksEdge, masksModel, masksDepth, masksSkin, masksLens,
        masksTone, masksToneFile, depthWhole, depthTile, depthFocus, focusEnergy, focusPooled,
    ]

    public static func named(_ name: String) -> EvidenceCase? { all.first { $0.name == name } }
}

/// The evidence directory's file for a case: Float32 RGB triples, little-endian, nothing else.
public enum EvidenceFile {
    public static func url(for evidenceCase: EvidenceCase, in directory: URL) -> URL {
        directory.appendingPathComponent("\(evidenceCase.name).f32")
    }

    public static func write(_ values: [Float], to url: URL) throws {
        var data = Data(capacity: values.count * 4)
        for v in values {
            withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        try data.write(to: url)
    }

    public static func read(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count % 4 == 0 else { throw EvidenceError.malformed(url.lastPathComponent) }
        // Each value's four bytes loaded as they lie, little-endian, whatever the machine's own order.
        return data.withUnsafeBytes { bytes in
            (0..<bytes.count / 4).map {
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4 * $0, as: UInt32.self)))
            }
        }
    }
}

public enum EvidenceError: Error, CustomStringConvertible {
    case malformed(String)
    case missing(String)

    public var description: String {
        switch self {
        case .malformed(let f): "\(f): not a whole number of Float32 values"
        case .missing(let f): "\(f): missing"
        }
    }
}

/// The comparison of one case's output with its reference.
public struct EvidenceResult: Sendable, CustomStringConvertible {
    public let name: String
    public let meanDeltaE: Double
    public let p99DeltaE: Double
    public let maxDeltaE: Double
    public let passed: Bool
    public let problem: String?

    public var description: String {
        if let problem { return "FAIL \(name): \(problem)" }
        let stats = String(format: "mean ΔE00 %.5f, p99 %.5f, max %.5f", meanDeltaE, p99DeltaE, maxDeltaE)
        return "\(passed ? "ok  " : "FAIL") \(name): \(stats)"
    }
}

public enum EvidenceCheck {
    /// Compares `output` (Float32 triples in the case's output space) with the case's reference.
    public static func compare(_ evidenceCase: EvidenceCase, output: [Float]) -> EvidenceResult {
        guard output.count == evidenceCase.count * 3 else {
            return EvidenceResult(
                name: evidenceCase.name, meanDeltaE: .nan, p99DeltaE: .nan, maxDeltaE: .nan, passed: false,
                problem: "\(output.count) values, expected \(evidenceCase.count * 3)")
        }
        let toXYZ = evidenceCase.outputSpace.toXYZ
        let expected = evidenceCase.expected()
        var deltas = [Double]()
        deltas.reserveCapacity(evidenceCase.count)
        for i in 0..<evidenceCase.count {
            let got = triple(output, i)
            guard got.x.isFinite, got.y.isFinite, got.z.isFinite else {
                return EvidenceResult(
                    name: evidenceCase.name, meanDeltaE: .nan, p99DeltaE: .nan, maxDeltaE: .nan, passed: false,
                    problem: "value \(i) is not finite")
            }
            deltas.append(DeltaE.ciede2000(Lab(xyz: toXYZ * expected[i]), Lab(xyz: toXYZ * got)))
        }
        deltas.sort()
        let mean = deltas.reduce(0, +) / Double(deltas.count)
        let p99 = deltas[min(deltas.count - 1, Int((Double(deltas.count) * 0.99).rounded(.up)) - 1)]
        let maximum = deltas.last ?? 0
        let passed = mean <= evidenceCase.maxMeanDeltaE && p99 <= evidenceCase.maxP99DeltaE
        return EvidenceResult(
            name: evidenceCase.name, meanDeltaE: mean, p99DeltaE: p99, maxDeltaE: maximum, passed: passed,
            problem: nil)
    }

    /// Checks every case in the catalog against the outputs in `directory`.
    public static func check(directory: URL) -> [EvidenceResult] {
        EvidenceCatalog.all.map { evidenceCase in
            let url = EvidenceFile.url(for: evidenceCase, in: directory)
            do {
                return compare(evidenceCase, output: try EvidenceFile.read(url))
            } catch {
                return EvidenceResult(
                    name: evidenceCase.name, meanDeltaE: .nan, p99DeltaE: .nan, maxDeltaE: .nan, passed: false,
                    problem: "\(error)")
            }
        }
    }
}
