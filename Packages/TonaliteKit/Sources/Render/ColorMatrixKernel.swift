// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Applies a 3×3 colour matrix to linear RGB triples on the GPU.

#if canImport(Metal)
import ColorScience
import Metal

public final class ColorMatrixKernel {
    private let gpu: GPU
    private let pipeline: MTLComputePipelineState

    public init(gpu: GPU) throws {
        self.gpu = gpu
        pipeline = try gpu.pipeline("apply_color_matrix")
    }

    /// `rgb` holds RGB triples; returns the converted triples.
    public func apply(_ matrix: Matrix3, to rgb: [Float]) throws -> [Float] {
        precondition(rgb.count % 3 == 0, "RGB triples")
        let count = rgb.count / 3
        guard count > 0 else { return [] }
        let bytes = rgb.count * MemoryLayout<Float>.stride
        guard let src = gpu.device.makeBuffer(bytes: rgb, length: bytes, options: .storageModeShared),
              let dst = gpu.device.makeBuffer(length: bytes, options: .storageModeShared),
              let commands = gpu.queue.makeCommandBuffer(),
              let encoder = commands.makeComputeCommandEncoder()
        else { throw RenderError.commandFailed("could not allocate") }

        var packed = matrix.metalFloat3x3
        var n = UInt32(count)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(src, offset: 0, index: 0)
        encoder.setBuffer(dst, offset: 0, index: 1)
        encoder.setBytes(&packed, length: packed.count * MemoryLayout<Float>.stride, index: 2)
        encoder.setBytes(&n, length: MemoryLayout<UInt32>.stride, index: 3)
        encoder.dispatchThreads(
            MTLSize(width: count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed("\(error)") }

        let out = dst.contents().bindMemory(to: Float.self, capacity: rgb.count)
        return Array(UnsafeBufferPointer(start: out, count: rgb.count))
    }
}
#endif
