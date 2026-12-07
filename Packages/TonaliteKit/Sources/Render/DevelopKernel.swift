// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop step on the GPU (Shaders/Develop.metal), from the same parameters as its reference (Develop.apply).

#if canImport(Metal)
import Develop
import Metal

public final class DevelopKernel {
    private let pipeline: MTLComputePipelineState

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("develop_image")
    }

    /// Develops `source` into `destination` (the same size).
    public func encode(
        into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, parameters: DevelopParameters
    ) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        var uniforms = DevelopUniforms(parameters)
        encoder.label = "develop"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<DevelopUniforms>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: destination.width, height: destination.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }
}

/// Mirrors `DevelopUniforms` in Develop.metal: three float4, then eight floats (80 bytes).
struct DevelopUniforms {
    var wb0: SIMD4<Float>
    var wb1: SIMD4<Float>
    var wb2: SIMD4<Float>
    var gain: Float
    var contrastSlope: Float
    var highlights: Float
    var shadows: Float
    var saturation: Float
    var headroom: Float
    var mapA: Float
    var mapB: Float

    init(_ p: DevelopParameters) {
        let c = p.whiteBalance.transposed.rows
        wb0 = SIMD4(Float(c.0.x), Float(c.0.y), Float(c.0.z), 0)
        wb1 = SIMD4(Float(c.1.x), Float(c.1.y), Float(c.1.z), 0)
        wb2 = SIMD4(Float(c.2.x), Float(c.2.y), Float(c.2.z), 0)
        gain = Float(p.gain)
        contrastSlope = Float(p.contrastSlope)
        highlights = Float(p.highlights)
        shadows = Float(p.shadows)
        saturation = Float(p.saturation)
        headroom = Float(p.headroom)
        mapA = Float(p.mapA)
        mapB = Float(p.mapB)
    }
}
#endif
