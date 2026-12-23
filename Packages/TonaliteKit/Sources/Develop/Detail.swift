// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sharpening and noise reduction (tonality-editor, DESIGN.md "Detail"; crates/engine/src/detail.rs,
// crates/color/src/noise.rs, shaders/detail/*.wgsl, the owner's Apache-2.0 work), as the reference in plain Swift:
// Shaders/Detail.metal and Render/DetailKernel.swift do the same on the GPU, and the Mac's evidence holds the two
// together (docs/CI.md). Both run on the linear picture before the develop, as the server's export runs them.
//
// Noise reduction is à-trous wavelet shrinkage (Starck and Murtagh) in a variance-stabilized opponent space: the
// luminance through a square-root transform, so photon noise becomes the same size at every level, the two chroma
// differences scaled by the same derivative; five B3-spline bands, each soft-thresholded against the noise it keeps;
// then back. The transform is the photo's own when its noise could be measured (σ² = gain·y + read, Foi et al. 2008:
// the generalized Anscombe transform, and Mäkitalo and Foi's exact unbiased inverse, 2013), else a fixed one.
// Sharpening is Richardson–Lucy deconvolution of the luminance with a Gaussian point spread (Richardson 1972; Lucy
// 1974), damped, the colour scaled with the luminance so hue is untouched.
//
// Detail per layer (`DetailStrength`; the web's `shaders/detail/strength.wgsl`, `DetailSettings::layers`,
// `Detail::strength_map`): a mask layer's noise reduction and sharpness are added to the global amounts where its
// mask is, so the luminance's threshold and the sharpening's blend are a strength at each pixel. The masks are in the
// develop's frame and read at the same place in this one, which is the lens correction's few pixels away near the
// corners of a distorting lens, as on the web.

import Foundation

/// σ²(y) = gain·y + read, in the units of the luminance it was measured on (the mean of R, G and B of the linear
/// source, white about 1): shot noise, which grows with the light, plus read noise, which doesn't.
public struct NoiseModel: Sendable, Equatable, Codable {
    public var gain: Double
    public var read: Double

    public init(gain: Double, read: Double) {
        self.gain = gain
        self.read = read
    }

    public func sigma(_ level: Double) -> Double { (gain * max(level, 0) + read).squareRoot() }

    /// The gain the transform is given, and its variance at no light, ⅜·gain² + read.
    var base: (gain: Double, zero: Double) {
        let a = max(gain, 1e-12)
        return (a, 0.375 * a * a + max(read, 0))
    }

    /// The generalized Anscombe transform, less its value at no light: unit-variance noise at every level. Its own
    /// form, 2·√(y/a + ⅜ + b/a²), adds b/a² to every level, which for noise that hardly grows with the light (a near
    /// 0, b not) leaves a 32-bit float nothing for the picture: Detail.metal's came back black. This is the same
    /// transform moved by a constant, (2/a)·(√(a·y + z) − √z) with z = ⅜·a² + b, written so that it holds there,
    /// where it is y / √b (tonality-editor's `noise::forward`, its S-50).
    public func forward(_ y: Double) -> Double {
        let (a, zero) = base
        // Under no light by more than the noise's own floor: where the papers' form ends.
        let under = a * y + zero
        if under <= 0 { return -2 * zero.squareRoot() / a }
        return 2 * y / (under.squareRoot() + zero.squareRoot())
    }

    /// Mäkitalo and Foi's closed-form approximation of the exact unbiased inverse, for a denoised `forward`. With
    /// D = t + 2·√z / a, the transform as they write it, their a·(¼D² + ¼√(3/2)/D − 11/8/D² + ⅝√(3/2)/D³ − ⅛ − b/a²)
    /// is t·(¼·a·t + √z) + a·(¼ + …), its large terms cancelled on paper. Below D = 1 the expansion's negative
    /// powers run away and the algebraic inverse takes over; both stop at no light.
    public func inverse(_ t: Double) -> Double {
        let (a, zero) = base
        let sz = zero.squareRoot()
        var y = t * (0.25 * a * t + sz)
        let ad = a * t + 2 * sz
        if ad >= a {
            let q = a / ad
            let r = 1.2247449  // √(3/2)
            y += a * (0.25 + q * (0.25 * r + q * (-1.375 + q * 0.625 * r)))
        }
        return max(y, 0)
    }
}

/// A photo's noise, measured once on its centre and kept with it: the noise level after the fixed transform, and
/// its model with the level after its own transform (about 1, by construction) when the model could be measured.
public struct DetailNoise: Sendable, Equatable {
    public var fixedSigma: Double
    public var model: (NoiseModel, Double)?

    public init(fixedSigma: Double, model: (NoiseModel, Double)?) {
        self.fixedSigma = fixedSigma
        self.model = model
    }

    public static func == (a: DetailNoise, b: DetailNoise) -> Bool {
        a.fixedSigma == b.fixedSigma && a.model?.0 == b.model?.0 && a.model?.1 == b.model?.1
    }

    /// The stabilization to denoise with: the photo's model when it could be measured, the fixed one otherwise.
    public var stabilization: DetailFilter.Stabilization {
        if let (m, s) = model { return .model(m, s) }
        return .fixed(fixedSigma)
    }

    /// The noise of a frame of linear RGB pixels, as the server measures it (`Detail::noise`): on its centre, at
    /// most `DetailFilter.measureSide` pixels a side.
    public init(rgb: [Float], width: Int, height: Int) {
        let (w, h) = (min(width, DetailFilter.measureSide), min(height, DetailFilter.measureSide))
        let (x0, y0) = ((width - w) / 2, (height - h) / 2)
        var tile = [Float](repeating: 0, count: w * h * 3)
        var lum = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let s = 3 * ((y0 + y) * width + x0 + x), t = 3 * (y * w + x)
                tile[t] = rgb[s]
                tile[t + 1] = rgb[s + 1]
                tile[t + 2] = rgb[s + 2]
                lum[y * w + x] = (rgb[s] + rgb[s + 1] + rgb[s + 2]) / 3
            }
        }
        fixedSigma = DetailFilter.stabilizedSigma(rgb: tile, width: w, height: h, under: .fixed(0))
        if let (m, _) = NoiseEstimate.estimate(lum: lum, width: w, height: h) {
            model = (m, DetailFilter.stabilizedSigma(rgb: tile, width: w, height: h, under: .model(m, 0)))
        } else {
            model = nil
        }
    }
}

/// The noise level function of one photo, estimated from the photo itself after Foi, Trimeche, Katkovnik and
/// Egiazarian, "Practical Poissonian-Gaussian noise modeling and fitting for single-image raw-data" (IEEE TIP
/// 2008): the luminance's local mean is the level, a high-pass with a known noise gain is the noise, flat pixels
/// only (texture is not noise), a robust spread per level bin, and a weighted line through σ² against the level
/// (crates/color/src/noise.rs).
public enum NoiseEstimate {
    /// One level bin: its mean level, its noise, and how many flat pixels it had.
    public struct Bin: Sendable, Equatable {
        public var level: Double
        public var sigma: Double
        public var count: Int
    }

    /// The high-pass `y − mean(4-neighbours)`: for white noise of variance σ² its variance is 1.25 σ².
    static let highpassGain = 1.118_034
    /// Level bins: log-spaced from `low` to 1.
    static let bins = 24
    static let low = 1.0 / 4096
    /// The share of each bin kept, flattest first.
    static let flatShare = 0.4
    static let minPerBin = 400

    /// The noise level function of a luminance image, `width` × `height`, row-major. Nil when there are not enough
    /// flat, unclipped levels to fit a line: a frame that is all texture, or all one level.
    public static func estimate(lum: [Float], width w: Int, height h: Int) -> (NoiseModel, [Bin])? {
        guard w >= 16, h >= 16 else { return nil }
        func at(_ x: Int, _ y: Int) -> Double { Double(lum[y * w + x]) }
        // 5×5 box mean, by separable running sums.
        let r = 2
        var tmp = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let x0 = max(x - r, 0), x1 = min(x + r, w - 1)
                var s = 0.0
                for xx in x0...x1 { s += at(xx, y) }
                tmp[y * w + x] = s / Double(x1 - x0 + 1)
            }
        }
        var mean = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(y - r, 0), y1 = min(y + r, h - 1)
            for x in 0..<w {
                var s = 0.0
                for yy in y0...y1 { s += tmp[yy * w + x] }
                mean[y * w + x] = s / Double(y1 - y0 + 1)
            }
        }
        // Per interior pixel: its level, its high-pass, and how much structure the smoothed image has there.
        var binned = [[(level: Double, hp: Double, structure: Double)]](repeating: [], count: bins)
        let span = log(1 / low)
        for y in 3..<(h - 3) {
            for x in 3..<(w - 3) {
                let level = mean[y * w + x]
                guard level >= low, level < 0.9 else { continue }
                let hp = at(x, y) - 0.25 * (at(x - 1, y) + at(x + 1, y) + at(x, y - 1) + at(x, y + 1))
                let gx = mean[y * w + x + 2] - mean[y * w + x - 2]
                let gy = mean[(y + 2) * w + x] - mean[(y - 2) * w + x]
                let b = Int(log(level / low) / span * Double(bins))
                binned[min(b, bins - 1)].append((level, hp, (gx * gx + gy * gy).squareRoot()))
            }
        }
        var out: [Bin] = []
        for var bin in binned {
            guard bin.count >= minPerBin else { continue }
            bin.sort { $0.structure < $1.structure }
            bin = Array(bin.prefix(max(Int(Double(bin.count) * flatShare), minPerBin / 2)))
            let level = bin.reduce(0.0) { $0 + $1.level } / Double(bin.count)
            let dev = bin.map { abs($0.hp) }.sorted()
            let med = dev[dev.count / 2]
            out.append(Bin(level: level, sigma: 1.4826 * med / highpassGain, count: bin.count))
        }
        guard let model = fit(out) else { return nil }
        return (model, out)
    }

    /// Weighted least squares of σ² = a·level + b over the bins, each weighted by its count over its variance
    /// squared (a variance estimate's own spread grows with it), with a and b held non-negative.
    public static func fit(_ bins: [Bin]) -> NoiseModel? {
        guard bins.count >= 3 else { return nil }
        var (sw, sx, sy, sxx, sxy) = (0.0, 0.0, 0.0, 0.0, 0.0)
        for b in bins {
            let v = b.sigma * b.sigma
            let w = Double(b.count) / max(v * v, 1e-30)
            sw += w
            sx += w * b.level
            sy += w * v
            sxx += w * b.level * b.level
            sxy += w * b.level * v
        }
        let det = sw * sxx - sx * sx
        guard abs(det) >= 1e-30 else { return nil }
        var a = (sw * sxy - sx * sy) / det, b = (sxx * sy - sx * sxy) / det
        // A negative term means the data can't separate the two: refit with it at zero.
        if b < 0 {
            b = 0
            a = sxy / sxx
        }
        if a < 0 {
            a = 0
            b = sy / sw
        }
        guard a.isFinite, b.isFinite, a > 0 || b > 0 else { return nil }
        return NoiseModel(gain: a, read: b)
    }
}

/// The detail passes on an image of linear RGB (`Float` triples, row by row), in double precision.
public enum DetailFilter {
    /// Noise of each à-trous B3-spline band relative to white noise at scale 0 (Starck and Murtagh).
    public static let bandNoise: [Double] = [0.889, 0.200, 0.086, 0.041, 0.020]
    /// Chroma channels carry about √6 times the stabilized luma noise.
    public static let chromaNoise = 2.45
    /// The fixed transform's floor, y = 2·√(luminance + ε).
    public static let stabEps = 0.0005
    /// The noise is measured on the picture's centre, at most this many pixels a side.
    public static let measureSide = 1024
    /// The pixels a tile of the picture needs around it for noise reduction, so its centre matches the whole: the
    /// five bands reach 2·(1 + 2 + 4 + 8 + 16) = 62.
    public static let denoiseReach = 64

    /// The stabilization a denoise runs under: the fixed transform or the photo's model, each with the noise level
    /// measured after it.
    public enum Stabilization: Sendable, Equatable {
        case fixed(Double)
        case model(NoiseModel, Double)

        public var sigma: Double {
            switch self {
            case .fixed(let s), .model(_, let s): s
            }
        }

        /// (a, b, c) as the GPU reads them: the model's gain and read, and 1 for the model's transform.
        public var params: (a: Double, b: Double, c: Double) {
            switch self {
            case .fixed: (0, 0, 0)
            case .model(let m, _): (m.gain, m.read, 1)
            }
        }
    }

    /// The `i`th pixel of linear RGB triples, in double precision.
    @inline(__always) static func pixel(_ rgb: [Float], _ i: Int) -> SIMD3<Double> {
        let r: Double = Double(rgb[3 * i])
        let g: Double = Double(rgb[3 * i + 1])
        let b: Double = Double(rgb[3 * i + 2])
        return SIMD3(r, g, b)
    }

    /// Linear RGB → variance-stabilized opponent channels (shaders/detail/to_opponent.wgsl).
    public static func toOpponent(_ c: SIMD3<Double>, _ stab: Stabilization) -> SIMD3<Double> {
        let lum = max((c.x + c.y + c.z) / 3, 0)
        switch stab {
        case .model(let m, _):
            let (a, zero) = m.base
            // The noise's standard deviation at this level, as the transform has it.
            let root = (a * lum + zero).squareRoot()
            return SIMD3(2 * lum / (root + zero.squareRoot()), (c.x - c.y) / root, (c.z - c.y) / root)
        case .fixed:
            let s = (lum + stabEps).squareRoot()
            return SIMD3(2 * s, (c.x - c.y) / s, (c.z - c.y) / s)
        }
    }

    /// The inverse: the coarse residual plus the shrunk details, back to linear RGB (from_opponent.wgsl).
    public static func fromOpponent(_ o: SIMD3<Double>, _ stab: Stabilization) -> SIMD3<Double> {
        let s = max(o.x / 2, 0)
        var lum = s * s - stabEps
        var scale = s
        if case .model(let m, _) = stab {
            let (a, zero) = m.base
            lum = m.inverse(o.x)
            // `toOpponent`'s root for the denoised value.
            scale = max(0.5 * a * o.x + zero.squareRoot(), 0)
        }
        let c1 = o.y * scale, c2 = o.z * scale
        let g = lum - (c1 + c2) / 3
        return SIMD3(g + c1, g, g + c2)
    }

    /// One axis of the à-trous B3-spline smoothing: taps at ±step and ±2·step, weights 1 4 6 4 1 / 16, the
    /// picture's edges clamped (atrous_blur.wgsl).
    static func atrous(_ src: [SIMD3<Double>], _ w: Int, _ h: Int, step: Int, axis: Int) -> [SIMD3<Double>] {
        let weights = [1.0, 4, 6, 4, 1]
        var out = src
        for y in 0..<h {
            for x in 0..<w {
                var acc = SIMD3<Double>(repeating: 0)
                for k in -2...2 {
                    let (sx, sy) = axis == 0 ? (x + k * step, y) : (x, y + k * step)
                    acc += weights[k + 2] * src[min(max(sy, 0), h - 1) * w + min(max(sx, 0), w - 1)]
                }
                out[y * w + x] = acc / 16
            }
        }
        return out
    }

    static func soft(_ v: Double, _ t: Double) -> Double { v.sign == .minus ? -max(-v - t, 0) : max(v - t, 0) }

    /// The noise level of the stabilized luma at scale 0 under `stab`, from the median absolute finest detail of a
    /// picture (`Detail::stabilized_sigma`).
    public static func stabilizedSigma(rgb: [Float], width w: Int, height h: Int, under stab: Stabilization) -> Double {
        let opp = (0..<(w * h)).map { toOpponent(pixel(rgb, $0), stab) }
        let coarse = atrous(atrous(opp, w, h, step: 1, axis: 0), w, h, step: 1, axis: 1)
        let d = (0..<(w * h)).map { abs(opp[$0].x - coarse[$0].x) }.sorted()
        return max(d[d.count / 2] / 0.6745 / bandNoise[0], 1e-5)
    }

    /// Noise reduction: `luminance` and `chroma` 0…100 (`Detail::denoise`). `strengths`: the luminance's strength at
    /// each pixel, 0…1 (`DetailStrength.map`'s x), in place of `luminance`; nil is the same everywhere.
    public static func denoise(
        rgb: [Float], width w: Int, height h: Int, luminance: Double, chroma: Double, under stab: Stabilization,
        strengths: [SIMD2<Double>]? = nil
    ) -> [SIMD3<Double>] {
        var fine = (0..<(w * h)).map { toOpponent(pixel(rgb, $0), stab) }
        var acc = [SIMD3<Double>](repeating: SIMD3(repeating: 0), count: w * h)
        let sigma = stab.sigma
        let strength = min(max(luminance, 0), 100) / 100
        let (kl, kc) = (3.0, 4.0 * min(max(chroma, 0), 100) / 100)
        for (j, noise) in bandNoise.enumerated() {
            let coarse = atrous(atrous(fine, w, h, step: 1 << j, axis: 0), w, h, step: 1 << j, axis: 1)
            let t = sigma * noise
            let tc = kc * t * chromaNoise
            for i in 0..<(w * h) {
                let d = fine[i] - coarse[i]
                let tl = kl * t * (strengths?[i].x ?? strength)
                acc[i] += SIMD3(soft(d.x, tl), soft(d.y, tc), soft(d.z, tc))
            }
            fine = coarse
        }
        return (0..<(w * h)).map { fromOpponent(fine[$0] + acc[$0], stab) }
    }

    /// The Gaussian's radius in pixels for a sigma, as both sides take it.
    public static func sharpenRadius(sigma: Double) -> (sigma: Double, radius: Int) {
        let s = min(max(sigma, 0.3), 3)
        return (s, min(max(Int((3 * s).rounded(.up)), 1), 9))
    }

    static func gauss(_ src: [Double], _ w: Int, _ h: Int, sigma: Double, radius r: Int, axis: Int) -> [Double] {
        var out = src
        for y in 0..<h {
            for x in 0..<w {
                var acc = 0.0, wsum = 0.0
                for k in -r...r {
                    let weight = exp(-Double(k * k) / (2 * sigma * sigma))
                    let (sx, sy) = axis == 0 ? (x + k, y) : (x, y + k)
                    acc += weight * src[min(max(sy, 0), h - 1) * w + min(max(sx, 0), w - 1)]
                    wsum += weight
                }
                out[y * w + x] = acc / wsum
            }
        }
        return out
    }

    /// Sharpening: Richardson–Lucy on the luminance, `iterations` times, blended by `amount` (0…100), the colour
    /// scaled with it (`Detail::sharpen`, rl_*.wgsl). `strengths`: the blend at each pixel, 0…1
    /// (`DetailStrength.map`'s y), in place of `amount`; nil is the same everywhere.
    public static func sharpen(
        _ rgb: [SIMD3<Double>], width w: Int, height h: Int, amount: Double, sigma: Double, iterations: Int,
        strengths: [SIMD2<Double>]? = nil
    ) -> [SIMD3<Double>] {
        let (s, r) = sharpenRadius(sigma: sigma)
        let observed = rgb.map { max(($0.x + $0.y + $0.z) / 3, 0) }
        var estimate = observed
        for _ in 0..<min(max(iterations, 1), 30) {
            let blurred = gauss(gauss(estimate, w, h, sigma: s, radius: r, axis: 0), w, h, sigma: s, radius: r, axis: 1)
            let ratio = (0..<(w * h)).map { min(max(observed[$0] / max(blurred[$0], 1e-6), 0.25), 4) }
            let correction = gauss(gauss(ratio, w, h, sigma: s, radius: r, axis: 0), w, h, sigma: s, radius: r, axis: 1)
            for i in 0..<(w * h) { estimate[i] *= correction[i] }
        }
        let a = min(max(amount, 0), 100) / 100
        return (0..<(w * h)).map { i in
            let y = observed[i], e = max(estimate[i], 0)
            let target = y + (e - y) * (strengths?[i].y ?? a)
            let k = y > 1e-6 ? target / y : 1
            return rgb[i] * k
        }
    }

    /// The pixels a tile needs around it so its inside matches the whole picture (`Detail::margin`): the wavelets'
    /// reach, plus the Gaussian's radius twice an iteration for up to ten iterations, 8…160.
    public static func margin(_ d: Detail) -> Int {
        var m = d.denoises ? denoiseReach : 0
        if d.sharpens {
            m += sharpenRadius(sigma: d.sharpenRadius).radius * 2 * min(max(d.sharpenIterations, 1), 10)
        }
        return min(max(m, 8), 160)
    }

    /// Both passes as the edit asks (`Detail::apply`): noise reduction, then sharpening; the picture as it was
    /// when neither is asked for. `layers`: the mask layers' detail (`DetailStrength.layers`) and each layer's mask
    /// over the frame at this pixel (`weights`: a pixel's index to the masks as sampled, one a layer); a pass runs
    /// when the global amount or any layer asks for it.
    public static func apply(
        rgb: [Float], width w: Int, height h: Int, _ d: Detail, noise: DetailNoise,
        layers: [DetailLayer?] = [], weights: ((Int) -> [Double])? = nil
    ) -> [SIMD3<Double>] {
        var strengths: [SIMD2<Double>]?
        var most = d
        if let weights, layers.contains(where: { $0 != nil }) {
            strengths = (0..<(w * h)).map { DetailStrength.at(d, layers, weights: weights($0)) }
            most = DetailStrength.most(d, layers)
        }
        var out: [SIMD3<Double>]
        if most.denoiseLuminance > 0 || most.denoiseChroma > 0 {
            out = denoise(
                rgb: rgb, width: w, height: h, luminance: d.denoiseLuminance, chroma: d.denoiseChroma, under: noise.stabilization,
                strengths: strengths)
        } else {
            out = (0..<(w * h)).map { pixel(rgb, $0) }
        }
        if most.sharpenAmount > 0 {
            out = sharpen(
                out, width: w, height: h, amount: d.sharpenAmount, sigma: d.sharpenRadius, iterations: d.sharpenIterations,
                strengths: strengths)
        }
        return out
    }
}

/// One mask layer's detail (`LayerDetail`): what it adds to the global noise reduction and sharpening at full weight
/// (−1…1 each), and how its mask applies.
public struct DetailLayer: Sendable, Equatable {
    public var noise: Double
    public var sharpness: Double
    /// 0…1.
    public var amount: Double
    public var invert: Bool

    public init(noise: Double, sharpness: Double, amount: Double, invert: Bool) {
        (self.noise, self.sharpness, self.amount, self.invert) = (noise, sharpness, amount, invert)
    }
}

/// Detail per layer (`detail/strength.wgsl`, `Detail::strength_map`): the strength of the luminance's noise reduction
/// and of the sharpening at each pixel, the global amounts plus each mask layer's own, weighted by its mask as the
/// develop weighs it (inverted, scaled by its amount).
public enum DetailStrength {
    /// The layers' detail, a slot a layer (`MaskLayer.maxLayers` at most); nil for a layer that changes neither
    /// amount, or that this version doesn't render with the model masks named `models`.
    public static func layers(_ masks: [MaskLayer], models: Set<String> = []) -> [DetailLayer?] {
        masks.prefix(MaskLayer.maxLayers).map { m in
            guard m.renders(models: models), m.sharpness != 0 || m.noise != 0 else { return nil }
            return DetailLayer(
                noise: min(max(m.noise, -100), 100) / 100, sharpness: min(max(m.sharpness, -100), 100) / 100,
                amount: min(max(m.amount, 0), 100) / 100, invert: m.invert)
        }
    }

    /// The strengths at a pixel whose masks read `weights` (one a layer, as sampled): x the luminance's noise
    /// reduction, y the sharpening, 0…1 each.
    public static func at(_ d: Detail, _ layers: [DetailLayer?], weights: [Double]) -> SIMD2<Double> {
        var s = SIMD2(min(max(d.denoiseLuminance, 0), 100) / 100, min(max(d.sharpenAmount, 0), 100) / 100)
        for (i, layer) in layers.enumerated() {
            guard let l = layer, i < weights.count else { continue }
            var w = min(max(weights[i], 0), 1)
            if l.invert { w = 1 - w }
            s += w * l.amount * SIMD2(l.noise, l.sharpness)
        }
        return SIMD2(min(max(s.x, 0), 1), min(max(s.y, 0), 1))
    }

    /// `d` with the most noise reduction and sharpening any pixel may get (`most_denoise`, `most_sharpen`): the
    /// global amount plus every layer that adds. What decides which passes run, and a tile's margin.
    public static func most(_ d: Detail, _ layers: [DetailLayer?]) -> Detail {
        var out = d
        for case let l? in layers {
            out.denoiseLuminance += max(l.noise, 0) * 100 * l.amount
            out.sharpenAmount += max(l.sharpness, 0) * 100 * l.amount
        }
        return out
    }
}
