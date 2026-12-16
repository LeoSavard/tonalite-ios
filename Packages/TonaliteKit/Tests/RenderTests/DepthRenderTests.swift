// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens blur and haze by distance where they are wired in: the renderer's chain before the develop (the whole photo
// and a loupe's tile reading its whole's map) and the export, against Develop's reference (Depth.swift; the passes
// are tonality-editor's crates/engine/src/depth.rs). An edit without either effect, or a photo without a depth map,
// renders as it did.

#if canImport(MetalKit)
import ColorScience
import CoreGraphics
import Develop
import Export
import Foundation
import ImageIO
import Metal
import simd
@testable import Render
import Testing

@Suite("Depth effects, wired in")
@MainActor
struct DepthRenderTests {
    /// A picture `w` × `h`: grey on the left, a ramp of blue toward the right edge, a bright column in the far part.
    static func scene(_ w: Int, _ h: Int) -> [Float] {
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let t = Float(x) / Float(w - 1)
                let c: SIMD3<Float> = x == w * 3 / 4 ? SIMD3(3, 3, 3) : SIMD3(0.2, 0.2 + 0.1 * t, 0.2 + 0.5 * t * t)
                for k in 0..<3 { rgb[3 * (y * w + x) + k] = c[k] * (1 + 0.2 * Float(y % 3)) }
            }
        }
        return rgb
    }

    /// The left near, then farther toward the right edge.
    static func map(_ w: Int, _ h: Int) -> DepthMap {
        DepthMap(width: w, height: h, nearness: (0..<(w * h)).map { i in
            let u = (Float(i % w) + 0.5) / Float(w)
            return u < 0.4 ? 1 : max(0, 1 - (u - 0.4) / 0.5)
        })
    }

    static func texture(_ gpu: GPU, _ rgb: [Float], _ w: Int, _ h: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        let t = try #require(gpu.device.makeTexture(descriptor: d))
        var rgba = [Float](repeating: 1, count: w * h * 4)
        for i in 0..<(w * h) { for c in 0..<3 { rgba[4 * i + c] = rgb[3 * i + c] } }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: rgba, bytesPerRow: w * 16)
        return t
    }

    /// What the develop would read for `recipe`, read back as RGB triples; nil when it is the photo itself.
    static func source(_ renderer: PhotoRenderer, _ recipe: EditRecipe) throws -> [Float]? {
        let gpu = renderer.gpu
        let commands = try #require(gpu.queue.makeCommandBuffer())
        let made = try #require(renderer.sourceForDevelop(recipe, commands: commands))
        if made === renderer.image {
            commands.commit()
            return nil
        }
        let (w, h) = (made.width, made.height)
        // Half floats through a buffer the CPU can read (this Mac has no Float16, and a private texture no bytes).
        let buffer = try #require(gpu.device.makeBuffer(length: w * h * 8, options: .storageModeShared))
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(
            from: made, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
            destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        let halves = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt16.self), count: w * h * 4)
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { for c in 0..<3 { rgb[3 * i + c] = half(halves[4 * i + c]) } }
        return rgb
    }

    /// An IEEE 754 half as a Float.
    static func half(_ h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let (e, m) = (Int((h >> 10) & 0x1F), Float(h & 0x3FF))
        if e == 0 { return sign * m * Float(sign: .plus, exponent: -24, significand: 1) }
        if e == 31 { return m == 0 ? sign * .infinity : .nan }
        return sign * (1 + m / 1024) * Float(sign: .plus, exponent: e - 15, significand: 1)
    }

    static func worst(_ got: [Float], _ expected: [SIMD3<Double>]) -> Double {
        var worst = 0.0
        for (i, e) in expected.enumerated() {
            for c in 0..<3 { worst = max(worst, abs(Double(got[3 * i + c]) - e[c]) / max(e[c], 0.05)) }
        }
        return worst
    }

    @Test("The renderer's chain: the whole photo, a loupe's tile in its frame, and nothing without an effect or a map")
    func renderer() throws {
        let gpu = try GPU()
        let (w, h) = (64, 48)
        let rgb = Self.scene(w, h)
        // A map twice the preview's size: read as it is, by the preview and by the loupe.
        let map = Self.map(128, 96)
        let whole = try PhotoRenderer(gpu: gpu)
        whole.measuresNoise = false
        whole.image = try Self.texture(gpu, rgb, w, h)
        var recipe = EditRecipe()
        recipe.exposure = 0.3
        // No effect asked for, with or without a map: the photo itself, as before.
        #expect(try Self.source(whole, recipe) == nil)
        whole.depth = map
        #expect(try Self.source(whole, recipe) == nil)
        recipe.haze = 70
        recipe.lensBlur = LensBlur(amount: 100, focus: 100, range: 10)
        // An effect asked for and no map: the photo itself.
        whole.depth = nil
        #expect(try Self.source(whole, recipe) == nil && whole.depthAirlight() == nil)
        whole.depth = map
        let air = try #require(whole.depthAirlight())
        let expectedAir = map.airlight(rgb: rgb, width: w, height: h)
        #expect(simd_length(air - expectedAir) < 1e-5)
        let params = try #require(DepthParams(recipe, airlight: air, frame: SIMD2(w, h)))
        let expected = DepthEffects.apply(rgb: rgb, width: w, height: h, depth: map, params)
        let got = try #require(try Self.source(whole, recipe))
        #expect(Self.worst(got, expected) < 0.01, "the whole photo: \(Self.worst(got, expected))")
        #expect(Self.worst(rgb, expected) > 0.2, "and the effects change it")
        // Asked again with nothing changed, and with the haze changed.
        let again = try #require(try Self.source(whole, recipe))
        #expect(again == got)
        var lighter = recipe
        lighter.haze = 20
        let lighterExpected = DepthEffects.apply(
            rgb: rgb, width: w, height: h, depth: map, try #require(DepthParams(lighter, airlight: air, frame: SIMD2(w, h))))
        #expect(Self.worst(try #require(try Self.source(whole, lighter)), lighterExpected) < 0.01)

        // A loupe's tile: 32 × 24 of the photo at twice the preview's size (128 × 96), at (56, 40), reading the
        // whole's map and airlight, the blur sized by the frame.
        let (tw, th) = (32, 24)
        let full = Self.scene(128, 96)
        var cut = [Float](repeating: 0, count: tw * th * 3)
        for y in 0..<th { for x in 0..<tw { for c in 0..<3 { cut[3 * (y * tw + x) + c] = full[3 * ((y + 40) * 128 + x + 56) + c] } } }
        let tile = try PhotoRenderer(gpu: gpu)
        tile.measuresNoise = false
        tile.image = try Self.texture(gpu, cut, tw, th)
        tile.partOf = (whole, SIMD2(56, 40), SIMD2(128, 96))
        let tileParams = try #require(DepthParams(recipe, airlight: air, frame: SIMD2(128, 96), offset: SIMD2(56, 40)))
        #expect(tileParams.radius == 3.2)
        let tileExpected = DepthEffects.apply(rgb: cut, width: tw, height: th, depth: map, tileParams)
        let tileGot = try #require(try Self.source(tile, recipe))
        #expect(Self.worst(tileGot, tileExpected) < 0.01, "the loupe's tile: \(Self.worst(tileGot, tileExpected))")
    }

    @Test("Recent's thumbnail goes through the depth effects, as the screen does")
    func thumbnail() throws {
        let gpu = try GPU()
        let (w, h) = (64, 48)
        let renderer = try PhotoRenderer(gpu: gpu)
        renderer.measuresNoise = false
        renderer.image = try Self.texture(gpu, Self.scene(w, h), w, h)
        var recipe = EditRecipe()
        recipe.haze = 70
        renderer.recipe = recipe
        func pixels() throws -> [UInt8] {
            let image = try #require(renderer.thumbnail(longEdge: 64))
            let data = try #require(image.dataProvider?.data as Data?)
            return [UInt8](data)
        }
        let without = try pixels()
        renderer.depth = Self.map(128, 96)
        let with = try pixels()
        #expect(with.count == without.count)
        let changed = zip(with, without).filter { abs(Int($0) - Int($1)) > 8 }.count
        #expect(changed > with.count / 20, "the haze shows in the thumbnail: \(changed) of \(with.count) bytes")
    }

    @Test("An export takes the depth map it is given, and renders as before without it")
    func export() throws {
        let gpu = try GPU()
        let (w, h) = (64, 48)
        // Grey, the right edge blue: the far part, whose colour is the airlight.
        var pixels = [UInt8]()
        for _ in 0..<h { for x in 0..<w { pixels += x >= w - 4 ? [40, 80, 220, 255] : [128, 128, 128, 255] } }
        let source = try writePNG(pixels, width: w, height: h)
        defer { try? FileManager.default.removeItem(at: source) }
        let exporter = try Exporter(gpu: gpu)
        let map = Self.map(w, h)

        func exported(_ recipe: EditRecipe, depth: DepthMap?, airlight: SIMD3<Double>? = nil) throws -> [UInt8] {
            let tiff = FileManager.default.temporaryDirectory.appendingPathComponent("depth-\(UUID()).tif")
            defer { try? FileManager.default.removeItem(at: tiff) }
            try exporter.render(
                source: source, recipe: recipe, settings: ExportSettings(format: .tiff), to: tiff, depth: depth, airlight: airlight)
            let t = try #require(CGImageSourceCreateWithURL(tiff as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(t, 0, nil))
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try #require(CGContext(
                data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return rgba
        }
        func at(_ rgba: [UInt8], _ x: Int) -> SIMD3<Int> {
            let i = 4 * (h / 2 * w + x)
            return SIMD3(Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
        }
        let plain = EditRecipe()
        var hazy = EditRecipe()
        hazy.haze = 100
        let before = try exported(plain, depth: nil)
        // Without an effect the map changes nothing; with one and no map, nothing either.
        #expect(try exported(plain, depth: map) == before)
        #expect(try exported(hazy, depth: nil) == before)
        let hazed = try exported(hazy, depth: map)
        // Near (the left) as it was; far grey (three quarters across) toward the blue of the distance.
        #expect(at(hazed, 8) == at(before, 8), "near: \(at(hazed, 8)), was \(at(before, 8))")
        let (was, now) = (at(before, 48), at(hazed, 48))
        #expect(now.z > was.z + 10 && now.x < was.x - 10, "far: \(now), was \(was)")
        // An airlight given is the one used: toward red instead.
        let red = at(try exported(hazy, depth: map, airlight: SIMD3(0.8, 0.05, 0.05)), 48)
        #expect(red.x > was.x + 10 && red.z < was.z - 10, "far, toward a red airlight: \(red), was \(was)")
        // A blur leaves the focus sharp and spreads the far edge.
        var blurred = EditRecipe()
        blurred.lensBlur = LensBlur(amount: 100, focus: 100, range: 10)
        let soft = try exported(blurred, depth: map)
        #expect(at(soft, 8) == at(before, 8))
        #expect(at(soft, w - 5) != at(before, w - 5), "the far edge is blurred: \(at(soft, w - 5)), was \(at(before, w - 5))")
    }
}
#endif
