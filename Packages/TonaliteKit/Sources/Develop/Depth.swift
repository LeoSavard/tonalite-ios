// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens blur and haze by distance (Tonalité's module `depth`; its DESIGN.md §15, "Depth effects"), translated from
// tonality-editor's crates/color/src/depth.rs (the parameters, `MAX_BLUR`, `MAX_HAZE`, `GATHER_RADIUS`, the
// refinement's sizes), crates/color/src/params.rs (`LensBlur`, `haze`), shaders/depth/effects.wgsl and
// shaders/client/depth_refine.wgsl, depth_down.wgsl, depth_gather.wgsl, depth_compose.wgsl (the passes), and
// crates/worker/src/model_masks.rs (`airlight`, `farthest_cut`). The owner's own Apache-2.0 work.
//
// The plain-Swift reference: Shaders/Depth.metal is the same arithmetic on the GPU (`DepthKernel`); keep the two
// identical. The effects run on the linear picture after the lens correction and the defringe and before the
// develop, as Tonalité's engine orders them, so a blurred highlight spreads as the light it is and haze is light in
// the scene before the white balance sees it.
//
// The depth map is the caller's: nearness, 0 at the farthest point of the photo and 1 at the nearest, over the whole
// photo as decoded (upright, before the lens correction), at the map's own size. The web's comes from a model that
// gives inverse depth; a portrait's disparity or the LiDAR's depth in metres becomes the same thing through
// `DepthMap(width:height:disparity:)` or `DepthMap(width:height:metres:)`.

import Foundation

/// A lens blur by distance (Tonalité's `LensBlur`): how far it reaches, where the focus is, and how deep the sharp
/// band around it is.
public struct LensBlur: Codable, Sendable, Hashable {
    /// 0…100: the blur at the farthest from the focus, up to `DepthParams.maxBlur` of the long edge.
    public var amount: Double = 50
    /// 0…100: the distance in focus, as the depth map reads it (0 farthest, 100 nearest).
    public var focus: Double = 100
    /// 0…100: how much of the depth range around the focus stays sharp.
    public var range: Double = 10

    public init(amount: Double = 50, focus: Double = 100, range: Double = 10) {
        self.amount = amount
        self.focus = focus
        self.range = range
    }

    /// Fields missing take the web's defaults (serde's `default` on the struct).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 50
        focus = try c.decodeIfPresent(Double.self, forKey: .focus) ?? 100
        range = try c.decodeIfPresent(Double.self, forKey: .range) ?? 10
    }
}

/// A photo's depth as the effects read it: nearness, 0 farthest … 1 nearest, row after row from the top, over the
/// whole photo as decoded (upright, before the lens correction), at the map's own size, read through a linear filter.
public struct DepthMap: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var nearness: [Float]

    public init(width: Int, height: Int, nearness: [Float]) {
        precondition(width > 0 && height > 0 && nearness.count == width * height, "a depth map needs width × height values")
        self.width = width
        self.height = height
        self.nearness = nearness
    }

    /// From disparity (1 / metres, larger is nearer: a portrait's map, or `1 / depth`), which is what the web's model
    /// gives and what a lens's blur follows: nearness is the disparity between the map's own farthest and nearest
    /// readings, the 1st and 99th percentiles so that a stray reading doesn't set the scale. A pixel without a
    /// reading (NaN, infinite or ≤ 0) takes the nearest reading in its row, else in its column, so a hole in a
    /// LiDAR map is not read as the farthest point of the photo (which haze would fill and the blur would smear).
    /// Nil when the map has fewer than two readings.
    public init?(width: Int, height: Int, disparity: [Float]) {
        guard width > 0, height > 0, disparity.count == width * height else { return nil }
        let valid = disparity.filter { $0.isFinite && $0 > 0 }.sorted()
        guard valid.count > 1 else { return nil }
        let lo = valid[valid.count / 100], hi = valid[(valid.count - 1) * 99 / 100]
        let span = max(hi - lo, 1e-6)
        var out = [Float](repeating: .nan, count: disparity.count)
        for (i, d) in disparity.enumerated() where d.isFinite && d > 0 { out[i] = min(max((d - lo) / span, 0), 1) }
        Self.fill(&out, width: width, height: height)
        self.init(width: width, height: height, nearness: out)
    }

    /// From depth in metres (the LiDAR scanner's own unit): through its disparity, `1 / metres`.
    public init?(width: Int, height: Int, metres: [Float]) {
        self.init(width: width, height: height, disparity: metres.map { $0.isFinite && $0 > 0 ? 1 / $0 : .nan })
    }

    /// Each NaN takes the nearest value in its row (the left one on a tie), then, for rows with none, in its column.
    static func fill(_ v: inout [Float], width: Int, height: Int) {
        func line(_ count: Int, _ index: (Int) -> Int) {
            var last = -1
            var i = 0
            while i < count {
                if !v[index(i)].isNaN { last = i; i += 1; continue }
                var next = i
                while next < count, v[index(next)].isNaN { next += 1 }
                guard last >= 0 || next < count else { return }
                for j in i..<next {
                    let fromLeft = last >= 0 && (next >= count || j - last <= next - j)
                    v[index(j)] = v[index(fromLeft ? last : next)]
                }
                i = next
            }
        }
        for y in 0..<height { line(width) { y * width + $0 } }
        for x in 0..<width { line(height) { $0 * width + x } }
        for i in v.indices where v[i].isNaN { v[i] = 0 }
    }

    /// The map at `u`, `v` (0…1 across and down), through a linear filter clamped at its edges, as the GPU reads it.
    @inline(__always) public func sample(_ u: Double, _ v: Double) -> Double {
        let x = u * Double(width) - 0.5, y = v * Double(height) - 0.5
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let (tx, ty) = (x - fx, y - fy)
        let x0 = min(max(Int(fx), 0), width - 1), x1 = min(max(Int(fx) + 1, 0), width - 1)
        let y0 = min(max(Int(fy), 0), height - 1), y1 = min(max(Int(fy) + 1, 0), height - 1)
        let a = Double(nearness[y0 * width + x0]), b = Double(nearness[y0 * width + x1])
        let c = Double(nearness[y1 * width + x0]), d = Double(nearness[y1 * width + x1])
        return (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty
    }

    // MARK: The airlight

    /// The share of the photo, farthest first, whose colour is the airlight.
    public static let airlightShare = 0.03

    /// The nearness, over 256 levels as the web's 8-bit depth mask has them, that the farthest `share` of the map
    /// lies at or under (`farthest_cut`).
    func farthestCut(_ share: Double) -> Int {
        var levels = [Int](repeating: 0, count: 256)
        for n in nearness { levels[Self.level(n)] += 1 }
        let rank = Int(Double(max(nearness.count - 1, 0)) * share)
        var seen = 0
        for (level, n) in levels.enumerated() {
            seen += n
            if seen > rank { return level }
        }
        return 255
    }

    @inline(__always) static func level(_ n: Float) -> Int { n.isFinite ? Int((min(max(n, 0), 1) * 255).rounded()) : 0 }

    /// Where in a picture `width` × `height` the map's texel (`x`, `y`) reads the photo for the airlight: the pixel
    /// its centre falls in ((x + ½) / map width × width, floored; in whole numbers, so the GPU's single precision and
    /// this agree on every texel).
    public func airlightPixel(_ x: Int, _ y: Int, width: Int, height: Int) -> (x: Int, y: Int) {
        let px = (2 * x + 1) * width / (2 * self.width)
        let py = (2 * y + 1) * height / (2 * self.height)
        return (min(px, width - 1), min(py, height - 1))
    }

    /// The airlight from the photo read at each of the map's texels (`samples`: RGBA Float quadruples, the map's
    /// size, row by row): their mean over the farthest `airlightShare` of the map.
    public func airlight(samples: [Float]) -> SIMD3<Double> {
        precondition(samples.count == width * height * 4)
        let cut = farthestCut(Self.airlightShare)
        var sum = SIMD3<Double>(repeating: 0)
        var n = 0
        for i in 0..<(width * height) where Self.level(nearness[i]) <= cut {
            sum += SIMD3(Double(samples[4 * i]), Double(samples[4 * i + 1]), Double(samples[4 * i + 2]))
            n += 1
        }
        return sum / Double(max(n, 1))
    }

    /// The photo's airlight, the light haze tends to: the mean of the photo (`rgb`: linear RGB Float triples,
    /// `width` × `height`, the photo as decoded, in the map's frame) over the farthest 3 % of the map.
    public func airlight(rgb: [Float], width: Int, height: Int) -> SIMD3<Double> {
        var samples = [Float](repeating: 0, count: self.width * self.height * 4)
        for y in 0..<self.height {
            for x in 0..<self.width {
                let p = airlightPixel(x, y, width: width, height: height)
                let (i, o) = (3 * (p.y * width + p.x), 4 * (y * self.width + x))
                samples[o] = rgb[i]
                samples[o + 1] = rgb[i + 1]
                samples[o + 2] = rgb[i + 2]
            }
        }
        return airlight(samples: samples)
    }
}

// MARK: The refinement

/// The depth map with the photo's own edges (shaders/client/depth_refine.wgsl): joint bilateral upsampling (Kopf,
/// Cohen, Lischinski and Uyttendaele, 2007, from the paper). Each texel is a weighted mean of 5 × 5 depths a texel of
/// the map apart, weighted by distance and by how closely the photo's luminance there matches the photo's here, so
/// depth steps where the photo steps. It depends on the photo and the map alone, not on any slider: made once and kept.
public enum DepthRefine {
    /// The longest edge a refined map is made at (`REFINE_MAX_EDGE`).
    public static let maxEdge = 2048
    /// How different two luminances must be, in the photo's linear light, before one pixel's depth stops speaking
    /// for the other (`REFINE_SIGMA`).
    public static let sigma = 0.08
    /// Taps each way: 5 × 5.
    static let radius = 2
    /// Rec. 2020 luminance.
    static let luma = SIMD3<Double>(0.2627, 0.6780, 0.0593)

    /// The size to refine a depth map to, for a frame of `frame` pixels: the frame, its long edge capped at
    /// `maxEdge`, its proportions kept (`refined_size`).
    public static func refinedSize(_ frame: SIMD2<Int>) -> SIMD2<Int> {
        let long = max(frame.x, frame.y)
        if long <= maxEdge || long == 0 { return frame }
        let scale = Double(maxEdge) / Double(long)
        return SIMD2(max(Int((Double(frame.x) * scale).rounded()), 1), max(Int((Double(frame.y) * scale).rounded()), 1))
    }

    /// The distance between taps in a refined map `size` pixels big: one texel of the map's own, along the long edge
    /// (the web's map is its model's, always 518 a side; the phone's is the photo's own, whatever its size).
    public static func spacing(_ size: SIMD2<Int>, mapWidth: Int, mapHeight: Int) -> Double {
        Double(max(size.x, size.y)) / Double(max(mapWidth, mapHeight, 1))
    }

    /// The size of the map the effects read for a frame of `frame` pixels, made by `refine`; nil when the map can be
    /// read as it is: a frame no larger than the map has nothing to repair, and no lens correction moved the
    /// picture under it (`moved`). With a correction and nothing to repair, the map is remade at its own size, in
    /// the corrected frame.
    public static func size(frame: SIMD2<Int>, mapWidth: Int, mapHeight: Int, moved: Bool) -> SIMD2<Int>? {
        let size = refinedSize(frame)
        if spacing(size, mapWidth: mapWidth, mapHeight: mapHeight) >= 1 { return size }
        return moved ? SIMD2(mapWidth, mapHeight) : nil
    }

    /// `depth` refined to `width` × `height` against `photo` (linear RGB Float triples, `photoWidth` ×
    /// `photoHeight`: the frame the effects run on, after the lens correction; both are read across their whole
    /// frame through a linear filter, so neither has to be that size). `lens`: the correction the photo went
    /// through, for a frame `lensFrame` pixels big (`MaskRaster.lens`): the map, which covers the photo before the
    /// lens, is read where the lens reads the picture (the green channel's geometry), so it stays on what it
    /// measured. With taps less than a pixel apart there is nothing to repair and the map is copied (through the
    /// lens, when there is one).
    public static func refine(
        _ depth: DepthMap, photo: [Float], photoWidth: Int, photoHeight: Int, width: Int, height: Int,
        lens: LensModel.Params? = nil, lensFrame: SIMD2<Double> = .zero
    ) -> DepthMap {
        let dims = SIMD2(Double(width), Double(height))
        let step = spacing(SIMD2(width, height), mapWidth: depth.width, mapHeight: depth.height)
        func luminance(_ at: SIMD2<Double>) -> Double {
            let x = at.x / dims.x * Double(photoWidth) - 0.5, y = at.y / dims.y * Double(photoHeight) - 0.5
            let fx = x.rounded(.down), fy = y.rounded(.down)
            let (tx, ty) = (x - fx, y - fy)
            let x0 = min(max(Int(fx), 0), photoWidth - 1), x1 = min(max(Int(fx) + 1, 0), photoWidth - 1)
            let y0 = min(max(Int(fy), 0), photoHeight - 1), y1 = min(max(Int(fy) + 1, 0), photoHeight - 1)
            func tap(_ x: Int, _ y: Int) -> Double {
                let i = 3 * (y * photoWidth + x)
                return Double(photo[i]) * luma.x + Double(photo[i + 1]) * luma.y + Double(photo[i + 2]) * luma.z
            }
            return (tap(x0, y0) * (1 - tx) + tap(x1, y0) * tx) * (1 - ty) + (tap(x0, y1) * (1 - tx) + tap(x1, y1) * tx) * ty
        }
        func nearness(_ at: SIMD2<Double>) -> Double {
            var uv = at / dims
            if let lens { uv = lens.sources(uv * lensFrame).green / lensFrame }
            return depth.sample(uv.x, uv.y)
        }
        var out = [Float](repeating: 0, count: width * height)
        let spatial = 1.5 * step
        let invSpatial = 1 / (2 * spatial * spatial)
        let invRange = 1 / (2 * sigma * sigma)
        for y in 0..<height {
            for x in 0..<width {
                let here = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                if step < 1 {
                    out[y * width + x] = Float(nearness(here))
                    continue
                }
                let centre = luminance(here)
                var sum = 0.0, weight = 0.0
                for dy in -radius...radius {
                    for dx in -radius...radius {
                        let offset = SIMD2(Double(dx), Double(dy)) * step
                        let at = SIMD2(min(max(here.x + offset.x, 0.5), dims.x - 0.5), min(max(here.y + offset.y, 0.5), dims.y - 0.5))
                        let d = luminance(at) - centre
                        let w = exp(-(offset.x * offset.x + offset.y * offset.y) * invSpatial - d * d * invRange)
                        sum += w * nearness(at)
                        weight += w
                    }
                }
                out[y * width + x] = Float(sum / weight)
            }
        }
        return DepthMap(width: width, height: height, nearness: out)
    }
}

// MARK: The effects

/// What the depth passes take (Tonalité's `DepthParams`, crates/color/src/depth.rs `pack`): the edit's lens blur
/// and haze for one texture, the whole frame or a part of it.
public struct DepthParams: Sendable, Equatable {
    /// The largest lens blur radius, as a fraction of the picture's long edge (`LensBlur.amount` 100).
    public static let maxBlur = 0.025
    /// Haze at ±100: the optical depth at the farthest point. At 3, the farthest point keeps 5 % of its own light.
    public static let maxHaze = 3.0
    /// The blur gathers at a resolution where the largest disc's radius is at most this many texels.
    public static let gatherRadius = 16.0
    /// The gather's samples, on a golden-angle spiral over the largest disc.
    public static let samples = 160
    static let goldenAngle: Float = 2.39996323

    /// This texture's first pixel in the frame the depth map covers, in its pixels.
    public var offset: SIMD2<Double>
    /// That frame's size, in this texture's pixels.
    public var frame: SIMD2<Double>
    /// The light haze tends to, in the picture's own linear RGB.
    public var airlight: SIMD3<Double>
    /// The optical depth at the farthest point: above 0 adds haze, below removes it.
    public var haze: Double
    /// The largest blur radius, in this texture's pixels.
    public var radius: Double
    /// The nearness in focus, 0…1.
    public var focus: Double
    /// Half the in-focus band of nearness.
    public var band: Double
    public var blurs: Bool
    /// How many of this texture's pixels a low-resolution texel covers, each way; at least 1.
    public var scale: Int

    /// The passes' parameters for a texture at `offset` in a frame `frame` pixels big; nil when the edit has neither
    /// effect, and the passes don't run.
    public init?(_ recipe: EditRecipe, airlight: SIMD3<Double>, frame: SIMD2<Int>, offset: SIMD2<Double> = .zero) {
        self.init(lensBlur: recipe.lensBlur, haze: recipe.haze, airlight: airlight, frame: frame, offset: offset)
    }

    public init?(lensBlur: LensBlur?, haze: Double, airlight: SIMD3<Double>, frame: SIMD2<Int>, offset: SIMD2<Double> = .zero) {
        let blur = lensBlur.flatMap { $0.amount > 0 ? $0 : nil }
        let haze = min(max(haze, -100), 100)
        if blur == nil, haze == 0 { return nil }
        self.offset = offset
        self.frame = SIMD2(Double(frame.x), Double(frame.y))
        self.airlight = airlight
        self.haze = haze / 100 * Self.maxHaze
        if let b = blur {
            radius = min(max(b.amount, 0), 100) / 100 * Self.maxBlur * Double(max(frame.x, frame.y))
            focus = min(max(b.focus, 0), 100) / 100
            band = min(max(b.range, 0), 100) / 200
            blurs = true
            scale = Int(max((radius / Self.gatherRadius).rounded(.up), 1))
        } else {
            (radius, focus, band, blurs, scale) = (0, 0, 0, false, 1)
        }
    }

    /// Whether `recipe` asks for either effect.
    public static func wanted(_ recipe: EditRecipe) -> Bool {
        (recipe.lensBlur?.amount ?? 0) > 0 || min(max(recipe.haze, -100), 100) != 0
    }

    /// How far the blur can reach, in this texture's pixels: the margin a part of the frame needs around it to come
    /// out as it would in the whole picture. 0 without blur.
    public var reach: Int { blurs ? Int(radius.rounded(.up)) + 2 * scale : 0 }

    /// The same effects for a texture at `offset` in the frame.
    public func at(_ offset: SIMD2<Double>) -> DepthParams {
        var p = self
        p.offset = offset
        return p
    }

    // MARK: The maths the passes share (shaders/depth/effects.wgsl)

    /// How near the point at `p` (pixels of the texture being processed) is.
    @inline(__always) func nearness(_ depth: DepthMap, _ px: Double, _ py: Double) -> Double {
        depth.sample((px + offset.x) / frame.x, (py + offset.y) / frame.y)
    }

    /// The blur radius at nearness `n`, in this texture's pixels: a thin lens's circle of confusion grows with the
    /// difference in inverse depth from the focal plane, which nearness is linear in.
    @inline(__always) public func coc(_ n: Double) -> Double { radius * max(abs(n - focus) - band, 0) }

    /// The largest radius any point of the photo can have.
    public var maxCoc: Double { radius * max(max(focus, 1 - focus) - band, 0) }

    /// Haze along the line of sight: transmittance t = exp(−τ·d), d = 1 − nearness. Adding it mixes the light toward
    /// the airlight as distance grows; removing it inverts that, with t floored at 0.2 so the far end can't run
    /// away, and never below black.
    @inline(__always) public func hazed(_ c: SIMD3<Double>, _ n: Double) -> SIMD3<Double> {
        if haze == 0 { return c }
        if haze > 0 {
            let t = exp(-haze * (1 - n))
            return c * t + airlight * (1 - t)
        }
        let t = max(exp(haze * (1 - n)), 0.2)
        let r = (c - airlight * (1 - t)) / t
        return SIMD3(max(r.x, 0), max(r.y, 0), max(r.z, 0))
    }
}

/// The depth passes over a picture, in plain Swift.
public enum DepthEffects {
    /// `rgb` (linear RGB Float triples, `width` × `height`) with the haze and lens blur `p` describes. `depth` is
    /// the map covering the frame `p` places the picture in, in that frame (after the lens correction, when there is
    /// one: `DepthRefine.refine`).
    public static func apply(rgb: [Float], width: Int, height: Int, depth: DepthMap, _ p: DepthParams) -> [SIMD3<Double>] {
        func pixel(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let i = 3 * (y * width + x)
            return SIMD3(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
        }
        let blurred = p.blurs ? gather(down(rgb: rgb, width: width, height: height, depth: depth, p), depth: depth, p) : nil
        let k = Double(p.scale)
        var out = [SIMD3<Double>](repeating: .zero, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (px, py) = (Double(x) + 0.5, Double(y) + 0.5)
                let n = p.nearness(depth, px, py)
                var c = p.hazed(pixel(x, y), n)
                if let blurred {
                    let b = blurred.sample(px / k / Double(blurred.width), py / k / Double(blurred.height))
                    let a = max(min(max(p.coc(n) / (2 * k), 0), 1), b.w)
                    c += (SIMD3(b.x, b.y, b.z) - c) * a
                }
                out[y * width + x] = c
            }
        }
        return out
    }

    /// A low-resolution picture: RGB and, after the gather, the share that came from nearer, blurred points.
    struct Small {
        var width: Int
        var height: Int
        var values: [SIMD4<Double>]

        /// Through a linear filter clamped at the edges, at `u`, `v` (0…1).
        @inline(__always) func sample(_ u: Double, _ v: Double) -> SIMD4<Double> {
            let x = u * Double(width) - 0.5, y = v * Double(height) - 0.5
            let fx = x.rounded(.down), fy = y.rounded(.down)
            let (tx, ty) = (x - fx, y - fy)
            let x0 = min(max(Int(fx), 0), width - 1), x1 = min(max(Int(fx) + 1, 0), width - 1)
            let y0 = min(max(Int(fy), 0), height - 1), y1 = min(max(Int(fy) + 1, 0), height - 1)
            let top = values[y0 * width + x0] * (1 - tx) + values[y0 * width + x1] * tx
            let bottom = values[y1 * width + x0] * (1 - tx) + values[y1 * width + x1] * tx
            return top * (1 - ty) + bottom * ty
        }
    }

    /// Pass 1, when blurring: the picture averaged down by `scale` each way, with the haze applied.
    static func down(rgb: [Float], width: Int, height: Int, depth: DepthMap, _ p: DepthParams) -> Small {
        let k = p.scale
        let (sw, sh) = ((width + k - 1) / k, (height + k - 1) / k)
        var out = [SIMD4<Double>](repeating: .zero, count: sw * sh)
        for sy in 0..<sh {
            for sx in 0..<sw {
                var acc = SIMD3<Double>(repeating: 0)
                var count = 0.0
                for j in 0..<k {
                    for i in 0..<k {
                        let (x, y) = (sx * k + i, sy * k + j)
                        guard x < width, y < height else { continue }
                        let o = 3 * (y * width + x)
                        acc += SIMD3(Double(rgb[o]), Double(rgb[o + 1]), Double(rgb[o + 2]))
                        count += 1
                    }
                }
                let n = p.nearness(depth, (Double(sx) + 0.5) * Double(k), (Double(sy) + 0.5) * Double(k))
                let c = p.hazed(acc / max(count, 1), n)
                out[sy * sw + sx] = SIMD4(c.x, c.y, c.z, 1)
            }
        }
        return Small(width: sw, height: sh, values: out)
    }

    /// Pass 2: the lens blur at low resolution, as a gather that stands in for scattering. Each sample on a
    /// golden-angle spiral over the largest disc counts if its own disc reaches this texel. A sample farther than
    /// this texel only reaches as far as this texel's own disc does, so a sharp subject doesn't take in the blurred
    /// background behind it; a nearer one reaches with its whole disc, so a blurred foreground spreads over what is
    /// behind it. Each sample weighs by the inverse of its disc's area, which spreads a point's light evenly over
    /// its disc: a bright point becomes a bright disc. The fourth value is the share of the result that came from
    /// nearer, blurred points, which the last pass uses to let a blurred foreground cover a sharp background.
    static func gather(_ small: Small, depth: DepthMap, _ p: DepthParams) -> Small {
        let k = Double(p.scale)
        let radius = p.maxCoc / k
        var out = small.values
        let samples = DepthParams.samples
        // The spiral, as the GPU's single precision makes it.
        let spiral: [SIMD2<Double>] = (0..<samples).map { i in
            let r = radius * ((Double(i) + 0.5) / Double(samples)).squareRoot()
            let a = Float(i) * DepthParams.goldenAngle
            return SIMD2(r * Double(cos(a)), r * Double(sin(a)))
        }
        let area = Double.pi * radius * radius / Double(samples)
        for y in 0..<small.height {
            for x in 0..<small.width {
                let centre = small.values[y * small.width + x]
                if radius < 0.5 {
                    out[y * small.width + x] = SIMD4(centre.x, centre.y, centre.z, 0)
                    continue
                }
                let (px, py) = (Double(x) + 0.5, Double(y) + 0.5)
                let nP = p.nearness(depth, px * k, py * k)
                let cP = p.coc(nP) / k
                let w0 = 1 / max(cP * cP, 1)
                var sum = SIMD3(centre.x, centre.y, centre.z) * w0
                var total = w0
                var front = 0.0
                for i in 0..<samples {
                    let r = radius * ((Double(i) + 0.5) / Double(samples)).squareRoot()
                    let (qx, qy) = (px + spiral[i].x, py + spiral[i].y)
                    let nQ = p.nearness(depth, qx * k, qy * k)
                    let cQ = p.coc(nQ) / k
                    let reach = nQ >= nP ? cQ : min(cQ, cP)
                    let cover = min(max(reach - r + 0.5, 0), 1)
                    if cover <= 0 { continue }
                    let w = area * cover / max(cQ * cQ, 1)
                    let s = small.sample(qx / Double(small.width), qy / Double(small.height))
                    sum += SIMD3(s.x, s.y, s.z) * w
                    total += w
                    if nQ > nP + 0.02, cQ > cP { front += w }
                }
                let c = sum / total
                out[y * small.width + x] = SIMD4(c.x, c.y, c.z, front / total)
            }
        }
        return Small(width: small.width, height: small.height, values: out)
    }
}
