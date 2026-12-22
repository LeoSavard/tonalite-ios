// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A file's camera profile (a DCP, as the DNG specification defines it: Adobe, "Digital Negative Specification" 1.6,
// chapter 6, "Mapping Camera Color Space to CIE XYZ Space", and the ProfileHueSatMap and ProfileLookTable tags),
// rendered as Tonalité's server renders it. Translated from tonality-editor:
//
//  - crates/color/src/dcp.rs: the profile's data (`Profile`, `HsvTable`), its forward matrix and HueSatMap at the
//    white balance's temperature (`forward_at`, `hue_sat_at`), a table applied to a linear ProPhoto colour (`apply`),
//    and Rec. 2020 to ProPhoto (`rec2020_to_prophoto`);
//  - crates/color/src/params/pack.rs: the forward matrix in the camera matrix's place (`pack_with`) and the pass's
//    matrices and exposure (`profile_pass`);
//  - shaders/client/profile.wgsl: the pass, on the develop's input: white-balanced, into linear ProPhoto RGB through
//    the forward matrix, the HueSatMap, then the LookTable at the exposure the profile is meant for, and back.
//
// The server's pass reads camera-native RGB; the phone's working image is that RGB already through the as-shot white
// and the camera's matrix (`CameraColor.proxyMatrix`), so the pass's matrices here undo that first. A profile renders
// where the camera's colour is known: a photo from the server (docs/DESIGN.md, "The camera profile"). The profile's
// tone curve is the maker's look of contrast and is not read, as on the server: Tonalité's own curve stays in charge.
//
// Held to the server's own code by ΔE2000 on its vectors (docs/TESTING.md, "Against the server's own code"), and
// Shaders/Develop.metal's `profilePass` to this by the Mac's evidence.

import ColorScience
import Foundation

/// One hue/saturation/value table: `dims` hue × saturation × value divisions, three floats an entry (hue shift in
/// degrees, saturation scale, value scale), value slowest, then hue, saturation fastest (the DNG order).
public struct HSVTable: Codable, Sendable, Hashable {
    public var dims: [Int]
    public var data: [Float]
    /// Value divisions spaced in sRGB's encoding rather than linearly (`ProfileHueSatMapEncoding` 1).
    public var srgb: Bool

    public init(dims: [Int], data: [Float], srgb: Bool = false) {
        self.dims = dims
        self.data = data
        self.srgb = srgb
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dims = try c.decode([Int].self, forKey: .dims)
        data = try c.decode([Float].self, forKey: .data)
        srgb = try c.decodeIfPresent(Bool.self, forKey: .srgb) ?? false
    }

    public var isValid: Bool {
        guard dims.count == 3 else { return false }
        let (h, s, v) = (dims[0], dims[1], dims[2])
        return h >= 1 && s >= 2 && v >= 1 && data.count == h * s * v * 3
    }

    /// The table applied to a linear ProPhoto colour: its hue (0…6), saturation and value looked up with
    /// interpolation (hue wrapping round), then shifted and scaled (`dcp::apply`). A colour with a negative channel
    /// passes untouched, as the server's pass leaves it (profile.wgsl's `apply_table`). The table must be valid.
    public func apply(_ rgb: RGB) -> RGB {
        let (r, g, b) = (rgb.x, rgb.y, rgb.z)
        let mx = max(r, g, b), mn = min(r, g, b)
        if mx <= 0 || mn < 0 { return rgb }
        let delta = mx - mn
        let s = delta / mx
        var h: Double
        if delta <= 0 {
            h = 0
        } else if r == mx {
            h = (g - b) / delta
        } else if g == mx {
            h = 2 + (b - r) / delta
        } else {
            h = 4 + (r - g) / delta
        }
        if h < 0 { h += 6 }
        let (hd, sd, vd) = (dims[0], dims[1], dims[2])
        func entry(_ hi: Int, _ si: Int, _ vi: Int) -> RGB {
            let o = ((vi * hd + hi % hd) * sd + si) * 3
            return RGB(Double(data[o]), Double(data[o + 1]), Double(data[o + 2]))
        }
        let hf = h * Double(hd) / 6
        let sf = s * Double(sd - 1)
        let vv = srgb ? Self.srgbEncode(min(mx, 1)) : min(mx, 1)
        let vf = vv * Double(max(vd, 1) - 1)
        let h0 = Int(hf.rounded(.down))
        let s0 = min(Int(sf.rounded(.down)), sd - 2)
        let v0 = min(Int(vf.rounded(.down)), max(vd - 2, 0))
        let th = hf - Double(h0), ts = sf - Double(s0)
        let tv = vd > 1 ? vf - Double(v0) : 0
        var acc = RGB.zero
        for (dv, wv) in [(0, 1 - tv), (1, tv)] {
            if wv == 0 || (vd == 1 && dv == 1) { continue }
            for (dh, wh) in [(0, 1 - th), (1, th)] {
                for (ds, ws) in [(0, 1 - ts), (1, ts)] {
                    acc += (wv * wh * ws) * entry(h0 + dh, s0 + ds, min(v0 + dv, vd - 1))
                }
            }
        }
        var h2 = (h + acc.x * 6 / 360).truncatingRemainder(dividingBy: 6)
        if h2 < 0 { h2 += 6 }
        // A hue a hair below zero rounds to a whole turn: it is zero.
        if h2 >= 6 { h2 -= 6 }
        let s2 = clamp(s * acc.y, 0, 1)
        let v2 = mx * acc.z
        // Back from HSV.
        let i = h2.rounded(.down)
        let f = h2 - i
        let p = v2 * (1 - s2), q = v2 * (1 - s2 * f), u = v2 * (1 - s2 * (1 - f))
        switch Int(i) {
        case 0: return RGB(v2, u, p)
        case 1: return RGB(q, v2, p)
        case 2: return RGB(p, v2, u)
        case 3: return RGB(p, q, v2)
        case 4: return RGB(u, p, v2)
        default: return RGB(v2, p, q)
        }
    }

    static func srgbEncode(_ v: Double) -> Double {
        v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
}

/// A DCP's data, as a photo's file carries it and the server sends it (`GET …/assets/{key}/camera-profile`,
/// tonality-editor docs/DEVICES.md, "What an edit needs to render"): `tonality_color::dcp::Profile`'s own form.
public struct CameraProfile: Codable, Sendable, Hashable {
    /// `ProfileName`.
    public var name: String
    /// `ForwardMatrix1/2` (white-balanced camera RGB → XYZ under D50), each with its calibration's temperature.
    public var forward: [Forward]
    /// `ProfileHueSatMapData1/2`, each with its calibration's temperature.
    public var hueSat: [Map]
    /// `ProfileLookTableData`.
    public var look: HSVTable?

    /// A forward matrix at a calibration's temperature; in JSON a pair, `[temperature, rows]`.
    public struct Forward: Codable, Sendable, Hashable {
        public var temperatureK: Double
        public var matrix: Matrix3

        public init(temperatureK: Double, matrix: Matrix3) {
            self.temperatureK = temperatureK
            self.matrix = matrix
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            temperatureK = try c.decode(Double.self)
            let rows = try c.decode([[Double]].self)
            guard rows.count == 3, rows.allSatisfy({ $0.count == 3 }) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "a forward matrix is three rows of three")
            }
            matrix = Matrix3(
                rows: SIMD3(rows[0][0], rows[0][1], rows[0][2]), SIMD3(rows[1][0], rows[1][1], rows[1][2]),
                SIMD3(rows[2][0], rows[2][1], rows[2][2]))
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(temperatureK)
            let m = matrix
            try c.encode((0..<3).map { r in (0..<3).map { m[r, $0] } })
        }
    }

    /// A HueSatMap at a calibration's temperature; in JSON a pair, `[temperature, table]`.
    public struct Map: Codable, Sendable, Hashable {
        public var temperatureK: Double
        public var table: HSVTable

        public init(temperatureK: Double, table: HSVTable) {
            self.temperatureK = temperatureK
            self.table = table
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            temperatureK = try c.decode(Double.self)
            table = try c.decode(HSVTable.self)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(temperatureK)
            try c.encode(table)
        }
    }

    public init(name: String, forward: [Forward] = [], hueSat: [Map] = [], look: HSVTable? = nil) {
        self.name = name
        self.forward = forward
        self.hueSat = hueSat
        self.look = look
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        forward = try c.decodeIfPresent([Forward].self, forKey: .forward) ?? []
        hueSat = try c.decodeIfPresent([Map].self, forKey: .hueSat) ?? []
        look = try c.decodeIfPresent(HSVTable.self, forKey: .look)
    }

    /// The weight of the lower-temperature calibration of two at `t`: by inverse temperature, as `CameraColor`
    /// interpolates its matrices, held at each end (`dcp.rs`'s `weight`). Two calibrations at one temperature have no
    /// between: the first of them is taken.
    static func weight(lo: Double, hi: Double, at t: Double) -> Double {
        guard lo != hi else { return 1 }
        return clamp((1 / t - 1 / hi) / (1 / lo - 1 / hi), 0, 1)
    }

    /// `dcp.rs`'s `pick`: none, the one, or the first two mixed by `weight`.
    private static func pick<T>(
        _ items: [(temperature: Double, value: T)], at t: Double, mix: (T, T, Double) -> T
    ) -> T? {
        guard let a = items.first else { return nil }
        guard items.count > 1 else { return a.value }
        let b = items[1]
        let (lo, hi) = a.temperature <= b.temperature ? (a, b) : (b, a)
        return mix(lo.value, hi.value, weight(lo: lo.temperature, hi: hi.temperature, at: t))
    }

    /// The forward matrix at a white balance's temperature; nil for a profile without one.
    public func forward(at temperatureK: Double) -> Matrix3? {
        Self.pick(forward.map { (temperature: $0.temperatureK, value: $0.matrix) }, at: temperatureK) { a, b, w in
            Matrix3(
                rows: a.rows.0 * w + b.rows.0 * (1 - w), a.rows.1 * w + b.rows.1 * (1 - w),
                a.rows.2 * w + b.rows.2 * (1 - w))
        }
    }

    /// The HueSatMap at a white balance's temperature; nil for a profile without one, or with one that isn't valid.
    /// Two maps of different divisions aren't mixed: the lower temperature's is taken.
    public func hueSat(at temperatureK: Double) -> HSVTable? {
        let table = Self.pick(hueSat.map { (temperature: $0.temperatureK, value: $0.table) }, at: temperatureK) { a, b, w in
            guard a.dims == b.dims else { return a }
            var data = [Float](repeating: 0, count: min(a.data.count, b.data.count))
            for i in data.indices { data[i] = Float(Double(a.data[i]) * w + Double(b.data[i]) * (1 - w)) }
            return HSVTable(dims: a.dims, data: data, srgb: a.srgb)
        }
        return table.flatMap { $0.isValid ? $0 : nil }
    }

    /// The LookTable, when it is valid.
    public var validLook: HSVTable? { look.flatMap { $0.isValid ? $0 : nil } }

    /// ProPhoto RGB (ROMM, linear), with its D50 white: the space the DNG specification applies its tables in.
    public static let proPhoto = RGBColorSpace(
        red: .init(x: 0.7347, y: 0.2653), green: .init(x: 0.1596, y: 0.8404), blue: .init(x: 0.0366, y: 0.0001),
        white: WhitePoint.d50)

    /// Linear Rec. 2020 (D65) → linear ProPhoto RGB (D50), Bradford-adapted, so a neutral stays neutral.
    public static let rec2020ToProPhoto =
        proPhoto.fromXYZ * ChromaticAdaptation.matrix(from: WhitePoint.d65, to: WhitePoint.d50) * RGBColorSpace.rec2020.toXYZ
}

/// A photo's camera and the profile its file carries: what an edit with `cameraProfile: "file"` renders with.
public struct CameraProfileSource: Sendable, Equatable {
    public var camera: CameraColor
    public var profile: CameraProfile

    public init(camera: CameraColor, profile: CameraProfile) {
        self.camera = camera
        self.profile = profile
    }

    /// The profile under an edit: the matrix that takes the working image (the server's proxy through
    /// `CameraColor.proxyMatrix`) to white-balanced linear Rec. 2020 in the develop's white balance's place, and the
    /// pass over the working image before it, where the profile has a table.
    ///
    /// As the server packs it (`pack_with`, `profile_pass`): the camera's multipliers at `white` (`resolved`), the
    /// profile's forward matrix at that white's temperature (to XYZ under D50, adapted to D65, into Rec. 2020,
    /// scaled so the white maps to white) in the place of the camera matrix, which stays for a profile without one;
    /// and the LookTable read at the person's exposure over the file's own `BaselineExposure`, not Tonalité's
    /// stand-in for a file without one, which is a rendering choice of its own.
    public func rendering(white: Chromaticity, exposure: Double) -> (whiteBalance: Matrix3, pass: CameraProfilePass?) {
        let resolved = camera.resolved(white: white)
        var toWork = resolved.camToRec2020
        if let forward = profile.forward(at: resolved.temperature) {
            var m = RGBColorSpace.rec2020.fromXYZ * ChromaticAdaptation.matrix(from: WhitePoint.d50, to: WhitePoint.d65) * forward
            let w = m * SIMD3(1, 1, 1)
            m = Matrix3(rows: m.rows.0 / w.x, m.rows.1 / w.y, m.rows.2 / w.z)
            toWork = m
        }
        // The working image back to camera-native RGB, then balanced at this white.
        let proxy = camera.proxyMatrix(developed: false)
        let balanced = Matrix3(diagonal: resolved.mul) * proxy.inverse
        let baseline = pow(2, camera.baselineExposure ?? CameraColor.standInBaselineEV)
        let whiteBalance = Matrix3(diagonal: SIMD3(repeating: baseline)) * toWork * balanced
        let hueSat = profile.hueSat(at: resolved.temperature)
        let look = profile.validLook
        guard hueSat != nil || look != nil else { return (whiteBalance, nil) }
        let toProPhoto = CameraProfile.rec2020ToProPhoto * toWork * balanced
        return (whiteBalance, CameraProfilePass(
            toProPhoto: toProPhoto, fromProPhoto: toProPhoto.inverse, hueSat: hueSat, look: look,
            lookExposure: pow(2, exposure + (camera.baselineExposure ?? 0))))
    }
}

/// The camera profile pass (the server's `ProfilePass`, shaders/client/profile.wgsl): a profile's tables on the
/// develop's input, so the develop itself is unchanged. Worked out once per recipe.
public struct CameraProfilePass: Sendable, Hashable {
    /// The working image → linear ProPhoto RGB (D50), white-balanced, at the sensor's own scale; and back.
    public var toProPhoto: Matrix3
    public var fromProPhoto: Matrix3
    /// The HueSatMap at the white balance's temperature.
    public var hueSat: HSVTable?
    public var look: HSVTable?
    /// The exposure the LookTable is read at: the file's `BaselineExposure` and the person's exposure, as the DNG
    /// specification has it. The input is scene light at the sensor's scale; the develop applies its own after.
    public var lookExposure: Double

    public init(toProPhoto: Matrix3, fromProPhoto: Matrix3, hueSat: HSVTable?, look: HSVTable?, lookExposure: Double) {
        self.toProPhoto = toProPhoto
        self.fromProPhoto = fromProPhoto
        self.hueSat = hueSat
        self.look = look
        self.lookExposure = lookExposure
    }

    /// One pixel of the working image through the pass: the HueSatMap, then the LookTable, in ProPhoto.
    public func apply(_ c: RGB) -> RGB {
        var pp = toProPhoto * c
        if let hueSat { pp = hueSat.apply(pp) }
        if let look {
            let e = max(lookExposure, 1e-6)
            pp = look.apply(pp * e) / e
        }
        return fromProPhoto * pp
    }
}
