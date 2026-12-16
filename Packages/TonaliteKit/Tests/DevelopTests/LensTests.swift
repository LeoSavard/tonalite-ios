// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens correction's model and reference (Lens.swift): plain Swift, so these run on Linux too. After the server's own
// tests (tonality-editor, crates/color/src/lens.rs and crates/raw/src/lens.rs).

@testable import Develop
import Foundation
import Testing

/// A ZV-1 at 9.4 mm, from its own table (the server's test profile).
private func barrel() -> LensProfile {
    let table = [1265, 1218, 1083, 860, 562, 209, -179, -580, -972, -1353, -1725]
    return LensProfile(
        id: "test", label: "test", center: SIMD2(0.5, 0.5),
        distortion: LensCurve(table.enumerated().map { SIMD2(Double($0.offset) / 10, 1 + Double($0.element) / 16384) }),
        required: true)
}

@Suite("Lens correction")
struct LensTests {
    @Test("Curves pass through their points and hold flat past the ends, without overshoot")
    func curves() {
        let c = LensCurve([SIMD2(0, 1), SIMD2(0.5, 2), SIMD2(1, 1.5)])
        #expect(abs(c.value(0.5) - 2) < 1e-12 && abs(c.value(1) - 1.5) < 1e-12 && c.value(3) == 1.5)
        #expect((0...100).allSatisfy { c.value(Double($0) / 100) <= 2 + 1e-12 })
        #expect(LensCurve([]).value(0.3) == 1 && LensCurve([SIMD2(0, 1.2)]).value(0.3) == 1.2)
        #expect(!LensCurve([SIMD2(0, 1), SIMD2(1, 1)]).departs && c.departs)
    }

    @Test("No profile or zero strength is the identity")
    func identity() {
        var p = barrel()
        let off = Lens(distortion: 0, lateralCa: 0, vignetting: 0)
        let e = LensModel.effective(p, off, aspect: 1.5)
        #expect(e.flags == 0 && e.zoom == 1 && e.knots.allSatisfy { $0 == SIMD4(repeating: 1) })
        p.distortion = nil
        let e2 = LensModel.effective(p, Lens(), aspect: 1.5)
        #expect(e2.flags == 0 && e2.zoom == 1)
    }

    @Test("The zoom fills the frame without blank edges, and reaches the photo's edge somewhere")
    func zoom() {
        let aspect = 1.5
        let e = LensModel.effective(barrel(), Lens(), aspect: aspect)
        #expect(e.zoom > 0.9 && e.zoom < 1.2, "zoom \(e.zoom)")
        let hd = (aspect * aspect + 1).squareRoot() / 2
        let (w, h) = (aspect / hd, 1 / hd)
        var touches = false
        for i in 0...200 {
            let t = Double(i) / 200
            for u in [SIMD2(w * (t - 0.5), -h / 2), SIMD2(w * (t - 0.5), h / 2), SIMD2(-w / 2, h * (t - 0.5)), SIMD2(w / 2, h * (t - 0.5))] {
                let p = e.source(u * e.zoom)
                #expect(abs(p.x) <= w / 2 + 1e-3 && abs(p.y) <= h / 2 + 1e-3, "\(u) reads \(p)")
                touches = touches || abs(abs(p.x) - w / 2) < 2e-3 || abs(abs(p.y) - h / 2) < 2e-3
            }
        }
        #expect(touches)
    }

    @Test("A tap through the correction and back lands where it was (the web's screenToSource and sourceToScreen)")
    func tapsThroughTheLens() throws {
        let e = LensModel.effective(barrel(), Lens(), aspect: 1.5)
        let size = SIMD2(300.0, 200.0)
        let p = LensModel.Params(e, center: SIMD2(0.5, 0.5), frame: SIMD2(300, 200))
        func far(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }
        // The centre stays; a corner moves, out to the picture's edge as the barrel is undone.
        #expect(far(p.uncorrected(SIMD2(0.5, 0.5), size: size), SIMD2(0.5, 0.5)) < 1e-12)
        #expect(far(p.uncorrected(SIMD2(0.05, 0.05), size: size), SIMD2(0.05, 0.05)) > 1e-3)
        for q in [SIMD2(0.1, 0.2), SIMD2(0.5, 0.9), SIMD2(0.93, 0.07), SIMD2(0.3, 0.55)] {
            let shown = try #require(p.corrected(q, size: size))
            #expect(far(p.uncorrected(shown, size: size), q) < 1e-7, "\(q) → \(shown)")
        }
    }

    @Test("Half strength halves the displacement and the stops")
    func halfStrength() {
        var p = barrel()
        p.vignetting = LensCurve([SIMD2(0, 1), SIMD2(1, 4)])
        let full = LensModel.effective(p, Lens(), aspect: 1.5)
        let half = LensModel.effective(p, Lens(distortion: 50, vignetting: 50), aspect: 1.5)
        let i = LensModel.knots * 2 / 3
        #expect(abs((half.knots[i].x - 1) - (full.knots[i].x - 1) / 2) < 1e-12)
        #expect(abs(log2(half.knots[i].w) - log2(full.knots[i].w) / 2) < 1e-12)
    }

    @Test("The optical centre follows the orientation")
    func orientedCentre() {
        let c = SIMD2(0.2, 0.7)
        #expect(LensProfile.orientedCenter(c, exifOrientation: 1) == c)
        let r = LensProfile.orientedCenter(c, exifOrientation: 3)
        #expect(abs(r.x - 0.8) < 1e-12 && abs(r.y - 0.3) < 1e-12)
        let q = LensProfile.orientedCenter(c, exifOrientation: 6)
        #expect(abs(q.x - 0.3) < 1e-12 && abs(q.y - 0.2) < 1e-12)
    }

    /// An opcode list as a DNG writes it (big-endian): a WarpRectilinear with one plane and a FixVignetteRadial.
    private func opcodeList() -> Data {
        var d = Data()
        func u32(_ v: UInt32) { for k in [24, 16, 8, 0] { d.append(UInt8((v >> UInt32(k)) & 0xFF)) } }
        func f64(_ v: Double) { for k in stride(from: 56, through: 0, by: -8) { d.append(UInt8((v.bitPattern >> UInt64(k)) & 0xFF)) } }
        u32(2)
        // WarpRectilinear: id 1, DNG version, flags, size; N = 1, 6 coefficients, centre.
        u32(1); u32(0x01030000); u32(0); u32(4 + 48 + 16)
        u32(1)
        for v in [1.0, -0.05, 0.01, 0.0, 0.0, 0.0] { f64(v) }
        f64(0.5); f64(0.5)
        // FixVignetteRadial: id 3; k0…k4, centre.
        u32(3); u32(0x01030000); u32(0); u32(40 + 16)
        for v in [0.3, 0.1, 0.0, 0.0, 0.0] { f64(v) }
        f64(0.5); f64(0.5)
        return d
    }

    @Test("A DNG's opcodes read as a profile: barrel from the warp, a gain from the vignette")
    func opcodes() throws {
        let list = try #require(DNGOpcodes.parse(opcodeList()))
        #expect(list.count == 2)
        guard case .warpRectilinear(let planes, let center) = list[0] else { Issue.record("no warp"); return }
        #expect(planes.count == 1 && planes[0][1] == -0.05 && center == SIMD2(0.5, 0.5))
        guard case .fixVignetteRadial(let k, _) = list[1] else { Issue.record("no vignette"); return }
        #expect(k[0] == 0.3 && k[1] == 0.1)
        let p = try #require(DNGOpcodes.profile(list2: [], list3: list, size: SIMD2(3000, 2000)))
        #expect(p.id == "dng" && p.distortion != nil && p.caRed == nil && p.vignetting != nil)
        // At the corner (r = 1 in the model, 1 in the opcode's), the warp reads from 1 − 0.05 + 0.01 of the radius.
        #expect(abs(p.distortion!.value(1) - 0.96) < 1e-9)
        #expect(abs(p.vignetting!.value(1) - 1.4) < 1e-9 && abs(p.vignetting!.value(0) - 1) < 1e-9)
        // Nothing when nothing departs from 1.
        #expect(DNGOpcodes.profile(list2: [], list3: [.warpRectilinear(planes: [[1, 0, 0, 0, 0, 0]], center: SIMD2(0.5, 0.5))], size: SIMD2(100, 100)) == nil)
        #expect(DNGOpcodes.parse(Data([0, 0, 0, 1, 0])) == nil)
    }

    @Test("The reference remap moves a dot where the model says and brightens the corners by the gain")
    func remap() {
        let (w, h) = (300, 200)
        var profile = LensProfile(
            id: "t", label: "t", center: SIMD2(0.5, 0.5),
            distortion: LensCurve([SIMD2(0, 1), SIMD2(1, 0.9)]), caRed: LensCurve([SIMD2(0, 1), SIMD2(1, 1.002)]),
            vignetting: LensCurve([SIMD2(0, 1), SIMD2(1, 2)]))
        let e = LensModel.effective(profile, Lens(), aspect: Double(w) / Double(h))
        let params = LensModel.Params(e, center: profile.center, frame: SIMD2(w, h))
        let grey = [Float](repeating: 0.1, count: w * h * 3)
        let out = LensModel.remap(rgb: grey, inWidth: w, inHeight: h, params: params, outWidth: w, outHeight: h)
        #expect(abs(out[100 * w + 150].x - 0.1) < 1e-3)
        let corner = out[2 * w + 2].x
        #expect(corner > 0.14 && corner < 0.2, "corner gain \(corner / 0.1)")
        // A single bright pixel shows up where the corrected image reads it from.
        profile.vignetting = nil
        let flat = LensModel.Params(LensModel.effective(profile, Lens(), aspect: Double(w) / Double(h)), center: profile.center, frame: SIMD2(w, h))
        var dot = [Float](repeating: 0, count: w * h * 3)
        dot[3 * (30 * w + 40) + 1] = 1
        let moved = LensModel.remap(rgb: dot, inWidth: w, inHeight: h, params: flat, outWidth: w, outHeight: h)
        var best = (0.0, 0, 0)
        for y in 0..<h { for x in 0..<w where moved[y * w + x].y > best.0 { best = (moved[y * w + x].y, x, y) } }
        let b = flat.sourceBounds(x: Double(best.1), y: Double(best.2), width: 1, height: 1)
        #expect(abs((b.x0 + b.x1) / 2 - 40.5) < 1 && abs((b.y0 + b.y1) / 2 - 30.5) < 1, "peak \(best) reads \(b)")
        // A tile from a crop matches the whole image's rectangle.
        var scene = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w {
            scene[3 * (y * w + x)] = Float(sin(Double(x) * 0.07) * 0.4 + 0.5)
            scene[3 * (y * w + x) + 1] = Float(cos(Double(y) * 0.05) * 0.4 + 0.5)
            scene[3 * (y * w + x) + 2] = Float(sin(Double(x + y) * 0.03) * 0.4 + 0.5)
        } }
        let whole = LensModel.remap(rgb: scene, inWidth: w, inHeight: h, params: params, outWidth: w, outHeight: h)
        let tile = (x: 10, y: 12, w: 64, h: 48)
        let sb = params.sourceBounds(x: Double(tile.x), y: Double(tile.y), width: Double(tile.w), height: Double(tile.h))
        let (cx, cy) = (max(Int(sb.x0.rounded(.down)) - 3, 0), max(Int(sb.y0.rounded(.down)) - 3, 0))
        let (cw, ch) = (min(Int(sb.x1.rounded(.up)) + 3, w) - cx, min(Int(sb.y1.rounded(.up)) + 3, h) - cy)
        var crop = [Float](repeating: 0, count: cw * ch * 3)
        for y in 0..<ch { for x in 0..<cw { for c in 0..<3 { crop[3 * (y * cw + x) + c] = scene[3 * ((cy + y) * w + cx + x) + c] } } }
        let placed = LensModel.Params(e, center: profile.center, frame: SIMD2(w, h), outOffset: SIMD2(Double(tile.x), Double(tile.y)), inOffset: SIMD2(Double(cx), Double(cy)))
        let got = LensModel.remap(rgb: crop, inWidth: cw, inHeight: ch, params: placed, outWidth: tile.w, outHeight: tile.h)
        var worst = 0.0
        for y in 0..<tile.h { for x in 0..<tile.w {
            let a = whole[(tile.y + y) * w + tile.x + x], b = got[y * tile.w + x]
            worst = max(worst, abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
        } }
        #expect(worst < 1e-9, "tile against whole: \(worst)")
    }

    @Test("Defringe takes the colour out of a purple fringe beside an edge and leaves a purple field alone")
    func defringe() {
        let (w, h) = (64, 16)
        var rgb = [Float](repeating: 0, count: w * h * 3)
        // Left dark, right bright, with a purple band on the dark side of the edge; a purple field far from it.
        for y in 0..<h { for x in 0..<w {
            var c: SIMD3<Float> = x < 32 ? SIMD3(0.02, 0.02, 0.02) : SIMD3(0.5, 0.5, 0.5)
            if x >= 29 && x < 32 { c = SIMD3(0.08, 0.02, 0.12) }
            if x < 8 { c = SIMD3(0.08, 0.02, 0.12) }
            rgb[3 * (y * w + x)] = c.x; rgb[3 * (y * w + x) + 1] = c.y; rgb[3 * (y * w + x) + 2] = c.z
        } }
        let hue = DefringeFilter.hueChroma(SIMD3(0.08, 0.02, 0.12)).hue * 180 / .pi
        #expect(hue > 280 && hue < 345, "purple at \(hue)°")
        let out = DefringeFilter.apply(rgb: rgb, width: w, height: h, Defringe(purple: 100), longEdge: 4000)
        let fringe = out[8 * w + 30], field = out[8 * w + 3]
        #expect(abs(fringe.x - fringe.z) < 0.01 && abs(fringe.x - fringe.y) < 0.01, "fringe neutral: \(fringe)")
        #expect(abs(field.x - 0.08) < 1e-6 && abs(field.z - 0.12) < 1e-6, "field kept: \(field)")
        #expect(DefringeFilter.inBand(300 * .pi / 180, from: 280 * .pi / 180, to: 345 * .pi / 180) == 1)
        #expect(DefringeFilter.inBand(10 * .pi / 180, from: 350 * .pi / 180, to: 20 * .pi / 180) == 1, "a band wraps round")
        #expect(DefringeFilter.inBand(100 * .pi / 180, from: 280 * .pi / 180, to: 345 * .pi / 180) == 0)
    }

    @Test("The recipe carries the lens and the defringe, nil by default")
    func recipe() throws {
        var r = EditRecipe()
        #expect(r.lens == nil && r.defringe == nil)
        r.lens = Lens(profile: "dng", distortion: 80)
        r.defringe = Defringe(purple: 40)
        let back = try EditRecipe.decoded(r.encoded())
        #expect(back.lens == r.lens && back.defringe == r.defringe && back.lens?.lateralCa == 100)
    }
}
