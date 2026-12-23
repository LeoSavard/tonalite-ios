// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The crop's map and its fitting, held to the server's own tests (tonality-editor, crates/color/src/geometry.rs).

import ColorScience
@testable import Develop
import Foundation
import Testing

@Suite("Crop and straighten")
struct GeometryTests {
    @Test("A photo whose file asks for a crop starts cropped to it, and Reset then says all of the picture outright")
    func theFilesCrop() {
        let crop = Crop(left: 0.03, top: 0.08, right: 0.98, bottom: 0.94)
        let start = EditRecipe().starting(cropped: crop)
        #expect(start.geometry?.crop == crop && start.geometry?.rotate == 0 && start.geometry?.angle == 0)
        #expect(start.geometry?.isResettable == true)
        // No crop asked, all of the picture, one out of order or outside it, or a recipe with a geometry: as it was.
        #expect(EditRecipe().starting(cropped: nil) == EditRecipe() && EditRecipe().starting(cropped: Crop()) == EditRecipe())
        #expect(EditRecipe().starting(cropped: Crop(left: 0.5, top: 0, right: 0.5, bottom: 1)) == EditRecipe())
        #expect(EditRecipe().starting(cropped: Crop(left: -0.1, top: 0, right: 1, bottom: 1)) == EditRecipe())
        var turned = EditRecipe()
        turned.geometry = Geometry()
        turned.geometry?.rotate = 1
        #expect(turned.starting(cropped: crop) == turned)
        // What Reset leaves: nothing for any other photo; for this one, all of the picture, which is not "never edited".
        #expect(Geometry.kept(nil, fileAsksForACrop: false) == nil && Geometry.kept(Geometry(), fileAsksForACrop: false) == nil)
        #expect(Geometry.kept(nil, fileAsksForACrop: true) == Geometry() && Geometry.kept(Geometry(), fileAsksForACrop: true) == Geometry())
        #expect(Geometry.kept(start.geometry, fileAsksForACrop: true) == start.geometry)
        #expect(Geometry.kept(start.geometry, fileAsksForACrop: false) == start.geometry)
        #expect(!Geometry().isResettable)
        // The ratio lock alone is kept, as before, and can be reset.
        var locked = Geometry()
        locked.ratio = 1.5
        #expect(Geometry.kept(locked, fileAsksForACrop: false) == locked && locked.isResettable)
        // All of the picture said outright draws as no geometry does.
        #expect(Geometry().isIdentity)
    }

    /// The server's test picture: 3:2.
    static let a = 1.5

    private func close(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> Bool { abs(p.x - q.x) < 1e-9 && abs(p.y - q.y) < 1e-9 }

    @Test("Nothing set is the identity")
    func nothingSet() {
        let g = Geometry()
        #expect(g.isIdentity)
        let m = g.toPicture(Self.a)
        for p in [SIMD2(0.0, 0.0), SIMD2(0.3, 0.7), SIMD2(1.0, 1.0)] { #expect(close(Geometry.map(m, p), p)) }
        #expect(g.outputSize(SIMD2(3000, 2000)) == SIMD2(3000, 2000))
        #expect(g.autoCrop(Self.a) == Crop())
        #expect(close(g.quad(Self.a)[2], SIMD2(1, 1)))
    }

    @Test("The crop is where the output reads")
    func theCrop() {
        var g = Geometry()
        g.crop = Crop(left: 0.1, top: 0.2, right: 0.6, bottom: 0.9)
        let m = g.toPicture(Self.a)
        #expect(close(Geometry.map(m, SIMD2(0, 0)), SIMD2(0.1, 0.2)))
        #expect(close(Geometry.map(m, SIMD2(1, 1)), SIMD2(0.6, 0.9)))
        #expect(g.outputSize(SIMD2(3000, 2000)) == SIMD2(1500, 1400))
    }

    @Test("A quarter turn puts the top-left top-right")
    func aQuarterTurn() {
        var g = Geometry()
        g.rotate = 1
        let m = g.toPicture(Self.a)
        #expect(close(Geometry.map(m, SIMD2(1, 0)), SIMD2(0, 0)))
        #expect(close(Geometry.map(m, SIMD2(1, 1)), SIMD2(1, 0)))
        #expect(g.outputSize(SIMD2(3000, 2000)) == SIMD2(2000, 3000))
        for k in 0..<4 {
            var g = Geometry()
            g.rotate = k
            g.flip = k % 2 == 1
            let m = g.toPicture(Self.a)
            let back = m.inverse * m
            #expect(close(Geometry.map(back, SIMD2(0.3, 0.8)), SIMD2(0.3, 0.8)))
            // The tool's own turn agrees with the map: a crop corner twisted onto the output reads back from the picture.
            let s = g.twist(SIMD2(0.25, 0.75))
            #expect(close(g.untwist(s), SIMD2(0.25, 0.75)))
            #expect(close(Geometry.map(m, s), SIMD2(0.25, 0.75)), "turn \(k)")
        }
        var mirrored = Geometry()
        mirrored.flip = true
        #expect(close(Geometry.map(mirrored.toPicture(Self.a), SIMD2(0, 0)), SIMD2(1, 0)))
    }

    /// Clockwise: what is east of the centre in the output came from north-east of it in the picture.
    @Test("A positive angle turns the picture clockwise")
    func clockwise() {
        var g = Geometry()
        g.angle = 10
        let p = Geometry.map(g.toPicture(Self.a), SIMD2(0.75, 0.5))
        #expect(p.x > 0.5 && p.y < 0.5, "\(p)")
        #expect(close(Geometry.map(g.toPicture(Self.a), SIMD2(0.5, 0.5)), SIMD2(0.5, 0.5)))
    }

    @Test("Keystone stretches the side it names")
    func keystone() {
        func spanX(_ m: Matrix3, _ t: Double) -> Double { Geometry.map(m, SIMD2(0.9, t)).x - Geometry.map(m, SIMD2(0.1, t)).x }
        var g = Geometry()
        g.vertical = 50
        var m = g.toPicture(Self.a)
        #expect(spanX(m, 0.1) < spanX(m, 0.9), "top \(spanX(m, 0.1)) bottom \(spanX(m, 0.9))")
        g.vertical = -50
        m = g.toPicture(Self.a)
        #expect(spanX(m, 0.1) > spanX(m, 0.9))
        g = Geometry()
        g.horizontal = 50
        m = g.toPicture(Self.a)
        func spanY(_ s: Double) -> Double { Geometry.map(m, SIMD2(s, 0.9)).y - Geometry.map(m, SIMD2(s, 0.1)).y }
        #expect(spanY(0.9) < spanY(0.1), "right \(spanY(0.9)) left \(spanY(0.1))")
        g = Geometry()
        g.aspect = 50
        m = g.toPicture(Self.a)
        #expect(Geometry.map(m, SIMD2(0.5, 0)).y > 0, "taller output reads less of the height")
    }

    @Test("Straightening crops to the largest frame of the same shape")
    func straighteningCrops() {
        var g = Geometry()
        g.angle = 8
        let c = g.autoCrop(Self.a)
        let q = g.quad(Self.a)
        #expect(Geometry.cropInside(q, c))
        #expect(!Geometry.cropInside(q, .around(c.center, width: c.width * 1.01, height: c.height * 1.01)))
        #expect(abs(c.width / c.height - 1) < 1e-6, "same shape as the photo")
        #expect(abs(c.center.x - 0.5) < 1e-3 && abs(c.center.y - 0.5) < 1e-3)
        // The crop nobody drew follows the angle, there and back.
        let tilted = g.fitted(from: Geometry(), Self.a)
        #expect(tilted.crop.near(c))
        var level = tilted
        level.angle = 0
        let back = level.fitted(from: tilted, Self.a)
        #expect(back.crop == Crop())
    }

    @Test("A drawn crop keeps its place until it must shrink")
    func aDrawnCrop() {
        let drawn = Crop(left: 0.4, top: 0.4, right: 0.6, bottom: 0.6)
        var before = Geometry()
        before.crop = drawn
        var next = before
        next.angle = 5
        let after = next.fitted(from: before, Self.a)
        #expect(after.crop == drawn)
        let corner = Crop(left: 0, top: 0, right: 0.3, bottom: 0.3)
        before = Geometry()
        before.crop = corner
        next = before
        next.angle = 10
        let shrunk = next.fitted(from: before, Self.a)
        #expect(Geometry.cropInside(shrunk.quad(Self.a), shrunk.crop))
        #expect(abs(shrunk.crop.width / shrunk.crop.height - 1) < 1e-9)
        #expect(shrunk.crop.width < 0.3)
    }

    @Test("A locked ratio is in the output's orientation")
    func aLockedRatio() {
        var g = Geometry()
        g.ratio = 1
        g.crop = g.autoCrop(Self.a)
        let size = g.outputSize(SIMD2(3000, 2000))
        #expect(abs(Double(size.x) / Double(size.y) - 1) < 1e-3, "\(size)")
        var turned = Geometry()
        turned.ratio = 4.0 / 5.0
        turned.rotate = 1
        turned.crop = turned.autoCrop(Self.a)
        let s = turned.outputSize(SIMD2(3000, 2000))
        #expect(abs(Double(s.x) / Double(s.y) - 0.8) < 1e-3, "\(s)")
    }

    /// The export's warp reads the texel the frame says (the server's `warp_params_place_the_input`).
    @Test("The warp places the input")
    func theWarp() {
        var g = Geometry()
        g.crop = Crop(left: 0.5, top: 0, right: 1, bottom: 0.5)
        let pic = SIMD2(400, 200)
        let out = g.outputSize(pic)
        #expect(out == SIMD2(200, 100))
        let m = g.warpMatrix(picture: pic, output: out)
        #expect(close(Geometry.map(m, SIMD2(0, 0)), SIMD2(200, 0)))
        #expect(close(Geometry.map(m, SIMD2(200, 100)), SIMD2(400, 100)))
    }

    @Test("The frame has what the tool needs")
    func theFrame() {
        var g = Geometry()
        g.angle = 8
        g.crop = g.autoCrop(Self.a)
        let f = g.frame(SIMD2(3000, 2000))
        #expect(f.size.x < 3000 && f.size.y < 2000)
        #expect(f.bounds.left < 0 && f.bounds.right > 1, "the straightened picture spills past the crop's frame")
        #expect(f.auto.near(g.crop))
        #expect(close(Geometry.map(f.fromPicture * f.toPicture, SIMD2(0.2, 0.9)), SIMD2(0.2, 0.9)))
    }

    @Test("The recipe keeps a geometry as the server writes it, and none when there is none")
    func inTheRecipe() throws {
        var r = EditRecipe()
        #expect(!String(decoding: try r.encoded(), as: UTF8.self).contains("geometry"))
        var g = Geometry()
        g.angle = 2.5
        g.crop = Crop(left: 0.1, top: 0.1, right: 0.9, bottom: 0.9)
        g.ratio = 1.5
        r.geometry = g
        let back = try EditRecipe.decoded(try r.encoded())
        #expect(back.geometry == g)
        // The server's own words, with a field left out, read at its default.
        let json = #"{"process":2,"geometry":{"rotate":1,"crop":{"left":0.2}}}"#
        let fromServer = try EditRecipe.decoded(Data(json.utf8))
        #expect(fromServer.geometry?.rotate == 1)
        #expect(fromServer.geometry?.crop == Crop(left: 0.2, top: 0, right: 1, bottom: 1))
        #expect(fromServer.geometry?.flip == false)
    }
}
