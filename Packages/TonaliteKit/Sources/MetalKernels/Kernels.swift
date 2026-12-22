// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The kernels in `Kernels/`, as `nle-msl` wrote them from the WGSL, compiled for this device when first used, and
// dispatched by name with their uniforms, textures and storage buffers in binding order (`kernels.json` says which
// Metal slot each one takes). A uniform is filled field by field, by the names the WGSL gives them, at the offsets
// naga read there: no layout is copied into Swift.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation
import Metal

public struct KernelTable: Decodable, Sendable {
    public struct Binding: Decodable, Sendable {
        public let binding: Int
        public let kind: String
        public let slot: Int
        public let name: String?
        /// A uniform's struct.
        public let type: String?
        public let size: Int?
    }

    public struct Entry: Decodable, Sendable {
        public let entry: String
        public let function: String
        public let workgroupSize: [Int]
        public let bindings: [Binding]
        /// The bytes of each of its workgroup arrays, in the order of its threadgroup arguments.
        public let threadgroupMemory: [Int]
    }

    /// A uniform struct as naga laid it out.
    public struct Layout: Decodable, Sendable {
        public struct Field: Decodable, Sendable {
            public let name: String
            public let offset: Int
            public let size: Int
            /// `f32`, `u32` or `i32`.
            public let scalar: String
        }
        public let size: Int
        public let fields: [Field]
    }

    public let kernels: [String: Entry]
    public let uniforms: [String: Layout]

    /// The folder of kernels this package ships, and their table.
    public static let folder = Bundle.module.url(forResource: "Kernels", withExtension: nil)
    public static let shipped: KernelTable = {
        guard let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("kernels.json")),
              let table = try? JSONDecoder().decode(KernelTable.self, from: data)
        else { fatalError("Kernels/kernels.json is missing from the bundle, or unreadable") }
        return table
    }()
}

/// A uniform struct's bytes, set field by field by name. A field the struct lacks, or a value of another size or
/// type, stops with its name: a layout changed in the WGSL can't move pixels unnoticed.
public struct Uniform {
    public let type: String
    private let layout: KernelTable.Layout
    public private(set) var data: Data

    /// The struct named so in the WGSL, all zeros.
    public init(_ type: String) {
        guard let layout = KernelTable.shipped.uniforms[type] else { preconditionFailure("no uniform struct \(type) in kernels.json") }
        self.type = type
        self.layout = layout
        data = Data(count: layout.size)
    }

    public mutating func set(_ field: String, _ values: [Float]) { put(field, values, "f32") }
    public mutating func set(_ field: String, _ values: [UInt32]) { put(field, values, "u32") }
    public mutating func set(_ field: String, _ value: Float) { put(field, [value], "f32") }
    public mutating func set(_ field: String, _ value: UInt32) { put(field, [value], "u32") }

    private mutating func put<T>(_ name: String, _ values: [T], _ scalar: String) {
        guard let f = layout.fields.first(where: { $0.name == name }) else { preconditionFailure("\(type) has no field \(name)") }
        precondition(f.scalar == scalar, "\(type).\(name) holds \(f.scalar), not \(scalar)")
        values.withUnsafeBytes { src in
            precondition(src.count == f.size, "\(type).\(name) is \(f.size) bytes, not \(src.count)")
            data.withUnsafeMutableBytes { dst in
                dst.baseAddress!.advanced(by: f.offset).copyMemory(from: src.baseAddress!, byteCount: src.count)
            }
        }
    }
}

/// What was missing to set something up: a device, a buffer, a kernel, a file.
public struct SetupError: LocalizedError, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
    /// What `localizedDescription` says, rather than "error 1".
    public var errorDescription: String? { description }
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
        guard let q = device.makeCommandQueue() else { throw SetupError("no command queue") }
        queue = q
        guard let dir = KernelTable.folder else { throw SetupError("the Kernels folder is missing from the bundle") }
        self.dir = dir
        table = KernelTable.shipped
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
        guard let entry = table.kernels[name] else { throw SetupError("no kernel \(name) in kernels.json") }
        let t0 = Date()
        let source = try String(contentsOf: dir.appendingPathComponent("\(name).metal"), encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: options)
        guard let function = library.makeFunction(name: entry.function) else {
            throw SetupError("\(name).metal has no function \(entry.function)")
        }
        let p = (try device.makeComputePipelineState(function: function), entry)
        pipelines[name] = p
        compiled.append((name, Date().timeIntervalSince(t0)))
        return p
    }

    /// One pass: binds `uniforms`, `textures` and `buffers` (storage) to the kernel's bindings of their kinds, in
    /// binding order, and dispatches threads enough to cover `grid` (rounded up to whole workgroups of the kernel's
    /// own size).
    public func dispatch(_ name: String, _ enc: MTLComputeCommandEncoder, uniforms: [Uniform], textures: [MTLTexture],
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
                precondition(uniform.type == b.type, "\(name): binding \(b.binding) is \(b.type ?? "?"), not \(uniform.type)")
                uniform.data.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: b.slot) }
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
#endif
