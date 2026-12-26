// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A camera's colour as Tonalité's server describes it (tonality-editor, crates/color/src/camera.rs: `CameraColor`,
// `resolve`, `as_shot_xy`): what a server proxy needs to become the phone's linear Rec. 2020 with the shot's white
// applied. The server's proxy is camera-native linear RGB — the as-shot white balance divided back out after
// demosaic — so the phone resolves the white itself, as the web's packer does for every frame it renders.

import Foundation

/// A camera's colour, as the server's `meta` describes it: the as-shot multipliers and one or two calibrations
/// (XYZ → camera RGB matrices, each at an illuminant's temperature). A developed file (JPEG, HEIC) comes as a
/// camera whose "sensor" is its colour space: multipliers 1, one calibration with that space's XYZ → RGB.
public struct CameraColor: Codable, Sendable, Equatable {
    public struct Calibration: Codable, Sendable, Equatable {
        public var temperatureK: Double
        /// XYZ → camera RGB, rows.
        public var xyzToCamera: [[Double]]

        public init(temperatureK: Double, xyzToCamera: [[Double]]) {
            self.temperatureK = temperatureK
            self.xyzToCamera = xyzToCamera
        }

        var matrix: Matrix3 {
            guard xyzToCamera.count == 3, xyzToCamera.allSatisfy({ $0.count == 3 }) else { return .identity }
            return Matrix3(
                rows: SIMD3(xyzToCamera[0][0], xyzToCamera[0][1], xyzToCamera[0][2]),
                SIMD3(xyzToCamera[1][0], xyzToCamera[1][1], xyzToCamera[1][2]),
                SIMD3(xyzToCamera[2][0], xyzToCamera[2][1], xyzToCamera[2][2]))
        }
    }

    /// As-shot white balance multipliers, camera RGB.
    public var asShotMul: [Double]
    public var calibrations: [Calibration]
    /// `BaselineExposure` (DNG 50730), in stops, where the file states it; the server's stand-in otherwise.
    public var baselineExposure: Double?

    public init(asShotMul: [Double], calibrations: [Calibration], baselineExposure: Double? = nil) {
        self.asShotMul = asShotMul
        self.calibrations = calibrations
        self.baselineExposure = baselineExposure
    }

    enum CodingKeys: String, CodingKey { case asShotMul, calibrations, baselineExposure }

    /// Tonalité's baseline exposure for a RAW that states none (`BASELINE_EV`), the server's and the phone's one number.
    public static let standInBaselineEV = 1.15

    /// A developed file in `space`: no white balance to resolve, its own matrix to XYZ.
    public static func developed(_ space: RGBColorSpace) -> CameraColor {
        let m = space.fromXYZ
        return CameraColor(
            asShotMul: [1, 1, 1],
            calibrations: [Calibration(temperatureK: 6504, xyzToCamera: [
                [m[0, 0], m[0, 1], m[0, 2]], [m[1, 0], m[1, 1], m[1, 2]], [m[2, 0], m[2, 1], m[2, 2]],
            ])])
    }

    /// XYZ → camera RGB at `temperatureK`: the one calibration, or two interpolated by inverse temperature
    /// (DNG's rule), clamped to the pair. A file without any opens as sRGB primaries, as the server does.
    public func xyzToCamera(at temperatureK: Double) -> Matrix3 {
        switch calibrations.count {
        case 0: return RGBColorSpace.sRGB.fromXYZ
        case 1: return calibrations[0].matrix
        default:
            let (a, b) = (calibrations[0], calibrations[1])
            let (lo, hi) = a.temperatureK <= b.temperatureK ? (a, b) : (b, a)
            let inv = { (t: Double) in 1 / t }
            let w = min(max((inv(temperatureK) - inv(hi.temperatureK)) / (inv(lo.temperatureK) - inv(hi.temperatureK)), 0), 1)
            // `w` is 1 at the low calibration's temperature, 0 at the high one's (the server's `mat::lerp`).
            return lerp(lo.matrix, hi.matrix, w)
        }
    }

    /// `a` weighted `w`, `b` the rest.
    private func lerp(_ a: Matrix3, _ b: Matrix3, _ w: Double) -> Matrix3 {
        Matrix3(
            rows: a.rows.0 * w + b.rows.0 * (1 - w),
            a.rows.1 * w + b.rows.1 * (1 - w),
            a.rows.2 * w + b.rows.2 * (1 - w))
    }

    /// The white point under which `neutral`, a camera RGB, is grey. Iterates because the colour matrix depends
    /// on the temperature it finds (the server's `neutral_xy`). The guard inside is the phone's own: the server's
    /// `xyz_to_xy` divides by X + Y + Z with no check, so on a degenerate neutral (a zero, a NaN, an infinity) it
    /// returns NaN where this returns D65; a camera that gives one is broken, and the two agree on every other
    /// (docs/PARITY.md, "Ingest").
    public func neutral(_ neutral: SIMD3<Double>) -> Chromaticity {
        var xy = WhitePoint.d65
        for _ in 0..<30 {
            let t = WhiteBalance(xy).temperature
            let xyz = xyzToCamera(at: t).inverse * neutral
            let sum = xyz.x + xyz.y + xyz.z
            guard sum > 0, xyz.x.isFinite, xyz.y.isFinite, xyz.z.isFinite else { return WhitePoint.d65 }
            xy = Chromaticity(x: xyz.x / sum, y: xyz.y / sum)
        }
        return xy
    }

    /// The white point implied by the as-shot multipliers. The guard is the phone's own, as `neutral`'s: the
    /// server's `as_shot_xy` divides by the multipliers unchecked (a zero multiplier gives NaN there, D65 here).
    public var asShot: Chromaticity {
        guard asShotMul.count == 3, asShotMul.allSatisfy({ $0 > 0 && $0.isFinite }) else { return WhitePoint.d65 }
        let m = asShotMul
        return neutral(SIMD3(m[1] / m[0], 1, m[1] / m[2]))
    }

    /// The white balance resolved at `white` (the server's `resolve`): the multipliers that make a `white`
    /// camera RGB grey, and the matrix from that white-balanced camera RGB to linear Rec. 2020 under D65,
    /// normalised so the white maps to (1, 1, 1).
    public struct Resolved: Sendable, Equatable {
        public var temperature: Double
        public var tint: Double
        /// Camera RGB multipliers, green 1.
        public var mul: SIMD3<Double>
        /// White-balanced camera RGB → linear Rec. 2020 (D65).
        public var camToRec2020: Matrix3
    }

    public func resolved(white: Chromaticity) -> Resolved {
        let wb = WhiteBalance(white)
        let cm = xyzToCamera(at: wb.temperature)
        let neutral = cm * white.xyz()
        let mul = SIMD3(neutral.y / neutral.x, 1, neutral.y / neutral.z)
        let camWBToXYZ = cm.inverse * Matrix3(diagonal: SIMD3(1 / mul.x, 1, 1 / mul.z))
        var m = RGBColorSpace.rec2020.fromXYZ * ChromaticAdaptation.matrix(from: white, to: WhitePoint.d65) * camWBToXYZ
        let w = m * SIMD3(1, 1, 1)
        m = Matrix3(rows: m.rows.0 / w.x, m.rows.1 / w.y, m.rows.2 / w.z)
        return Resolved(temperature: wb.temperature, tint: wb.tint, mul: mul, camToRec2020: m)
    }

    /// The one matrix that takes the server's proxy (camera-native linear RGB) to the phone's working image: the
    /// as-shot white applied, camera to Rec. 2020, and, for a RAW, the baseline exposure the server would apply.
    public func proxyMatrix(developed: Bool) -> Matrix3 {
        let r = resolved(white: asShot)
        let gain = developed ? 1.0 : pow(2, baselineExposure ?? Self.standInBaselineEV)
        return Matrix3(diagonal: SIMD3(repeating: gain)) * r.camToRec2020 * Matrix3(diagonal: r.mul)
    }
}
