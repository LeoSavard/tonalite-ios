// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// CIE data at 380–730 nm in 10 nm steps, as colour-science 0.4.7 (BSD-3-Clause, the Colour Developers:
// https://github.com/colour-science/colour) distributes it: the CIE 1931 2° standard observer's colour-matching
// functions, the D65 illuminant and the CIE daylight basis functions S0, S1, S2 (CIE standard data). Taken from
// Tonalité's own copy (tonality-editor, crates/color/src/spectral_data.rs), converted value for value. Used by
// Spectral.swift.

/// The CIE tables black and white sees colours through.
enum SpectralData {
    /// x̄, ȳ, z̄ per wavelength.
    static let cmf: [SIMD3<Double>] = [
        SIMD3(0.001368, 3.9e-05, 0.00645),
        SIMD3(0.004243, 0.00012, 0.02005),
        SIMD3(0.01431, 0.000396, 0.06785),
        SIMD3(0.04351, 0.00121, 0.2074),
        SIMD3(0.13438, 0.004, 0.6456),
        SIMD3(0.2839, 0.0116, 1.3856),
        SIMD3(0.34828, 0.023, 1.74706),
        SIMD3(0.3362, 0.038, 1.77211),
        SIMD3(0.2908, 0.06, 1.6692),
        SIMD3(0.19536, 0.09098, 1.28764),
        SIMD3(0.09564, 0.13902, 0.81295),
        SIMD3(0.03201, 0.20802, 0.46518),
        SIMD3(0.0049, 0.323, 0.272),
        SIMD3(0.0093, 0.503, 0.1582),
        SIMD3(0.06327, 0.71, 0.07825),
        SIMD3(0.1655, 0.862, 0.04216),
        SIMD3(0.2904, 0.954, 0.0203),
        SIMD3(0.43345, 0.99495, 0.00875),
        SIMD3(0.5945, 0.995, 0.0039),
        SIMD3(0.7621, 0.952, 0.0021),
        SIMD3(0.9163, 0.87, 0.00165),
        SIMD3(1.0263, 0.757, 0.0011),
        SIMD3(1.0622, 0.631, 0.0008),
        SIMD3(1.0026, 0.503, 0.00034),
        SIMD3(0.85445, 0.381, 0.00019),
        SIMD3(0.6424, 0.265, 5e-05),
        SIMD3(0.4479, 0.175, 2e-05),
        SIMD3(0.2835, 0.107, -0.0),
        SIMD3(0.1649, 0.061, 0.0),
        SIMD3(0.0874, 0.032, 0.0),
        SIMD3(0.04677, 0.017, 0.0),
        SIMD3(0.0227, 0.00821, 0.0),
        SIMD3(0.011359, 0.004102, 0.0),
        SIMD3(0.00579, 0.002091, 0.0),
        SIMD3(0.002899, 0.001047, 0.0),
        SIMD3(0.00144, 0.00052, 0.0),
    ]
    /// Relative spectral power, 100 at 560 nm.
    static let d65: [Double] = [
        49.9755, 54.6482, 82.7549, 91.486, 93.4318, 86.6823, 104.865, 117.008, 117.812, 114.861,
        115.923, 108.811, 109.354, 107.802, 104.79, 107.689, 104.405, 104.046, 100.0, 96.3342,
        95.788, 88.6856, 90.0062, 89.5991, 87.6987, 83.2886, 83.6992, 80.0268, 80.2146, 82.2778,
        78.2842, 69.7213, 71.6091, 74.349, 61.604, 69.8856,
    ]
    /// CIE daylight's basis functions (CIE 15): a daylight of any temperature is S0 + M1·S1 + M2·S2.
    static let daylightS0: [Double] = [
        63.4, 65.8, 94.8, 104.8, 105.9, 96.8, 113.9, 125.6, 125.5, 121.3,
        121.3, 113.5, 113.1, 110.8, 106.5, 108.8, 105.3, 104.4, 100.0, 96.0,
        95.1, 89.1, 90.5, 90.3, 88.4, 84.0, 85.1, 81.9, 82.6, 84.9,
        81.3, 71.9, 74.3, 76.4, 63.3, 71.7,
    ]
    static let daylightS1: [Double] = [
        38.5, 35.0, 43.4, 46.3, 43.9, 37.1, 36.7, 35.9, 32.6, 27.9,
        24.3, 20.1, 16.2, 13.2, 8.6, 6.1, 4.2, 1.9, 0.0, -1.6,
        -3.5, -3.5, -5.8, -7.2, -8.6, -9.5, -10.9, -10.7, -12.0, -14.0,
        -13.6, -12.0, -13.3, -12.9, -10.6, -11.6,
    ]
    static let daylightS2: [Double] = [
        3.0, 1.2, -1.1, -0.5, -0.7, -1.2, -2.6, -2.9, -2.8, -2.6,
        -2.6, -1.8, -1.5, -1.3, -1.2, -1.0, -0.5, -0.3, 0.0, 0.2,
        0.5, 2.1, 3.2, 4.1, 4.7, 5.1, 6.7, 7.3, 8.6, 9.8,
        10.2, 8.3, 9.6, 8.5, 7.0, 7.6,
    ]
}
