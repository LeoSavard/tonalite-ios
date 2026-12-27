// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Transfer functions: encoded values to linear light and back.

import Foundation

/// The sRGB transfer function (IEC 61966-2-1), as written: a linear segment near black, then a 2.4 power.
///
/// The server spells it two ways, and so does this. `encode` and `decode` take any value, mirrored for a negative
/// one: the server's `crates/color/src/dcp.rs` `srgb_encode` (a profile's table built in double precision, nothing
/// clamped). `encodeClamped` and `decodeClamped` hold the value to 0…1 first: the server's `srgb_encode1` and
/// `srgb_decode1` in `shaders/common/transfer.wgsl`, and `crates/color/src/lut.rs`'s `srgb_encode`/`srgb_decode`,
/// which every shader and export of a finished picture reads through. A caller mirrors one of the two: the clamped
/// pair where its server twin is the WGSL's, the plain pair where it is `dcp.rs`.
public enum SRGB {
    // The curve's constants (IEC 61966-2-1), named once: the server's `tone::srgb` (crates/color/src/tone.rs), held
    // to it by PipelineContractTests (`tone.srgb`); `Develop/Tone.swift`'s encode and decode read these too.
    /// Linear light up to here is the straight segment.
    public static let linearLimit = 0.0031308
    /// An encoded value up to here is the straight segment.
    public static let encodedLimit = 0.04045
    /// The straight segment's slope.
    public static let slope = 12.92
    /// The power segment: `scale × v^(1/gamma) − offset`.
    public static let scale = 1.055
    public static let offset = 0.055
    public static let gamma = 2.4

    /// Encoded value to linear light.
    public static func decode(_ v: Double) -> Double {
        let a = abs(v)
        let linear = a <= encodedLimit ? a / slope : pow((a + offset) / scale, gamma)
        return v < 0 ? -linear : linear
    }

    /// Linear light to encoded value.
    public static func encode(_ v: Double) -> Double {
        let a = abs(v)
        let encoded = a <= linearLimit ? a * slope : scale * pow(a, 1 / gamma) - offset
        return v < 0 ? -encoded : encoded
    }

    public static func decode(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(decode(v.x), decode(v.y), decode(v.z)) }

    /// `srgb_decode1` (shaders/common/transfer.wgsl): the value held to 0…1, then decoded.
    public static func decodeClamped(_ x: Double) -> Double {
        let v = min(max(x, 0.0), 1.0)
        if v <= encodedLimit { return v / slope }
        return pow((v + offset) / scale, gamma)
    }

    /// `srgb_encode1` (shaders/common/transfer.wgsl): the value held to 0…1, then encoded.
    public static func encodeClamped(_ x: Double) -> Double {
        let v = min(max(x, 0.0), 1.0)
        if v <= linearLimit { return slope * v }
        return scale * pow(v, 1.0 / gamma) - offset
    }

    /// `srgb_encode` (shaders/common/transfer.wgsl): each channel through `encodeClamped`.
    public static func encodeClamped(_ c: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(encodeClamped(c.x), encodeClamped(c.y), encodeClamped(c.z))
    }

    /// An encoded value in [0, 1] as it is stored in 8 bits, back as a value in [0, 1].
    public static func quantize8(_ v: Double) -> Double { (min(max(v, 0), 1) * 255).rounded() / 255 }

    public static func quantize8(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(quantize8(v.x), quantize8(v.y), quantize8(v.z))
    }
}

/// Hybrid log-gamma (ITU-R BT.2100), what the phone's camera develops its frames to.
public enum HLG {
    /// The scale of a capture: diffuse white (1 after the camera's gain) at E = 0.2647, a 75 % signal (ITU-R BT.2408);
    /// the server's `CAPTURE_SCALE` (crates/color/src/params.rs), held to it by PipelineContractTests
    /// (`camera.captureScale`). `RawIngest/RawDeveloper.swift` scales its output matrix by it.
    public static let captureScale: Float = 0.2647
}
