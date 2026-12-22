// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Colour reversal film, spectrally: Tonalité's own (tonality-editor, crates/color/src/slide.rs, `SlideModel`,
// `SlideProfile`, `Slide::exposure_lut`; shaders/develop/slide.wgsl, `slide_colour`; the stage's place in
// shaders/client/develop.wgsl; DESIGN.md §7, "Colour film"), translated.
//
// A colour stock is rendered through two tables. The first holds each colour's three layer responses over the colour
// cube: the colour's spectrum (Spectral, Jakob and Hanika) lit by the scene's light, at the exposure a meter gives
// the stock's ISO speed (ISO 2720), through the sheet's spectral sensitivities. Everything in it is public, so it is
// built here, per edit (`exposureTable`), from the stock's model as the server sends it (`SlideModel`: its route
// `…/stocks/{id}`, the "slide" the server's packer takes).
//
// The second holds the slide's colour on a light table over the three layers' log H, in log₂ (`SlideProfile`, the
// route `…/stocks/{id}/profile`), with where a layer response of 1 lands in it. The server measures both through two
// licensed standards (ISO 5-3's Status A densitometer, ISO 7589's sensitometric daylight) that it reads from its
// operator's copies; neither can be recovered from the table or the three offsets, which is why the server hands them
// to the browser, and to this phone. The phone carries no standard: it renders from what the server sends, so only the
// per-pixel step is reimplemented here (`colour`), exactly as the shader does it.
//
// A stock's chain replaces the neutral rendering of a RAW, mixed in by the film's amount, on the light as it stands
// after the grain and a stock's curve (the server's `scene`). What comes out is a slide seen on the display, so Blacks,
// Whites and the curves grade it as they grade a developed file (`Develop.apply`).

import Foundation

/// What the server's packer takes from a colour stock (`slide::SlideModel`, the `slide` of `GET …/stocks/{id}`): its
/// three layers' spectral sensitivities and its speed, from which each edit's light makes the layers' exposures, and
/// the numbers that place its profile's response table.
public struct SlideModel: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// The red, green and blue layers' spectral sensitivities, relative to one another, at `Spectral.samples`
    /// wavelengths (380–730 nm, every 10 nm).
    public var sensitivity: [[Double]]
    public var iso: Double
    /// Where a layer response of 1 lands in the response table, per layer, as a fraction of its domain.
    public var offsets: [Float]
    /// A decade of log H as a fraction of the response table's domain.
    public var scale: Float
    /// The response table's side.
    public var side: Int

    public init(
        id: String, name: String, sensitivity: [[Double]], iso: Double, offsets: [Float], scale: Float, side: Int
    ) {
        self.id = id
        self.name = name
        self.sensitivity = sensitivity
        self.iso = iso
        self.offsets = offsets
        self.scale = scale
        self.side = side
    }

    /// Whether the model is whole: three sensitivities of `Spectral.samples` each, three offsets, a speed.
    public var isValid: Bool {
        sensitivity.count == 3 && sensitivity.allSatisfy { $0.count == Spectral.samples } && offsets.count == 3
            && iso > 0 && side > 1 && scale.isFinite
    }
}

/// A colour stock's profile (`slide::SlideProfile`, as its `to_bytes` writes it and `GET …/stocks/{id}/profile`
/// answers): the slide's colour over the layers' log H, as log₂ of linear Rec. 2020 on the display with the light
/// table's white at 1, `side`³ entries of four floats, red fastest; and where a response of 1 lands in it.
public struct SlideProfile: Sendable, Equatable {
    public var offsets: SIMD3<Float>
    public var scale: Float
    public var side: Int
    public var response: [Float]

    public init(offsets: SIMD3<Float>, scale: Float, side: Int, response: [Float]) {
        self.offsets = offsets
        self.scale = scale
        self.side = side
        self.response = response
    }

    /// `SCSL`, then the format's version (1), the side, a zero; the offsets and the scale; the table. Little-endian.
    static let magic: UInt32 = 0x4C53_4353
    static let version: UInt32 = 1

    /// A profile from its bytes; nil for anything else (a truncated download, another version), as the server's
    /// `SlideProfile::parse`: no profile rather than a wrong rendering.
    public init?(bytes: Data) {
        let b = [UInt8](bytes)
        guard b.count >= 32, b.count % 4 == 0 else { return nil }
        func word(_ i: Int) -> UInt32 {
            UInt32(b[i * 4]) | UInt32(b[i * 4 + 1]) << 8 | UInt32(b[i * 4 + 2]) << 16 | UInt32(b[i * 4 + 3]) << 24
        }
        func float(_ i: Int) -> Float { Float(bitPattern: word(i)) }
        guard word(0) == Self.magic, word(1) == Self.version else { return nil }
        let side = Int(word(2))
        guard side > 0, side <= 1024 else { return nil }
        let entries = side * side * side * 4
        guard b.count == 32 + entries * 4 else { return nil }
        offsets = SIMD3(float(4), float(5), float(6))
        scale = float(7)
        self.side = side
        response = (0..<entries).map { float(8 + $0) }
    }

    /// The profile as its bytes, as the server writes them (for tests and the stand-in server).
    public var bytes: Data {
        var out = Data(capacity: 32 + response.count * 4)
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        for v in [Self.magic, Self.version, UInt32(side), 0] { put(v) }
        for v in [offsets.x, offsets.y, offsets.z, scale] + response { put(v.bitPattern) }
        return out
    }
}

/// A colour stock as the renderer takes it: its model and its profile's table, both from the server. A reference
/// type, compared by identity: its table is a few megabytes, and the renderers ask whether it changed at every draw.
public final class SlideStock: Sendable, Equatable {
    public let model: SlideModel
    /// The response table (`SlideProfile.response`), `side`³ entries of four floats.
    public let response: [Float]
    public let side: Int
    /// The profile's offsets and scale, as the shader reads them (`slide_log_h`): the model's own.
    public let offsets: SIMD3<Double>
    public let scale: Double

    /// Nil unless the model is whole and the profile's table is the one the model describes.
    public init?(model: SlideModel, profile: SlideProfile) {
        guard model.isValid, profile.side == model.side, profile.response.count == model.side * model.side * model.side * 4
        else { return nil }
        self.model = model
        response = profile.response
        side = profile.side
        offsets = SIMD3(Double(model.offsets[0]), Double(model.offsets[1]), Double(model.offsets[2]))
        scale = Double(model.scale)
    }

    public var id: String { model.id }

    public static func == (a: SlideStock, b: SlideStock) -> Bool { a === b }
}

public enum Slide {
    /// A reflected-light meter's calibration constant (ISO 2720) and the lens factor: a metered middle grey gets
    /// `qLens · kMeter / S` lux·s at speed S.
    static let kMeter = 12.5
    static let qLens = 0.65
    /// Tonalité's middle grey, the reflectance the meter is taken to read.
    static let grey = 0.18
    /// Luminous efficacy, lm/W.
    static let km = 683.0
    /// The spectra's sampling interval, nm.
    static let stepNM = 10.0
    /// A decade in log₂, for log₁₀, as the shader writes it (`SLIDE_LOG10`).
    static let log10Of2 = 0.30102999566398

    /// The factor turning reflectance × the light's relative spectrum into spectral exposure for a metered exposure
    /// (`Slide::exposure_scale`).
    static func exposureScale(iso: Double, light: [Double]) -> Double {
        var y = 0.0
        for i in 0..<Spectral.samples { y += grey * light[i] * SpectralData.cmf[i].y * stepNM }
        return qLens * kMeter / iso / (km * y)
    }

    /// Over the colour cube (`Spectral.grid`³, red fastest), each colour's three layer responses per unit of its
    /// largest channel under `light` (`Slide::exposure_lut`): four floats an entry (red, green, blue, 0). Nil for a
    /// model that isn't whole or a light that isn't `Spectral.samples` long.
    public static func exposureTable(_ model: SlideModel, light: [Double]) -> [Float]? {
        guard model.isValid, light.count == Spectral.samples else { return nil }
        let scale = exposureScale(iso: model.iso, light: light)
        // The weight of each sample in each layer's response: the light, the sensitivity, the interval.
        let weights = model.sensitivity.map { s in (0..<Spectral.samples).map { light[$0] * scale * s[$0] * stepNM } }
        let n = Spectral.grid * Spectral.grid * Spectral.grid
        var out = [Float](repeating: 0, count: n * 4)
        Spectral.gridReflectances.withUnsafeBufferPointer { r in
            for k in 0..<n {
                for layer in 0..<3 {
                    var q = 0.0
                    for i in 0..<Spectral.samples { q += r[k * Spectral.samples + i] * weights[layer][i] }
                    out[k * 4 + layer] = Float(q)
                }
            }
        }
        return out
    }

    /// `exposureTable` for a stock and a light by its id (`Spectral.light`), the white balance's temperature for
    /// `white-balance`. The last table is kept: the develop step asks for it at every draw.
    public static func exposureTable(_ stock: SlideStock, light: String, temperature: Double) -> [Float]? {
        let key = "\(stock.id)|\(light)|\(light == "white-balance" ? temperature : 0)"
        if let table = last.get(key, stock) { return table }
        guard let spectrum = Spectral.light(light, temperature: temperature),
              let table = exposureTable(stock.model, light: spectrum)
        else { return nil }
        last.set(key, stock, table)
        return table
    }

    private final class Last: @unchecked Sendable {
        private let lock = NSLock()
        private var key = ""
        private weak var stock: SlideStock?
        private var table: [Float] = []

        func get(_ key: String, _ stock: SlideStock) -> [Float]? {
            lock.lock()
            defer { lock.unlock() }
            return key == self.key && stock === self.stock ? table : nil
        }

        func set(_ key: String, _ stock: SlideStock, _ table: [Float]) {
            lock.lock()
            defer { lock.unlock() }
            (self.key, self.stock, self.table) = (key, stock, table)
        }
    }
    private static let last = Last()

    /// Trilinear blend of a table of `side`³ entries of four floats at `p`, in lattice units (`slide_sample`): the
    /// first three of each entry.
    static func sample(_ table: [Float], side: Int, _ p: RGB) -> RGB {
        let last = side - 1
        let q = p.clamped(lowerBound: .zero, upperBound: RGB(repeating: Double(last)))
        let fl = q.rounded(.down)
        let i0 = SIMD3<Int>(min(Int(fl.x), last), min(Int(fl.y), last), min(Int(fl.z), last))
        let i1 = SIMD3<Int>(min(i0.x + 1, last), min(i0.y + 1, last), min(i0.z + 1, last))
        let f = q - fl
        return table.withUnsafeBufferPointer { t in
            func at(_ x: Int, _ y: Int, _ z: Int) -> RGB {
                let e = (x + y * side + z * side * side) * 4
                return RGB(Double(t[e]), Double(t[e + 1]), Double(t[e + 2]))
            }
            let c00 = mix(at(i0.x, i0.y, i0.z), at(i1.x, i0.y, i0.z), f.x)
            let c10 = mix(at(i0.x, i1.y, i0.z), at(i1.x, i1.y, i0.z), f.x)
            let c01 = mix(at(i0.x, i0.y, i1.z), at(i1.x, i0.y, i1.z), f.x)
            let c11 = mix(at(i0.x, i1.y, i1.z), at(i1.x, i1.y, i1.z), f.x)
            return mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z)
        }
    }

    /// The slide's colour, linear Rec. 2020 on the display with the light table's white at 1, for the light `c` the
    /// film is exposed to (linear Rec. 2020, white-balanced, middle grey 0.18): `slide_colour`. `exposures` is
    /// `exposureTable`'s for the edit's light.
    public static func colour(_ c: RGB, exposures: [Float], stock: SlideStock) -> RGB {
        let rgb = pointwiseMax(c, .zero)
        let m = rgb.max()
        // Light is linear, so the table holds a colour's responses per unit of its largest channel: a pixel's are
        // that channel times the table's at its chromaticity.
        var q = RGB.zero
        if m > 1e-10 {
            let at = (rgb / m).clamped(lowerBound: .zero, upperBound: RGB(repeating: 1)) * Double(Spectral.grid - 1)
            q = m * sample(exposures, side: Spectral.grid, at)
        }
        // Each layer's log H on its own curve. Past either end of the table every curve is flat, which is what
        // clamping to the domain gives, an unexposed frame included: a reversal stock leaves it at full density.
        let lq = RGB(log2(max(q.x, 1e-30)), log2(max(q.y, 1e-30)), log2(max(q.z, 1e-30)))
        let t = stock.offsets + lq * log10Of2 * stock.scale
        let l = sample(stock.response, side: stock.side, t * Double(stock.side - 1))
        return RGB(exp2(l.x), exp2(l.y), exp2(l.z))
    }
}
