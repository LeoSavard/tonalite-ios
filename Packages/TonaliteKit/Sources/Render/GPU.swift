// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The GPU device and the shaders compiled into this module. Apple platforms only: on Linux this module is empty, and
// its kernels' references live in plain-Swift modules (ColorScience, Evidence).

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

/// The GPU and this module's compiled shaders. Metal devices, queues, libraries and pipeline states are safe to use
/// from any thread (Metal's threading model), hence `@unchecked Sendable`.
public final class GPU: @unchecked Sendable {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let library: MTLLibrary

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw RenderError.noDevice }
        self.device = device
        self.queue = queue
        queue.label = "Tonalité"
        library = try device.makeDefaultLibrary(bundle: .module)
    }

    public var name: String { device.name }

    func pipeline(_ function: String) throws -> MTLComputePipelineState {
        guard let f = library.makeFunction(name: function) else { throw RenderError.noFunction(function) }
        return try device.makeComputePipelineState(function: f)
    }
}

extension Matrix3 {
    /// As Metal's `float3x3` in a buffer: three columns, each padded to four floats.
    var metalFloat3x3: [Float] {
        let c = transposed.rows
        return [c.0, c.1, c.2].flatMap { [Float($0.x), Float($0.y), Float($0.z), 0] }
    }
}
#endif
