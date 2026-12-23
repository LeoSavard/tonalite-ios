// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sharpening and noise reduction's reference (Detail.swift): plain Swift, so these run on Linux too. After the
// engine's own tests (tonality-editor, crates/engine/src/detail.rs and crates/color/src/noise.rs).

@testable import Develop
import Foundation
import Testing

/// SplitMix64, so the pictures are the same on every platform.
private struct Draw {
    var state: UInt64
    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) * 0x1p-53
    }
    /// About normal, by twelve uniform draws.
    mutating func normal() -> Double { (0..<12).reduce(0.0) { s, _ in s + unit() } - 6 }
}

/// A ramp of light across `w` × `h` with noise of σ² = gain·level + read on every channel.
private func noisyRamp(_ w: Int, _ h: Int, gain: Double, read: Double, seed: UInt64 = 7) -> (rgb: [Float], lum: [Float]) {
    var draw = Draw(state: seed)
    var rgb = [Float](repeating: 0, count: w * h * 3), lum = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            let level = 0.01 + 0.85 * (Double(x) + 0.5) / Double(w)
            let sigma = (gain * level + read).squareRoot()
            var sum = 0.0
            for c in 0..<3 {
                let v = max(level + draw.normal() * sigma, 0)
                rgb[3 * (y * w + x) + c] = Float(v)
                sum += v
            }
            lum[y * w + x] = Float(sum / 3)
        }
    }
    return (rgb, lum)
}

private func variance(_ v: [Double]) -> Double {
    let m = v.reduce(0, +) / Double(v.count)
    return v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)
}

@Suite("Sharpening and noise")
struct DetailTests {
    @Test("Nothing asked for is nothing to do; the radius and iterations alone change nothing")
    func noop() throws {
        #expect(Detail().isNoop && Detail(sharpenRadius: 2, sharpenIterations: 3).isNoop)
        #expect(!Detail(sharpenAmount: 1).isNoop && Detail(denoiseChroma: 5).denoises && !Detail(denoiseChroma: 5).sharpens)
        var r = EditRecipe()
        let plain = try String(decoding: r.encoded(), as: UTF8.self)
        #expect(!plain.contains("detail"))
        r.detail = Detail(sharpenAmount: 30, sharpenRadius: 1.5)
        #expect(try EditRecipe.decoded(r.encoded()).detail == r.detail)
    }

    @Test("The generalized Anscombe transform has unit slope against the noise, and its unbiased inverse comes back within a percent or two")
    func anscombe() {
        let m = NoiseModel(gain: 0.002, read: 1e-5)
        for y in [0.05, 0.2, 0.5, 1.0] {
            let d = m.forward(y)
            // Unit variance after the transform: its slope is 1/σ, with the transform's own 3a²/8 in σ².
            let slope = (m.forward(y + 1e-6) - d) / 1e-6
            let sigma = (m.gain * y + m.read + 0.375 * m.gain * m.gain).squareRoot()
            #expect(abs(slope * sigma - 1) < 1e-3)
            // The unbiased inverse is not the algebraic one: it differs by about a quarter of a photon, which is
            // most at the darkest level here (25 photons' worth).
            #expect(abs(m.inverse(d) - y) / y < 0.02, "\(y) → \(m.inverse(d))")
            // It is the papers' transform less its value at no light, and their inverse of it.
            let a = m.gain, s2 = m.read / (a * a)
            let paper = { (v: Double) in 2 * (v / a + 0.375 + s2).squareRoot() }
            #expect(abs(d - (paper(y) - paper(0))) < 1e-9 * paper(y))
            let big = paper(y), r = 1.5.squareRoot()
            let x = 0.25 * big * big + 0.25 * r / big - 1.375 / (big * big) + 0.625 * r / (big * big * big) - 0.125 - s2
            #expect(abs(m.inverse(d) - a * x) < 1e-7 * y)
        }
        // No light gives the transform's zero, which comes back as next to nothing; well under it, nothing.
        #expect(m.forward(0) == 0 && m.inverse(0) < m.gain && m.inverse(-1) == 0)
    }

    @Test("Noise that does not grow with the light keeps its picture: a model with no gain is a Gaussian's transform")
    func noGain() {
        // What a picture developed already, or merged from many frames, measures as: the fit's gain is nothing. The
        // papers' form adds read / gain² to every level, 10¹⁹ here, which a 32-bit float cannot hold a picture
        // beside: Detail.metal's came back black.
        for gain in [0, 1e-20, 1e-9, 1e-7] {
            let m = NoiseModel(gain: gain, read: 8.65e-6)
            let sigma = m.read.squareRoot()
            for y in [0.0, 1e-4, 0.003, 0.05, 0.3, 1.0, 4.0] {
                let t = m.forward(y)
                #expect(abs(t - y / sigma) <= 0.02 * (y / sigma), "\(gain), \(y): \(t)")
                #expect(abs(m.inverse(t) - y) <= 1e-9 * y + 5e-8, "\(gain), \(y): \(m.inverse(t))")
                // Small enough for a float beside the picture's own values: the papers' form is 10⁹ and more.
                #expect(t < 2000)
            }
            // The opponent channels and back: the picture's own colours.
            let c = SIMD3<Double>(0.31, 0.27, 0.22)
            let stab = DetailFilter.Stabilization.model(m, 1)
            let back = DetailFilter.fromOpponent(DetailFilter.toOpponent(c, stab), stab)
            #expect(abs(back.x - c.x) < 1e-6 && abs(back.y - c.y) < 1e-6 && abs(back.z - c.z) < 1e-6, "\(back)")
        }
    }

    @Test("The noise model is measured back from a picture that has it")
    func estimate() throws {
        // The luminance is the mean of three channels with independent noise: a third of a channel's variance.
        let (_, lum) = noisyRamp(256, 192, gain: 0.004, read: 2e-5)
        let (model, bins) = try #require(NoiseEstimate.estimate(lum: lum, width: 256, height: 192))
        #expect(bins.count >= 5)
        #expect(abs(model.gain - 0.004 / 3) / (0.004 / 3) < 0.25, "gain \(model.gain)")
        #expect(model.read >= 0 && model.read < 1e-4, "read \(model.read)")
        // A flat picture has nothing to fit.
        #expect(NoiseEstimate.estimate(lum: [Float](repeating: 0.3, count: 64 * 64), width: 64, height: 64) == nil)
        #expect(NoiseEstimate.estimate(lum: [Float](repeating: 0.3, count: 8 * 8), width: 8, height: 8) == nil)
    }

    @Test("The measured noise after the fixed transform is about the picture's, and about 1 after its own")
    func stabilizedSigma() throws {
        let (rgb, _) = noisyRamp(192, 192, gain: 0.004, read: 1e-5)
        let noise = DetailNoise(rgb: rgb, width: 192, height: 192)
        let (model, sigma) = try #require(noise.model)
        #expect(model.gain > 0)
        #expect(abs(sigma - 1) < 0.35, "stabilized σ \(sigma)")
        #expect(noise.fixedSigma > 0.01 && noise.fixedSigma < 0.5, "fixed σ \(noise.fixedSigma)")
    }

    @Test("Noise reduction takes most of the noise off a flat patch and keeps its level; a flat picture is left alone")
    func denoise() {
        let (w, h) = (96, 96)
        var draw = Draw(state: 3)
        let level = 0.3, sigma = 0.03
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h * 3) { rgb[i] = Float(level + draw.normal() * sigma) }
        let stab = DetailFilter.Stabilization.fixed(DetailFilter.stabilizedSigma(rgb: rgb, width: w, height: h, under: .fixed(0)))
        let out = DetailFilter.denoise(rgb: rgb, width: w, height: h, luminance: 100, chroma: 100, under: stab)
        let inner = (16..<80).flatMap { y in (16..<80).map { x in out[y * w + x] } }
        let before = variance((16..<80).flatMap { y in (16..<80).map { x in Double(rgb[3 * (y * w + x) + 1]) } })
        let after = variance(inner.map { $0.y })
        #expect(after < before / 8, "variance \(before) → \(after)")
        let mean = inner.reduce(SIMD3<Double>(repeating: 0), +) / Double(inner.count)
        #expect(abs(mean.x - level) < 0.01 && abs(mean.y - level) < 0.01 && abs(mean.z - level) < 0.01)
        // Flat: nothing to shrink, nothing changes.
        let flat = [Float](repeating: 0.2, count: w * h * 3)
        let same = DetailFilter.denoise(rgb: flat, width: w, height: h, luminance: 80, chroma: 80, under: .fixed(0.01))
        #expect(same.allSatisfy { abs($0.x - 0.2) < 1e-6 && abs($0.y - 0.2) < 1e-6 && abs($0.z - 0.2) < 1e-6 })
    }

    @Test("Sharpening steepens a soft edge, keeps hue, leaves a flat picture alone, and does nothing at 0")
    func sharpen() {
        let (w, h) = (64, 32)
        var rgb = [SIMD3<Double>]()
        for _ in 0..<h {
            for x in 0..<w {
                // A soft step, 0.2 to 0.8, with a colour cast.
                let t = 0.5 + 0.5 * tanh((Double(x) - 31.5) / 3)
                let y = 0.2 + 0.6 * t
                rgb.append(SIMD3(y * 1.1, y, y * 0.9))
            }
        }
        let out = DetailFilter.sharpen(rgb, width: w, height: h, amount: 100, sigma: 1.5, iterations: 10)
        let row = 16 * w
        let slopeBefore = rgb[row + 32].y - rgb[row + 31].y
        let slopeAfter = out[row + 32].y - out[row + 31].y
        #expect(slopeAfter > slopeBefore * 1.15, "slope \(slopeBefore) → \(slopeAfter)")
        #expect(abs(out[row + 32].x / out[row + 32].y - 1.1) < 1e-9 && abs(out[row + 32].z / out[row + 32].y - 0.9) < 1e-9)
        let same = DetailFilter.sharpen(rgb, width: w, height: h, amount: 0, sigma: 1.5, iterations: 10)
        #expect(zip(same, rgb).allSatisfy { abs($0.y - $1.y) < 1e-12 })
        let flat = [SIMD3<Double>](repeating: SIMD3(0.4, 0.4, 0.4), count: w * h)
        #expect(DetailFilter.sharpen(flat, width: w, height: h, amount: 100, sigma: 1, iterations: 5)
            .allSatisfy { abs($0.y - 0.4) < 1e-9 })
    }

    @Test("A mask layer's detail is added to the global amounts where its mask is, and clamped")
    func strengths() {
        var a = MaskLayer.new(.brush), b = MaskLayer.new(.brush), c = MaskLayer(mask: "subject")
        (a.noise, a.sharpness, a.amount) = (50, -40, 50)
        (b.sharpness, b.invert) = (80, true)
        c.noise = 30
        let d = Detail(sharpenAmount: 30, denoiseLuminance: 20)
        // A layer with neither, and one on a model's mask the photo doesn't have, add nothing.
        #expect(DetailStrength.layers([a, MaskLayer.new(.linear), c]) == [
            DetailLayer(noise: 0.5, sharpness: -0.4, amount: 0.5, invert: false), nil, nil])
        #expect(DetailStrength.layers([c], models: ["subject"]) == [DetailLayer(noise: 0.3, sharpness: 0, amount: 1, invert: false)])
        let layers = DetailStrength.layers([a, b])
        func near(_ s: SIMD2<Double>, _ x: Double, _ y: Double) -> Bool { abs(s.x - x) < 1e-12 && abs(s.y - y) < 1e-12 }
        // Outside the first mask, inside the second (inverted: no weight): the global amounts.
        #expect(near(DetailStrength.at(d, layers, weights: [0, 1]), 0.2, 0.3))
        // Inside the first at half its amount; the second, inverted, where its mask is not.
        #expect(near(DetailStrength.at(d, layers, weights: [1, 1]), 0.45, 0.1))
        #expect(near(DetailStrength.at(d, layers, weights: [1, 0]), 0.45, 0.9))
        #expect(near(DetailStrength.at(Detail(sharpenAmount: 90), layers, weights: [0, 0]), 0, 1))
        #expect(near(DetailStrength.at(Detail(), layers, weights: [1, 1]), 0.25, 0))
        // The most any pixel may get decides the passes and the margin.
        let most = DetailStrength.most(Detail(), layers)
        #expect(most.denoiseLuminance == 25 && most.sharpenAmount == 80 && DetailFilter.margin(most) == 124)
    }

    @Test("Layered, a pass runs where a layer asks for it, and the picture is as it was where none does")
    func layered() {
        let (w, h) = (48, 32)
        var rng = SystemRandomNumberGenerator()
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            let level = 0.2 + 0.5 * Double(i % w) / Double(w)
            for c in 0..<3 { rgb[3 * i + c] = Float(level + Double.random(in: -0.03...0.03, using: &rng)) }
        }
        let noise = DetailNoise(rgb: rgb, width: w, height: h)
        var layer = MaskLayer.new(.brush)
        layer.noise = 80
        layer.sharpness = 50
        let layers = DetailStrength.layers([layer])
        // The mask covers the left half.
        let out = DetailFilter.apply(rgb: rgb, width: w, height: h, Detail(), noise: noise, layers: layers) { [$0 % w < w / 2 ? 1 : 0] }
        let whole = DetailFilter.apply(
            rgb: rgb, width: w, height: h, Detail(sharpenAmount: 50, denoiseLuminance: 80), noise: noise)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let was = SIMD3(Double(rgb[3 * i]), Double(rgb[3 * i + 1]), Double(rgb[3 * i + 2]))
                let d = out[i] - was
                if x >= w / 2 {
                    // No strength: the wavelets' round trip, which is the picture to rounding.
                    #expect(max(abs(d.x), abs(d.y), abs(d.z)) < 1e-9)
                }
            }
        }
        // Where the mask is, far from its edge, the luminance is smoothed as the whole picture's would be.
        func rough(_ p: [SIMD3<Double>], _ xs: Range<Int>) -> Double {
            var sum = 0.0
            for y in 4..<(h - 4) { for x in xs { sum += abs(p[y * w + x].y - p[(y + 1) * w + x].y) } }
            return sum
        }
        let before = (0..<(w * h)).map { SIMD3(Double(rgb[3 * $0]), Double(rgb[3 * $0 + 1]), Double(rgb[3 * $0 + 2])) }
        #expect(rough(out, 2..<8) < rough(before, 2..<8))
        #expect(abs(rough(out, 2..<8) - rough(whole, 2..<8)) < 0.35 * rough(whole, 2..<8))
        // No layers and no weights: the plain passes.
        #expect(DetailFilter.apply(rgb: rgb, width: w, height: h, Detail(denoiseLuminance: 30), noise: noise, layers: [nil]) { _ in [1] }
            == DetailFilter.apply(rgb: rgb, width: w, height: h, Detail(denoiseLuminance: 30), noise: noise))
    }

    @Test("The margin a tile needs follows the engine's rule")
    func margin() {
        #expect(DetailFilter.margin(Detail()) == 8)
        #expect(DetailFilter.margin(Detail(denoiseLuminance: 10)) == 64)
        // Radius 1 → Gaussian radius 3 → 3 × 2 × 10 iterations = 60; with the wavelets' 64, 124.
        #expect(DetailFilter.margin(Detail(sharpenAmount: 10)) == 60)
        #expect(DetailFilter.margin(Detail(sharpenAmount: 10, denoiseLuminance: 10)) == 124)
        #expect(DetailFilter.margin(Detail(sharpenAmount: 10, sharpenRadius: 3, sharpenIterations: 30, denoiseLuminance: 10)) == 160)
    }
}
