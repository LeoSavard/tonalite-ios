// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// 3D LUTs as a look (tonality-editor, crates/color/src/lut.rs, shaders/client/look.wgsl, shaders/common/lut3d.wgsl;
// its DESIGN.md §15, "3D LUTs"): a `.cube` file (Adobe's Cube LUT Specification 1.0, which Resolve and most grading
// tools write) applied after the develop. A creative LUT maps display-encoded colour to display-encoded colour in the
// space it was built in, which the file doesn't say, so the edit does (`LutSpace`): the develop's display-linear
// output (the display's space, Display P3 on screen) is taken into that space and encoding, held to its gamut, through
// the table by tetrahedral interpolation, and back. Develop.metal's `applyLook` is the same arithmetic on the GPU.

import ColorScience
import Foundation

/// The space a LUT was built in: its primaries and its encoding, input and output alike.
public enum LutSpace: String, Codable, Sendable, CaseIterable {
    /// sRGB primaries and the sRGB curve (IEC 61966-2-1): what Photoshop and most photo tools export.
    case srgb
    /// Rec. 709 primaries and BT.1886's γ 2.4 with a zero black: what video grading tools build in.
    case rec709
    /// Display P3: P3 primaries, D65, the sRGB curve.
    case displayP3 = "display-p3"

    /// The web's words (`LutControls.svelte`'s `SPACES`).
    public var label: String {
        switch self {
        case .srgb: "sRGB"
        case .rec709: "Rec.709 video"
        case .displayP3: "Display P3"
        }
    }

    public var note: String {
        switch self {
        case .srgb: "Photoshop and most photo tools build LUTs in sRGB."
        case .rec709: "Video grading tools build for Rec.709 with a γ 2.4 display."
        case .displayP3: "P3 primaries with the sRGB curve, as Apple’s displays."
        }
    }

    /// Linear Rec. 2020 to the space's own linear primaries (Rec. 709's are sRGB's).
    public var fromRec2020: Matrix3 {
        self == .displayP3 ? DisplayMatrices.rec2020ToP3 : DisplayMatrices.rec2020ToSRGB
    }

    /// γ 2.4 (Rec. 709) rather than the sRGB curve.
    public var gamma24: Bool { self == .rec709 }
}

/// A 3D LUT applied as a look, by the id it is stored under (`LookLut`).
public struct LookLut: Codable, Sendable, Hashable {
    /// The file's id: the first 16 hex digits of its SHA-256, as Tonalité's server stores it.
    public var id: String
    /// The name it was brought in under, so the edit still says what it was where the file is missing.
    public var name: String
    /// 0…100: how much of the LUT's change is taken, mixed in its own encoding.
    public var amount = 100.0
    public var space = LutSpace.srgb

    public init(id: String, name: String, amount: Double = 100, space: LutSpace = .srgb) {
        (self.id, self.name, self.amount, self.space) = (id, name, amount, space)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 100
        space = try c.decodeIfPresent(LutSpace.self, forKey: .space) ?? .srgb
    }

    /// The matrices the pass runs with for a develop that ended in `display` (`LookLut::uniform`): the display's
    /// linear colour into the LUT's own primaries, `from_rec2020(space) × inverse(display_from_rec2020(display))`,
    /// and its `mat::inverse` back.
    public func matrices(for display: DevelopPack.Display) -> (toLut: Matrix3, fromLut: Matrix3) {
        let toLut = space.fromRec2020 * DisplayMatrices.inverse(display.fromRec2020)
        return (toLut, DisplayMatrices.inverse(toLut))
    }

    /// The look on one colour of the develop's output, in the display's space it ended in (the pass's `main`): the
    /// colour taken into the LUT's space and held to its gamut, encoded, through the table, mixed by the amount in that
    /// encoding, decoded and back; what the gamut held back returns in proportion to what the LUT left, so an amount of
    /// 0 changes nothing.
    public func apply(_ c: RGB, _ lut: CubeLut, display: DevelopPack.Display = .displayP3) -> RGB {
        let amount = min(max(self.amount, 0), 100) / 100
        guard amount > 0 else { return c }
        let (toLut, fromLut) = matrices(for: display)
        let inside = (toLut * c).clamped(lowerBound: RGB(repeating: 0), upperBound: RGB(repeating: 1))
        let e = RGB(encode(inside.x), encode(inside.y), encode(inside.z))
        let t = (e - lut.domainMin) / (lut.domainMax - lut.domainMin)
        let graded = lut.sample(normalised: t)
        let held = c - fromLut * inside
        let mixed = e + (graded - e) * amount
        return fromLut * RGB(decode(mixed.x), decode(mixed.y), decode(mixed.z)) + held * (1 - amount)
    }

    func encode(_ v: Double) -> Double {
        let v = min(max(v, 0), 1)
        if space.gamma24 { return pow(v, 1 / 2.4) }
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    func decode(_ v: Double) -> Double {
        let v = min(max(v, 0), 1)
        if space.gamma24 { return pow(v, 2.4) }
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
}

/// A parsed `.cube` file's 3D table. Entries run red fastest, then green, then blue, as the file lists them.
public struct CubeLut: Sendable, Equatable {
    /// The largest table taken: no grading tool writes more than 65³, and 129³ is already 34 MB of floats.
    public static let maxSize = 129

    public var title: String?
    public var size: Int
    public var domainMin: RGB
    public var domainMax: RGB
    public var table: [SIMD3<Float>]

    public init(title: String? = nil, size: Int, domainMin: RGB = RGB(repeating: 0), domainMax: RGB = RGB(repeating: 1), table: [SIMD3<Float>]) {
        (self.title, self.size, self.domainMin, self.domainMax, self.table) = (title, size, domainMin, domainMax, table)
    }

    /// Why a file is refused, in the web's words.
    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public let description: String
        public init(description: String) { self.description = description }
    }

    /// Parses a `.cube` file (`parse_cube`). Keywords other than the specification's are skipped, as it asks; a 1D
    /// table, or a file with both, is refused rather than half-applied.
    public init(cube text: String) throws {
        var title: String?
        var size: Int?
        var lo = RGB(repeating: 0), hi = RGB(repeating: 1)
        var table: [SIMD3<Float>] = []
        func triple(_ rest: Substring, _ line: Int) throws -> SIMD3<Double> {
            let v = rest.split(whereSeparator: \.isWhitespace).map { Double($0) }
            guard v.count == 3, let a = v[0], let b = v[1], let c = v[2] else {
                throw ParseError(description: "line \(line): expected three numbers")
            }
            return SIMD3(a, b, c)
        }
        for (n, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = n + 1
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            let parts = l.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let key = parts[0]
            let rest = parts.count > 1 ? parts[1].drop { $0.isWhitespace } : ""
            switch key {
            case "TITLE":
                title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            case "LUT_3D_SIZE":
                guard let s = Int(rest.trimmingCharacters(in: .whitespaces)) else {
                    throw ParseError(description: "line \(line): LUT_3D_SIZE is not a number")
                }
                guard (2...Self.maxSize).contains(s) else {
                    throw ParseError(description: "LUT_3D_SIZE \(s) is outside 2…\(Self.maxSize)")
                }
                size = s
            case "LUT_1D_SIZE":
                throw ParseError(description: "this is a 1D LUT; only 3D LUTs are supported")
            case "DOMAIN_MIN":
                lo = try triple(rest, line)
            case "DOMAIN_MAX":
                hi = try triple(rest, line)
            case "LUT_3D_INPUT_RANGE":
                // Resolve's older form: one range for all three channels.
                let v = rest.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                guard v.count == 2 else { throw ParseError(description: "line \(line): expected two numbers") }
                (lo, hi) = (RGB(repeating: v[0]), RGB(repeating: v[1]))
            default:
                if let first = key.first, first.isNumber || first == "-" || first == "." || first == "+" {
                    table.append(SIMD3<Float>(try triple(Substring(l), line)))
                }
            }
        }
        guard let size else { throw ParseError(description: "no LUT_3D_SIZE: not a 3D .cube file") }
        let expected = size * size * size
        guard table.count == expected else {
            throw ParseError(description: "LUT_3D_SIZE \(size) needs \(expected) entries; the file has \(table.count)")
        }
        guard hi.x > lo.x, hi.y > lo.y, hi.z > lo.z else {
            throw ParseError(description: "DOMAIN_MAX must exceed DOMAIN_MIN in every channel")
        }
        guard table.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
            throw ParseError(description: "the table holds a value that is not a number")
        }
        self.init(title: title, size: size, domainMin: lo, domainMax: hi, table: table)
    }

    /// The table at a point normalised to its domain (0…1 each way, clamped), by tetrahedral interpolation (Kasson,
    /// Nin, Plouffe and Hafner, "Performing color space conversions with three-dimensional linear interpolation",
    /// 1995), which keeps the grey axis on the table's own greys, as trilinear does not (`sample`).
    public func sample(normalised t: RGB) -> RGB {
        let n = size
        func at(_ i: SIMD3<Int>) -> RGB { RGB(table[i.x + n * (i.y + n * i.z)]) }
        let p = t.clamped(lowerBound: RGB(repeating: 0), upperBound: RGB(repeating: 1)) * Double(n - 1)
        let base = SIMD3(min(Int(p.x), n - 2), min(Int(p.y), n - 2), min(Int(p.z), n - 2))
        let f = p - RGB(base)
        // The tetrahedron holding the point, by the order of its fractions: with fₐ ≥ f_b ≥ f_c it is the walk
        // (0,0,0) → along a → then b → (1,1,1), weighted 1 − fₐ, fₐ − f_b, f_b − f_c and f_c. Ties as the shader
        // breaks them.
        let (a, ab, w): (SIMD3<Int>, SIMD3<Int>, RGB) =
            if f.x >= f.y && f.y >= f.z { (SIMD3(1, 0, 0), SIMD3(1, 1, 0), RGB(f.x, f.y, f.z)) }
            else if f.x >= f.z && f.z >= f.y { (SIMD3(1, 0, 0), SIMD3(1, 0, 1), RGB(f.x, f.z, f.y)) }
            else if f.y >= f.x && f.x >= f.z { (SIMD3(0, 1, 0), SIMD3(1, 1, 0), RGB(f.y, f.x, f.z)) }
            else if f.y >= f.z && f.z >= f.x { (SIMD3(0, 1, 0), SIMD3(0, 1, 1), RGB(f.y, f.z, f.x)) }
            else if f.z >= f.x && f.x >= f.y { (SIMD3(0, 0, 1), SIMD3(1, 0, 1), RGB(f.z, f.x, f.y)) }
            else { (SIMD3(0, 0, 1), SIMD3(0, 1, 1), RGB(f.z, f.y, f.x)) }
        let one = SIMD3(1, 1, 1)
        return at(base) * (1 - w.x) + at(base &+ a) * (w.x - w.y) + at(base &+ ab) * (w.y - w.z) + at(base &+ one) * w.z
    }
}
