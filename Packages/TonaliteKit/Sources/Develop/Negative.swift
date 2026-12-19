// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film negative photographed or scanned, inverted by its density (tonality-editor, crates/color/src/params.rs's
// `Negative`, shaders/develop/negative.wgsl, web/src/lib/modules/film/negative.ts; its DESIGN.md §7, "Negatives").
// A negative's transmittance T at a point is 10^−D, and above its base the density is γ·log₁₀ of the exposure it had
// (the straight line of its characteristic curve), so the scene's light, per channel, is (T_base / T)^(1/γ). Dividing
// by the base removes the orange mask and the light it was lit by; γ undoes the film's contrast. The base's own level
// is taken off, so unexposed film is black, and grey is scaled into place (`scale`).
//
// Unlike the server, which inverts the camera's own RGB, the phone inverts the decoder's linear Rec. 2020 (balanced
// to the as-shot white): the base is divided out per channel of that space, which is close to the camera's but not
// the same, so a mask's tint can be left slightly different; the white balance set afterwards takes it out.

import Foundation

public struct Negative: Codable, Sendable, Hashable {
    /// The film base's colour, as the photo holds it: an unexposed part of the film (its rebate, between frames).
    public var base: [Double]
    /// The film's contrast, the slope of its characteristic curve: about 0.6 for colour negative.
    public var gamma: Double

    /// What multiplies the inverted exposure above the base's (`(T_base / T)^(1/γ) − 1`) to put a typical negative's
    /// grey near 0.18: grey sits about two decades of exposure above the film's threshold (`NEGATIVE_SCALE`).
    public static let scale = 0.0018

    public init(base: [Double] = [1, 1, 1], gamma: Double = 0.6) {
        (self.base, self.gamma) = (base, gamma)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let b = try c.decodeIfPresent([Double].self, forKey: .base) ?? [1, 1, 1]
        base = b.count == 3 ? b : [1, 1, 1]
        gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? 0.6
    }

    /// The base (at least 1e-6 each) and 1/γ, γ held to 0.2…3: the develop's uniform.
    public var uniform: SIMD4<Double> {
        SIMD4(max(base[0], 1e-6), max(base[1], 1e-6), max(base[2], 1e-6), 1 / min(max(gamma, 0.2), 3))
    }

    /// A colour of the negative inverted, as the develop inverts it (`Negative::invert`).
    public func invert(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let u = uniform
        func one(_ v: Double, _ b: Double) -> Double { max(pow(b / max(v, b * 1e-6), u.w) - 1, 0) * Self.scale }
        return SIMD3(one(c.x, u.x), one(c.y, u.y), one(c.z, u.z))
    }

    /// Where a negative starts, from the photo's pixels (`startNegative`): the clearest film in the frame as its base
    /// (each channel's 99.5th percentile, the rebate if it shows), γ 0.6, and the mean of the picture inverted, which
    /// the white balance is then set to make grey.
    public static func start(_ pixels: [SIMD3<Double>]) -> (negative: Negative, mean: SIMD3<Double>) {
        func pick(_ k: Int) -> Double {
            let v = pixels.map { $0[k] }.sorted()
            return v.isEmpty ? 1 : v[min(Int(Double(v.count) * 0.995), v.count - 1)]
        }
        let negative = Negative(base: [pick(0), pick(1), pick(2)], gamma: 0.6)
        var mean = SIMD3<Double>(repeating: 0)
        for p in pixels { mean += negative.invert(p) / Double(pixels.count) }
        return (negative, mean)
    }
}
