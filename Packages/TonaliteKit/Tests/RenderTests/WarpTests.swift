// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the crop's warp and the present pass read the texels the geometry says (Tonalité's
// `crops_and_turns_texel_for_texel`, crates/engine/src/warp.rs).

#if canImport(Metal)
import ColorScience
import Develop
import Foundation
import Metal
import Render
import Testing

@Suite("The crop's warp")
struct WarpTests {
    /// A ramp: red is the column, green the row.
    static func ramp(_ gpu: GPU, _ w: Int, _ h: Int) throws -> MTLTexture {
        let t = try texture(gpu, w, h)
        var rgba = [Float](repeating: 0.5, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { rgba[(y * w + x) * 4] = Float(x); rgba[(y * w + x) * 4 + 1] = Float(y) } }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: rgba, bytesPerRow: w * 16)
        return t
    }

    static func texture(_ gpu: GPU, _ w: Int, _ h: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
        return t
    }

    static func read(_ gpu: GPU, _ t: MTLTexture, _ encode: (MTLCommandBuffer) -> Void) throws -> [Float] {
        guard let commands = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("commands") }
        encode(commands)
        if t.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: t)
            blit.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        var out = [Float](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&out, bytesPerRow: t.width * 16, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        return out
    }

    @Test("A crop and a quarter turn read exactly the texels the frame says")
    func cropsAndTurns() throws {
        let gpu = try GPU()
        let kernel = try WarpKernel(gpu: gpu)
        let (w, h) = (40, 20)
        let src = try Self.ramp(gpu, w, h)
        var g = Geometry()
        g.rotate = 1
        g.crop = Crop(left: 0.25, top: 0, right: 0.75, bottom: 0.5)
        let size = g.outputSize(SIMD2(w, h))
        #expect(size == SIMD2(10, 20))
        let dst = try Self.texture(gpu, size.x, size.y)
        let out = try Self.read(gpu, dst) { kernel.encode(into: $0, source: src, destination: dst, geometry: g) }
        func at(_ x: Int, _ y: Int) -> [Float] { [out[(y * size.x + x) * 4], out[(y * size.x + x) * 4 + 1]].map { ($0 * 1000).rounded() / 1000 } }
        // Turned clockwise: the output's top-right is the crop's top-left, texel (10, 0).
        #expect(at(9, 0) == [10, 0])
        #expect(at(0, 0) == [10, 9])
        #expect(at(0, 19) == [29, 9])
    }

    @Test("The present pass shows the same output, through the same map")
    func presentShowsTheCrop() throws {
        let gpu = try GPU()
        let present = try PresentKernel(gpu: gpu)
        let (w, h) = (40, 20)
        let src = try Self.ramp(gpu, w, h)
        var g = Geometry()
        g.rotate = 1
        g.crop = Crop(left: 0.25, top: 0, right: 0.75, bottom: 0.5)
        let frame = g.frame(SIMD2(w, h))
        let dst = try Self.texture(gpu, frame.size.x, frame.size.y)
        let out = try Self.read(gpu, dst) {
            present.encode(
                into: $0, source: src, destination: dst, placement: CGRect(x: 0, y: 0, width: frame.size.x, height: frame.size.y),
                geometry: frame.toPicture, displaySpace: .rec2020, nearest: true)
        }
        func at(_ x: Int, _ y: Int) -> [Float] { [out[(y * frame.size.x + x) * 4], out[(y * frame.size.x + x) * 4 + 1]].map { ($0 * 100).rounded() / 100 } }
        #expect(at(9, 0) == [10, 0])
        #expect(at(0, 19) == [29, 9])
    }

    @Test("The board shows through a picture's opacity only when the pass is told the picture has one")
    func presentShowsTheBoard() throws {
        let gpu = try GPU()
        let present = try PresentKernel(gpu: gpu)
        // The ramp's alpha is 0.5 everywhere.
        let src = try Self.ramp(gpu, 40, 20)
        func shown(transparent: Bool) throws -> [Float] {
            let dst = try Self.texture(gpu, 40, 20)
            let out = try Self.read(gpu, dst) {
                present.encode(
                    into: $0, source: src, destination: dst, placement: CGRect(x: 0, y: 0, width: 40, height: 20),
                    displaySpace: .rec2020, nearest: true, transparent: transparent)
            }
            // Texel (1, 0), red 1, on the board's first square; and (17, 0), red 17, on its second.
            return [out[4], out[17 * 4]]
        }
        let plain = try shown(transparent: false)
        #expect(abs(plain[0] - 1) < 0.001 && abs(plain[1] - 17) < 0.01, "\(plain)")
        // Halfway, encoded, between the picture and the board's 0.45 and 0.6.
        let halfway = { (c: Double, board: Double) in Float(SRGB.decode((SRGB.encode(c) + board) / 2)) }
        let got = try shown(transparent: true)
        #expect(abs(got[0] - halfway(1, 0.45)) < 0.001 && abs(got[1] - halfway(17, 0.6)) < 0.01, "\(got)")
    }
}
#endif
