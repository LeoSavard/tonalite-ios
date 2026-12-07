// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Chromatic adaptation: XYZ seen under one white, as it would look under another.

import simd

public enum ChromaticAdaptation {
    /// The Bradford cone response matrix (Lam, 1985), as published in ICC.1 Annex E.
    public static let bradford = simd_double3x3(rows: [
        SIMD3(0.8951, 0.2664, -0.1614),
        SIMD3(-0.7502, 1.7135, 0.0367),
        SIMD3(0.0389, -0.0685, 1.0296),
    ])

    /// A von Kries transform in the given cone space, taking XYZ under `source` to XYZ under `destination`.
    public static func matrix(
        from source: Chromaticity, to destination: Chromaticity, coneSpace: simd_double3x3 = bradford
    ) -> simd_double3x3 {
        let s = coneSpace * source.xyz()
        let d = coneSpace * destination.xyz()
        return coneSpace.inverse * simd_double3x3(diagonal: d / s) * coneSpace
    }
}
