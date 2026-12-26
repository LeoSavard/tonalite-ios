// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The kernels in `Kernels/`, as `tonality-capture-msl` wrote them from the WGSL, compiled for this device when first
// used, and dispatched by name with their uniforms, textures, samplers and storage buffers in binding order
// (`kernels.json` says which Metal slot each one takes). A uniform is filled field by field, by the names the WGSL
// gives them, at the offsets naga read there (`Uniform`), or given whole as the bytes a generated Swift mirror
// encodes (`Uniform(type:bytes:)`, the develop's `DevelopParams` from `DevelopUniforms.swift`): no layout is copied
// into Swift by hand.
//
// A kernel that cannot be built on the device (its source does not compile, its function is missing, the GPU refuses
// its pipeline) is an error, not a crash: `prepare` throws it (`KernelFailure`), `dispatch` encodes nothing for it and
// keeps it (`firstFailure`, `check`), and it is logged once. Each kernel's GPU binary is kept in a Metal binary
// archive in the caches (`archiveRoot`: a folder per OS version, GPU and app build, a file per kernel named by a hash
// of its source), so a kernel compiled once on this device is read back at the next launch; Metal's front end still
// reads the source. A file missing, unreadable or of another GPU is compiled again and rewritten. The `compile`
// events say which (`archived`).

import Foundation
#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux the runner compiles to nothing (docs/CI.md)
import CryptoKit
import Metal
import os
#endif

// The table and the uniforms are plain Swift: read and checked on Linux too (MetalKernelsTests), where the kernels
// themselves cannot be compiled.
public struct KernelTable: Decodable, Sendable {
    public struct Binding: Decodable, Sendable {
        public let binding: Int
        /// `uniform`, `texture`, `storage_texture`, `storage` or `sampler`. A kind this runner does not know is kept
        /// as it is read: the kernel that has it is refused by `build`, the others load.
        public let kind: String
        public let slot: Int
        public let name: String?
        /// A uniform's struct.
        public let type: String?
        public let size: Int?
        /// The bind group, where it is not 0 (the develop's masks are group 1, its output group 2).
        public let group: Int?
        /// A texture's dimension where it is not a plain 2D one: `1d`, `3d`, `2d_array`.
        public let dimension: String?
        /// A storage texture's format, and whether the kernel writes it.
        public let format: String?
        public let writes: Bool?

        /// The bind group, 0 when the entry says none.
        public var bindGroup: Int { group ?? 0 }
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
            /// `f32`, `u32` or `i32`; nil for a field that is a struct, or an array of them (`struct`, `count`).
            public let scalar: String?
            /// The struct a field holds, or its array's element (`MaskParams.layers`: `MaskLayer`, `count` 8).
            public let `struct`: String?
            public let count: Int?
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

    /// The struct named so in the WGSL, as bytes a generated mirror encoded (`DevelopParams.bytes`); they must be
    /// the struct's whole size.
    public init(_ type: String, bytes: [UInt8]) {
        self.init(type)
        precondition(bytes.count == layout.size, "\(type) is \(layout.size) bytes, not \(bytes.count)")
        data = Data(bytes)
    }

    public mutating func set(_ field: String, _ values: [Float]) { put(field, values, "f32") }
    public mutating func set(_ field: String, _ values: [UInt32]) { put(field, values, "u32") }
    public mutating func set(_ field: String, _ value: Float) { put(field, [value], "f32") }
    public mutating func set(_ field: String, _ value: UInt32) { put(field, [value], "u32") }

    private mutating func put<T>(_ name: String, _ values: [T], _ scalar: String) {
        guard let f = layout.fields.first(where: { $0.name == name }) else { preconditionFailure("\(type) has no field \(name)") }
        precondition(f.scalar == scalar, "\(type).\(name) holds \(f.scalar ?? f.struct ?? "?"), not \(scalar)")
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

/// A kernel that could not be built on this device: its source would not compile, it lacks the function its table
/// names, or the GPU refused its pipeline. An error to show and log, not a crash: the work that needed it stops, the
/// app goes on.
public struct KernelFailure: LocalizedError, CustomStringConvertible {
    public let kernel: String
    public let reason: String
    public init(kernel: String, reason: String) { (self.kernel, self.reason) = (kernel, reason) }
    public var description: String { "the GPU kernel \(kernel) could not be built on this device: \(reason)" }
    public var errorDescription: String? { description }
}

#if canImport(Metal)
public final class Kernels {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let table: KernelTable
    private let dir: URL
    private let options: MTLCompileOptions
    private let lock = NSLock()
    private var pipelines: [String: (MTLComputePipelineState, KernelTable.Entry)] = [:]
    private var compiled: [(name: String, seconds: Double, archived: Bool)] = []
    /// Each kernel that could not be built: asked for again, it throws the same failure at once rather than being
    /// compiled again at every frame. In order, for `firstFailure`.
    private var failed: [String: KernelFailure] = [:]
    private var failures: [KernelFailure] = []
    /// Where this device's GPU binaries are kept for this OS and this build of the app (`archiveRoot`); nil: none.
    public let archiveFolder: URL?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Tonalite", category: "kernels")
    /// How the sources are compiled, as part of each binary's name: a change of options is a change of binary.
    private static let compileKey = "msl3.0-invariant-relaxed"

    /// The kernels' GPU binaries between launches: in the caches, which the system may empty whenever it needs the
    /// room (each kernel is then compiled from its source again). A folder of the program's own: on a Mac the caches
    /// are shared, and the app, the lab, take-develop and the tests each keep theirs.
    /// On a Mac only, for now. In the iOS simulator, writing an archive aborts inside Metal (`MTLReportFailure` from
    /// `legacySerializeToURL`, an assertion, not an error: every RAW opened crashed the release crawl of 0.2.4), and it
    /// has not been tried on a phone, where a failure of that kind would crash the app the same way. iOS keeps its own
    /// cache of compiled kernels, which the archive matches once warm (DESIGN.md). Turn it on for iOS after a run on
    /// the phone shows it writes and reads back.
    public static var archiveRoot: URL? {
        #if os(macOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("tonalite-kernels", isDirectory: true)
            .appendingPathComponent(ProcessInfo.processInfo.processName, isDirectory: true)
        #else
        nil
        #endif
    }

    /// Reads the kernels' table; each kernel is compiled when first used, or by `prepare`. `folder` holds the kernels'
    /// sources (the package's own by default; a test gives others). Binaries are kept under `archiveRoot`, in a folder
    /// of this OS, GPU and app build: the folders of any other are removed, as stale. Nil keeps none.
    public init(device: MTLDevice, folder: URL? = nil, archiveRoot: URL? = Kernels.archiveRoot) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw SetupError("no command queue") }
        queue = q
        guard let dir = folder ?? KernelTable.folder else { throw SetupError("the Kernels folder is missing from the bundle") }
        self.dir = dir
        table = KernelTable.shipped
        // Relaxed maths, invariance preserved (docs/PARITY.md, "Numerics"): no NaN or infinity assumed away, as the
        // server's Vulkan renders keep them; reassociation and contraction still allowed, as its drivers do. Not `.safe`:
        // measured 1.8–2.8× slower on the develop for the same ΔE against the Swift reference. Neither mode makes `pow`,
        // `exp2` or `log2` precise (that is `mathFloatingPointFunctions = .precise`, untimed). wgpu's own Metal backend
        // compiles these same translations relaxed too (`MTLMathMode::Relaxed` on macOS 15 and iOS 18).
        options = MTLCompileOptions()
        options.languageVersion = .version3_0
        options.preserveInvariance = true
        options.mathMode = .relaxed
        if let archiveRoot {
            let info = Bundle.main.infoDictionary
            let key = Self.hash([ProcessInfo.processInfo.operatingSystemVersionString, device.name,
                                 info?["CFBundleShortVersionString"] as? String ?? "", info?["CFBundleVersion"] as? String ?? ""]
                .joined(separator: "|"))
            archiveFolder = archiveRoot.appendingPathComponent(key, isDirectory: true)
            let fm = FileManager.default
            for old in (try? fm.contentsOfDirectory(atPath: archiveRoot.path)) ?? [] where old != key {
                try? fm.removeItem(at: archiveRoot.appendingPathComponent(old))
            }
        } else {
            archiveFolder = nil
        }
    }

    /// Compiles the kernels named, if they are not yet, so that a recording does not wait for them. The first that
    /// cannot be built is thrown (a `KernelFailure`).
    public func prepare(_ names: [String]) throws {
        for name in names { _ = try pipeline(name) }
    }

    /// Each kernel compiled so far, in order, the seconds it took, and whether its binary came from the archive.
    public var compileTimes: [(name: String, seconds: Double, archived: Bool)] { lock.withLock { compiled } }

    /// The first kernel that could not be built, if any. `dispatch` encodes nothing for it, so a command buffer that
    /// asked for it is not whole: whoever encodes one without `prepare` calls `check` before committing it.
    public var firstFailure: KernelFailure? { lock.withLock { failures.first } }

    /// Throws `firstFailure`, if there is one.
    public func check() throws {
        if let f = firstFailure { throw f }
    }

    private func pipeline(_ name: String) throws -> (MTLComputePipelineState, KernelTable.Entry) {
        lock.lock()
        defer { lock.unlock() }
        if let p = pipelines[name] { return p }
        if let f = failed[name] { throw f }
        do {
            let p = try build(name)
            pipelines[name] = p
            return p
        } catch {
            let f = error as? KernelFailure ?? KernelFailure(kernel: name, reason: error.localizedDescription)
            failed[name] = f
            failures.append(f)
            Self.log.error("\(f.description, privacy: .public)")
            throw f
        }
    }

    /// Compiles one kernel, its GPU binary read from the archive where it was kept before, else compiled and kept.
    private func build(_ name: String) throws -> (MTLComputePipelineState, KernelTable.Entry) {
        guard let entry = table.kernels[name] else { throw KernelFailure(kernel: name, reason: "not in kernels.json") }
        if let b = entry.bindings.first(where: { !["uniform", "texture", "storage_texture", "storage", "sampler"].contains($0.kind) }) {
            throw KernelFailure(kernel: name, reason: "binding \(b.binding) is of a kind not supported here (\(b.kind))")
        }
        let t0 = Date()
        let source = try String(contentsOf: dir.appendingPathComponent("\(name).metal"), encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: options)
        guard let function = library.makeFunction(name: entry.function) else {
            throw KernelFailure(kernel: name, reason: "\(name).metal has no function \(entry.function)")
        }
        let descriptor = MTLComputePipelineDescriptor()
        descriptor.label = name
        descriptor.computeFunction = function
        // Named by the source it was compiled from: a kernel changed is a binary not found, never a stale one.
        let file = archiveFolder?.appendingPathComponent("\(name)-\(Self.hash(Self.compileKey + source)).metallib")
        var archived = false
        var state: MTLComputePipelineState?
        if let file, FileManager.default.fileExists(atPath: file.path) {
            // Kept before. A file Metal cannot read, or that holds no binary for this GPU, is compiled again below.
            let d = MTLBinaryArchiveDescriptor()
            d.url = file
            if let archive = try? device.makeBinaryArchive(descriptor: d) {
                descriptor.binaryArchives = [archive]
                state = try? device.makeComputePipelineState(descriptor: descriptor, options: .failOnBinaryArchiveMiss, reflection: nil)
                archived = state != nil
            }
        }
        if state == nil {
            // Compiled once, into an archive that is written for next time, and the pipeline made from it.
            descriptor.binaryArchives = file.flatMap { keep(descriptor, at: $0, kernel: name) }.map { [$0] }
            state = try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
        }
        compiled.append((name, Date().timeIntervalSince(t0), archived))
        return (state!, entry)
    }

    /// The kernel's binary compiled into a new archive, written to `file` whole or not at all (another name, then
    /// renamed), the kernel's binaries of other sources removed. Nil where any of it fails: the kernel is compiled
    /// without, and that is all.
    private func keep(_ descriptor: MTLComputePipelineDescriptor, at file: URL, kernel name: String) -> MTLBinaryArchive? {
        let fm = FileManager.default
        do {
            let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
            try archive.addComputePipelineFunctions(descriptor: descriptor)
            let folder = file.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for old in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where old.hasPrefix(name + "-") {
                try? fm.removeItem(at: folder.appendingPathComponent(old))
            }
            let partial = folder.appendingPathComponent(".\(UUID().uuidString).metallib")
            try archive.serialize(to: partial)
            try fm.moveItem(at: partial, to: file)
            return archive
        } catch {
            Self.log.notice("\(name): its binary is not kept (\(error.localizedDescription, privacy: .public))")
            return nil
        }
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// One pass: binds `uniforms`, `textures`, `samplers` and `buffers` (storage) to the kernel's bindings of their
    /// kinds, in binding order (group by group, as the table lists them), and dispatches threads enough to cover
    /// `grid` (rounded up to whole workgroups of the kernel's own size). A kernel that cannot be built encodes
    /// nothing (`firstFailure`, `check`). A binding that does not fit the kernel's is a mistake in the code, and stops
    /// here as one.
    public func dispatch(_ name: String, _ enc: MTLComputeCommandEncoder, uniforms: [Uniform], textures: [MTLTexture],
                         samplers: [MTLSamplerState] = [], buffers: [MTLBuffer] = [], grid: (Int, Int)) {
        // A kernel that could not be built encodes nothing; it is logged and kept as `firstFailure`.
        guard let built = try? self.pipeline(name) else { return }
        let (pipeline, entry) = built
        enc.setComputePipelineState(pipeline)
        var next = 0, nextUniform = 0, nextBuffer = 0, nextSampler = 0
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
            case "sampler":
                enc.setSamplerState(samplers[nextSampler], index: b.slot)
                nextSampler += 1
            default:
                preconditionFailure("\(name): binding kind \(b.kind) is not supported")  // refused by `build`
            }
        }
        precondition(next == textures.count, "\(name): \(textures.count) textures for \(next) bindings")
        precondition(nextUniform == uniforms.count, "\(name): \(uniforms.count) uniforms for \(nextUniform) bindings")
        precondition(nextBuffer == buffers.count, "\(name): \(buffers.count) buffers for \(nextBuffer) bindings")
        precondition(nextSampler == samplers.count, "\(name): \(samplers.count) samplers for \(nextSampler) bindings")
        for (index, length) in entry.threadgroupMemory.enumerated() { enc.setThreadgroupMemoryLength(length, index: index) }
        let size = MTLSize(width: entry.workgroupSize[0], height: entry.workgroupSize[1], depth: 1)
        let groups = MTLSize(width: (grid.0 + size.width - 1) / size.width, height: (grid.1 + size.height - 1) / size.height, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: size)
    }
}
#endif
