// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Channel swap (tonality-editor, crates/color/src/channels.rs, shaders/develop/channels.wgsl and
// shaders/client/channels.wgsl; its DESIGN.md §7, "Channels"), translated: each channel of the picture (red, green,
// blue and alpha) fed by a channel of one's choice, or by nothing. On a RAW's photosites, in the camera's own colour
// (`ChannelSites`, a stage of the develop, after Dehaze), or on the finished picture (`ChannelFinish`, after the LUT).
// Where alpha lets the picture through, a background colour shows, or with no fill nothing does. Develop.metal does the
// same per pixel.

import ColorScience
import Foundation

/// A channel of a picture. Alpha as a source is full everywhere: a photo is opaque.
public enum Channel: String, Codable, CaseIterable, Sendable {
    case alpha, green, red, blue

    public var label: String {
        switch self {
        case .alpha: "Alpha"
        case .green: "Green"
        case .red: "Red"
        case .blue: "Blue"
        }
    }
}

/// Where the channels change places.
public enum ChannelStage: String, Codable, Sendable {
    /// The finished picture's red, green and blue (sRGB's, whatever the screen's), after every other tool.
    case picture
    /// What the camera's photosites recorded, white-balanced and exposed, before the light and colour tools. A RAW whose
    /// camera is known only; anything else takes `picture`.
    case photosites
}

/// The colour behind the picture, as its wheel and slider set it: OKLab hue in degrees; 0…100 from grey to the most
/// colourful sRGB holds at this hue and luminance; 0…100 of OKLab lightness.
public struct Backdrop: Codable, Sendable, Hashable {
    public var hue: Double = 0
    public var saturation: Double = 0
    public var luminance: Double = 0

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        luminance = try c.decodeIfPresent(Double.self, forKey: .luminance) ?? 0
    }

    /// This background, as changed from `was` by its wheel or slider (the web's `pickBackdrop`). Black and white hold no
    /// colour, and the background starts black: a colour picked there would stay black whatever it was (the owner,
    /// 2026-12-25), so it takes Luminance to the middle. Only a pick does: the slider goes to either end and stays.
    public func picked(over was: Backdrop) -> Backdrop {
        var next = self
        if saturation > 0, hue != was.hue || saturation != was.saturation, luminance <= 0 || luminance >= 100 { next.luminance = 50 }
        return next
    }

    /// The colour, sRGB-encoded (the server's `Backdrop::srgb`): saturation a share of the most OKLab chroma sRGB holds
    /// at this hue and lightness (24 halvings from 0.4, past any), so none is clipped.
    public var srgb: RGB {
        let l = min(max(luminance, 0), 100) / 100, h = hue * .pi / 180
        func at(_ c: Double) -> RGB { Self.fromOKLab(l, c * cos(h), c * sin(h)) }
        func fits(_ c: Double) -> Bool {
            let v = at(c)
            return min(v.x, v.y, v.z) >= -1e-6 && max(v.x, v.y, v.z) <= 1 + 1e-6
        }
        var lo = 0.0, hi = 0.4
        for _ in 0..<24 {
            let mid = 0.5 * (lo + hi)
            if fits(mid) { lo = mid } else { hi = mid }
        }
        let v = at(lo * min(max(saturation, 0), 100) / 100)
        func e(_ x: Double) -> Double { SRGB.encode(min(max(x, 0), 1)) }
        return RGB(e(v.x), e(v.y), e(v.z))
    }

    /// OKLab → linear sRGB (Björn Ottosson, "A perceptual color space for image processing", 2020).
    private static func fromOKLab(_ l: Double, _ a: Double, _ b: Double) -> RGB {
        func cube(_ v: Double) -> Double { v * v * v }
        let x = cube(l + 0.3963377774 * a + 0.2158037573 * b)
        let y = cube(l - 0.1055613458 * a - 0.0638541728 * b)
        let z = cube(l - 0.0894841775 * a - 1.2914855480 * b)
        return RGB(
            4.0767416621 * x - 3.3077115913 * y + 0.2309699292 * z,
            -1.2684380046 * x + 2.6097574011 * y - 0.3413193965 * z,
            -0.0041960863 * x - 0.7034186147 * y + 1.7076147010 * z)
    }
}

/// The channels' tool (Tonalité's `Channels`). A field names the channel its column's block came from; the editor
/// always keeps one block a column, and an edit that says otherwise renders as it says.
public struct Channels: Codable, Sendable, Hashable {
    public var alpha = Channel.alpha
    public var green = Channel.green
    public var red = Channel.red
    public var blue = Channel.blue
    /// The blocks turned off, by the channel they carry: each gives nothing wherever it stands.
    public var off: [Channel] = []
    public var stage = ChannelStage.picture
    /// The colour behind the picture where alpha lets it through: black until chosen.
    public var background = Backdrop()
    /// Whether that colour is there; false is no fill, the picture transparent, and the colour kept to come back to.
    public var fill = true

    /// The columns, in the owner's order (2026-12-24).
    public static let columns: [Channel] = [.alpha, .green, .red, .blue]

    public init() {}

    enum CodingKeys: String, CodingKey { case alpha, green, red, blue, off, stage, background, fill }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alpha = try c.decodeIfPresent(Channel.self, forKey: .alpha) ?? .alpha
        green = try c.decodeIfPresent(Channel.self, forKey: .green) ?? .green
        red = try c.decodeIfPresent(Channel.self, forKey: .red) ?? .red
        blue = try c.decodeIfPresent(Channel.self, forKey: .blue) ?? .blue
        off = try c.decodeIfPresent([Channel].self, forKey: .off) ?? []
        stage = try c.decodeIfPresent(ChannelStage.self, forKey: .stage) ?? .picture
        background = try c.decodeIfPresent(Backdrop.self, forKey: .background) ?? Backdrop()
        fill = try c.decodeIfPresent(Bool.self, forKey: .fill) ?? true
    }

    /// The channel feeding `column`.
    public subscript(column: Channel) -> Channel {
        get {
            switch column {
            case .alpha: alpha
            case .green: green
            case .red: red
            case .blue: blue
            }
        }
        set {
            switch column {
            case .alpha: alpha = newValue
            case .green: green = newValue
            case .red: red = newValue
            case .blue: blue = newValue
            }
        }
    }

    /// Whether every channel is in its own place and on: the picture as it was.
    public var isIdentity: Bool { off.isEmpty && Self.columns.allSatisfy { self[$0] == $0 } }
    /// Nothing said at all: the edit then has no such field, and reads as one made before the tool existed.
    public var isAtRest: Bool { self == Channels() }
    /// Whether the picture this makes can be transparent somewhere: alpha isn't full everywhere, and nothing is behind.
    public var isTransparent: Bool { !fill && (alpha != .alpha || off.contains(.alpha)) }

    /// The block in one column and the block in another trade places, so each column always holds one.
    public mutating func trade(_ from: Channel, _ to: Channel) {
        (self[from], self[to]) = (self[to], self[from])
    }

    /// The block carrying `channel` turned off, or back on; kept in the columns' order, so an edit reads one way.
    public mutating func toggle(_ channel: Channel) {
        off = Self.columns.filter { off.contains($0) != ($0 == channel) }
    }

    /// What the columns show, in the web's words: "Red shows blue", "Green off"; empty with every block at home and on.
    public var sentence: [String] {
        Self.columns.compactMap { k in
            if off.contains(self[k]) { return "\(k.label) off" }
            return self[k] == k ? nil : "\(k.label) shows \(self[k].rawValue)"
        }
    }

    /// Red's, green's, blue's and alpha's rows: how much of red, green and blue each takes, and a constant.
    var rows: [SIMD4<Double>] {
        [red, green, blue, alpha].map { source in
            if off.contains(source) { return .zero }
            switch source {
            case .red: return SIMD4(1, 0, 0, 0)
            case .green: return SIMD4(0, 1, 0, 0)
            case .blue: return SIMD4(0, 0, 1, 0)
            case .alpha: return SIMD4(0, 0, 0, 1)
            }
        }
    }
}

private func over(_ r: SIMD4<Double>, _ c: RGB) -> Double { r.x * c.x + r.y * c.y + r.z * c.z + r.w }

/// The swap on the photosites, as rows over the develop's working colour (the server's `Channels::site_uniform`).
public struct ChannelSites: Sendable, Equatable {
    /// Red's, green's, blue's and alpha's.
    public var rows: [SIMD4<Double>]

    /// `toWork`: white-balanced camera RGB to the working colour.
    public init(_ c: Channels, toWork: Matrix3) {
        let back = toWork.inverse
        let work = c.rows.map { r in
            func column(_ j: Int) -> Double { r.x * back[0, j] + r.y * back[1, j] + r.z * back[2, j] }
            return SIMD4(column(0), column(1), column(2), r.w)
        }
        rows = (0..<3).map { i in work[0] * toWork[i, 0] + work[1] * toWork[i, 1] + work[2] * toWork[i, 2] } + [work[3]]
    }

    public func colour(_ c: RGB) -> RGB { RGB(over(rows[0], c), over(rows[1], c), over(rows[2], c)) }
    /// The opacity the photosites feeding alpha give (`site_alpha`): their light, encoded as a picture shows it.
    public func opacity(_ c: RGB) -> Double { min(SRGB.encode(min(max(over(rows[3], c), 0), 1)), 1) }
}

/// The tool on the finished picture, in the display's linear space where the develop left it (the server's
/// `ChannelParams`, `Channels::uniform`).
public struct ChannelFinish: Sendable, Equatable {
    public var rows: [SIMD4<Double>]
    /// Whether the channels change places here; not where the photosites' already did.
    public var swaps: Bool
    /// The colour behind, sRGB-encoded; nil leaves the picture transparent.
    public var background: RGB?
    /// The display's linear primaries → linear sRGB, and back, as the server builds them for the display: the identity
    /// on an sRGB display; `REC2020_TO_SRGB` over the inverse of `REC2020_TO_P3` on Display P3; `REC2020_TO_SRGB` on
    /// Rec. 2020; `from_srgb` its `mat::inverse` (the identity's left as is).
    public var toSRGB: Matrix3
    public var fromSRGB: Matrix3

    /// `opaque`: for something that holds no transparency (a JPEG, a HEIC, a film's frame), where no fill is black.
    /// `display`: the space the develop ends in, which the picture arrives here in.
    public init(_ c: Channels, stage: ChannelStage, opaque: Bool, display: DevelopPack.Display = .displayP3) {
        rows = c.rows
        swaps = stage == .picture
        background = c.fill ? c.background.srgb : opaque ? .zero : nil
        switch display {
        case .srgb:
            toSRGB = .identity
            fromSRGB = .identity
        case .displayP3:
            toSRGB = DisplayMatrices.rec2020ToSRGB * DisplayMatrices.inverse(DisplayMatrices.rec2020ToP3)
            fromSRGB = DisplayMatrices.inverse(toSRGB)
        case .rec2020:
            toSRGB = DisplayMatrices.rec2020ToSRGB
            fromSRGB = DisplayMatrices.inverse(toSRGB)
        }
    }

    /// The colour (in the display's space, as the develop left it) and its opacity: an opacity is a channel's encoded
    /// value, and the mix over the background is of encoded values, as every viewer of a transparent file makes it.
    public func apply(_ colour: RGB, opacity: Double = 1, _ p: DevelopParameters) -> (colour: RGB, opacity: Double) {
        var c = colour, a = min(max(opacity, 0), 1)
        if swaps {
            let s = toSRGB * c
            c = fromSRGB * RGB(over(rows[0], s), over(rows[1], s), over(rows[2], s))
            a = min(max(SRGB.encode(over(rows[3], s)), 0), 1)
        }
        if let background {
            if a < 1 {
                let s = toSRGB * c
                let e = background * (1 - a) + RGB(SRGB.encode(s.x), SRGB.encode(s.y), SRGB.encode(s.z)) * a
                c = fromSRGB * SRGB.decode(e)
            }
            a = 1
        }
        // Within the display, as the develop's own output is (`flags.y`).
        func held(_ v: Double) -> Double { min(max(v, 0), p.headroom) }
        return (RGB(held(c.x), held(c.y), held(c.z)), a)
    }
}
