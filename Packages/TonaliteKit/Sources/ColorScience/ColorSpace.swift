// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// RGB colour spaces defined by their primaries and white point, and their matrices to and from CIE XYZ.

import simd

/// A CIE 1931 xy chromaticity.
public struct Chromaticity: Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// The XYZ tristimulus of this chromaticity with luminance `Y`.
    public func xyz(luminance Y: Double = 1) -> SIMD3<Double> {
        SIMD3(x / y * Y, Y, (1 - x - y) / y * Y)
    }
}

/// CIE standard illuminants, as 2° observer chromaticities with four decimals, the values the colour-space
/// standards (Rec. 2020, sRGB, ICC) themselves use.
public enum WhitePoint {
    public static let d65 = Chromaticity(x: 0.3127, y: 0.3290)
    public static let d50 = Chromaticity(x: 0.3457, y: 0.3585)
}

/// A linear RGB colour space: three primaries and a white point. Transfer functions are kept apart, because the
/// whole develop chain works on linear values.
public struct RGBColorSpace: Sendable, Hashable {
    public var red: Chromaticity
    public var green: Chromaticity
    public var blue: Chromaticity
    public var white: Chromaticity

    public init(red: Chromaticity, green: Chromaticity, blue: Chromaticity, white: Chromaticity) {
        self.red = red
        self.green = green
        self.blue = blue
        self.white = white
    }

    /// ITU-R BT.2020: the working space of the develop chain.
    public static let rec2020 = RGBColorSpace(
        red: .init(x: 0.708, y: 0.292), green: .init(x: 0.170, y: 0.797), blue: .init(x: 0.131, y: 0.046),
        white: WhitePoint.d65)

    /// Display P3 (DCI-P3 primaries, D65): the iPhone screen's space.
    public static let displayP3 = RGBColorSpace(
        red: .init(x: 0.680, y: 0.320), green: .init(x: 0.265, y: 0.690), blue: .init(x: 0.150, y: 0.060),
        white: WhitePoint.d65)

    /// sRGB / ITU-R BT.709.
    public static let sRGB = RGBColorSpace(
        red: .init(x: 0.640, y: 0.330), green: .init(x: 0.300, y: 0.600), blue: .init(x: 0.150, y: 0.060),
        white: WhitePoint.d65)

    /// Linear RGB to XYZ, scaled so that RGB (1, 1, 1) is the white point at Y = 1 (SMPTE RP 177).
    public var toXYZ: simd_double3x3 {
        let primaries = simd_double3x3(columns: (red.xyz(), green.xyz(), blue.xyz()))
        let scale = primaries.inverse * white.xyz()
        return primaries * simd_double3x3(diagonal: scale)
    }

    /// XYZ to linear RGB.
    public var fromXYZ: simd_double3x3 { toXYZ.inverse }

    /// Linear RGB in this space to linear RGB in `other`. Both must share a white point; otherwise adapt
    /// first (`ChromaticAdaptation`).
    public func conversion(to other: RGBColorSpace) -> simd_double3x3 {
        precondition(white == other.white, "different white points: adapt first")
        return other.fromXYZ * toXYZ
    }
}
