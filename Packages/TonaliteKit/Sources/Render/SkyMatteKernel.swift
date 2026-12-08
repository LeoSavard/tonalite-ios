// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sky's edge on the GPU (Shaders/SkyMatte.metal), from the same constants as its reference (Masks.SkyMatte):
// Apple's sky matte brought to a decoded frame's resolution, the frame as the guide.

#if canImport(Metal)
import Masks
import Metal

public final class SkyMatteKernel {
    private let down: MTLComputePipelineState
    private let box: MTLComputePipelineState
    private let coef: MTLComputePipelineState
    private let apply: MTLComputePipelineState
    private let device: MTLDevice

    public init(gpu: GPU) throws {
        down = try gpu.pipeline("skymatte_down")
        box = try gpu.pipeline("localmap_box")
        coef = try gpu.pipeline("skymatte_coef")
        apply = try gpu.pipeline("skymatte_apply")
        device = gpu.device
    }

    /// A texture for a frame's matte, `width` × `height`: one channel, half float.
    public func makeMatte(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        let texture = device.makeTexture(descriptor: d)
        texture?.label = "sky matte"
        return texture
    }

    /// Encodes the refined matte of `source` (linear Rec. 2020, as decoded) into `destination`, the source's size,
    /// from Apple's matte `coarse` (upright as the source, any size; its first channel). False if the GPU has no
    /// memory for the grid.
    @discardableResult
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, coarse: MTLTexture, destination: MTLTexture
    ) -> Bool {
        let width = source.width, height = source.height
        let k = SkyMatte.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        func texture() -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let s0 = texture(), let s1 = texture(), let s2 = texture(), let s3 = texture(), let spare = texture(),
              let encoder = commands.makeComputeCommandEncoder()
        else { return false }
        encoder.label = "sky matte"
        func run(_ pipeline: MTLComputePipelineState, _ textures: [MTLTexture], size: MTLTexture, _ set: () -> Void) {
            encoder.setComputePipelineState(pipeline)
            for (i, t) in textures.enumerated() { encoder.setTexture(t, index: i) }
            set()
            let tw = pipeline.threadExecutionWidth
            let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
            encoder.dispatchThreads(
                MTLSize(width: size.width, height: size.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        }
        var scale = UInt32(k)
        var eps = Float(SkyMatte.eps)
        let r = UInt32(SkyMatte.radius(width: width, height: height))
        func boxed(_ from: MTLTexture, _ to: MTLTexture, axis: UInt32) {
            var radiusAxis = SIMD2<UInt32>(r, axis)
            run(box, [from, to], size: to) {
                encoder.setBytes(&radiusAxis, length: MemoryLayout<SIMD2<UInt32>>.size, index: 0)
            }
        }
        // The grid's statistics, each boxed in place through the spare texture; the models into the spare, boxed
        // (spare → s0 → spare); applied at every pixel.
        run(down, [source, coarse, s0, s1, s2, s3], size: s0) {
            encoder.setBytes(&scale, length: MemoryLayout<UInt32>.size, index: 0)
        }
        for s in [s0, s1, s2, s3] {
            boxed(s, spare, axis: 0)
            boxed(spare, s, axis: 1)
        }
        run(coef, [s0, s1, s2, s3, spare], size: spare) {
            encoder.setBytes(&eps, length: MemoryLayout<Float>.size, index: 0)
        }
        boxed(spare, s0, axis: 0)
        boxed(s0, spare, axis: 1)
        run(apply, [source, spare, destination], size: destination) {
            encoder.setBytes(&scale, length: MemoryLayout<UInt32>.size, index: 0)
        }
        encoder.endEncoding()
        return true
    }
}
#endif
