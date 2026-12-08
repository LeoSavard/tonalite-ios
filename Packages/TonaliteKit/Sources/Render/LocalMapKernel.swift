// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Highlights by region's map on the GPU (Shaders/LocalMap.metal), from the same constants as its reference
// (Develop.LocalMap): built once per decoded photo, whatever the edit, and read by the develop step.

#if canImport(Metal)
import Develop
import Metal

/// A frame's map, as the develop step reads it.
public struct RegionMap: @unchecked Sendable {
    /// The smoothed linear model (a, b) per texel, RGBA32Float.
    public let texture: MTLTexture
    /// The size of the image it was made from, in pixels.
    public let frame: SIMD2<Float>
    /// Map texels per pixel of the image being developed, across and down.
    public var scale: SIMD2<Float>
    /// Where the developed image's first pixel sits in the frame, in the developed image's pixels.
    public var origin = SIMD2<Float>(0, 0)

    /// The map as an image that is part of the frame reads it: `part`'s first pixel at `origin` in a frame `full`
    /// pixels across (the loupe's tile, decoded at full resolution, of a photo whose map was made from its screen
    /// proxy).
    public func reading(part origin: SIMD2<Float>, ofFrame full: SIMD2<Float>) -> RegionMap {
        var placed = self
        placed.scale = scale * frame / full
        placed.origin = origin
        return placed
    }
}

public final class LocalMapKernel {
    private let down: MTLComputePipelineState
    private let box: MTLComputePipelineState
    private let coef: MTLComputePipelineState
    private let device: MTLDevice

    public init(gpu: GPU) throws {
        down = try gpu.pipeline("localmap_down")
        box = try gpu.pipeline("localmap_box")
        coef = try gpu.pipeline("localmap_coef")
        device = gpu.device
    }

    /// Encodes `source`'s map (linear Rec. 2020, as decoded) into `commands`. Nil if the GPU has no memory for it.
    public func encode(into commands: MTLCommandBuffer, source: MTLTexture) -> RegionMap? {
        let width = source.width, height = source.height
        let k = LocalMap.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        func texture() -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let a = texture(), let b = texture(), let encoder = commands.makeComputeCommandEncoder() else {
            return nil
        }
        a.label = "region map"
        encoder.label = "region map"
        func run(_ pipeline: MTLComputePipelineState, _ from: MTLTexture, _ to: MTLTexture, _ set: () -> Void) {
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(from, index: 0)
            encoder.setTexture(to, index: 1)
            set()
            let tw = pipeline.threadExecutionWidth
            let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
            encoder.dispatchThreads(
                MTLSize(width: to.width, height: to.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        }
        var scale = UInt32(k)
        var eps = Float(LocalMap.eps)
        let r = UInt32(LocalMap.radius(width: width, height: height))
        func boxed(_ from: MTLTexture, _ to: MTLTexture, axis: UInt32) {
            var radiusAxis = SIMD2<UInt32>(r, axis)
            run(box, from, to) { encoder.setBytes(&radiusAxis, length: MemoryLayout<SIMD2<UInt32>>.size, index: 0) }
        }
        // The statistics into a, boxed (a → b → a), the model (a → b), boxed (b → a → b): the map ends in b.
        run(down, source, a) { encoder.setBytes(&scale, length: MemoryLayout<UInt32>.size, index: 0) }
        boxed(a, b, axis: 0)
        boxed(b, a, axis: 1)
        run(coef, a, b) { encoder.setBytes(&eps, length: MemoryLayout<Float>.size, index: 0) }
        boxed(b, a, axis: 0)
        boxed(a, b, axis: 1)
        encoder.endEncoding()
        let inverse = 1 / Float(k)
        return RegionMap(
            texture: b, frame: SIMD2(Float(width), Float(height)), scale: SIMD2(inverse, inverse))
    }
}
#endif
