// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: a server proxy becomes the working image the right way up, through the camera's matrix.

#if canImport(Metal)
import ColorScience
import Decode
import Foundation
import Metal
import Render
import Testing

@Suite("A server proxy decoded")
struct ProxyDecodeTests {
    // IEEE half floats by hand: `Float16` is not a type on Intel Macs.
    private static func half(_ f: Float) -> UInt16 {
        if f == 0 { return 0 }
        let e = Int(f.exponent), m = f.significandBitPattern >> 13
        return UInt16(e + 15) << 10 | UInt16(m)
    }

    private static func float(_ h: UInt16) -> Float {
        if h == 0 { return 0 }
        let e = Int(h >> 10 & 0x1F) - 15, m = Float(h & 0x3FF) / 1024
        return (1 + m) * Float(pow(2, Double(e)))
    }

    /// Half-float RGBA rows, top first.
    private static func proxy(_ rows: [[SIMD4<Float>]]) -> Data {
        var halves: [UInt16] = []
        for row in rows { for p in row { halves += [half(p.x), half(p.y), half(p.z), half(p.w)] } }
        return halves.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func read(_ gpu: GPU, _ texture: MTLTexture) throws -> [Float] {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: texture.width, height: texture.height, mipmapped: false)
        d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
        guard let shared = gpu.device.makeTexture(descriptor: d), let commands = gpu.queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder()
        else { throw RenderError.commandFailed("read") }
        blit.copy(from: texture, to: shared)
        if shared.storageMode == .managed { blit.synchronize(resource: shared) }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        var halves = [UInt16](repeating: 0, count: texture.width * texture.height * 4)
        shared.getBytes(&halves, bytesPerRow: texture.width * 8, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return halves.map(float)
    }

    @Test("Rows stay top first, the camera's white comes out white, alpha is dropped")
    func upright() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        // Top row: camera grey (the as-shot white divided out) and black; bottom row: red-ish and blue-ish, with a
        // clipped-fraction alpha the picture must not keep.
        let mul: SIMD3<Float> = [2.0996, 1, 1.4453]
        let grey = SIMD4<Float>(0.18 / mul.x, 0.18, 0.18 / mul.z, 0)
        let pixels = Self.proxy([
            [grey, SIMD4(0, 0, 0, 0.5)],
            [SIMD4(0.4, 0.1, 0.1, 1), SIMD4(0.05, 0.1, 0.5, 0.25)],
        ])
        let camera = CameraColor(
            asShotMul: [2.0996, 1, 1.4453],
            calibrations: [CameraColor.Calibration(temperatureK: 6504, xyzToCamera: [
                [1.0405, -0.3755, -0.1270], [-0.5461, 1.3787, 0.1793], [-0.1040, 0.2015, 0.6785],
            ])])
        let decoded = try decoder.decode(
            proxyPixels: pixels, width: 2, height: 2, camera: camera, developed: false, fullSize: CGSize(width: 8, height: 8),
            label: "test")
        // What the alpha said is kept beside the picture: clipped everywhere but at the grey.
        let clipped = try #require(decoded.clipped)
        #expect(clipped.width == 2 && clipped.height == 2)
        #expect(!clipped.contains(x: 0, y: 0) && clipped.contains(x: 1, y: 0) && clipped.contains(x: 0, y: 1) && clipped.contains(x: 1, y: 1))
        #expect(decoded.isRAW)
        #expect(decoded.texture.width == 2 && decoded.texture.height == 2)
        let out = try Self.read(gpu, decoded.texture)
        let expected = 0.18 * Float(pow(2, CameraColor.standInBaselineEV))
        // Top left: grey at the baseline, rows top first.
        #expect(abs(out[0] - expected) < 0.01 && abs(out[1] - expected) < 0.01 && abs(out[2] - expected) < 0.01, "\(out) expected \(expected); cpu \([grey, SIMD4<Float>(0, 0, 0, 0.5), SIMD4<Float>(0.4, 0.1, 0.1, 1), SIMD4<Float>(0.05, 0.1, 0.5, 0.25)].map { camera.proxyMatrix(developed: false) * SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z)) })")
        #expect(out[3] == 1 && out[7] == 1 && out[11] == 1 && out[15] == 1)
        // Top right: black.
        #expect(out[4] == 0 && out[5] == 0 && out[6] == 0)
        // Bottom left is the red one, bottom right the blue one.
        #expect(out[8] > out[10] && out[14] > out[12])
        #expect(abs(decoded.asShot.x - 0.3127) < 0.05 && abs(decoded.asShot.y - 0.329) < 0.05)
    }

    @Test("A developed proxy is only converted to Rec. 2020")
    func developed() throws {
        let gpu = try GPU()
        let decoder = ImageDecoder(gpu: gpu)
        let pixels = Self.proxy([[SIMD4(0.5, 0.5, 0.5, 1)]])
        let decoded = try decoder.decode(
            proxyPixels: pixels, width: 1, height: 1, camera: .developed(.sRGB), developed: true,
            fullSize: CGSize(width: 1, height: 1), label: "test")
        #expect(!decoded.isRAW)
        let out = try Self.read(gpu, decoded.texture)
        #expect(abs(out[0] - 0.5) < 0.002 && abs(out[1] - 0.5) < 0.002 && abs(out[2] - 0.5) < 0.002, "\(out)")
    }
}
#endif
