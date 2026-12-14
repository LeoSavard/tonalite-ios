// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The kernels in `Kernels/`, as `nle-msl` wrote them from the WGSL, compiled for this device when first used, and
// dispatched by name with their uniforms, textures and storage buffers in binding order (`kernels.json` says which
// Metal slot each one takes). A uniform is filled field by field, by the names the WGSL gives them, at the offsets
// naga read there: no layout is copied into Swift.
//
// A kernel's GPU binary is kept in a binary archive in the app's caches (`archiveURL`), so a kernel compiled once on
// this phone is served from the archive at the next launch: Metal's front end still reads the source, the back end's
// work is read back. The `compile` events say which (`archived`). A kernel that cannot be compiled is recorded
// (`firstFailure`) and encodes nothing, rather than ending the app in the middle of a take: whoever encodes a frame
// reads `firstFailure` before committing it, and `prepare` throws the error up front for the kernels it is given.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation
import Metal

public struct KernelTable: Decodable {
    public struct Binding: Decodable {
        public let binding: Int
        public let kind: String
        public let slot: Int
        public let name: String?
        /// A uniform's struct.
        public let type: String?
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

    /// A uniform struct as naga laid it out.
    public struct Layout: Decodable {
        public struct Field: Decodable {
            public let name: String
            public let offset: Int
            public let size: Int
            /// `f32`, `u32` or `i32`.
            public let scalar: String
        }
        public let size: Int
        public let fields: [Field]
        /// Each field by its name, so that setting one (`Uniform.set`, many times a frame) is a lookup, not a search.
        public let byName: [String: Field]

        enum CodingKeys: String, CodingKey { case size, fields }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            size = try c.decode(Int.self, forKey: .size)
            fields = try c.decode([Field].self, forKey: .fields)
            byName = Dictionary(fields.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        }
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
        guard let f = layout.byName[name] else { preconditionFailure("\(type) has no field \(name)") }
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
public struct SetupError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public final class Kernels {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let table: KernelTable
    private let dir: URL
    private let options: MTLCompileOptions
    private let lock = NSLock()
    private var pipelines: [String: (MTLComputePipelineState, KernelTable.Entry)] = [:]
    private var compiled: [(name: String, seconds: Double, archived: Bool)] = []
    private var failures: [(kernel: String, error: Error)] = []
    /// The GPU binaries of the kernels compiled on this phone, kept between launches at `archiveURL`; nil where Metal
    /// gives none, and then every kernel is compiled from its source at each launch.
    private let archive: MTLBinaryArchive?
    private let archiveURL: URL?
    /// Whether the archive holds a kernel not yet written to its file.
    private var archiveDirty = false

    /// Where the kernels' GPU binaries are kept between launches: the app's caches, one archive a GPU, which iOS may
    /// clear whenever it needs the room.
    public static func archiveURL(for device: MTLDevice) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let name = String(device.name.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return caches.appendingPathComponent("tonalite-kernels-\(name).metallib")
    }

    /// Reads the kernels' table and opens the archive at `archiveURL` (the device's own, by default; a file that is
    /// not there yet, or that this Metal cannot read, starts an empty one). Each kernel is compiled when first used,
    /// or by `prepare`.
    public init(device: MTLDevice, archiveURL: URL? = nil) throws {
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
        let url = archiveURL ?? Self.archiveURL(for: device)
        self.archiveURL = url
        let existing = MTLBinaryArchiveDescriptor()
        if let url, FileManager.default.fileExists(atPath: url.path) { existing.url = url }
        archive = (try? device.makeBinaryArchive(descriptor: existing))
            ?? (try? device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor()))
    }

    /// Compiles the kernels named, if they are not yet, so that a recording does not wait for them; the first that
    /// cannot be compiled is thrown. Then writes the archive, so that the next launch finds them.
    public func prepare(_ names: [String]) throws {
        for name in names { _ = try pipeline(name) }
        saveArchive()
    }

    /// Writes the kernels compiled since the archive was last written to its file; nothing where there is none.
    public func saveArchive() {
        lock.lock()
        defer { lock.unlock() }
        guard archiveDirty, let archive, let archiveURL else { return }
        do {
            try archive.serialize(to: archiveURL)
            archiveDirty = false
        } catch {
            // A cache: a kernel that could not be kept is compiled again next time, and that is all.
        }
    }

    /// Each kernel compiled so far, in order, the seconds it took, and whether the archive served its binary.
    public var compileTimes: [(name: String, seconds: Double, archived: Bool)] { lock.withLock { compiled } }

    /// The first kernel `dispatch` could not run, if any: the frame being encoded is not whole without it, so whoever
    /// commits a frame reads this first.
    public var firstFailure: (kernel: String, error: Error)? { lock.withLock { failures.first } }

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
        let descriptor = MTLComputePipelineDescriptor()
        descriptor.label = name
        descriptor.computeFunction = function
        var state: MTLComputePipelineState?
        var archived = false
        if let archive {
            // Served from the archive where it holds this kernel's binary; else compiled, and added for next time.
            descriptor.binaryArchives = [archive]
            state = try? device.makeComputePipelineState(descriptor: descriptor, options: .failOnBinaryArchiveMiss, reflection: nil)
            archived = state != nil
        }
        let pipeline: MTLComputePipelineState
        if let state {
            pipeline = state
        } else {
            pipeline = try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
            if let archive, (try? archive.addComputePipelineFunctions(descriptor: descriptor)) != nil { archiveDirty = true }
        }
        let p = (pipeline, entry)
        pipelines[name] = p
        compiled.append((name, Date().timeIntervalSince(t0), archived))
        return p
    }

    /// One pass: binds `uniforms`, `textures` and `buffers` (storage) to the kernel's bindings of their kinds, in
    /// binding order, and dispatches threads enough to cover `grid` (rounded up to whole workgroups of the kernel's
    /// own size). A kernel that cannot be compiled encodes nothing and is recorded (`firstFailure`). A binding that
    /// does not fit the kernel's is a mistake in the code, and stops here as one.
    public func dispatch(_ name: String, _ enc: MTLComputeCommandEncoder, uniforms: [Uniform], textures: [MTLTexture],
                         buffers: [MTLBuffer] = [], grid: (Int, Int)) {
        let (pipeline, entry): (MTLComputePipelineState, KernelTable.Entry)
        do {
            (pipeline, entry) = try self.pipeline(name)
        } catch {
            lock.withLock { failures.append((name, error)) }
            return
        }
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
                preconditionFailure("\(name): binding kind \(b.kind) is not supported")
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
