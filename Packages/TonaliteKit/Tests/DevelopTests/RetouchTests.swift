// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Retouch's reference (Retouch.swift): plain Swift, so these run on Linux too. After the server's own test
// (tonality-editor, crates/engine/src/retouch.rs) and the web's (web/src/lib/editor/retouch.test.mjs).

@testable import Develop
import Foundation
import Testing

@Suite("Retouch")
struct RetouchTests {
    /// The engine's test scene: a textured surface under light falling off across it, with a dark blemish.
    static let (w, h) = (256, 128)
    static func texture(_ x: Int, _ y: Int) -> Double { 1 + 0.15 * (Double((x * 7 + y * 13) % 11) / 11 - 0.5) }
    static func light(_ x: Int) -> Double { 0.4 * exp2(-Double(x) / 120) }
    static func clean(_ x: Int, _ y: Int) -> Double { light(x) * texture(x, y) }
    static func scene() -> [Float] {
        var img = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w {
            let blemish = hypot(Double(x) - 60, Double(y) - 64) < 9 ? 1.0 : 0.0
            let v = clean(x, y) * (1 - 0.8 * blemish)
            img[3 * (y * w + x)] = Float(v * 1.1); img[3 * (y * w + x) + 1] = Float(v); img[3 * (y * w + x) + 2] = Float(v * 0.9)
        } }
        return img
    }

    /// Mean error in stops over the spot, on green.
    static func error(_ out: [SIMD3<Double>]) -> Double {
        var e = 0.0, n = 0.0
        for y in 52..<76 { for x in 48..<72 {
            e += abs(log2(out[y * w + x].y / clean(x, y)))
            n += 1
        } }
        return e / n
    }

    @Test("Heal matches the light; a clone of the same patch does not; nothing outside the spot moves")
    func healMatchesTheLight() {
        let img = Self.scene()
        func spot(_ kind: SpotKind) -> PixelSpot { PixelSpot(kind: kind, at: SIMD2(60, 64), from: SIMD2(140, 64), radius: 14, feather: 0, opacity: 1) }
        let healed = RetouchFilter.apply(rgb: img, width: Self.w, height: Self.h, spots: [spot(.heal)])
        let cloned = RetouchFilter.apply(rgb: img, width: Self.w, height: Self.h, spots: [spot(.clone)])
        let before = (0..<(Self.w * Self.h)).map { SIMD3(Double(img[3 * $0]), Double(img[3 * $0 + 1]), Double(img[3 * $0 + 2])) }
        let (eb, ec, eh) = (Self.error(before), Self.error(cloned), Self.error(healed))
        #expect(eh < 0.1, "healed \(eh), cloned \(ec), blemish \(eb)")
        #expect(eh < 0.3 * ec)
        for (x, y) in [(10, 10), (100, 64), (200, 100)] {
            #expect(healed[y * Self.w + x] == before[y * Self.w + x])
        }
    }

    @Test("Red eye darkens a red pupil and leaves the rest; feather and opacity soften the edge")
    func redEyeAndEdges() {
        let (w, h) = (64, 64)
        var img = [Float](repeating: 0.3, count: w * h * 3)
        for y in 0..<h { for x in 0..<w where hypot(Double(x) - 32, Double(y) - 32) < 8 {
            img[3 * (y * w + x)] = 0.6; img[3 * (y * w + x) + 1] = 0.1; img[3 * (y * w + x) + 2] = 0.1
        } }
        let fixed = RetouchFilter.apply(rgb: img, width: w, height: h, spots: [PixelSpot(kind: .redEye, at: SIMD2(32, 32), from: SIMD2(32, 32), radius: 10, feather: 0, opacity: 1)])
        let pupil = fixed[32 * w + 32]
        #expect(abs(pupil.x - 0.1) < 1e-6 && abs(pupil.y - 0.1) < 1e-6, "pupil \(pupil)")
        #expect(abs(fixed[5 * w + 5].x - 0.3) < 1e-6 && abs(fixed[5 * w + 5].z - 0.3) < 1e-6)
        // A half-feathered, half-opaque clone of grey over the pupil: at the centre half way, nearer the rim less.
        let soft = RetouchFilter.apply(rgb: img, width: w, height: h, spots: [PixelSpot(kind: .clone, at: SIMD2(32, 32), from: SIMD2(10, 10), radius: 10, feather: 0.5, opacity: 0.5)])
        #expect(abs(soft[32 * w + 32].x - 0.45) < 1e-6)
        #expect(soft[32 * w + 38].x > 0.47 && soft[32 * w + 38].x < 0.50, "\(soft[32 * w + 38].x)")
    }

    @Test("A spot's pixels and box follow the frame and the tile's offset")
    func pixels() {
        let s = Spot(kind: .heal, at: [0.25, 0.5], from: [0.5, 0.5], radius: 0.05, feather: 50, opacity: 80)
        let p = PixelSpot(s, frame: SIMD2(4000, 3000))
        #expect(p.at == SIMD2(1000, 1500) && p.radius == 200 && p.feather == 0.5 && p.opacity == 0.8)
        let q = PixelSpot(s, frame: SIMD2(4000, 3000), offset: SIMD2(900, 1400))
        #expect(q.at == SIMD2(100, 100) && q.from == SIMD2(1100, 100))
        let b = try! #require(q.box(width: 512, height: 512))
        #expect(b.x0 == 0 && b.y0 == 0 && b.x1 == 326 && b.y1 == 326)
        #expect(PixelSpot(s, frame: SIMD2(4000, 3000), offset: SIMD2(3000, 2000)).box(width: 512, height: 512) == nil)
        #expect(abs(Spot.radius(sizeValue: Spot.sizeValue(0.02)) - 0.02) < 1e-12 && Spot.sizeValue(0.002) == 0 && abs(Spot.sizeValue(0.1) - 100) < 1e-9)
    }

    @Test("The source is chosen where the surroundings are most alike, two to four radii away")
    func chooseSource() {
        let (w, h) = (200, 100)
        // Dark left half, bright right half: a spot in the left half takes from the left half.
        let lum = (0..<(w * h)).map { i in Float(i % w < 100 ? -3 : 0) }
        let from = RetouchFilter.chooseSource(lum: lum, width: w, height: h, at: SIMD2(0.3, 0.5), radius: 0.02)
        #expect(from.x < 0.5, "\(from)")
        let d = hypot((from.x - 0.3) * Double(w), (from.y - 0.5) * Double(h)) / (0.02 * Double(w))
        #expect(d > 2 && d < 4, "\(d) radii away")
    }

    @Test("The recipe carries its spots, none by default")
    func recipe() throws {
        var r = EditRecipe()
        #expect(r.spots.isEmpty)
        r.spots = [Spot(kind: .redEye, at: [0.2, 0.3], radius: 0.01)]
        let back = try EditRecipe.decoded(r.encoded())
        #expect(back.spots == r.spots)
    }
}
