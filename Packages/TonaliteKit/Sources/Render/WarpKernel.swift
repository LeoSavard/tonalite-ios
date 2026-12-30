// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The crop's warp (Warp.metal; Tonalité's `WarpPass`, crates/engine/src/warp.rs): a developed picture resampled into
// its geometry's output, for an export and Recent's thumbnail.

#if canImport(Metal)
import ColorScience
import Develop
import Metal

public final class WarpKernel {
    private let pipeline: MTLComputePipelineState

    public init(gpu: GPU) throws {
        pipeline = try gpu.pipeline("warp_catmull_rom")
    }

    /// A texture of the geometry's output size, like `source` (RGBA16F, private), or nil without the memory for it. With
    /// `scratch`, the one it has of that size is taken up again.
    public static func output(for source: MTLTexture, geometry: Geometry, on device: MTLDevice, scratch: MapScratch? = nil) -> MTLTexture? {
        let size = geometry.outputSize(SIMD2(source.width, source.height))
        if let scratch { return scratch.texture(device, width: size.x, height: size.y, label: "warped", format: .rgba16Float) }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        let t = device.makeTexture(descriptor: d)
        t?.label = "warped"
        return t
    }

    /// Encodes `source` (the picture, upright) through `geometry` into `destination`, whose size is the geometry's
    /// output for a picture of the source's size.
    public func encode(into commands: MTLCommandBuffer, source: MTLTexture, destination: MTLTexture, geometry: Geometry) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        var m = geometry.warpMatrix(
            picture: SIMD2(source.width, source.height), output: SIMD2(destination.width, destination.height)).metalFloat3x3
        var through = Pane.Map.metal(geometry.pane?.map)
        encoder.label = "warp"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&m, length: m.count * MemoryLayout<Float>.stride, index: 0)
        encoder.setBytes(&through, length: through.count * MemoryLayout<Float>.stride, index: 1)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: destination.width, height: destination.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }
}
#endif
