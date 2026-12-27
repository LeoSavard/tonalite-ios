// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The working space to the displays', as the server writes them: `REC2020_TO_P3` and `REC2020_TO_SRGB` in
// tonality-editor's crates/color/src/mat.rs, ten digits each, copied here digit for digit so both pipelines multiply by
// the same numbers (docs/PARITY.md, "Numerics"). A derivation from chromaticities (`RGBColorSpace.conversion`) lands
// within 5 × 10⁻¹¹ of them, and stays for the spaces the server has no constant for; `DisplayMatricesTests` holds the
// two together. The inverse is the server's `mat::inverse`, operation for operation, so a lane rounds as its does.

public enum DisplayMatrices {
    /// Linear Rec. 2020 → linear Display P3 (`mat::REC2020_TO_P3`).
    public static let rec2020ToP3 = Matrix3(
        rows: SIMD3(1.3435782526, -0.2821796705, -0.0613985821),
        SIMD3(-0.0652974528, 1.0757879158, -0.0104904631),
        SIMD3(0.0028217873, -0.0195984945, 1.0167767073))

    /// Linear Rec. 2020 → linear sRGB (`mat::REC2020_TO_SRGB`).
    public static let rec2020ToSRGB = Matrix3(
        rows: SIMD3(1.6604910021, -0.5876411388, -0.0728498633),
        SIMD3(-0.1245504745, 1.1328998971, -0.0083494226),
        SIMD3(-0.0181507634, -0.100578898, 1.1187296614))

    /// Back from Display P3, as the server would take it: `mat::inverse` of its constant.
    public static let p3ToRec2020 = inverse(rec2020ToP3)

    /// Back from sRGB: `mat::inverse` of the server's constant.
    public static let sRGBToRec2020 = inverse(rec2020ToSRGB)

    /// Linear Rec. 2020 to `space`: the server's constant where it has one (Display P3, sRGB; the identity for
    /// Rec. 2020 itself), else derived from the chromaticities.
    public static func fromRec2020(to space: RGBColorSpace) -> Matrix3 {
        switch space {
        case .displayP3: rec2020ToP3
        case .sRGB: rec2020ToSRGB
        case .rec2020: .identity
        default: RGBColorSpace.rec2020.conversion(to: space)
        }
    }

    /// `mat::inverse` (crates/color/src/mat.rs), written as the server writes it: the cofactors, then each over the
    /// determinant, in its order, so every lane rounds as the server's does. `Matrix3.inverse` (the adjugate by cross
    /// products) is the same matrix to 10⁻¹⁵; this is the one for a number that must match the server's bits.
    public static func inverse(_ m: Matrix3) -> Matrix3 {
        let (a, b, c) = (m[0, 0], m[0, 1], m[0, 2])
        let (d, e, f) = (m[1, 0], m[1, 1], m[1, 2])
        let (g, h, i) = (m[2, 0], m[2, 1], m[2, 2])
        let (ca, cb, cc) = (e * i - f * h, -(d * i - f * g), d * h - e * g)
        let det = a * ca + b * cb + c * cc
        return Matrix3(
            rows: SIMD3(ca / det, -(b * i - c * h) / det, (b * f - c * e) / det),
            SIMD3(cb / det, (a * i - c * g) / det, -(a * f - c * d) / det),
            SIMD3(cc / det, -(a * h - b * g) / det, (a * e - b * d) / det))
    }
}
