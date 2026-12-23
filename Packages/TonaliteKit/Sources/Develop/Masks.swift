// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mask layers (Tonalité's DESIGN.md §15; `tonality_color::params::MaskAdjustment`, `Gradient`, `Stroke`,
// `tonality_color::color_range`, `shaders/develop/masks.wgsl`, `shaders/client/{brush,brush_composite,gradient}.wgsl`):
// a mask, painted with the brush, drawn as a gradient or selected by colour, and the light and colour it adds on top
// of the global edit where it is. Each value is added, weighted by the mask, to what the global edit does there:
// `ev = global.ev + Σ wₖ · maskₖ.ev`. No layers is exactly the global edit.
//
// The plain-Swift reference: `MaskRaster` makes a layer's mask (Masks.metal's `mask_layer` is the same arithmetic),
// `MaskParameters` turns the layers into what the develop step adds at a pixel (`MaskMix`), which `Develop.apply`
// takes. The masks are placed on the picture before the lens correction, and the develop reads the picture after it:
// with a correction that moves the picture, `MaskRaster.render` makes each mask in the corrected frame, reading the
// gradient, the strokes and a model's mask where the lens reads the picture (the green channel's geometry, no
// vignetting: the web's `shaders/client/lens_mask.wgsl`, driven by `editor.svelte.ts`'s `maskLens` and
// `layerTexture`, and `crates/engine/src/brush.rs`). A colour range is not moved: it is judged on the frame being
// developed. A layer on a model's mask (the subject, the sky…) reads the photo's `ModelMask` of that name, which the app
// makes (Vision, the photo's own mattes) and the engine never stores. A layer's own curve comes after the global
// curve (`layer_curves`), its colour mixer is added to the global one's bands, and its sharpness and noise reduction
// are added to the global Detail amounts (`DetailStrength`, Detail.swift; the web's `detail/strength.wgsl`). Not yet
// here, from the web: a depth layer's band (`range`), a colour range kept to skin (`within`), a layer's edge.

import ColorScience
import Foundation

/// One mask layer: which mask, and what it adds where the mask is.
public struct MaskLayer: Codable, Sendable, Hashable {
    /// Which mask: `brush` (only its strokes), `gradient` (`gradient`'s shape), `color` (`color`'s range), or a mask a
    /// model makes (`subject`, `sky`, …), which this version keeps but does not render.
    public var mask: String
    /// Apply to everything the mask leaves out.
    public var invert = false
    /// How much of the mask applies, 0…100.
    public var amount = 100.0
    /// Stops, added to the global exposure.
    public var exposure = 0.0
    /// −100…100 each.
    public var contrast = 0.0
    public var saturation = 0.0
    /// Warmer (+) or cooler (−), more magenta (+) or green (−), relative to the global white balance; −100…100.
    public var temperature = 0.0
    public var tint = 0.0
    /// −100…100, as the global sliders: they move this layer's white and black points from the global ones.
    public var whites = 0.0
    public var blacks = 0.0
    /// −100…100: sharpening, and luminance noise reduction, added to the global Detail amounts where the mask is
    /// (`DetailStrength`).
    public var sharpness = 0.0
    public var noise = 0.0
    /// A curve over display-encoded values, applied after the global curve where the mask is. Highlights and Shadows
    /// move its points at 75 % and 25 % (`highlights`, `shadows`). Empty is none.
    public var curve: [CurvePoint] = []
    /// Colour mixer values added to the global ones where the mask is.
    public var mixer = Mixer()
    /// A gradient layer's shape; nil for any other kind.
    public var gradient: MaskGradient?
    /// A colour-range layer's colours; nil for any other kind.
    public var color: ColorRange?
    /// Brush strokes over the mask, in the order they were painted.
    public var strokes: [Stroke] = []
    /// The mask's edge blurred and thresholded again (`MaskEdge`), after the shape, the colours and the strokes; nil
    /// is the edge as made.
    public var edge: MaskEdge?
    /// Only where a model's mask lies in this band (`MaskRange`): a band of distance, for a depth layer; nil is the
    /// mask as it is. Before the strokes, so painting still adds to or takes from what the band selects.
    public var range: MaskRange?

    public static let brush = "brush"
    public static let gradientKind = "gradient"
    public static let colorKind = "color"
    /// The most layers an edit renders (`MAX_MASKS`).
    public static let maxLayers = 8

    public init(mask: String) { self.mask = mask }

    /// A new layer of a kind, as the web's Add starts it (`addMask`): a linear gradient darkening the sky from the
    /// top, a radial one in the middle of the frame, a colour range on skin tones.
    public static func new(_ kind: NewKind) -> MaskLayer {
        switch kind {
        case .brush: return MaskLayer(mask: brush)
        case .linear:
            var m = MaskLayer(mask: gradientKind)
            m.gradient = .linear(from: [0.5, 0.2], to: [0.5, 0.55])
            return m
        case .radial:
            var m = MaskLayer(mask: gradientKind)
            m.gradient = .radial(centre: [0.5, 0.5], axes: [0.25, 0.18], angle: 0, feather: 50)
            return m
        case .color:
            var m = MaskLayer(mask: colorKind)
            m.color = ColorRange()
            return m
        }
    }

    public enum NewKind: String, CaseIterable, Sendable {
        case brush, linear, radial, color

        public var label: String {
            switch self {
            case .brush: "Brush"
            case .linear: "Linear gradient"
            case .radial: "Radial gradient"
            case .color: "Colour range"
            }
        }
    }

    /// Whether this version renders it without a model's mask: a brush, a gradient with its shape, or a colour range.
    public var renders: Bool {
        mask == Self.brush || (mask == Self.gradientKind && gradient != nil) || mask == Self.colorKind
    }

    /// The masks models make (the web's `MASK_NAMES`, in its order): a layer on one renders where the photo has it.
    public static let modelNames = ["subject", "skin", "face-skin", "body-skin", "hair", "clothes", "depth", "sky"]

    /// A person's own mask, `person-1`, `person-2`… (the server's add-on `segment-sam21`, its S-26; the web's
    /// `maskLabel`): its number, from 1, or nil for any other name.
    public static func person(_ name: String) -> Int? {
        guard name.hasPrefix("person-") else { return nil }
        let digits = name.dropFirst("person-".count)
        guard let first = digits.first, first != "0", digits.allSatisfy({ $0.isASCII && $0.isNumber }), digits.count <= 4 else { return nil }
        return Int(digits)
    }

    /// A mask a model makes (`modelNames`), or a person's (the server's `is_model_mask`).
    public static func isModelMask(_ name: String) -> Bool { modelNames.contains(name) || person(name) != nil }

    /// `names` that models make, in the web's order: the people's after clothes (largest first, as the server lists
    /// them), then depth and sky.
    public static func ordered(_ names: some Sequence<String>) -> [String] {
        let all = Set(names)
        let people = all.compactMap { n in person(n).map { (n, $0) } }.sorted { $0.1 < $1.1 }.map(\.0)
        let before = ["subject", "skin", "face-skin", "body-skin", "hair", "clothes"]
        return before.filter(all.contains) + people + ["depth", "sky"].filter(all.contains)
    }

    /// Whether this version renders it, with the photo's model masks named `models` (a depth layer's is the photo's
    /// depth map, `ModelMask(depth:)`).
    public func renders(models: Set<String>) -> Bool {
        renders || (Self.isModelMask(mask) && models.contains(mask))
    }

    /// The model's mask this layer needs from the photo, apart from depth (the photo's own map): a layer on one, or a
    /// colour range kept to one (`ColorRange.within`).
    public var modelMask: String? {
        if mask == Self.colorKind { return color?.within }
        return mask != "depth" && Self.isModelMask(mask) ? mask : nil
    }

    /// "Brush", "Not linear gradient", … as the web names a layer (`MasksPanel`'s `label`), less the number.
    public var kindLabel: String {
        switch mask {
        case Self.brush: "Brush"
        case Self.gradientKind: gradient?.kind == .radial ? "Radial gradient" : "Linear gradient"
        case Self.colorKind: "Colour range"
        case "subject": "Subject"
        case "sky": "Sky"
        case "skin": "Skin"
        case "face-skin": "Face skin"
        case "body-skin": "Body skin"
        case "hair": "Hair"
        case "clothes": "Clothes"
        case "depth": "Depth"
        default: Self.person(mask).map { "Person \($0)" } ?? mask
        }
    }

    /// Whether any adjustment moves anything: a layer at its defaults adds nothing.
    public var adjusts: Bool {
        exposure != 0 || contrast != 0 || saturation != 0 || temperature != 0 || tint != 0 || whites != 0 || blacks != 0
            || sharpness != 0 || noise != 0 || hasCurve || !mixer.isZero
            || (color.map { $0.uniformityHue > 0 || $0.uniformitySaturation > 0 } ?? false)
    }

    /// Whether the layer has a curve that does something (`has_curve`): not empty, and not the two ends alone.
    public var hasCurve: Bool { !curve.isEmpty && curve != CurvePoint.identity }

    /// Where Shadows and Highlights sit on a layer's curve (the web's `CURVE_ANCHORS`), and how far ±100 moves them.
    public static let shadowsAnchor = 0.25
    public static let highlightsAnchor = 0.75
    static let anchorRange = 0.15

    /// Highlights as the layer's curve holds it: its point at 75 %, ±100 being ±0.15 (the web's `curvePointOffset`,
    /// `withCurvePoint`; web/src/lib/state/edit-view.ts). 0 takes the point away.
    public var highlights: Double {
        get { Self.offset(curve, at: Self.highlightsAnchor) }
        set { curve = Self.with(curve, at: Self.highlightsAnchor, newValue) }
    }

    /// Shadows as the layer's curve holds it: its point at 25 %.
    public var shadows: Double {
        get { Self.offset(curve, at: Self.shadowsAnchor) }
        set { curve = Self.with(curve, at: Self.shadowsAnchor, newValue) }
    }

    /// Whether a curve's point is Shadows' or Highlights' (the web's `isAnchor`).
    public static func isAnchor(_ x: Double) -> Bool { abs(x - shadowsAnchor) < 1e-6 || abs(x - highlightsAnchor) < 1e-6 }

    static func offset(_ curve: [CurvePoint], at x: Double) -> Double {
        guard let p = curve.first(where: { abs($0.x - x) < 1e-6 }) else { return 0 }
        // Rounded, so a slider's value comes back as it was set.
        return ((p.y - x) / anchorRange * 100 * 1e6).rounded() / 1e6
    }

    /// `curve` with the point at `x` set to `v` (−100…100); a curve left doing nothing is no curve at all, as the
    /// web stores it.
    static func with(_ curve: [CurvePoint], at x: Double, _ v: Double) -> [CurvePoint] {
        let rest = curve.filter { abs($0.x - x) >= 1e-6 }
        var out = rest
        if v != 0 {
            out = (rest.isEmpty ? CurvePoint.identity : rest) + [CurvePoint(x, min(max(x + v / 100 * anchorRange, 0), 1))]
            out.sort { $0.x < $1.x }
        }
        return out == CurvePoint.identity ? [] : out
    }

    enum CodingKeys: String, CodingKey {
        case mask, invert, amount, exposure, contrast, saturation, temperature, tint, whites, blacks, sharpness, noise
        case curve, mixer, gradient, color, strokes, edge, range
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mask = try c.decode(String.self, forKey: .mask)
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 100
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
        sharpness = try c.decodeIfPresent(Double.self, forKey: .sharpness) ?? 0
        noise = try c.decodeIfPresent(Double.self, forKey: .noise) ?? 0
        curve = try c.decodeIfPresent([CurvePoint].self, forKey: .curve) ?? []
        mixer = try c.decodeIfPresent(Mixer.self, forKey: .mixer) ?? Mixer()
        gradient = try c.decodeIfPresent(MaskGradient.self, forKey: .gradient)
        color = try c.decodeIfPresent(ColorRange.self, forKey: .color)
        strokes = try c.decodeIfPresent([Stroke].self, forKey: .strokes) ?? []
        edge = try c.decodeIfPresent(MaskEdge.self, forKey: .edge)
        range = try c.decodeIfPresent(MaskRange.self, forKey: .range)
    }
}

/// A band of a model's mask (Tonalité's `MaskRange`, crates/color/src/params.rs, and `in_range` in
/// shaders/client/brush_composite.wgsl): 1 between `from` and `to` (0…100 of the mask; for depth, 0 the farthest and
/// 100 the nearest, either order), fading to 0 over `feather` beyond each end.
public struct MaskRange: Codable, Sendable, Hashable {
    public var from: Double
    public var to: Double
    public var feather: Double

    public init(from: Double, to: Double, feather: Double) {
        (self.from, self.to, self.feather) = (from, to, feather)
    }

    /// The band as the shader takes it (`MaskRange::uniform`): low and high ends and the feather, 0…1.
    public var uniform: SIMD3<Double> {
        let a = min(max(from, 0), 100), b = min(max(to, 0), 100)
        return SIMD3(min(a, b) / 100, max(a, b) / 100, min(max(feather, 0), 100) / 100)
    }

    /// How much of the mask's value `v` (0…1) the band keeps.
    public func weight(_ v: Double) -> Double {
        let u = uniform
        let f = max(u.z, 1e-4)
        return smoothstep(u.x - f, u.x, v) * (1 - smoothstep(u.y, u.y + f, v))
    }
}

/// A layer's edge (Tonalité's `MaskEdge`, crates/color/src/params.rs, and `shaders/client/mask_edge.wgsl`; its
/// DESIGN.md §15, "Mask edges"): the mask blurred over `width` and thresholded again, which moves the edge by `shift`
/// and softens it by `feather`. The blur runs where its radius is at most 16 texels: the mask averaged down, blurred
/// across then down by a Gaussian, and read back at full size through the threshold's ramp (`plan`, `apply`; the
/// Metal is `MaskKernel`'s edge passes).
public struct MaskEdge: Codable, Sendable, Hashable {
    /// 0–100: how far the edge reaches, up to `maxShare` of the long edge.
    public var width = 20.0
    /// 0–100: how soft it is across that width; 0 is a crisp edge, only moved and smoothed.
    public var feather = 100.0
    /// −100–100: the edge pushed inward (−) or outward (+), within the width.
    public var shift = 0.0

    /// The widest an edge reaches, as a fraction of the mask's long edge (`MAX_EDGE`).
    public static let maxShare = 0.05

    public init(width: Double = 20, feather: Double = 100, shift: Double = 0) {
        (self.width, self.feather, self.shift) = (width, feather, shift)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 20
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 100
        shift = try c.decodeIfPresent(Double.self, forKey: .shift) ?? 0
    }

    /// The passes for a mask of some size (`EdgePlan`): averaged down by `scale` into `small`, blurred over `radius`
    /// texels of that, then thresholded at `threshold` with a ramp `ramp` wide.
    public struct Plan: Sendable, Equatable {
        public var scale: Int
        public var small: (width: Int, height: Int)
        public var radius: Double
        public var threshold: Double
        public var ramp: Double

        public static func == (a: Plan, b: Plan) -> Bool {
            a.scale == b.scale && a.small == b.small && a.radius == b.radius && a.threshold == b.threshold && a.ramp == b.ramp
        }
    }

    /// The passes for a mask `width` × `height` big; nil when the edge reaches less than half a pixel.
    public func plan(width w: Int, height h: Int) -> Plan? {
        let reach = min(max(width, 0), 100) / 100 * Self.maxShare * Double(max(w, h))
        guard reach >= 0.5 else { return nil }
        let scale = max(Int((reach / 16).rounded(.up)), 1)
        return Plan(
            scale: scale, small: ((w + scale - 1) / scale, (h + scale - 1) / scale), radius: Double(Float(reach / Double(scale))),
            threshold: Double(Float(0.5 - min(max(shift, -100), 100) / 100 * 0.45)),
            ramp: Double(Float(max(min(max(feather, 0), 100) / 100, 0.02))))
    }

    /// `m` (`width` × `height`, row by row) with this edge; `m` itself when the edge is too narrow to show.
    public func apply(_ m: [Double], width w: Int, height h: Int) -> [Double] {
        guard let plan = plan(width: w, height: h) else { return m }
        let (sw, sh) = plan.small
        let k = plan.scale
        // Averaged down.
        var a = [Double](repeating: 0, count: sw * sh)
        for y in 0..<sh {
            for x in 0..<sw {
                var sum = 0.0, n = 0.0
                for j in 0..<k {
                    for i in 0..<k {
                        let px = x * k + i, py = y * k + j
                        if px < w, py < h { sum += m[py * w + px]; n += 1 }
                    }
                }
                a[y * sw + x] = sum / max(n, 1)
            }
        }
        // A Gaussian across, then down: sigma is half the radius.
        let reach = Int(plan.radius.rounded(.up))
        let sigma = max(plan.radius * 0.5, 0.5)
        let weights = (-reach...reach).map { t in exp(-0.5 * Double(t * t) / (sigma * sigma)) }
        func blur(_ src: [Double], across: Bool) -> [Double] {
            var out = src
            for y in 0..<sh {
                for x in 0..<sw {
                    var sum = 0.0, total = 0.0
                    for t in -reach...reach {
                        let px = across ? min(max(x + t, 0), sw - 1) : x
                        let py = across ? y : min(max(y + t, 0), sh - 1)
                        let wt = weights[t + reach]
                        sum += src[py * sw + px] * wt
                        total += wt
                    }
                    out[y * sw + x] = sum / total
                }
            }
            return out
        }
        a = blur(blur(a, across: true), across: false)
        // Read back at full size through the ramp around the threshold.
        let half = max(plan.ramp * 0.5, 0.001)
        var out = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let uv = SIMD2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                let v = MaskRaster.sample(a, width: sw, height: sh, at: uv)
                out[y * w + x] = smoothstep(plan.threshold - half, plan.threshold + half, v)
            }
        }
        return out
    }
}

/// A gradient layer's shape (`tonality_color::params::Gradient`), in the photo as shown. The weight falls linearly
/// with position across the transition: a soft graduated neutral-density filter's density.
public struct MaskGradient: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case linear, radial }
    public var kind: Kind
    /// Linear: full weight at and before `from`, none at and beyond `to`; `[x, y]` as fractions of the photo's width
    /// and height.
    public var from: [Double] = [0.5, 0.2]
    public var to: [Double] = [0.5, 0.55]
    /// Radial: full inside an ellipse, fading to none at its edge. `centre` as fractions of width and height; `axes`
    /// the two semi-axes as fractions of the long edge; `angle` the first axis's direction, degrees clockwise from
    /// horizontal; `feather` 0…100, how much of the radius the fade takes (0 is a hard edge).
    public var centre: [Double] = [0.5, 0.5]
    public var axes: [Double] = [0.25, 0.18]
    public var angle = 0.0
    public var feather = 50.0

    public static func linear(from: [Double], to: [Double]) -> MaskGradient {
        var g = MaskGradient(kind: .linear)
        (g.from, g.to) = (from, to)
        return g
    }

    public static func radial(centre: [Double], axes: [Double], angle: Double, feather: Double) -> MaskGradient {
        var g = MaskGradient(kind: .radial)
        (g.centre, g.axes, g.angle, g.feather) = (centre, axes, angle, feather)
        return g
    }

    public init(kind: Kind) { self.kind = kind }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        from = try c.decodeIfPresent([Double].self, forKey: .from) ?? [0.5, 0.2]
        to = try c.decodeIfPresent([Double].self, forKey: .to) ?? [0.5, 0.55]
        centre = try c.decodeIfPresent([Double].self, forKey: .centre) ?? [0.5, 0.5]
        axes = try c.decodeIfPresent([Double].self, forKey: .axes) ?? [0.25, 0.18]
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? 0
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 50
    }

    /// The shape in a target's pixels (`Gradient::uniform`): linear, `a` = from, to; radial, `a.xy` the centre, `b`
    /// the two semi-axes as vectors, `inner` the share of the radius inside which the weight is full.
    public struct Pixels: Sendable, Equatable {
        public var radial: Bool
        public var inner: Double
        public var a: SIMD4<Double>
        public var b: SIMD4<Double>
    }

    /// In a target of `width` × `height` pixels covering the photo as shown.
    public func pixels(width: Int, height: Int) -> Pixels {
        let (w, h) = (Double(max(width, 1)), Double(max(height, 1)))
        func px(_ p: [Double]) -> SIMD2<Double> { SIMD2(p[0] * w, p[1] * h) }
        switch kind {
        case .linear:
            let (f, t) = (px(from), px(to))
            return Pixels(radial: false, inner: 0, a: SIMD4(f.x, f.y, t.x, t.y), b: .zero)
        case .radial:
            let long = max(w, h)
            let r = angle * .pi / 180
            let (s, c) = (sin(r), cos(r))
            let o = px(centre)
            // The two semi-axes' ends, in pixels: a fraction of the long edge along each direction.
            let ea = SIMD2(max(axes[0], 1e-6) * long * c, max(axes[0], 1e-6) * long * s)
            let eb = SIMD2(max(axes[1], 1e-6) * long * -s, max(axes[1], 1e-6) * long * c)
            return Pixels(
                radial: true, inner: 1 - min(max(feather, 0), 100) / 100, a: SIMD4(o.x, o.y, 0, 0),
                b: SIMD4(ea.x, ea.y, eb.x, eb.y))
        }
    }

    /// The weight at a point of the target, in its pixels (`Gradient::weight`).
    public static func weight(_ p: Pixels, at q: SIMD2<Double>) -> Double {
        if !p.radial {
            let d = SIMD2(p.a.z - p.a.x, p.a.w - p.a.y)
            let t = ((q.x - p.a.x) * d.x + (q.y - p.a.y) * d.y) / max(d.x * d.x + d.y * d.y, 1e-12)
            return 1 - min(max(t, 0), 1)
        }
        let v = SIMD2(q.x - p.a.x, q.y - p.a.y)
        func proj(_ ax: SIMD2<Double>) -> Double { (v.x * ax.x + v.y * ax.y) / max(ax.x * ax.x + ax.y * ax.y, 1e-12) }
        let pa = proj(SIMD2(p.b.x, p.b.y)), pb = proj(SIMD2(p.b.z, p.b.w))
        let r = (pa * pa + pb * pb).squareRoot()
        if p.inner >= 1 { return r <= 1 ? 1 : 0 }
        return min(max(1 - (r - p.inner) / (1 - p.inner), 0), 1)
    }
}

/// One brush stroke on a mask (`Stroke`), in the photo as shown.
public struct Stroke: Codable, Sendable, Hashable {
    /// Take the mask away instead of painting it in.
    public var erase = false
    /// The brush's radius, as a fraction of the photo's long edge.
    public var radius = 0.05
    /// 0 is a hard edge; 1 fades from the centre out.
    public var feather = 0.5
    /// How much one stroke lays down, 0…1; painting over it again adds more.
    public var flow = 1.0
    /// The path, `[x, y]` as fractions of the photo's width and height. One point is a dab.
    public var points: [[Double]] = []

    public init(erase: Bool = false, radius: Double = 0.05, feather: Double = 0.5, flow: Double = 1, points: [[Double]] = []) {
        (self.erase, self.radius, self.feather, self.flow, self.points) = (erase, radius, feather, flow, points)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        erase = try c.decodeIfPresent(Bool.self, forKey: .erase) ?? false
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 0.05
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0.5
        flow = try c.decodeIfPresent(Double.self, forKey: .flow) ?? 1
        points = try c.decodeIfPresent([[Double]].self, forKey: .points) ?? []
    }

    /// The brush's settings as the panel sets them, each 0…100 (`brushStroke`): size is a radius from 0.3 % to 25 %
    /// of the long edge, evenly in ratio.
    public static func radius(size: Double) -> Double { 0.003 * pow(0.25 / 0.003, min(max(size, 0), 100) / 100) }

    /// A stroke as the brush lays it down (`brushStroke`): size 0…100 as `radius(size:)`, feather and flow in %.
    public init(erase: Bool, size: Double, feather: Double, flow: Double) {
        self.init(erase: erase, radius: Self.radius(size: size), feather: feather / 100, flow: flow / 100)
    }

    /// The stroke as the edit keeps it (the web's `endStroke`): its path simplified to within a tenth of the radius
    /// (at least half a pixel) in a `width` × `height` picture, and every number rounded to four decimals.
    public func saved(width: Int, height: Int) -> Stroke {
        let (w, h) = (Double(max(width, 1)), Double(max(height, 1)))
        let round = { (v: Double) in (v * 1e4).rounded() / 1e4 }
        let inPixels = points.filter { $0.count == 2 }.map { SIMD2($0[0] * w, $0[1] * h) }
        let kept = Self.simplify(inPixels, tolerance: max(0.5, radius * max(w, h) * 0.1))
        return Stroke(
            erase: erase, radius: round(radius), feather: round(feather), flow: round(flow),
            points: kept.map { [round($0.x / w), round($0.y / h)] })
    }

    /// Ramer–Douglas–Peucker (the web's `simplify`, gpu/brush.ts): the fewest points within `tolerance` of the path.
    public static func simplify(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard points.count >= 3 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (a, b) = stack.popLast() {
            let (pa, pb) = (points[a], points[b])
            let len = ((pb.x - pa.x) * (pb.x - pa.x) + (pb.y - pa.y) * (pb.y - pa.y)).squareRoot()
            var worst = -1.0
            var at = -1
            for i in (a + 1)..<max(b, a + 1) {
                let p = points[i]
                let d = len < 1e-12
                    ? ((p.x - pa.x) * (p.x - pa.x) + (p.y - pa.y) * (p.y - pa.y)).squareRoot()
                    : abs((pb.x - pa.x) * (pa.y - p.y) - (pa.x - p.x) * (pb.y - pa.y)) / len
                if d > worst { (worst, at) = (d, i) }
            }
            if worst > tolerance {
                keep[at] = true
                stack.append((a, at))
                stack.append((at, b))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    /// The stroke in a target's pixels: its segments (a dab is a segment from a point to itself), radius, feather
    /// and flow (`stroke_px`).
    public func pixels(width: Int, height: Int) -> (segments: [SIMD4<Double>], radius: Double, feather: Double, flow: Double) {
        let (w, h) = (Double(width), Double(height))
        let p = points.filter { $0.count == 2 }.map { SIMD2($0[0] * w, $0[1] * h) }
        let segments: [SIMD4<Double>] = switch p.count {
        case 0: []
        case 1: [SIMD4(p[0].x, p[0].y, p[0].x, p[0].y)]
        default: (1..<p.count).map { SIMD4(p[$0 - 1].x, p[$0 - 1].y, p[$0].x, p[$0].y) }
        }
        return (segments, max(radius, 0) * max(w, h), min(max(feather, 0), 1), min(max(flow, 0), 1))
    }

    /// The stroke's coverage at a point (`client/brush.wgsl`): its flow, falling to none over the edge, the most of
    /// any segment's, so a stroke lays down its flow once however its segments overlap.
    public static func coverage(
        _ s: (segments: [SIMD4<Double>], radius: Double, feather: Double, flow: Double), at q: SIMD2<Double>
    ) -> Double {
        var d = Double.infinity
        for seg in s.segments {
            let a = SIMD2(seg.x, seg.y), ab = SIMD2(seg.z - seg.x, seg.w - seg.y)
            let t = min(max(((q.x - a.x) * ab.x + (q.y - a.y) * ab.y) / max(ab.x * ab.x + ab.y * ab.y, 1e-8), 0), 1)
            let e = q - (a + ab * t)
            d = min(d, (e.x * e.x + e.y * e.y).squareRoot())
        }
        if d == .infinity { return 0 }
        // At least a pixel of edge however hard the brush, so its outline is antialiased at every size.
        let inner = min(s.radius * (1 - s.feather), s.radius - 1)
        return s.flow * (1 - smoothstep(inner, s.radius, d))
    }
}

/// A colour-range layer's colours (`tonality_color::color_range::ColorRange`): a hue sector with a saturation band and
/// a soft edge, judged in OKLab after the edit's white balance, before its exposure.
public struct ColorRange: Codable, Sendable, Hashable {
    /// The sector's centre, OKLab hue in degrees, and its full width.
    public var hue = 55.0
    public var width = 40.0
    /// Saturation (OKLab chroma over lightness, 0…100 for 0…0.5) from and to.
    public var saturation: [Double] = [8, 60]
    /// The soft edge beyond each limit: degrees of hue, and as many saturation points.
    public var feather = 10.0
    /// 0…100: how far the hue, and the saturation, of what the range selects are pulled toward its centre.
    public var uniformityHue = 0.0
    public var uniformitySaturation = 0.0
    /// Only within this model's mask (`skin`: "On skin", for people); nil is anywhere. The selection is multiplied by
    /// that mask; without it the layer selects nothing, as a layer on a model's mask weighs nothing without it.
    public var within: String?

    /// Below this OKLab lightness (about 0.8 % linear) a pixel's hue is mostly noise: it is not selected.
    static let dark = 0.2

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 55
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 40
        saturation = try c.decodeIfPresent([Double].self, forKey: .saturation) ?? [8, 60]
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 10
        uniformityHue = try c.decodeIfPresent(Double.self, forKey: .uniformityHue) ?? 0
        uniformitySaturation = try c.decodeIfPresent(Double.self, forKey: .uniformitySaturation) ?? 0
        within = try c.decodeIfPresent(String.self, forKey: .within)
    }

    /// OKLab lightness, chroma and hue (degrees, 0…360) of linear Rec. 2020 light, through linear sRGB clipped at 0 as
    /// the web judges it (`oklch` of `to_srgb`).
    public static func lch(_ rec2020: RGB) -> RGB {
        let srgb = toSRGB * rec2020
        let clipped = RGB(max(srgb.x, 0), max(srgb.y, 0), max(srgb.z, 0))
        let lab = OKLab.from(fromSRGB * clipped)
        var h = atan2(lab.z, lab.y) * 180 / .pi
        if h < 0 { h += 360 }
        return RGB(lab.x, (lab.y * lab.y + lab.z * lab.z).squareRoot(), h)
    }

    static let toSRGB = RGBColorSpace.rec2020.conversion(to: .sRGB)
    static let fromSRGB = RGBColorSpace.sRGB.conversion(to: .rec2020)

    /// How much one colour (OKLab lightness, chroma, hue) is in the range, 0…1 (`color_range::weight`).
    public func weight(_ lch: RGB) -> Double {
        let (l, c, h) = (lch.x, lch.y, lch.z)
        if l < Self.dark { return 0 }
        let f = max(feather, 0.5)
        let half = min(max(width / 2, 0), 180)
        var d = (h - hue + 540).truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        d = abs(d - 180)
        let wh = 1 - smoothstep(half, half + f, d)
        let sat = min(c / l * 200, 200)
        let (lo, hi) = (saturation[0], saturation[1])
        let ws = smoothstep(lo - f, lo, sat) * (1 - smoothstep(hi, hi + f, sat))
        return wh * ws
    }

    /// The uniformity the develop applies (`ColorRange::uniformity`): the pulls 0…1, the centre's hue in radians and
    /// its saturation as OKLab chroma over lightness. Zero for none.
    public var uniformity: SIMD4<Double> {
        let (h, s) = (min(max(uniformityHue, 0), 100), min(max(uniformitySaturation, 0), 100))
        if h == 0, s == 0 { return .zero }
        var centre = hue.truncatingRemainder(dividingBy: 360)
        if centre < 0 { centre += 360 }
        return SIMD4(h / 100, s / 100, centre * .pi / 180, (saturation[0] + saturation[1]) / 2 / 200)
    }
}

/// A layer's mask over a target covering the whole photo as shown, one value a pixel, 0…1: the kind's base (none for
/// a brush, the gradient's shape, the colour range's selection), then each stroke painted on or erased from it
/// (`client/brush_composite.wgsl`).
public enum MaskRaster {
    /// The long edge masks are made at: sampled through a linear filter by the develop step, at any size.
    public static let longEdge = 2048

    /// The size of a frame's masks: the frame's own when smaller.
    public static func size(frameWidth: Int, frameHeight: Int) -> (width: Int, height: Int) {
        let long = max(frameWidth, frameHeight, 1)
        if long <= longEdge { return (max(frameWidth, 1), max(frameHeight, 1)) }
        let k = Double(longEdge) / Double(long)
        return (max(Int((Double(frameWidth) * k).rounded()), 1), max(Int((Double(frameHeight) * k).rounded()), 1))
    }

    /// The lens correction as a frame's masks take it (`size(frameWidth:frameHeight:)` pixels): nil when it leaves the
    /// picture where it is (none, or vignetting alone), and the masks with it.
    public static func lens(_ effective: LensModel.Effective?, center: SIMD2<Double>, frameWidth: Int, frameHeight: Int) -> LensModel.Params? {
        guard let effective, effective.moves else { return nil }
        let s = size(frameWidth: frameWidth, frameHeight: frameHeight)
        return LensModel.Params(effective, center: center, frame: SIMD2(s.width, s.height))
    }

    /// `layer`'s mask at `width` × `height`, over the frame being developed. `colour`: that frame at a target pixel,
    /// linear Rec. 2020 after the edit's white balance (a colour range's selection reads it; nil selects nothing).
    /// `model`: the photo's mask the layer names, for a layer on a model's mask (nil: the layer weighs nothing).
    /// `lens`: the correction the frame went through, for a frame this size (`lens(_:center:frameWidth:frameHeight:)`):
    /// the gradient, the strokes and the model's mask, placed on the picture before the lens, are read where the lens
    /// reads the picture, so they stay on what they were drawn over. Nil: the frame is the picture as decoded.
    public static func render(
        _ layer: MaskLayer, width: Int, height: Int, colour: ((Int, Int) -> RGB)? = nil, model: ModelMask? = nil,
        lens: LensModel.Params? = nil
    ) -> [Double] {
        var out = [Double](repeating: 0, count: width * height)
        let onModel = model != nil && layer.renders(models: [layer.mask])
        guard layer.renders || onModel else { return out }
        let shape = layer.gradient.map { $0.pixels(width: width, height: height) }
        let strokes = layer.strokes.map { (erase: $0.erase, px: $0.pixels(width: width, height: height)) }
        for y in 0..<height {
            for x in 0..<width {
                let pixel = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
                // Where this pixel of the frame is in the picture before the lens.
                let q = lens?.sources(pixel).green ?? pixel
                var b = 0.0
                if layer.mask == MaskLayer.gradientKind, let shape {
                    b = MaskGradient.weight(shape, at: q)
                } else if layer.mask == MaskLayer.colorKind, let range = layer.color, let colour {
                    b = range.weight(ColorRange.lch(colour(x, y)))
                    // Kept to a model's mask (skin), read where it was made, before the lens.
                    if range.within != nil {
                        b *= model.map { min(max($0.sample(at: SIMD2(q.x / Double(width), q.y / Double(height))), 0), 1) } ?? 0
                    }
                } else if onModel, let model {
                    b = min(max(model.sample(at: SIMD2(q.x / Double(width), q.y / Double(height))), 0), 1)
                    if let range = layer.range { b = range.weight(b) }
                }
                for s in strokes {
                    let c = Stroke.coverage(s.px, at: q)
                    b = s.erase ? b * (1 - c) : b + (1 - b) * c
                }
                out[y * width + x] = b
            }
        }
        // The edge last, over the shape, the colours and the strokes.
        return layer.edge?.apply(out, width: width, height: height) ?? out
    }

    /// A mask read at a point of the frame, as fractions of its width and height: bilinear between the texels'
    /// centres, clamped to the edge (the develop step's linear sampler).
    public static func sample(_ m: [Double], width: Int, height: Int, at uv: SIMD2<Double>) -> Double {
        let fx = min(max(uv.x * Double(width) - 0.5, 0), Double(width - 1))
        let fy = min(max(uv.y * Double(height) - 0.5, 0), Double(height - 1))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let tx = fx - Double(x0), ty = fy - Double(y0)
        let top = m[y0 * width + x0] * (1 - tx) + m[y0 * width + x1] * tx
        let bottom = m[y1 * width + x0] * (1 - tx) + m[y1 * width + x1] * tx
        return top * (1 - ty) + bottom * ty
    }
}

/// A mask a model made for the photo (the subject, the sky, skin, hair): grey over the whole photo as shown, before
/// the lens correction (a layer on it moves it through the correction, `MaskRaster.render`), at any size; a layer
/// reads it through a linear filter. Eight bits a pixel, as Tonalité's
/// server sends its masks (a grey PNG): plenty for a matte, and four of them at 2048 px are 12 MB.
public struct ModelMask: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// Row by row from the top, 0 (none) to 255 (all).
    public let values: [UInt8]

    public init(width: Int, height: Int, values: [UInt8]) {
        precondition(values.count == width * height, "a model mask has a value a pixel")
        (self.width, self.height, self.values) = (width, height, values)
    }

    /// A depth layer's mask: the photo's depth map (`DepthMap`), nearness at eight bits, 255 the nearest, as the
    /// server's depth mask is.
    public init(depth: DepthMap) {
        self.init(width: depth.width, height: depth.height, values: depth.nearness.map {
            UInt8((min(max(Double($0), 0), 1) * 255).rounded())
        })
    }

    /// The depth map a depth mask holds: the reverse of `init(depth:)`, nearness from its eight bits. Your server's
    /// depth mask, as the depth of a photo without its own (Lens blur, haze by distance).
    public var depth: DepthMap {
        DepthMap(width: width, height: height, nearness: values.map { Float($0) / 255 })
    }

    /// The mask at a point of the frame, as fractions of its width and height: bilinear between the texels' centres,
    /// clamped to the edge (the mask kernel's linear sampler).
    public func sample(at uv: SIMD2<Double>) -> Double {
        let fx = min(max(uv.x * Double(width) - 0.5, 0), Double(width - 1))
        let fy = min(max(uv.y * Double(height) - 0.5, 0), Double(height - 1))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let tx = fx - Double(x0), ty = fy - Double(y0)
        let v = { (x: Int, y: Int) in Double(values[y * width + x]) / 255 }
        return (v(x0, y0) * (1 - tx) + v(x1, y0) * tx) * (1 - ty) + (v(x0, y1) * (1 - tx) + v(x1, y1) * tx) * ty
    }
}

/// What one layer adds at full weight, worked out once per recipe (`MaskLayer` in the web's uniform).
public struct MaskLayerParameters: Sendable, Equatable {
    /// White balance as gains in Bradford cone space, relative to the global one.
    public var cone: RGB
    /// Stops added to the exposure.
    public var ev: Double
    /// −1…1 each.
    public var contrast: Double
    public var saturation: Double
    /// 0…1, and whether to invert the mask.
    public var amount: Double
    public var invert: Bool
    /// The tone map's parameters at full weight, less the global ones: a RAW's black and white points, the toe's
    /// steepness and pivot, and the shoulder's white; a developed file's levels and knee. The steepness moves only
    /// with a stock (`tone_params` in crates/color/src/params/pack.rs: it follows the range the print's black leaves).
    public var black: Double
    public var white: Double
    public var toeK: Double = 0
    public var toePivot: Double
    public var shoulderWhite: Double
    public var levelsBlack: Double
    public var levelsWhite: Double
    public var knee: Double
    /// A colour range's uniformity (`ColorRange.uniformity`), zero for none.
    public var uniformity: SIMD4<Double>
    /// The layer's own curve, `Tone.lutSize` entries; nil without one.
    public var curve: [Double]? = nil
    /// What the layer adds to the global mixer's bands, as `DevelopParameters.mixer`; nil when it moves none.
    public var mixer: [RGB]? = nil
}

/// The layers' parameters, worked out once per recipe. `layers[i]` is nil for a layer this version doesn't render,
/// which weighs nothing (and keeps its slot, so mask `i` stays layer `i`'s).
public struct MaskParameters: Sendable, Equatable {
    public var layers: [MaskLayerParameters?]
    /// Linear Rec. 2020 to Bradford cone responses, and back: where a layer's white balance is a diagonal.
    public var toCone: Matrix3
    public var fromCone: Matrix3

    public static let toConeMatrix = ChromaticAdaptation.bradford * RGBColorSpace.rec2020.toXYZ
    public static let fromConeMatrix = toConeMatrix.inverse

    public var isEmpty: Bool { !layers.contains { $0 != nil } }

    /// The recipe's layers over the global develop `global` (made from the same recipe, `asShot`, `headroom` and
    /// `isRAW`).
    /// `models`: the model masks the photo has (a layer on one of them renders).
    public init(
        _ r: EditRecipe, global: DevelopParameters, asShot: Chromaticity, headroom: Double, isRAW: Bool, models: Set<String> = []
    ) {
        toCone = Self.toConeMatrix
        fromCone = Self.fromConeMatrix
        let globalWhite = r.whiteBalance ?? WhiteBalance(asShot)
        // The global white balance as a layer's own is worked out below, without a camera profile: under one,
        // `global.whiteBalance` is the profile's matrix, and a layer's white moves over it by the same cone gains.
        let toGlobal = ChromaticAdaptation.rebalance(
            in: .rec2020, asShot: asShot, target: r.whiteBalance?.chromaticity ?? asShot).inverse
        layers = r.masks.prefix(MaskLayer.maxLayers).map { m -> MaskLayerParameters? in
            guard m.renders(models: models) else { return nil }
            // The layer's own edit: its whites, blacks and exposure added to the global ones (`layer_edit`), and its
            // white moved from the global one (`mask_gains`): temperature ±100 is ±40 mired, tint ±100 is ±30.
            var e = r
            e.whites = r.whites + clamp(m.whites, -100, 100)
            e.blacks = r.blacks + clamp(m.blacks, -100, 100)
            e.exposure = r.exposure + clamp(m.exposure, -5, 5)
            var cone = RGB(1, 1, 1)
            if m.temperature != 0 || m.tint != 0 {
                let mired = clamp(1e6 / globalWhite.temperature - 0.4 * clamp(m.temperature, -100, 100), 20, 1000)
                e.whiteBalance = WhiteBalance(temperature: 1e6 / mired, tint: globalWhite.tint + 0.3 * clamp(m.tint, -100, 100))
                let local = DevelopParameters(e, asShot: asShot, headroom: headroom, isRAW: isRAW, stock: global.stock).whiteBalance
                // Both white balances are diagonal in cone space: the layer's over the global one is too.
                let d = Self.toConeMatrix * local * toGlobal * Self.fromConeMatrix
                cone = RGB(d[0, 0], d[1, 1], d[2, 2])
            }
            let p = DevelopParameters(e, asShot: asShot, headroom: headroom, isRAW: isRAW, stock: global.stock)
            var bands: [RGB]?
            if !m.mixer.isZero {
                var mixed = EditRecipe()
                mixed.mixer = m.mixer
                bands = DevelopParameters(mixed, asShot: asShot, headroom: headroom, isRAW: isRAW).mixer
            }
            return MaskLayerParameters(
                cone: cone, ev: clamp(m.exposure, -5, 5), contrast: clamp(m.contrast, -100, 100) / 100,
                saturation: clamp(m.saturation, -100, 100) / 100, amount: clamp(m.amount, 0, 100) / 100, invert: m.invert,
                black: p.black - global.black, white: p.white - global.white, toeK: p.toeK - global.toeK,
                toePivot: p.toePivot - global.toePivot,
                shoulderWhite: p.shoulderWhite - global.shoulderWhite, levelsBlack: p.levelsBlack - global.levelsBlack,
                levelsWhite: p.levelsWhite - global.levelsWhite, knee: p.knee - global.knee,
                uniformity: m.mask == MaskLayer.colorKind ? (m.color?.uniformity ?? .zero) : .zero,
                curve: m.hasCurve ? Tone.curveLUT(m.curve) : nil, mixer: bands)
        }
    }

    /// What the layers add at a pixel whose masks read `weights` (one a layer, as sampled).
    public func mix(_ weights: [Double]) -> MaskMix {
        var m = MaskMix()
        for (i, layer) in layers.enumerated() {
            guard let l = layer, i < weights.count else { continue }
            var w = min(max(weights[i], 0), 1)
            if l.invert { w = 1 - w }
            w *= l.amount
            if w <= 0 { continue }
            m.cone *= RGB(pow(l.cone.x, w), pow(l.cone.y, w), pow(l.cone.z, w))
            m.ev += w * l.ev
            m.contrast += w * l.contrast
            m.saturation += w * l.saturation
            m.black += w * l.black
            m.white += w * l.white
            m.toeK += w * l.toeK
            m.toePivot += w * l.toePivot
            m.shoulderWhite += w * l.shoulderWhite
            m.levelsBlack += w * l.levelsBlack
            m.levelsWhite += w * l.levelsWhite
            m.knee += w * l.knee
            if l.uniformity.x + l.uniformity.y > 0 {
                m.pulls.append(SIMD4(w * l.uniformity.x, w * l.uniformity.y, l.uniformity.z, l.uniformity.w))
            }
            if let curve = l.curve { m.curves.append((w, curve)) }
            if let bands = l.mixer {
                var sum = m.mixer ?? [RGB](repeating: .zero, count: bands.count)
                for b in bands.indices { sum[b] += w * bands[b] }
                m.mixer = sum
            }
        }
        m.toCone = toCone
        m.fromCone = fromCone
        return m
    }
}

/// What the layers add up to at one pixel (`MaskMix`).
public struct MaskMix: Sendable {
    public var cone = RGB(1, 1, 1)
    public var ev = 0.0
    public var contrast = 0.0
    public var saturation = 0.0
    public var black = 0.0
    public var white = 0.0
    public var toeK = 0.0
    public var toePivot = 0.0
    public var shoulderWhite = 0.0
    public var levelsBlack = 0.0
    public var levelsWhite = 0.0
    public var knee = 0.0
    /// Each colour range's uniformity by its weight: hue and saturation pulls, its centre.
    public var pulls: [SIMD4<Double>] = []
    /// Each layer's curve by its weight, in the layers' order.
    public var curves: [(weight: Double, lut: [Double])] = []
    /// What the layers add to the global mixer's bands; nil when none of them here moves the mixer.
    public var mixer: [RGB]?
    var toCone = Matrix3.identity
    var fromCone = Matrix3.identity

    public init() {}

    /// The develop's parameters at this pixel: the global ones with the layers added.
    func shape(_ p: DevelopParameters) -> DevelopParameters {
        var q = p
        if cone != RGB(1, 1, 1) { q.whiteBalance = fromCone * Matrix3(diagonal: cone) * toCone * p.whiteBalance }
        q.gain = p.gain * exp2(ev)
        q.black += black
        q.white += white
        q.toeK += toeK
        q.toePivot += toePivot
        q.shoulderWhite += shoulderWhite
        q.levelsBlack += levelsBlack
        q.levelsWhite += levelsWhite
        q.knee += knee
        q.saturation += saturation
        if let mixer {
            for b in q.mixer.indices where b < mixer.count { q.mixer[b] += mixer[b] }
            q.mixerOn = true
        }
        return q
    }

    /// The layers' curves on a display-encoded value the global curve already shaped, each by its weight
    /// (`layer_curves`): every curve reads the same value, and adds what it moves it by.
    func curved(_ e: Double) -> Double {
        var out = e
        for c in curves { out += c.weight * (Tone.sample(c.lut, e) - e) }
        return out
    }

    /// Local contrast on tone-mapped, display-linear light (`mask_contrast`): a power S-curve through middle grey on
    /// encoded luminance; `amount` −1…1 is an exponent of ½…2. The hue is kept.
    static func contrast(_ c: RGB, _ amount: Double, headroom: Double) -> RGB {
        if amount == 0 { return c }
        let y = dot(c, luma2020)
        if y <= 1e-10 { return c }
        if headroom > 1, y >= 1 { return c }
        let e = Tone.encode(y)
        let g = exp2(amount)
        let grey = Tone.greyEncoded
        let o = e < grey ? grey * pow(e / grey, g) : 1 - (1 - grey) * pow((1 - e) / (1 - grey), g)
        return c * (Tone.decode(o) / y)
    }

    /// Colour ranges' uniformity (`mask_uniformity`): each pulls the hue, and the saturation (OKLab chroma over
    /// lightness), of what it selected toward its centre; lightness kept.
    static func uniformity(_ c: RGB, _ pulls: [SIMD4<Double>]) -> RGB {
        if pulls.isEmpty { return c }
        var lab = OKLab.from(c)
        if lab.x <= 1e-4 { return c }
        for p in pulls {
            var chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot()
            var h = atan2(lab.z, lab.y)
            var d = p.z - h
            d -= 2 * .pi * ((d + .pi) / (2 * .pi)).rounded(.down)
            h += p.x * d
            let s = chroma / lab.x
            chroma = (s + p.y * (p.w - s)) * lab.x
            lab = RGB(lab.x, chroma * cos(h), chroma * sin(h))
        }
        return OKLab.to(lab)
    }
}
