// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The kernels in `Kernels/`, as `nle-msl` wrote them from the WGSL, compiled for this device when first used, and
// dispatched by name with their uniforms, textures and storage buffers in binding order (`kernels.json` says which
// Metal slot each one takes).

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
    public let table: KernelTable
    private let dir: URL
    private let options: MTLCompileOptions
    private let lock = NSLock()
    private var pipelines: [String: (MTLComputePipelineState, KernelTable.Entry)] = [:]
    private var compiled: [(name: String, seconds: Double)] = []

    /// Reads the kernels' table; each kernel is compiled when first used, or by `prepare`.
    public init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw OpenGateError.setup("no command queue") }
        queue = q
        guard let dir = Bundle.module.url(forResource: "Kernels", withExtension: nil) else {
            throw OpenGateError.setup("the Kernels folder is missing from the bundle")
        }
        self.dir = dir
        table = try JSONDecoder().decode(KernelTable.self, from: Data(contentsOf: dir.appendingPathComponent("kernels.json")))
        // As wgpu compiles MSL for Metal: the default (fast) math, invariance preserved.
        options = MTLCompileOptions()
        options.languageVersion = .version3_0
        options.preserveInvariance = true
    }

    /// Compiles the kernels named, if they are not yet, so that a recording does not wait for them.
    public func prepare(_ names: [String]) throws {
        for name in names { _ = try pipeline(name) }
    }

    /// Each kernel compiled so far, in order, and the seconds it took.
    public var compileTimes: [(name: String, seconds: Double)] { lock.withLock { compiled } }

    private func pipeline(_ name: String) throws -> (MTLComputePipelineState, KernelTable.Entry) {
        lock.lock()
        defer { lock.unlock() }
        if let p = pipelines[name] { return p }
        guard let entry = table.kernels[name] else { throw OpenGateError.setup("no kernel \(name) in kernels.json") }
        let t0 = Date()
        let source = try String(contentsOf: dir.appendingPathComponent("\(name).metal"), encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: options)
        guard let function = library.makeFunction(name: entry.function) else {
            throw OpenGateError.setup("\(name).metal has no function \(entry.function)")
        }
        let p = (try device.makeComputePipelineState(function: function), entry)
        pipelines[name] = p
        compiled.append((name, Date().timeIntervalSince(t0)))
        return p
    }

    /// One pass: binds `uniforms` (each a uniform struct as bytes), `textures` and `buffers` (storage) to the kernel's
    /// bindings of their kinds, in binding order, and dispatches threads enough to cover `grid` (rounded up to whole
    /// workgroups of the kernel's own size).
    public func dispatch(_ name: String, _ enc: MTLComputeCommandEncoder, uniforms: [Data], textures: [MTLTexture],
                         buffers: [MTLBuffer] = [], grid: (Int, Int)) {
        let (pipeline, entry): (MTLComputePipelineState, KernelTable.Entry)
        do { (pipeline, entry) = try self.pipeline(name) } catch { fatalError("\(name): \(error)") }
        enc.setComputePipelineState(pipeline)
        var next = 0, nextUniform = 0, nextBuffer = 0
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
            case "storage":
                enc.setBuffer(buffers[nextBuffer], offset: 0, index: b.slot)
                nextBuffer += 1
            default:
                fatalError("\(name): binding kind \(b.kind) is not supported")
            }
        }
        precondition(next == textures.count, "\(name): \(textures.count) textures for \(next) bindings")
        precondition(nextUniform == uniforms.count, "\(name): \(uniforms.count) uniforms for \(nextUniform) bindings")
        precondition(nextBuffer == buffers.count, "\(name): \(buffers.count) buffers for \(nextBuffer) bindings")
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
