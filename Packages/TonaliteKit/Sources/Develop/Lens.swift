// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens correction (tonality-editor, DESIGN.md §15; crates/color/src/lens.rs, crates/raw/src/lens.rs's DNG part,
// shaders/lens/remap.wgsl, shaders/client/lens.wgsl and defringe.wgsl, the owner's Apache-2.0 work), as the reference
// in plain Swift; Shaders/Lens.metal and Render/LensKernel.swift do the same on the GPU, and the Mac's evidence holds
// the two together (docs/CI.md).
//
// One radial model that every source converts into. Radii are measured from the optical centre and normalized so
// that 1 is the image's half-diagonal. Every curve is a function of the radius in the *corrected* image, except
// vignetting, which happens on the sensor and is a function of the radius a pixel is read from.
// - distortion: source radius ÷ corrected radius. Below 1 pulls the corners in (corrects barrel).
// - lateral CA: the red (blue) channel's source radius ÷ green's, at the same corrected radius.
// - vignetting: the gain that flattens the falloff; 1 at the centre, above 1 towards the corners.
// The phone reads a profile from a DNG's own opcodes (WarpRectilinear, FixVignetteRadial; DNG 1.7 §7); the server
// also has Sony's and Fujifilm's tables and the lensfun database, which the phone has not.

import Foundation

/// The edit's lens correction (Tonalité's `Lens`): the profile it was set against and each correction's strength,
/// 0…200, 100 the profile's full correction.
public struct Lens: Codable, Sendable, Hashable {
    /// `LensProfile.id`: `dng` (the file's own opcodes), `sony`, `fujifilm` or `lensfun:<maker>/<model>`.
    public var profile: String = ""
    public var distortion: Double = 100
    public var lateralCa: Double = 100
    public var vignetting: Double = 100

    public init(profile: String = "", distortion: Double = 100, lateralCa: Double = 100, vignetting: Double = 100) {
        self.profile = profile
        self.distortion = distortion
        self.lateralCa = lateralCa
        self.vignetting = vignetting
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decodeIfPresent(String.self, forKey: .profile) ?? ""
        distortion = try c.decodeIfPresent(Double.self, forKey: .distortion) ?? 100
        lateralCa = try c.decodeIfPresent(Double.self, forKey: .lateralCa) ?? 100
        vignetting = try c.decodeIfPresent(Double.self, forKey: .vignetting) ?? 100
    }
}

/// Axial chromatic aberration's fringes (Tonalité's `Defringe`): purple and green, each an amount 0…100 and the
/// OKLab hues (degrees, from and to) it takes. Nil in the recipe when both amounts are 0.
public struct Defringe: Codable, Sendable, Hashable {
    public var purple: Double = 0
    public var purpleHue: [Double] = [280, 345]
    public var green: Double = 0
    public var greenHue: [Double] = [120, 165]

    public init(purple: Double = 0, purpleHue: [Double] = [280, 345], green: Double = 0, greenHue: [Double] = [120, 165]) {
        self.purple = purple
        self.purpleHue = purpleHue
        self.green = green
        self.greenHue = greenHue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        purple = try c.decodeIfPresent(Double.self, forKey: .purple) ?? 0
        purpleHue = try c.decodeIfPresent([Double].self, forKey: .purpleHue) ?? [280, 345]
        green = try c.decodeIfPresent(Double.self, forKey: .green) ?? 0
        greenHue = try c.decodeIfPresent([Double].self, forKey: .greenHue) ?? [120, 165]
        if purpleHue.count != 2 { purpleHue = [280, 345] }
        if greenHue.count != 2 { greenHue = [120, 165] }
    }

    public var isZero: Bool { purple == 0 && green == 0 }

    /// How far from an edge a fringe reaches, as a share of the long edge, and the contrast across that reach, in
    /// stops, that counts as an edge: from its start to full.
    public static let reach = 0.0008
    public static let edgeStops = (from: 0.7, to: 1.5)
}

/// A function of radius through `(r, value)` points, `r` ascending: the tone curve's monotone cubic, so it never
/// overshoots between a table's knots; held flat past either end.
public struct LensCurve: Codable, Sendable, Equatable {
    public var points: [SIMD2<Double>]

    public init(_ points: [SIMD2<Double>]) { self.points = points }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        points = try c.decode([[Double]].self).map { SIMD2($0.count > 0 ? $0[0] : 0, $0.count > 1 ? $0[1] : 1) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(points.map { [$0.x, $0.y] })
    }

    /// A curve sampled from a function at `n` evenly spaced radii over `0 ... rMax`.
    public static func sample(_ n: Int, rMax: Double, _ f: (Double) -> Double) -> LensCurve {
        LensCurve((0..<n).map { i in
            let r = Double(i) / Double(n - 1) * rMax
            return SIMD2(r, f(r))
        })
    }

    public func value(_ r: Double) -> Double {
        switch points.count {
        case 0: return 1
        case 1: return points[0].y
        default:
            guard let spline = MonotoneCubic(points.map { CurvePoint($0.x, $0.y) }) else { return points[0].y }
            return spline.value(r)
        }
    }

    /// Whether the curve does something: an identity plane would cost a resample and change nothing.
    public var departs: Bool { points.contains { abs($0.y - 1) > 1e-6 } }
}

/// Where a correction came from, and its curves (Tonalité's `LensProfile`).
public struct LensProfile: Codable, Sendable, Equatable {
    public var id: String
    /// For people: "From the file (DNG)".
    public var label: String
    /// The optical centre in the image, 0…1, top-left origin: in the image as the phone shows it (upright).
    public var center: SIMD2<Double>
    public var distortion: LensCurve?
    public var caRed: LensCurve?
    public var caBlue: LensCurve?
    public var vignetting: LensCurve?
    /// The lens is designed to be corrected in software: uncorrected, the frame shows distortion the camera never
    /// let anyone see.
    public var required = false

    public init(id: String, label: String, center: SIMD2<Double>, distortion: LensCurve? = nil, caRed: LensCurve? = nil,
                caBlue: LensCurve? = nil, vignetting: LensCurve? = nil, required: Bool = false) {
        self.id = id
        self.label = label
        self.center = center
        self.distortion = distortion
        self.caRed = caRed
        self.caBlue = caBlue
        self.vignetting = vignetting
        self.required = required
    }

    public var hasChromatic: Bool { caRed != nil || caBlue != nil }
    /// A profile with no curve at all is no profile.
    public var isEmpty: Bool { distortion == nil && !hasChromatic && vignetting == nil }

    /// The centre turned as the picture is turned upright, by the EXIF orientation (1…8) of the stored picture.
    public static func orientedCenter(_ c: SIMD2<Double>, exifOrientation o: Int) -> SIMD2<Double> {
        switch o {
        case 2: SIMD2(1 - c.x, c.y)
        case 3: SIMD2(1 - c.x, 1 - c.y)
        case 4: SIMD2(c.x, 1 - c.y)
        case 5: SIMD2(c.y, c.x)
        case 6: SIMD2(1 - c.y, c.x)          // 90° clockwise: x' = 1 − y, y' = x
        case 7: SIMD2(1 - c.y, 1 - c.x)
        case 8: SIMD2(c.y, 1 - c.x)
        default: c
        }
    }
}

/// The model as the shader takes it, and the plain-Swift remap that is its reference.
public enum LensModel {
    /// Samples of each curve handed to the shader, evenly spaced over `0 ... rMax`.
    public static let knots = 64
    /// Corners sit at 1 when the optical centre is the image centre; an off-centre axis, a zoom that shows more
    /// than the frame, and pincushion's outward reach all read a little past it.
    public static let rMax = 1.5

    public static let distortionFlag: UInt32 = 1
    public static let chromaticFlag: UInt32 = 2
    public static let vignettingFlag: UInt32 = 4

    /// The four curves after the edit's strengths are applied, sampled for the shader, and the zoom that keeps
    /// blank edges out of the frame.
    public struct Effective: Sendable, Equatable {
        /// Per knot: distortion, red CA, blue CA, vignetting gain.
        public var knots: [SIMD4<Double>]
        public var flags: UInt32
        public var zoom: Double

        public static func radius(_ i: Int) -> Double { Double(i) / Double(LensModel.knots - 1) * LensModel.rMax }

        public func at(_ r: Double) -> SIMD4<Double> {
            let x = min(max(r / LensModel.rMax * Double(LensModel.knots - 1), 0), Double(LensModel.knots - 1))
            let i = min(Int(x.rounded(.down)), LensModel.knots - 2)
            let t = x - Double(i)
            return knots[i] + (knots[i + 1] - knots[i]) * t
        }

        /// Where the green channel of a corrected-image point `u` is read from, both relative to the optical
        /// centre in half-diagonals, before the zoom.
        public func source(_ u: SIMD2<Double>) -> SIMD2<Double> { u * at((u.x * u.x + u.y * u.y).squareRoot()).x }

        /// Whether the correction moves the picture (distortion, or lateral CA and the zoom that goes with it), as
        /// against only brightening it (vignetting): what is placed on the picture before the lens, a mask layer's
        /// mask, then moves with it.
        public var moves: Bool { flags & (LensModel.distortionFlag | LensModel.chromaticFlag) != 0 }

        /// Nothing to do: every knot 1 and no zoom.
        public static let identity = Effective(knots: [SIMD4<Double>](repeating: SIMD4(repeating: 1), count: LensModel.knots), flags: 0, zoom: 1)
    }

    static func strength(_ v: Double) -> Double { min(max(v / 100, 0), 2) }

    /// Apply the edit's strengths to a profile. `aspect` is width ÷ height of the image, which sets where its edges
    /// are for the zoom search.
    public static func effective(_ profile: LensProfile, _ lens: Lens, aspect: Double) -> Effective {
        let (sd, sc, sv) = (strength(lens.distortion), strength(lens.lateralCa), strength(lens.vignetting))
        var flags: UInt32 = 0
        var knots = [SIMD4<Double>](repeating: SIMD4(repeating: 1), count: Self.knots)
        for i in 0..<Self.knots {
            let r = Effective.radius(i)
            if let c = profile.distortion, sd > 0 {
                knots[i].x = 1 + sd * (c.value(r) - 1)
                flags |= distortionFlag
            }
            if sc > 0, profile.hasChromatic {
                knots[i].y = profile.caRed.map { 1 + sc * ($0.value(r) - 1) } ?? 1
                knots[i].z = profile.caBlue.map { 1 + sc * ($0.value(r) - 1) } ?? 1
                flags |= chromaticFlag
            }
            if let c = profile.vignetting, sv > 0 {
                // A power, not a blend: half strength is half the correction in stops, which is how falloff is seen.
                knots[i].w = pow(max(c.value(r), 1e-3), sv)
                flags |= vignettingFlag
            }
        }
        var e = Effective(knots: knots, flags: flags, zoom: 1)
        if flags & (distortionFlag | chromaticFlag) != 0 {
            e.zoom = fillZoom(e, center: profile.center, aspect: aspect)
        }
        return e
    }

    /// The widest view whose every edge pixel still reads from inside the photo: the zoom `k` for which the
    /// corrected frame, scaled by `k` about the optical centre, maps entirely into the source. Below 1 when the
    /// correction pushes outward (pincushion), above 1 when barrel correction pulls the corners in and there is
    /// more of the photo left to show. By bisection, which holds because `r · distortion(r)` rises with `r` for any
    /// usable profile.
    static func fillZoom(_ e: Effective, center: SIMD2<Double>, aspect: Double) -> Double {
        let hd = (aspect * aspect + 1).squareRoot() / 2
        let (w, h) = (aspect / hd, 1 / hd)
        let c = SIMD2((center.x - 0.5) * w, (center.y - 0.5) * h)
        let (x0, x1, y0, y1) = (-w / 2 - c.x, w / 2 - c.x, -h / 2 - c.y, h / 2 - c.y)
        var boundary: [SIMD2<Double>] = []
        for i in 0...64 {
            let t = Double(i) / 64
            let (x, y) = (x0 + (x1 - x0) * t, y0 + (y1 - y0) * t)
            boundary += [SIMD2(x, y0), SIMD2(x, y1), SIMD2(x0, y), SIMD2(x1, y)]
        }
        func inside(_ k: Double) -> Bool {
            boundary.allSatisfy { b in
                let u = b * k
                let v = e.at((u.x * u.x + u.y * u.y).squareRoot())
                let s = v.x * max(v.y, v.z, 1)
                let p = u * s
                // Half a texel's worth of slack keeps the clamp at the edge from ever reading as a blank band.
                return p.x >= x0 - 1e-4 && p.x <= x1 + 1e-4 && p.y >= y0 - 1e-4 && p.y <= y1 + 1e-4
            }
        }
        var (lo, hi) = (0.5, 1.5)
        if !inside(lo) { return lo }
        if inside(hi) { return hi }
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if inside(mid) { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// The lens pass's parameters for one texture (Tonalité's `LensParams`), in frame pixels: `frame` is the
    /// whole image's size in this texture's pixels, `outOffset` and `inOffset` place the output and input
    /// textures within that frame (zero for a whole image; a loupe tile and the source crop it reads set them).
    public struct Params: Sendable, Equatable {
        public var center: SIMD2<Double>
        public var outOffset: SIMD2<Double>
        public var inOffset: SIMD2<Double>
        /// The frame's half-diagonal in pixels: radius 1.
        public var halfDiag: Double
        public var zoom: Double
        /// Knots per unit radius.
        public var rScale: Double
        public var flags: UInt32
        public var knots: [SIMD4<Double>]

        public init(_ e: Effective, center: SIMD2<Double>, frame: SIMD2<Int>, outOffset: SIMD2<Double> = .zero, inOffset: SIMD2<Double> = .zero) {
            let (w, h) = (Double(frame.x), Double(frame.y))
            self.center = SIMD2(center.x * w, center.y * h)
            self.outOffset = outOffset
            self.inOffset = inOffset
            halfDiag = (w * w + h * h).squareRoot() / 2
            zoom = e.zoom
            rScale = Double(LensModel.knots - 1) / LensModel.rMax
            flags = e.flags
            knots = e.knots
        }

        public func at(_ r: Double) -> SIMD4<Double> {
            let x = min(max(r * rScale, 0), Double(LensModel.knots - 1))
            let i = min(Int(x.rounded(.down)), LensModel.knots - 2)
            let t = x - Double(i)
            return knots[i] + (knots[i + 1] - knots[i]) * t
        }

        /// Where a corrected pixel (frame coordinates, its centre) reads from, per channel, in frame pixels.
        public func sources(_ pixel: SIMD2<Double>) -> (red: SIMD2<Double>, green: SIMD2<Double>, blue: SIMD2<Double>, gain: Double) {
            let u = (pixel - center) / halfDiag * zoom
            let k = at((u.x * u.x + u.y * u.y).squareRoot())
            let g = u * k.x
            let green = center + g * halfDiag
            let gain = at(((green - center) / halfDiag).squareRootLength).w
            return (center + g * k.y * halfDiag, green, center + g * k.z * halfDiag, gain)
        }

        /// A point of the corrected frame, as fractions of `size` (the frame these parameters were made for), where
        /// it is in the picture before the correction: the green channel's geometry, where strokes, gradients and
        /// spots are placed (the web's `sourcePoint`, editor.svelte.ts's `screenToSource`).
        public func uncorrected(_ uv: SIMD2<Double>, size: SIMD2<Double>) -> SIMD2<Double> {
            sources(uv * size).green / size
        }

        /// `uncorrected` the other way: where a point of the picture before the correction shows in the corrected
        /// frame, by Newton's method from the point itself (the web's `sourceToScreen`); nil where it doesn't settle.
        public func corrected(_ q: SIMD2<Double>, size: SIMD2<Double>) -> SIMD2<Double>? {
            var p = q
            let h = 1e-4
            for _ in 0..<12 {
                let f = uncorrected(p, size: size)
                let e = q - f
                if (e.x * e.x + e.y * e.y).squareRoot() < 1e-9 { return p }
                let fx = (uncorrected(p + SIMD2(h, 0), size: size) - f) / h
                let fy = (uncorrected(p + SIMD2(0, h), size: size) - f) / h
                let det = fx.x * fy.y - fy.x * fx.y
                guard abs(det) > 1e-15 else { return nil }
                p += SIMD2(fy.y * e.x - fy.x * e.y, -fx.y * e.x + fx.x * e.y) / det
            }
            let e = q - uncorrected(p, size: size)
            return (e.x * e.x + e.y * e.y).squareRoot() < 1e-6 ? p : nil
        }

        /// The source pixels a corrected rectangle reads: `(x0, y0, x1, y1)` in frame pixels, exclusive at the far
        /// end, for the rectangle `(x, y, w, h)` of the corrected image. The image of a rectangle's edge under a
        /// continuous one-to-one map is the edge of its image, so walking the edge, with every channel's reach,
        /// finds the box. The caller adds whatever its filters need around it.
        public func sourceBounds(x: Double, y: Double, width w: Double, height h: Double) -> (x0: Double, y0: Double, x1: Double, y1: Double) {
            var (x0, y0, x1, y1) = (Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)
            for i in 0...64 {
                let t = Double(i) / 64
                for q in [SIMD2(x + w * t, y), SIMD2(x + w * t, y + h), SIMD2(x, y + h * t), SIMD2(x + w, y + h * t)] {
                    let u = (q - center) / halfDiag * zoom
                    let k = at((u.x * u.x + u.y * u.y).squareRoot())
                    for s in [k.x, k.x * k.y, k.x * k.z] {
                        let p = center + u * s * halfDiag
                        (x0, y0, x1, y1) = (min(x0, p.x), min(y0, p.y), max(x1, p.x), max(y1, p.y))
                    }
                }
            }
            return (x0, y0, x1, y1)
        }
    }

    // MARK: The reference

    /// Catmull-Rom weights for the four taps around a sample at fractional offset t.
    public static func catmullRom(_ t: Double) -> SIMD4<Double> {
        let t2 = t * t, t3 = t2 * t
        return SIMD4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2)
    }

    /// The lens pass over an input of `inWidth` × `inHeight` linear RGB pixels (Float triples) into an output of
    /// `outWidth` × `outHeight`, placed by `params` (client/lens.wgsl): bicubic reads per channel, clamped at the
    /// input's edge and floored at 0 (light can't ring below zero), the vignetting gain at the radius read from.
    public static func remap(
        rgb: [Float], inWidth: Int, inHeight: Int, params p: Params, outWidth: Int, outHeight: Int
    ) -> [SIMD3<Double>] {
        func tap(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let i = 3 * (min(max(y, 0), inHeight - 1) * inWidth + min(max(x, 0), inWidth - 1))
            return SIMD3(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
        }
        func read(_ frame: SIMD2<Double>) -> SIMD3<Double> {
            let q = frame - p.inOffset - 0.5
            let base = SIMD2(q.x.rounded(.down), q.y.rounded(.down))
            let wx = catmullRom(q.x - base.x), wy = catmullRom(q.y - base.y)
            let (bx, by) = (Int(base.x) - 1, Int(base.y) - 1)
            var acc = SIMD3<Double>(repeating: 0)
            for j in 0..<4 {
                var row = SIMD3<Double>(repeating: 0)
                for i in 0..<4 { row += tap(bx + i, by + j) * wx[i] }
                acc += row * wy[j]
            }
            return SIMD3(max(acc.x, 0), max(acc.y, 0), max(acc.z, 0))
        }
        var out = [SIMD3<Double>](repeating: .zero, count: outWidth * outHeight)
        for y in 0..<outHeight {
            for x in 0..<outWidth {
                let s = p.sources(SIMD2(Double(x) + 0.5, Double(y) + 0.5) + p.outOffset)
                var c = read(s.green)
                if p.flags & chromaticFlag != 0 {
                    c.x = read(s.red).x
                    c.z = read(s.blue).z
                }
                out[y * outWidth + x] = c * s.gain
            }
        }
        return out
    }
}

extension SIMD2 where Scalar == Double {
    var squareRootLength: Double { (x * x + y * y).squareRoot() }
}

// MARK: DNG opcodes

/// A DNG's opcode lists (big-endian; DNG 1.7 §7), read for the lens corrections a file carries.
public enum DNGOpcodes {
    public enum Opcode: Equatable, Sendable {
        /// Per plane: `kr0…kr3` (radial) and `kt0, kt1` (tangential); optical centre, normalized.
        case warpRectilinear(planes: [[Double]], center: SIMD2<Double>)
        /// Gain `1 + k0 r² + k1 r⁴ + … + k4 r¹⁰`; optical centre, normalized.
        case fixVignetteRadial(k: [Double], center: SIMD2<Double>)
        case other(UInt32)
    }

    public static func parse(_ d: Data) -> [Opcode]? {
        let b = [UInt8](d)
        func u32(_ o: Int) -> UInt32? {
            guard o >= 0, o + 4 <= b.count else { return nil }
            return UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
        }
        func f64(_ o: Int) -> Double? {
            guard o >= 0, o + 8 <= b.count else { return nil }
            var bits: UInt64 = 0
            for i in 0..<8 { bits = bits << 8 | UInt64(b[o + i]) }
            return Double(bitPattern: bits)
        }
        guard let count = u32(0) else { return nil }
        var off = 4
        var out: [Opcode] = []
        for _ in 0..<min(count, 256) {
            guard let id = u32(off), let size = u32(off + 12) else { return nil }
            let p = off + 16
            switch id {
            case 1:
                guard let n = u32(p), n >= 1, n <= 4 else { return nil }
                var planes: [[Double]] = []
                for i in 0..<Int(n) { planes.append((0..<6).map { f64(p + 4 + 48 * i + 8 * $0) ?? 0 }) }
                let c = p + 4 + 48 * Int(n)
                guard let cx = f64(c), let cy = f64(c + 8) else { return nil }
                out.append(.warpRectilinear(planes: planes, center: SIMD2(cx, cy)))
            case 3:
                guard let cx = f64(p + 40), let cy = f64(p + 48) else { return nil }
                out.append(.fixVignetteRadial(k: (0..<5).map { f64(p + 8 * $0) ?? 0 }, center: SIMD2(cx, cy)))
            default:
                out.append(.other(id))
            }
            off = p + Int(size)
        }
        return out
    }

    /// Radius in the model (1 = the image's half-diagonal) → radius in an opcode's normalization (1 = the farthest
    /// corner from its centre).
    static func opcodeRadius(center: SIMD2<Double>, size: SIMD2<Int>) -> Double {
        let (w, h) = (Double(size.x), Double(size.y))
        let (cx, cy) = (center.x * w, center.y * h)
        let dx = max(cx, w - cx), dy = max(cy, h - cy)
        let m = (dx * dx + dy * dy).squareRoot()
        return (w * w + h * h).squareRoot() / 2 / m
    }

    /// The profile a DNG's opcode lists give, for an image of `size` (the sensor's, as the opcodes are stated): the
    /// warp from OpcodeList3, the vignette from either list. Nil when neither is there or neither does anything.
    public static func profile(list2: [Opcode], list3: [Opcode], size: SIMD2<Int>) -> LensProfile? {
        var warp: (planes: [[Double]], center: SIMD2<Double>)?
        for case .warpRectilinear(let planes, let center) in list3 where warp == nil { warp = (planes, center) }
        var vignette: (k: [Double], center: SIMD2<Double>)?
        for case .fixVignetteRadial(let k, let center) in list2 + list3 where vignette == nil { vignette = (k, center) }
        guard warp != nil || vignette != nil else { return nil }
        let n = 97
        func departing(_ c: LensCurve) -> LensCurve? { c.departs ? c : nil }
        func radial(_ c: [Double], _ r: Double) -> Double { c[0] + c[1] * pow(r, 2) + c[2] * pow(r, 4) + c[3] * pow(r, 6) }
        var p = LensProfile(id: "dng", label: "From the file (DNG)", center: warp?.center ?? vignette?.center ?? SIMD2(0.5, 0.5))
        if let (planes, center) = warp {
            let s = opcodeRadius(center: center, size: size)
            // One plane covers all three channels; three are red, green, blue. Tangential terms are dropped: the
            // model is radial, and every file surveyed carries them as zero.
            let green = planes[planes.count >= 3 ? 1 : 0]
            p.distortion = departing(LensCurve.sample(n, rMax: LensModel.rMax) { radial(green, $0 * s) })
            if planes.count >= 3 {
                p.caRed = departing(LensCurve.sample(n, rMax: LensModel.rMax) { radial(planes[0], $0 * s) / radial(green, $0 * s) })
                p.caBlue = departing(LensCurve.sample(n, rMax: LensModel.rMax) { radial(planes[2], $0 * s) / radial(green, $0 * s) })
            }
        }
        if let (k, center) = vignette {
            let s = opcodeRadius(center: center, size: size)
            p.vignetting = departing(LensCurve.sample(n, rMax: LensModel.rMax) { r in
                let r2 = (r * s) * (r * s)
                var gain = 1.0, term = 1.0
                for coefficient in k { term *= r2; gain += coefficient * term }
                return gain
            })
        }
        return p.isEmpty ? nil : p
    }
}

// MARK: Defringe

/// The defringe pass (client/defringe.wgsl): a fringe is a fringe hue beside a steep luminance edge: each pixel's
/// hue is judged in OKLab (in the working space, linear Rec. 2020, where the phone's decode already is), the edge
/// as the largest contrast in log luminance across the reach along either axis, and a pixel with both is taken
/// toward neutral at its own luminance.
public enum DefringeFilter {
    static let luma = SIMD3<Double>(0.2627, 0.6780, 0.0593)
    /// Rec. 2020 → linear sRGB, for OKLab (Ottosson), columns as the shader's.
    static func toSRGB(_ c: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(1.6604910021 * c.x - 0.5876411388 * c.y - 0.0728498633 * c.z,
              -0.1245504745 * c.x + 1.1328998971 * c.y - 0.0083494226 * c.z,
              -0.0181507634 * c.x - 0.100578898 * c.y + 1.1187296614 * c.z)
    }

    /// OKLab hue (radians, 0…2π) and chroma of a linear Rec. 2020 colour.
    public static func hueChroma(_ c: SIMD3<Double>) -> (hue: Double, chroma: Double) {
        let s = toSRGB(c)
        let l = 0.4122214708 * s.x + 0.5363325363 * s.y + 0.0514459929 * s.z
        let m = 0.2119034982 * s.x + 0.6806995451 * s.y + 0.1073969566 * s.z
        let q = 0.0883024619 * s.x + 0.2817188376 * s.y + 0.6299787005 * s.z
        func cbrt(_ v: Double) -> Double { v < 0 ? -pow(-v, 1.0 / 3) : pow(v, 1.0 / 3) }
        let (l3, m3, q3) = (cbrt(l), cbrt(m), cbrt(q))
        let a = 1.9779984951 * l3 - 2.4285922050 * m3 + 0.4505937099 * q3
        let b = 0.0259040371 * l3 + 0.7827717662 * m3 - 0.8086757660 * q3
        var h = atan2(b, a)
        if h < 0 { h += 2 * .pi }
        return (h, (a * a + b * b).squareRoot())
    }

    /// How far inside a hue band (radians, from and to, wrapping round) a hue is: 1 inside, falling to 0 over 10°.
    public static func inBand(_ h: Double, from: Double, to: Double) -> Double {
        let tau = 2 * Double.pi, soft = 0.1745
        func wrap(_ x: Double) -> Double { (x + tau).truncatingRemainder(dividingBy: tau) }
        let width = wrap(to - from)
        if wrap(h - from) <= width { return 1 }
        return max(1 - wrap(from - h) / soft, 0) + max(1 - wrap(h - to) / soft, 0)
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The pass over `rgb` (linear Rec. 2020 Float triples, `width` × `height`); `longEdge` is the whole frame's,
    /// 0 to take the image's own.
    public static func apply(rgb: [Float], width w: Int, height h: Int, _ d: Defringe, longEdge: Int = 0) -> [SIMD3<Double>] {
        func at(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let i = 3 * (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1))
            return SIMD3(Double(rgb[i]), Double(rgb[i + 1]), Double(rgb[i + 2]))
        }
        func logY(_ c: SIMD3<Double>) -> Double { log2(max((c * luma).sum(), 1e-6)) }
        let purple = (amount: min(max(d.purple, 0), 100) / 100, from: d.purpleHue[0] * .pi / 180, to: d.purpleHue[1] * .pi / 180)
        let green = (amount: min(max(d.green, 0), 100) / 100, from: d.greenHue[0] * .pi / 180, to: d.greenHue[1] * .pi / 180)
        let long = Double(longEdge > 0 ? longEdge : max(w, h))
        let r = max(Int((Defringe.reach * long).rounded()), 1)
        var out = [SIMD3<Double>](repeating: .zero, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let c = at(x, y)
                let hc = hueChroma(c)
                let weight = purple.amount * inBand(hc.hue, from: purple.from, to: purple.to) + green.amount * inBand(hc.hue, from: green.from, to: green.to)
                if weight <= 0 || hc.chroma < 0.01 {
                    out[y * w + x] = c
                    continue
                }
                var lo = SIMD2<Double>(repeating: 1e9), hi = SIMD2<Double>(repeating: -1e9)
                for k in -r...r {
                    let a = logY(at(x + k, y)), b = logY(at(x, y + k))
                    lo = SIMD2(min(lo.x, a), min(lo.y, b))
                    hi = SIMD2(max(hi.x, a), max(hi.y, b))
                }
                let contrast = max(hi.x - lo.x, hi.y - lo.y)
                let wgt = min(max(weight * smoothstep(Defringe.edgeStops.from, Defringe.edgeStops.to, contrast), 0), 1)
                let neutral = SIMD3<Double>(repeating: (c * luma).sum())
                out[y * w + x] = c + (neutral - c) * wgt
            }
        }
        return out
    }
}
