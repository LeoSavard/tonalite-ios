// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The kernels in `Kernels/`, as `nle-msl` wrote them from the WGSL, compiled for this device, and dispatched by
// name with their uniform and textures in binding order (`kernels.json` says which Metal slot each one takes).

import Foundation
import Metal

public struct KernelTable: Decodable {
    public struct Binding: Decodable {
        public let binding: Int
        public let kind: String
        public let slot: Int
        public let name: String?
        public let size: Int?
    }

    public struct Entry: Decodable {
        public let entry: String
        public let function: String
        public let workgroupSize: [Int]
        public let bindings: [Binding]
        /// The bytes of each of its workgroup arrays, in the order of its threadgroup arguments.
        public let threadgroupMemory: [Int]
    }

    public let kernels: [String: Entry]
}

public enum OpenGateError: Error, CustomStringConvertible {
    case setup(String)
    public var description: String {
        switch self { case .setup(let s): return s }
    }
}

public final class Kernels {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    private var pipelines: [String: (MTLComputePipelineState, KernelTable.Entry)] = [:]

    public init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw OpenGateError.setup("no command queue") }
        queue = q
        guard let dir = Bundle.module.url(forResource: "Kernels", withExtension: nil) else {
            throw OpenGateError.setup("the Kernels folder is missing from the bundle")
        }
        let table = try JSONDecoder().decode(KernelTable.self, from: Data(contentsOf: dir.appendingPathComponent("kernels.json")))
        // As wgpu compiles MSL for Metal: the default (fast) math, invariance preserved.
        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        options.preserveInvariance = true
        for (name, entry) in table.kernels {
            let source = try String(contentsOf: dir.appendingPathComponent("\(name).metal"), encoding: .utf8)
            let library = try device.makeLibrary(source: source, options: options)
            guard let function = library.makeFunction(name: entry.function) else {
                throw OpenGateError.setup("\(name).metal has no function \(entry.function)")
            }
            pipelines[name] = (try device.makeComputePipelineState(function: function), entry)
        }
    }

    /// One pass: `uniform` is the kernel's uniform struct as bytes; `textures` are its other bindings in order;
    /// one invocation for each element of `grid`, in the kernel's own workgroups.
    /// Binds `uniforms` and `textures` to the kernel's bindings of their kinds, in binding order, and dispatches
    /// threads enough to cover `grid` (rounded up to whole workgroups).
    public func dispatch(_ name: String, _ enc: MTLComputeCommandEncoder, uniforms: [Data], textures: [MTLTexture], grid: (Int, Int)) {
        guard let (pipeline, entry) = pipelines[name] else { fatalError("no kernel \(name)") }
        enc.setComputePipelineState(pipeline)
        var next = 0, nextUniform = 0
        for b in entry.bindings {
            switch b.kind {
            case "uniform":
                let uniform = uniforms[nextUniform]
                nextUniform += 1
                precondition(uniform.count == b.size, "\(name): uniform is \(uniform.count) bytes, \(b.size ?? 0) expected")
                uniform.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: b.slot) }
            case "texture", "storage_texture":
                enc.setTexture(textures[next], index: b.slot)
                next += 1
            default:
                fatalError("\(name): binding kind \(b.kind) is not supported")
            }
        }
        precondition(next == textures.count, "\(name): \(textures.count) textures for \(next) bindings")
        precondition(nextUniform == uniforms.count, "\(name): \(uniforms.count) uniforms for \(nextUniform) bindings")
        for (index, length) in entry.threadgroupMemory.enumerated() { enc.setThreadgroupMemoryLength(length, index: index) }
        let size = MTLSize(width: entry.workgroupSize[0], height: entry.workgroupSize[1], depth: 1)
        let groups = MTLSize(width: (grid.0 + size.width - 1) / size.width, height: (grid.1 + size.height - 1) / size.height, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: size)
    }
}

/// A uniform struct's bytes, written field by field at the offsets its WGSL declaration has.
struct UniformBytes {
    private(set) var data: Data
    init(size: Int) { data = Data(count: size) }
    mutating func put<T>(_ values: [T], at offset: Int) {
        values.withUnsafeBytes { src in
            data.withUnsafeMutableBytes { dst in
                dst.baseAddress!.advanced(by: offset).copyMemory(from: src.baseAddress!, byteCount: src.count)
            }
        }
    }
}
