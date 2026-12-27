// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Testing
@testable import ColorScience

private func close(_ a: Matrix3, _ rows: [SIMD3<Double>], within tolerance: Double) -> Bool {
    a.maxDifference(to: Matrix3(rows: rows[0], rows[1], rows[2])) <= tolerance
}

@Suite("Colour spaces")
struct ColorSpaceTests {
    @Test("Rec. 2020 to XYZ matches the matrix derived in ITU-R BT.2087")
    func rec2020() {
        #expect(close(RGBColorSpace.rec2020.toXYZ, [
            SIMD3(0.636958, 0.144617, 0.168881),
            SIMD3(0.262700, 0.677998, 0.059302),
            SIMD3(0.000000, 0.028073, 1.060985),
        ], within: 1e-6))
    }

    /// The server types XYZ → Rec. 2020 as ten-digit constants (tonality-editor, crates/color/src/mat.rs,
    /// `XYZ_TO_REC2020`); the phone derives it from the primaries (`fromXYZ`). The two are one matrix: the derived one
    /// is within half a unit of the last digit of every constant, so anything typed from the server's digits and
    /// anything derived here agree, and `RawDeveloper` reads the derived one (its HLG output's matrix).
    @Test("XYZ to Rec. 2020, derived, is the server's XYZ_TO_REC2020 to its ten digits")
    func xyzToRec2020IsTheServers() {
        #expect(close(RGBColorSpace.rec2020.fromXYZ, [
            SIMD3(1.716651188, -0.3556707838, -0.2533662814),
            SIMD3(-0.6666843518, 1.6164812366, 0.0157685458),
            SIMD3(0.0176398574, -0.0427706133, 0.9421031212),
        ], within: 1e-9))
    }

    @Test("sRGB to XYZ matches IEC 61966-2-1's matrix")
    func sRGB() {
        #expect(close(RGBColorSpace.sRGB.toXYZ, [
            SIMD3(0.4124, 0.3576, 0.1805),
            SIMD3(0.2126, 0.7152, 0.0722),
            SIMD3(0.0193, 0.1192, 0.9505),
        ], within: 1e-4))
    }

    @Test("RGB white maps to the white point, and back", arguments: [
        RGBColorSpace.rec2020, .displayP3, .sRGB,
    ])
    func whiteRoundTrip(space: RGBColorSpace) {
        let white = space.toXYZ * SIMD3(1, 1, 1)
        #expect(white.distance(to: space.white.xyz()) < 1e-12)
        #expect((space.fromXYZ * white).distance(to: SIMD3(1, 1, 1)) < 1e-12)
    }

    @Test("Conversions between spaces compose and invert")
    func conversions() {
        let p3ToRec2020 = RGBColorSpace.displayP3.conversion(to: .rec2020)
        let back = RGBColorSpace.rec2020.conversion(to: .displayP3)
        let identity = back * p3ToRec2020
        #expect(close(identity, [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)], within: 1e-12))
        // Rec. 2020 holds P3: a P3 primary lands inside [0, 1] in Rec. 2020.
        let green = p3ToRec2020 * SIMD3(0, 1, 0)
        #expect(green.min() >= 0 && green.max() <= 1)
    }
}

@Suite("Chromatic adaptation")
struct AdaptationTests {
    @Test("Bradford takes the source white to the destination white exactly")
    func whites() {
        let m = ChromaticAdaptation.matrix(from: WhitePoint.d65, to: WhitePoint.d50)
        #expect((m * WhitePoint.d65.xyz()).distance(to: WhitePoint.d50.xyz()) < 1e-12)
    }

    @Test("Bradford D65 to D50 agrees with the commonly published matrix")
    func published() {
        // Published with slightly different white XYZ values, hence the looser tolerance.
        #expect(close(ChromaticAdaptation.matrix(from: WhitePoint.d65, to: WhitePoint.d50), [
            SIMD3(1.0478, 0.0229, -0.0501),
            SIMD3(0.0295, 0.9905, -0.0170),
            SIMD3(-0.0092, 0.0150, 0.7521),
        ], within: 5e-4))
    }

    @Test("Adapting there and back is the identity")
    func inverse() {
        let there = ChromaticAdaptation.matrix(from: WhitePoint.d65, to: WhitePoint.d50)
        let back = ChromaticAdaptation.matrix(from: WhitePoint.d50, to: WhitePoint.d65)
        #expect(close(back * there, [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)], within: 1e-12))
    }
}

@Suite("CIELAB")
struct LabTests {
    @Test("The white point is L* 100 with no colour")
    func white() {
        let lab = Lab(xyz: WhitePoint.d65.xyz())
        #expect(abs(lab.l - 100) < 1e-12 && abs(lab.a) < 1e-12 && abs(lab.b) < 1e-12)
    }

    @Test("XYZ round-trips through L*a*b*, including the dark linear segment", arguments: [
        SIMD3(0.2, 0.3, 0.4), SIMD3(0.9, 0.8, 0.1), SIMD3(0.001, 0.002, 0.0015), SIMD3(0.0, 0.0, 0.0),
    ])
    func roundTrip(xyz: SIMD3<Double>) {
        #expect(Lab(xyz: xyz).xyz().distance(to: xyz) < 1e-12)
    }

    @Test("Mid grey (Y = 0.18) is L* ≈ 49.5")
    func midGrey() {
        #expect(abs(Lab(xyz: WhitePoint.d65.xyz(luminance: 0.18)).l - 49.496) < 1e-3)
    }
}

@Suite("CIEDE2000")
struct DeltaETests {
    /// Pairs from Sharma, Wu and Dalal (2005), Table 1, with their published ΔE00 (four decimals).
    static let sharma: [(Lab, Lab, Double)] = [
        (Lab(l: 50, a: 2.6772, b: -79.7751), Lab(l: 50, a: 0, b: -82.7485), 2.0425),
        (Lab(l: 50, a: 3.1571, b: -77.2803), Lab(l: 50, a: 0, b: -82.7485), 2.8615),
        (Lab(l: 50, a: 2.8361, b: -74.0200), Lab(l: 50, a: 0, b: -82.7485), 3.4412),
        (Lab(l: 50, a: -1.3802, b: -84.2814), Lab(l: 50, a: 0, b: -82.7485), 1.0000),
        (Lab(l: 50, a: 0, b: 0), Lab(l: 50, a: -1, b: 2), 2.3669),
        (Lab(l: 50, a: -1, b: 2), Lab(l: 50, a: 0, b: 0), 2.3669),
        (Lab(l: 50, a: 2.5, b: 0), Lab(l: 73, a: 25, b: -18), 27.1492),
        (Lab(l: 60.2574, a: -34.0099, b: 36.2677), Lab(l: 60.4626, a: -34.1751, b: 39.4387), 1.2644),
        (Lab(l: 2.0776, a: 0.0795, b: -1.1350), Lab(l: 0.9033, a: -0.0636, b: -0.5514), 0.9082),
    ]

    @Test("Matches the published test data")
    func published() {
        for (a, b, expected) in Self.sharma {
            let d = DeltaE.ciede2000(a, b)
            #expect(abs(d - expected) < 1e-4, "\(a) vs \(b): \(d), expected \(expected)")
        }
    }

    @Test("Is zero for identical colours and symmetric")
    func properties() {
        for (a, b, _) in Self.sharma {
            #expect(DeltaE.ciede2000(a, a) == 0)
            #expect(abs(DeltaE.ciede2000(a, b) - DeltaE.ciede2000(b, a)) < 1e-12)
        }
    }
}

@Suite("Transfer functions")
struct TransferFunctionTests {
    @Test("sRGB decodes and encodes back, across the linear segment and the power curve", arguments: [
        0.0, 0.002, 0.04045, 0.05, 0.18, 0.5, 1.0, 1.5, -0.2,
    ])
    func roundTrip(v: Double) {
        // The standard's two breakpoints (0.04045 encoded, 0.0031308 linear) don't quite meet: a value right at the
        // breakpoint comes back 3e-8 off. Everywhere else the round trip is exact to rounding.
        let tolerance = abs(v - 0.04045) < 1e-9 ? 1e-7 : 1e-12
        #expect(abs(SRGB.encode(SRGB.decode(v)) - v) < tolerance)
    }

    @Test("sRGB's published points: 0.5 encoded is 0.2140 linear; 1 is 1")
    func published() {
        #expect(abs(SRGB.decode(0.5) - 0.214041) < 1e-6)
        #expect(SRGB.decode(1) == 1)
    }

    @Test("the clamped pair is the plain pair on 0…1 and holds the ends outside it, as the server's WGSL does", arguments: [
        0.0, 0.0031308, 0.002, 0.04045, 0.05, 0.18, 0.5, 1.0,
    ])
    func clampedInRange(v: Double) {
        #expect(SRGB.encodeClamped(v) == SRGB.encode(v))
        #expect(SRGB.decodeClamped(v) == SRGB.decode(v))
    }

    @Test("the clamped pair outside 0…1")
    func clampedOutside() {
        // White encodes as 1.055 × 1 − 0.055, the server's formula, which in double precision is 1 − 2⁻⁵³.
        #expect(abs(SRGB.encodeClamped(1.5) - 1) < 1e-15 && SRGB.decodeClamped(1.5) == 1)
        #expect(SRGB.encodeClamped(-0.2) == 0 && SRGB.decodeClamped(-0.2) == 0)
        #expect(abs(SRGB.encodeClamped(.infinity) - 1) < 1e-15 && SRGB.encodeClamped(-.infinity) == 0)
        // The plain pair, as dcp.rs: mirrored, unbounded.
        #expect(SRGB.encode(-0.2) == -SRGB.encode(0.2) && SRGB.encode(1.5) > 1)
        let three = SRGB.encodeClamped(SIMD3(-1, 0.5, 2))
        #expect(three.x == 0 && three.y == SRGB.encode(0.5) && abs(three.z - 1) < 1e-15)
    }

    @Test("8-bit quantisation rounds to the nearest of 256 levels and clamps")
    func quantize() {
        #expect(SRGB.quantize8(0.5) == 128.0 / 255)
        #expect(SRGB.quantize8(1.2) == 1)
        #expect(SRGB.quantize8(-0.1) == 0)
    }
}
