// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the kernels' runner on this machine's GPU. A kernel that cannot be built is an error thrown and kept, not
// a crash; a kernel's GPU binary is kept in its archive and read back by the next runner, and an archive that cannot
// be read is compiled again and rewritten. `TONALITE_KERNEL_TIMES=1` also times every kernel's build each way.

#if canImport(Metal)
import Foundation
import Metal
import MetalKernels
import Testing

@Suite("The kernels' runner")
struct KernelsTests {
    static let kernel = "ingest_normalize"

    /// A new folder of kernel sources: each shipped kernel named, as `change` makes its source.
    static func folder(_ names: [String] = [kernel], _ change: (String, String) -> String = { $1 }) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kernels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let shipped = try #require(KernelTable.folder)
        for name in names {
            let source = try String(contentsOf: shipped.appendingPathComponent("\(name).metal"), encoding: .utf8)
            try change(name, source).write(to: dir.appendingPathComponent("\(name).metal"), atomically: true, encoding: .utf8)
        }
        return dir
    }

    static func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kernel-archives-\(UUID().uuidString)")
    }

    static func archives(_ k: Kernels) -> [String] {
        guard let f = k.archiveFolder else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? []).filter { $0.hasSuffix(".metallib") && !$0.hasPrefix(".") }
    }

    /// Dispatches `kernel` into a real encoder, as a frame would.
    static func dispatch(_ k: Kernels) throws {
        let cmd = try #require(k.queue.makeCommandBuffer())
        let enc = try #require(cmd.makeComputeCommandEncoder())
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: 8, height: 8, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        let a = try #require(k.device.makeTexture(descriptor: d)), b = try #require(k.device.makeTexture(descriptor: d))
        k.dispatch(kernel, enc, uniforms: [Uniform("IngestParams")], textures: [a, b], grid: (8, 8))
        enc.endEncoding()
    }

    @Test("A kernel whose source does not compile is thrown by prepare, and dispatch encodes nothing")
    func brokenSource() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let k = try Kernels(device: device, folder: try Self.folder { _, _ in "kernel void ingest_normalize( { this is not Metal" },
                            archiveRoot: nil)
        let error = #expect(throws: KernelFailure.self) { try k.prepare([Self.kernel]) }
        #expect(error?.kernel == Self.kernel)
        // Asked again, the same failure at once: not compiled again.
        #expect(throws: KernelFailure.self) { try k.prepare([Self.kernel]) }
        try Self.dispatch(k)
        #expect(k.firstFailure?.kernel == Self.kernel)
        #expect(throws: KernelFailure.self) { try k.check() }
        #expect(k.compileTimes.isEmpty)
    }

    @Test("A kernel without the function its table names is thrown, not a crash")
    func missingFunction() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let function = try #require(KernelTable.shipped.kernels[Self.kernel]).function
        let k = try Kernels(device: device, folder: try Self.folder { _, s in s.replacingOccurrences(of: function, with: function + "_gone") },
                            archiveRoot: nil)
        let error = #expect(throws: KernelFailure.self) { try k.prepare([Self.kernel]) }
        #expect(error?.reason.contains("no function") == true)
        try Self.dispatch(k)
        #expect(throws: KernelFailure.self) { try k.check() }
    }

    @Test("A kernel that builds leaves no failure")
    func noFailure() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let k = try Kernels(device: device, folder: try Self.folder(), archiveRoot: nil)
        try k.prepare([Self.kernel])
        try Self.dispatch(k)
        #expect(k.firstFailure == nil)
        try k.check()
    }

    @Test("A kernel's binary is kept, read back by the next runner, and compiled again when its file is damaged")
    func archive() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let root = Self.temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        // Another OS's, GPU's or build's folder: removed as stale.
        let stale = root.appendingPathComponent("0123456789abcdef")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let sources = try Self.folder()

        let first = try Kernels(device: device, folder: sources, archiveRoot: root)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        try first.prepare([Self.kernel])
        #expect(first.compileTimes.map(\.archived) == [false])
        let files = Self.archives(first)
        #expect(files.count == 1)
        #expect(files.first?.hasPrefix(Self.kernel + "-") == true)

        let second = try Kernels(device: device, folder: sources, archiveRoot: root)
        try second.prepare([Self.kernel])
        #expect(second.compileTimes.map(\.archived) == [true])
        try Self.dispatch(second)
        try second.check()

        // The file damaged: compiled from the source, and the file written again whole.
        let file = try #require(second.archiveFolder).appendingPathComponent(try #require(files.first))
        try Data("not an archive".utf8).write(to: file)
        let third = try Kernels(device: device, folder: sources, archiveRoot: root)
        try third.prepare([Self.kernel])
        #expect(third.compileTimes.map(\.archived) == [false])
        let fourth = try Kernels(device: device, folder: sources, archiveRoot: root)
        try fourth.prepare([Self.kernel])
        #expect(fourth.compileTimes.map(\.archived) == [true])

        // The file cut short, and the caches emptied: the same.
        let bytes = try Data(contentsOf: file)
        try bytes.prefix(bytes.count / 3).write(to: file)
        let fifth = try Kernels(device: device, folder: sources, archiveRoot: root)
        try fifth.prepare([Self.kernel])
        #expect(fifth.compileTimes.map(\.archived) == [false])
        try FileManager.default.removeItem(at: root)
        let sixth = try Kernels(device: device, folder: sources, archiveRoot: root)
        try sixth.prepare([Self.kernel])
        #expect(sixth.compileTimes.map(\.archived) == [false])
        let before = Self.archives(sixth)
        #expect(before.count == 1)

        // A kernel's source changed: its old binary is not served, and is replaced.
        let changed = try Self.folder { _, s in s + "\n// changed\n" }
        let seventh = try Kernels(device: device, folder: changed, archiveRoot: root)
        try seventh.prepare([Self.kernel])
        #expect(seventh.compileTimes.map(\.archived) == [false])
        let after = Self.archives(seventh)
        #expect(after.count == 1)
        #expect(after != before)
    }

    /// Every shipped kernel built four ways, in seconds: with nothing kept by this runner (a nonce in each source, so
    /// that the system's own Metal cache has not seen it either, as far as a comment can tell it apart), the same
    /// sources again with the system's cache warm, into a new archive, and from that archive by a new runner.
    @Test("The kernels' build times, without and with the archive", .enabled(if: ProcessInfo.processInfo.environment["TONALITE_KERNEL_TIMES"] == "1"))
    func times() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let names = KernelTable.shipped.kernels.keys.sorted()
        func total(_ k: Kernels) throws -> Double {
            try k.prepare(names)
            return k.compileTimes.reduce(0) { $0 + $1.seconds }
        }
        let nonce = UUID().uuidString
        let sources = try Self.folder(names) { _, s in "// \(nonce)\n" + s }
        let cold = try total(try Kernels(device: device, folder: sources, archiveRoot: nil))
        let warm = try total(try Kernels(device: device, folder: sources, archiveRoot: nil))
        let root = Self.temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let other = try Self.folder(names) { _, s in "// \(UUID().uuidString)\n" + s }
        let writing = try total(try Kernels(device: device, folder: other, archiveRoot: root))
        let reader = try Kernels(device: device, folder: other, archiveRoot: root)
        let reading = try total(reader)
        print(String(format: "kernel times on %@, %d kernels: cold %.2f s, system cache warm %.2f s, compiled into the archive %.2f s, read from the archive %.2f s (%d of %d archived)",
                     device.name, names.count, cold, warm, writing, reading, reader.compileTimes.filter(\.archived).count, names.count))
    }
}
#endif
