// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Clarity calibrated to the common range: the server's process version 14 (tonality-editor, crates/color/src/params.rs
// `CLARITY_VERSION`, `Presence::uniform`, `local_contrast_stops`; its docs/PEER.md S-28), the recipe's process 3. Plain
// Swift, so these run on Linux too.

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("Clarity from process version 14")
struct ClarityTests {
    /// The server's own test vector (its S-28, `local_contrast_matches_the_phones_test_vector`): one map texel's
    /// coefficients, a RAW's black and white at the cameras' points, the pixel exposed 1.5× its source, and the change
    /// in stops at five settings — Texture 0 and Clarity +30, +100 and −50 at version 14, Clarity +60 at 13, and Texture
    /// +20 with Clarity +30 at 14. Within 2 × 10⁻⁶, as the server holds its own mirror.
    @Test("The server's test vector, within 2e-6 stop")
    func serversVector() {
        let coef = SIMD4<Double>(0.95, -0.1, 0.85, -0.4), wide = SIMD2<Double>(0.75, -0.8)
        let range = SIMD2<Double>(-5.8, 4.65)
        let settings: [(texture: Double, clarity: Double, calibrated: Bool)] = [
            (0, 30, true), (0, 100, true), (0, -50, true), (0, 60, false), (20, 30, true),
        ]
        let table: [(Double, [Double])] = [
            (-10, [-0.080781, -0.404411, 0.033486, -0.409358, -0.160245]),
            (-7, [-0.335482, -1.234801, 0.149502, -0.237973, -0.382612]),
            (-4, [-0.048733, -0.247711, 0.037492, -0.059968, -0.068702]),
            (-2.5, [0.097363, 0.482269, -0.018749, 0.029996, 0.092383]),
            (0, [0.335482, 1.234801, -0.11229, 0.179141, 0.354424]),
            (2, [0.33705, 1.237517, -0.119641, 0.296063, 0.374795]),
            (3.5, [0, 0, 0, 0.381443, 0.054975]),
        ]
        var worst = 0.0
        for (l, want) in table {
            for (s, w) in zip(settings, want) {
                let local = LocalMap.uniform(texture: s.texture, clarity: s.clarity, dehaze: 0, calibrated: s.calibrated)
                let got = LocalMap.localContrastStops(
                    l: l, exposed: l + log2(1.5), coef: coef, wide: wide, local: local, range: range)
                worst = max(worst, abs(got - w))
                #expect(abs(got - w) < 2e-6, "ℓ \(l), \(s): \(got) against \(w)")
            }
        }
        print("ClarityTests.serversVector: worst difference \(worst) stop")
    }

    /// `clarity_is_calibrated_from_version_14_and_kept_before`, the server's: 0 is the identity, the response is odd
    /// and rises with the slider, gentle near 0, 2.5 at +100 and −1 at −100; before 14, exactly the old uniform.
    @Test("Clarity's gain and the uniform, as the server's")
    func uniform() {
        #expect(LocalMap.clarityGain(0) == 0)
        #expect(LocalMap.uniform(texture: 0, clarity: 0, dehaze: 0, calibrated: true) == .zero)
        var last = -Double.infinity
        for i in -100...100 {
            let c = Double(i) / 100
            func r(_ c: Double) -> Double { let g = LocalMap.clarityGain(c); return c > 0 ? g / LocalMap.clarityGainMax : g }
            #expect(abs(r(-c) + r(c)) < 1e-12, "odd at \(c)")
            let g = LocalMap.clarityGain(c)
            #expect(g > last || i == -100, "rises at \(c)")
            last = g
            let u = LocalMap.uniform(texture: 0, clarity: Double(i), dehaze: 0, calibrated: true)
            #expect(u.y == Float(g) && u.z == (i == 0 ? 0 : 2))
        }
        #expect(LocalMap.clarityGain(1) == 2.5 && LocalMap.clarityGain(-1) == -1)
        // The server's listed values (its S-28).
        for (v, g) in [(10.0, 0.1375), (30, 0.4875), (60, 1.2), (100, 2.5), (-50, -0.375), (-100, -1)] {
            #expect(abs(LocalMap.clarityGain(v / 100) - g) < 1e-12, "\(v): \(LocalMap.clarityGain(v / 100))")
        }
        #expect(LocalMap.uniform(texture: 0, clarity: 250, dehaze: 0, calibrated: true)
            == LocalMap.uniform(texture: 0, clarity: 100, dehaze: 0, calibrated: true))
        for v in [-100.0, -37.5, 0, 12, 80, 100, 140] {
            let c = min(max(v, -100), 100) / 100
            #expect(LocalMap.uniform(texture: 20, clarity: v, dehaze: -10, calibrated: false) == SIMD4(0.2, Float(c), 1, -0.1))
        }
    }

    /// The version rule: a new recipe is at process 3, the server's 14; one saved before (process 2, or none) keeps
    /// the Clarity it was made with, its pixels exactly as before.
    @Test("A new recipe gets the new Clarity; one from before keeps the old, exactly")
    func versions() throws {
        #expect(EditRecipe().process == 3 && EditRecipe().clarityCalibrated)
        let old = try EditRecipe.decoded(Data(#"{"process":2,"presence":{"texture":20,"clarity":60}}"#.utf8))
        let none = try EditRecipe.decoded(Data(#"{"presence":{"texture":20,"clarity":60}}"#.utf8))
        #expect(!old.clarityCalibrated && !none.clarityCalibrated && none.process == 2)
        #expect(try EditRecipe.decoded(EditRecipe().encoded()).process == 3)
        // A recipe that sets nothing is default whatever process it names.
        var unset = EditRecipe()
        unset.process = 2
        #expect(unset.isDefault)

        // The old rendering, pixel for pixel: process 2 through `Develop.apply` is the formula as it always was.
        let (w, h) = (48, 32)
        let image = LocalMapTests.frame(w, h) { x, y in 0.05 + 0.6 * Double((x * 7 + y * 13) % 17) / 17 + (x < 24 ? 0.4 : 0) }
        let map = LocalMap(rgb: image, width: w, height: h)
        let p2 = DevelopParameters(old, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        var new = old
        new.process = 3
        let p3 = DevelopParameters(new, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(p2.local == SIMD4(0.2, 0.6, 1, 0) && p3.local == SIMD4(0.2, Float(LocalMap.clarityGain(0.6)), 2, 0))
        var moved = 0
        for i in stride(from: 0, to: w * h, by: 5) {
            let c = RGB(Double(image[3 * i]), Double(image[3 * i + 1]), Double(image[3 * i + 2]))
            let at = LocalMap.position(x: i % w, y: i / w, width: w, height: h)
            let model = map.model(at: at)
            let lit = p2.primaries * (p2.whiteBalance * c) * p2.gain
            let before = LocalMap.localContrast(c, lit, model: model, texture: 0.2, clarity: 0.6)
            let viaUniform = LocalMap.localContrast(c, lit, model: model, wide: map.wideModel(at: at), amount: p2.local, range: p2.clarityRange)
            // The uniform carries floats, as the GPU's: the same within its rounding.
            #expect(((before - viaUniform) * (before - viaUniform)).sum() < 1e-14)
            let a = Develop.apply(c, p2, local: model, wide: map.wideModel(at: at))
            let b = Develop.apply(c, p2, local: model)
            #expect(a == b, "the wide band is not read before 14")
            if Develop.apply(c, p3, local: model, wide: map.wideModel(at: at)) != a { moved += 1 }
        }
        #expect(moved > 0, "process 3 renders the new Clarity")
    }

    /// A section taken from another version or photo: Light brings its Clarity's process with it; the tone rendering
    /// leaves the target's Clarity as it was.
    @Test("Light carries Clarity's process; the rendering doesn't")
    func sections() {
        var old = EditRecipe()
        old.process = 2
        old.presence = Presence(clarity: 40)
        var new = EditRecipe()
        new.presence = Presence(clarity: -20)
        var a = old
        EditSection.light.take(from: new, into: &a)
        #expect(a.clarityCalibrated && a.presence == new.presence)
        var b = new
        EditSection.light.take(from: old, into: &b)
        #expect(!b.clarityCalibrated && b.presence == old.presence)
        var c = old
        EditSection.rendering.take(from: new, into: &c)
        #expect(!c.clarityCalibrated)
    }

    /// The wide band: a third self-guided filter, radius 0.03 of the long edge and ε 0.5, flat on a flat frame.
    @Test("The map's third band: its radius, and flat on a flat frame")
    func wideBand() {
        #expect(LocalMap.radius(width: 6912, height: 5184, share: LocalMap.wideRadiusShare) == 30)
        #expect(LocalMap.radius(width: 1024, height: 700, share: LocalMap.wideRadiusShare) == 31)
        let flat = LocalMapTests.frame(40, 40) { _, _ in 0.3 }
        let map = LocalMap(rgb: flat, width: 40, height: 40)
        let m = map.wideModel(at: LocalMap.position(x: 20, y: 20, width: 40, height: 40))
        let l = LocalMap.guide(RGB(repeating: Double(Float(0.3))))
        #expect(abs(m.x * l + m.y - l) < 1e-6, "the base of a flat frame is the frame")
        // A developed file's range for the midtone weight is the server's constant.
        var r = EditRecipe()
        r.presence = Presence(clarity: 40)
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false).clarityRange == SIMD2(-6, 2.47))
        let raw = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(raw.clarityRange == SIMD2(raw.black, raw.white))
    }
}

/// Held to the server's own code (dev/reference's `local-contrast` case; docs/TESTING.md, "Against the server's own
/// code"): `local_contrast_stops` and `Presence::uniform` over a grid of pixels, maps and settings on both sides of
/// process version 14, and the map the server's GPU makes of a frame of formulas, its three bands.
@Suite("Local contrast against the server")
struct LocalContrastReferenceTests {
    struct Vectors: Decodable {
        struct Setting: Decodable {
            let texture: Double
            let clarity: Double
            let processVersion: Int
            let local: [Float]
        }
        struct Sample: Decodable {
            let l: Double
            let exposed: Double
            let coef: [Double]
            let wide: [Double]
            let range: [Double]
            let stops: [Double]
        }
        struct Map: Decodable {
            let width: Int
            let height: Int
            let mapWidth: Int
            let mapHeight: Int
            let pixels: [Float]
            let bands: [Double]
            let wide: [Double]
        }
        let server: ReferenceVectors.Header.Server
        let settings: [Setting]
        let samples: [Sample]
        let map: Map?
    }

    static let files = ReferenceVectors.files(case: "local-contrast")

    @Test("The vectors kept in the repository are found")
    func found() {
        #expect(Self.files.contains { $0.lastPathComponent == "local-contrast-grid.json" })
    }

    /// The same formula in double precision on both sides, from the same single-precision uniform: rounding alone.
    @Test("Each pixel's change in stops, and each setting's uniform, are the server's", arguments: files)
    func perPixel(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        #expect(v.samples.count > 100 && v.settings.count >= 8)
        let locals = v.settings.map {
            LocalMap.uniform(texture: $0.texture, clarity: $0.clarity, dehaze: 0, calibrated: $0.processVersion >= 14)
        }
        for (s, local) in zip(v.settings, locals) {
            #expect(local == SIMD4(s.local[0], s.local[1], s.local[2], s.local[3]), "\(s.texture), \(s.clarity) at \(s.processVersion)")
        }
        var worst = 0.0
        for sample in v.samples {
            for (local, want) in zip(locals, sample.stops) {
                let got = LocalMap.localContrastStops(
                    l: sample.l, exposed: sample.exposed, coef: SIMD4(sample.coef[0], sample.coef[1], sample.coef[2], sample.coef[3]),
                    wide: SIMD2(sample.wide[0], sample.wide[1]), local: local, range: SIMD2(sample.range[0], sample.range[1]))
                worst = max(worst, abs(got - want))
            }
        }
        print("LocalContrastReferenceTests.perPixel: \(v.samples.count * locals.count) values, worst \(worst) stop (server \(v.server.commit.prefix(7)))")
        #expect(worst < 1e-9)
    }

    /// The map: the server makes it on the GPU in single precision from the half-precision frame; the phone's reference
    /// in double. Each band's base (a·ℓ + b at the texel's own ℓ), and what Clarity +60 and +100 and Texture 60 with
    /// Clarity −40 at 14 make of each pixel from either map, within 2 × 10⁻⁴ stop (measured at 69fab25: 2.2 × 10⁻⁵ for
    /// the bases, 4.2 × 10⁻⁵ for the change), ten times under the server's own bound between its shader and its
    /// mirror.
    @Test("The map's three bands are the server's", arguments: files)
    func map(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let m = try #require(v.map, "made with the harness's GPU")
        let phone = LocalMap(rgb: m.pixels, width: m.width, height: m.height)
        #expect(phone.width == m.mapWidth && phone.height == m.mapHeight)
        let n = m.mapWidth * m.mapHeight
        var worst = (fine: 0.0, mid: 0.0, wide: 0.0)
        for i in 0..<n {
            // The texel's own guide, as both filtered it (one pixel a texel at this size).
            let l = LocalMap.guide(RGB(Double(m.pixels[3 * i]), Double(m.pixels[3 * i + 1]), Double(m.pixels[3 * i + 2])))
            func base(_ a: Double, _ b: Double) -> Double { a * l + b }
            worst.fine = max(worst.fine, abs(base(phone.fineA[i], phone.fineB[i]) - base(m.bands[4 * i], m.bands[4 * i + 1])))
            worst.mid = max(worst.mid, abs(base(phone.a[i], phone.b[i]) - base(m.bands[4 * i + 2], m.bands[4 * i + 3])))
            worst.wide = max(worst.wide, abs(base(phone.wideA[i], phone.wideB[i]) - base(m.wide[2 * i], m.wide[2 * i + 1])))
        }
        // Each pixel's change from either map, as develop reads it at the pixel's centre (one pixel a texel here).
        var change = 0.0
        let settings = [
            LocalMap.uniform(texture: 0, clarity: 60, dehaze: 0, calibrated: true),
            LocalMap.uniform(texture: 60, clarity: -40, dehaze: 0, calibrated: true),
            LocalMap.uniform(texture: 0, clarity: 100, dehaze: 0, calibrated: true),
        ]
        for i in 0..<n {
            let c = RGB(Double(m.pixels[3 * i]), Double(m.pixels[3 * i + 1]), Double(m.pixels[3 * i + 2]))
            let l = LocalMap.guide(c)
            let at = LocalMap.position(x: i % m.width, y: i / m.width, width: m.width, height: m.height)
            let server = SIMD4(m.bands[4 * i], m.bands[4 * i + 1], m.bands[4 * i + 2], m.bands[4 * i + 3])
            let serverWide = SIMD2(m.wide[2 * i], m.wide[2 * i + 1])
            for local in settings {
                func stops(_ coef: SIMD4<Double>, _ wide: SIMD2<Double>) -> Double {
                    LocalMap.localContrastStops(
                        l: l, exposed: l + 0.5, coef: coef, wide: wide, local: local, range: SIMD2(-5.8, 4.65))
                }
                change = max(change, abs(stops(phone.model(at: at), phone.wideModel(at: at)) - stops(server, serverWide)))
            }
        }
        print("LocalContrastReferenceTests.map: \(m.mapWidth)×\(m.mapHeight), worst base: fine \(worst.fine), edge-preserving \(worst.mid), wide \(worst.wide) stop; worst change \(change) stop")
        #expect(worst.fine < 2e-4 && worst.mid < 2e-4 && worst.wide < 2e-4)
        #expect(change < 2e-4)
    }
}
