// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Metal kernels and the GPU device. Apple platforms only: on Linux this module is empty, and its reference
// implementations live in plain-Swift modules (ColorScience, Evidence).

#if canImport(Metal)
import ColorScience
import Metal

public enum RenderError: Error, CustomStringConvertible {
    case noDevice
    case noFunction(String)
    case commandFailed(String)

    public var description: String {
        switch self {
        case .noDevice: "no Metal device"
        case .noFunction(let name): "no Metal function \(name) in the module's library"
        case .commandFailed(let why): "GPU command failed: \(why)"
        }
    }
}

/// The GPU, and the shaders compiled into this module.
public final class GPU {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let library: MTLLibrary

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw RenderError.noDevice }
        self.device = device
        self.queue = queue
        library = try device.makeDefaultLibrary(bundle: .module)
    }

    public var name: String { device.name }

    func pipeline(_ function: String) throws -> MTLComputePipelineState {
        guard let f = library.makeFunction(name: function) else { throw RenderError.noFunction(function) }
        return try device.makeComputePipelineState(function: f)
    }
}

/// Applies a 3×3 colour matrix to linear RGB triples on the GPU.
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

        // float3x3 in Metal: three columns, each padded to four floats.
        let columns = matrix.transposed.rows
        var packed: [Float] = [columns.0, columns.1, columns.2].flatMap { [Float($0.x), Float($0.y), Float($0.z), 0] }
        var n = UInt32(count)

        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(src, offset: 0, index: 0)
        encoder.setBuffer(dst, offset: 0, index: 1)
        encoder.setBytes(&packed, length: packed.count * MemoryLayout<Float>.stride, index: 2)
        encoder.setBytes(&n, length: MemoryLayout<UInt32>.stride, index: 3)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(
            MTLSize(width: count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw RenderError.commandFailed("\(error)") }

        let out = dst.contents().bindMemory(to: Float.self, capacity: rgb.count)
        return Array(UnsafeBufferPointer(start: out, count: rgb.count))
    }
}
#endif
