// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The `.cube` reader and the look (tonality-editor, crates/color/src/lut.rs's tests and look.wgsl).

import Foundation
import Testing
import ColorScience
@testable import Develop

struct LookLutTests {
    func far(_ a: RGB, _ b: RGB) -> Double { let d = a - b; return max(abs(d.x), abs(d.y), abs(d.z)) }

    static func identity(_ n: Int) -> String {
        var s = "TITLE \"identity\"\n# a comment\nLUT_3D_SIZE \(n)\n"
        let m = Double(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n { s += "\(Double(r) / m) \(Double(g) / m) \(Double(b) / m)\n" } } }
        return s
    }

    @Test func parsesAndReproducesAnIdentity() throws {
        let lut = try CubeLut(cube: Self.identity(5))
        #expect(lut.title == "identity")
        #expect(lut.size == 5)
        for c in [RGB(0.1, 0.7, 0.33), RGB(0, 1, 0.5), RGB(0.95, 0.05, 0.6)] {
            let o = lut.sample(normalised: c)
            #expect(far(o, c) < 1e-6, "\(c) → \(o)")
        }
    }

    /// Red runs fastest: the entry after the first is (1/(n−1), 0, 0).
    @Test func readsRedFastest() throws {
        var text = "LUT_3D_SIZE 2\n"
        for i in 0..<8 { text += "\(i) \(10 + i) \(20 + i)\n" }
        let lut = try CubeLut(cube: text)
        #expect(lut.sample(normalised: RGB(1, 0, 0)) == RGB(1, 11, 21))
        #expect(lut.sample(normalised: RGB(0, 1, 0)) == RGB(2, 12, 22))
        #expect(lut.sample(normalised: RGB(0, 0, 1)) == RGB(4, 14, 24))
    }

    @Test func honoursTheDomain() throws {
        let text = Self.identity(3).replacingOccurrences(
            of: "LUT_3D_SIZE 3", with: "LUT_3D_SIZE 3\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2")
        let lut = try CubeLut(cube: text)
        // Input 1.0 is the middle of a [0, 2] domain, which the identity table maps to 0.5.
        let look = LookLut(id: "x", name: "x")
        let e = look.encode(0.2)
        let t = (RGB(repeating: e) - lut.domainMin) / (lut.domainMax - lut.domainMin)
        #expect(abs(lut.sample(normalised: t).x - e / 2) < 1e-6)
        #expect(lut.domainMax == RGB(repeating: 2))
    }

    @Test func refusesWhatItCannotApply() {
        func error(_ text: String) -> String {
            do { _ = try CubeLut(cube: text); return "" } catch { return "\(error)" }
        }
        #expect(error("LUT_1D_SIZE 4\n0 0 0\n").contains("1D"))
        #expect(error("LUT_3D_SIZE 2\n0 0 0\n").contains("8 entries"))
        #expect(error("0 0 0\n").contains("LUT_3D_SIZE"))
        #expect(!error("LUT_3D_SIZE 2\n0 0\n").isEmpty)
        #expect(error("LUT_3D_SIZE 200\n").contains("outside"))
    }

    /// Greys stay on the table's greys: a table that only darkens its grey axis leaves greys grey.
    @Test func tetrahedralKeepsGreysGrey() throws {
        let n = 9
        let m = Double(n - 1)
        var s = "LUT_3D_SIZE \(n)\n"
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = RGB(Double(r), Double(g), Double(b)) / m
            let grey = (c.x + c.y + c.z) / 3
            let o = c - RGB(repeating: 0.2 * grey * (1 - grey))
            s += "\(o.x) \(o.y) \(o.z)\n"
        } } }
        let lut = try CubeLut(cube: s)
        for v in [0.13, 0.5, 0.77] {
            let o = lut.sample(normalised: RGB(repeating: v))
            #expect(abs(o.x - o.y) < 1e-9 && abs(o.y - o.z) < 1e-9, "\(v) → \(o)")
        }
    }

    /// An identity table gives back every colour inside the LUT's gamut, at any amount and in any space. One outside
    /// it is held to the gamut at full amount, as the tool that built the table held it, and comes back in proportion
    /// to what the amount leaves.
    @Test func anIdentityLookChangesNothingInGamut() throws {
        let identity = try CubeLut(cube: Self.identity(17))
        // Colours of the smallest gamut, sRGB's, which all three spaces hold; the develop's output read here in
        // Rec. 2020 (a video frame's), so the matrices are the spaces' own from the working space.
        let colours = [RGB(0.18, 0.18, 0.18), RGB(0.5, 0.2, 0.05), RGB(0.02, 0.6, 0.3), RGB(0.9, 0.7, 0.8), RGB(1, 0, 0)]
            .map { LutSpace.srgb.fromRec2020.inverse * $0 }
        for space in LutSpace.allCases {
            for amount in [100.0, 40] {
                let look = LookLut(id: "i", name: "identity", amount: amount, space: space)
                for c in colours {
                    let o = look.apply(c, identity, display: .rec2020)
                    #expect(far(o, c) < 1e-9, "\(space) \(amount): \(c) → \(o)")
                }
                // In Display P3, where the screen's develop ends, the same colours as P3 values.
                let m = look.matrices(for: .displayP3)
                #expect(m.toLut.maxDifference(to: space.fromRec2020 * DisplayMatrices.p3ToRec2020) < 1e-12)
                #expect((m.toLut * m.fromLut).maxDifference(to: .identity) < 1e-12)
                for c in colours {
                    let inP3 = DisplayMatrices.rec2020ToP3 * c
                    #expect(far(look.apply(inP3, identity), inP3) < 1e-9, "\(space) \(amount) in P3: \(c)")
                }
            }
        }
        let wide = RGB(0, 0.9, 0.3)
        let srgb = LutSpace.srgb.fromRec2020
        let full = LookLut(id: "i", name: "identity").apply(wide, identity, display: .rec2020)
        #expect(far(full, srgb.inverse * (srgb * wide).clamped(lowerBound: .zero, upperBound: .one)) < 1e-9)
        let some = LookLut(id: "i", name: "identity", amount: 40).apply(wide, identity, display: .rec2020)
        #expect(far(some, full + (wide - full) * 0.6) < 1e-9)
        var invert = "LUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { invert += "\(1 - r) \(1 - g) \(1 - b)\n" } } }
        let none = LookLut(id: "n", name: "invert", amount: 0)
        #expect(none.apply(RGB(0.3, 0.2, 0.1), try CubeLut(cube: invert)) == RGB(0.3, 0.2, 0.1))
        let inverted = LookLut(id: "n", name: "invert", amount: 100, space: .rec709)
        // In γ 2.4, black inverts to white: (1,1,1) in Rec. 709 is (1,1,1) in Display P3 and in Rec. 2020.
        #expect(far(inverted.apply(RGB(0, 0, 0), try CubeLut(cube: invert)), RGB(1, 1, 1)) < 1e-9)
        #expect(far(inverted.apply(RGB(0, 0, 0), try CubeLut(cube: invert), display: .rec2020), RGB(1, 1, 1)) < 1e-9)
    }

    @Test func recipeCarriesTheLut() throws {
        var r = EditRecipe()
        r.lut = LookLut(id: "0123456789abcdef", name: "Teal", amount: 60, space: .displayP3)
        let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        #expect(json.contains("\"display-p3\""))
        #expect(try EditRecipe.decoded(Data(json.utf8)).lut == r.lut)
        let bare = try JSONDecoder().decode(LookLut.self, from: Data(#"{"id":"a","name":"b"}"#.utf8))
        #expect(bare.amount == 100 && bare.space == .srgb)
    }
}
