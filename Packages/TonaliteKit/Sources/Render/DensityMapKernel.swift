// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Black and white's density map on the GPU (Shaders/Develop.metal: `density_exposure`, `density_blur`), from the same
// parameters as its reference (Develop.DensityMap): made for each edit that has a developer with adjacency, or colour
// film's halation, and read by the develop step.

#if canImport(Metal)
import Develop
import Metal

/// A frame's density map, as the develop step reads it.
public struct DensityTexture: @unchecked Sendable {
    /// Log₂ exposure over middle grey, R32Float.
    public let texture: MTLTexture
    /// The size of the image it was made from, in pixels.
    public let frame: SIMD2<Float>
    /// The developed image's pixels per map texel, across and down: the server's `k`, which the develop step divides by.
    public var scale: SIMD2<Float>

    /// The map as an image that is part of the frame reads it: a frame `full` pixels across in the part's pixels (the
    /// loupe's tile, decoded at full resolution, of a photo whose map was made from its screen proxy). Where the part
    /// sits is the develop step's `frame` origin.
    public func reading(ofFrame full: SIMD2<Float>) -> DensityTexture {
        var placed = self
        placed.scale = scale * full / frame
        return placed
    }
}

public final class DensityMapKernel {
    private let exposure: MTLComputePipelineState
    private let blur: MTLComputePipelineState
    private let device: MTLDevice
    /// The map's two textures, kept while the size doesn't change: the map is made again at every draw of an edit.
    private var textures: (MTLTexture, MTLTexture)?
    private var monoBuffer: MTLBuffer?
    private var monoTable: [Float] = []

    public init(gpu: GPU) throws {
        exposure = try gpu.pipeline("density_exposure")
        blur = try gpu.pipeline("density_blur")
        device = gpu.device
    }

    private func textures(width: Int, height: Int) -> (MTLTexture, MTLTexture)? {
        if let textures, textures.0.width == width, textures.0.height == height { return textures }
        func texture() -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let a = texture(), let b = texture() else { return nil }
        a.label = "density map"
        textures = (a, b)
        return textures
    }

    private func mono(for table: [Float]) -> MTLBuffer? {
        if let monoBuffer, table == monoTable { return monoBuffer }
        // In colour (halation's map) there is no table: a buffer still has to be bound.
        monoBuffer = (table.isEmpty ? [0] : table).withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        monoTable = table
        return monoBuffer
    }

    /// Encodes `source`'s map (linear Rec. 2020, as decoded) for the edit `parameters` into `commands`. Nil when the
    /// edit reads none, or the GPU has no memory for it.
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, parameters: DevelopParameters
    ) -> DensityTexture? {
        guard parameters.needsDensityMap else { return nil }
        let width = source.width, height = source.height
        let k = DensityMap.scale(width: width, height: height)
        let w = (width + k - 1) / k, h = (height + k - 1) / k
        guard let (a, b) = textures(width: w, height: h), let mono = mono(for: parameters.monoTable),
              let encoder = commands.makeComputeCommandEncoder()
        else { return nil }
        encoder.label = "density map"
        func dispatch(_ pipeline: MTLComputePipelineState, _ to: MTLTexture) {
            let tw = pipeline.threadExecutionWidth
            let th = max(1, pipeline.maxTotalThreadsPerThreadgroup / tw)
            encoder.dispatchThreads(
                MTLSize(width: to.width, height: to.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
        }
        var uniforms = DevelopUniforms(parameters)
        var scale = UInt32(k)
        encoder.setComputePipelineState(exposure)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(a, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<DevelopUniforms>.stride, index: 0)
        encoder.setBuffer(mono, offset: 0, index: 1)
        encoder.setBytes(&scale, length: MemoryLayout<UInt32>.size, index: 2)
        dispatch(exposure, a)
        // Across (a → b), then down (b → a): the map ends in a.
        let sigma = Float(DensityMap.sigma(parameters: parameters, width: width, height: height))
        for (from, to, axis) in [(a, b, Float(0)), (b, a, Float(1))] {
            var sigmaAxis = SIMD2<Float>(sigma, axis)
            encoder.setComputePipelineState(blur)
            encoder.setTexture(from, index: 0)
            encoder.setTexture(to, index: 1)
            encoder.setBytes(&sigmaAxis, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            dispatch(blur, to)
        }
        encoder.endEncoding()
        return DensityTexture(texture: a, frame: SIMD2(Float(width), Float(height)), scale: SIMD2(Float(k), Float(k)))
    }
}
#endif
