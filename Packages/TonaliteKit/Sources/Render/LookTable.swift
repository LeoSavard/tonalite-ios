// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A `.cube` file's table on the GPU, for the look the develop pass ends with (Develop.metal's `applyLook`;
// tonality-editor, web/src/lib/gpu/luts.ts and look.ts: the table uploaded once per file, its uniform per edit).

#if canImport(Metal)
import ColorScience
import Develop
import Metal

/// A parsed `.cube` file as a 3D texture, entries red fastest as the file lists them.
public final class LookTable: @unchecked Sendable {
    public let lut: CubeLut
    let texture: MTLTexture

    /// The file's id (`LookLut.id`), the key an edit names it by.
    public let id: String

    /// Uploads the table once, through a blit into a private texture, the same on every GPU.
    public init(_ lut: CubeLut, id: String, gpu: GPU) throws {
        let n = lut.size
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba32Float
        (d.width, d.height, d.depth) = (n, n, n)
        d.usage = .shaderRead
        d.storageMode = .private
        let texels: [Float] = lut.table.flatMap { [$0.x, $0.y, $0.z, 1] }
        guard let texture = gpu.device.makeTexture(descriptor: d),
              let staging = texels.withUnsafeBytes({
                  gpu.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
              }),
              let commands = gpu.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { throw RenderError.commandFailed("LUT texture") }
        blit.copy(
            from: staging, sourceOffset: 0, sourceBytesPerRow: n * 16, sourceBytesPerImage: n * n * 16,
            sourceSize: MTLSize(width: n, height: n, depth: n), to: texture, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed("LUT upload: \(error)") }
        texture.label = "look LUT"
        self.lut = lut
        self.id = id
        self.texture = texture
    }

    /// Bound in the table's place when the edit has no LUT.
    static func none(device: MTLDevice) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba32Float
        (d.width, d.height, d.depth) = (1, 1, 1)
        d.usage = .shaderRead
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
        return t
    }
}

/// Mirrors `LookUniforms` in Develop.metal (Tonalité's `LookParams`). All zero is no look.
struct LookUniforms {
    typealias F4 = SIMD4<Float>
    var toLut = (F4.zero, F4.zero, F4.zero)
    var fromLut = (F4.zero, F4.zero, F4.zero)
    var domainMin = F4.zero
    var domainMax = F4.zero
    var size = F4.zero

    init() {}

    /// `display`: the space the develop's output is in, which the look reads (`LookLut.matrices`).
    init(_ look: LookLut, _ lut: CubeLut, display: DevelopPack.Display) {
        func columns(_ m: Matrix3) -> (F4, F4, F4) {
            let c = m.transposed.rows
            func f4(_ v: SIMD3<Double>) -> F4 { F4(Float(v.x), Float(v.y), Float(v.z), 0) }
            return (f4(c.0), f4(c.1), f4(c.2))
        }
        let m = look.matrices(for: display)
        toLut = columns(m.toLut)
        fromLut = columns(m.fromLut)
        let amount = Float(min(max(look.amount, 0), 100) / 100)
        domainMin = F4(Float(lut.domainMin.x), Float(lut.domainMin.y), Float(lut.domainMin.z), amount)
        domainMax = F4(Float(lut.domainMax.x), Float(lut.domainMax.y), Float(lut.domainMax.z), look.space.gamma24 ? 1 : 0)
        size = F4(Float(lut.size), amount > 0 ? 1 : 0, 0, 0)
    }
}
#endif
