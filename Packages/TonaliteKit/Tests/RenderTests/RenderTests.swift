// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the Metal kernels against their references. With TONALITE_EVIDENCE_DIR set (dev/mac-evidence), each
// case's raw output is written there, for the signed evidence that other machines check (docs/CI.md).

#if canImport(Metal)
import ColorScience
import Develop
import Evidence
import CoreGraphics
import Foundation
import Metal
import Render
import Testing

@Suite("Metal kernels")
struct RenderTests {
    /// Where to write evidence, if this run is producing it.
    static let evidenceDirectory: URL? = ProcessInfo.processInfo.environment["TONALITE_EVIDENCE_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Runs one evidence case's kernel, checks it here, and records the output for the checker.
    func run(_ evidenceCase: EvidenceCase, _ kernel: ([Float]) throws -> [Float]) throws {
        let output = try kernel(evidenceCase.inputs())
        let result = EvidenceCheck.compare(evidenceCase, output: output)
        #expect(result.passed, "\(result)")
        if let dir = Self.evidenceDirectory {
            try EvidenceFile.write(output, to: EvidenceFile.url(for: evidenceCase, in: dir))
        }
    }

    @Test("The colour matrix kernel matches Matrix3 (Rec. 2020 to Display P3)")
    func colorMatrix() throws {
        let gpu = try GPU()
        if let dir = Self.evidenceDirectory {
            try gpu.name.write(to: dir.appendingPathComponent("gpu.txt"), atomically: true, encoding: .utf8)
        }
        let kernel = try ColorMatrixKernel(gpu: gpu)
        let matrix = RGBColorSpace.rec2020.conversion(to: .displayP3)
        try run(EvidenceCatalog.rec2020ToDisplayP3) { try kernel.apply(matrix, to: $0) }
    }

    @Test("The display kernel converts, applies exposure and keeps values above 1")
    func present() throws {
        let gpu = try GPU()
        let kernel = try PresentKernel(gpu: gpu)
        try run(EvidenceCatalog.present) { rgb in
            try Self.throughTextures(gpu, rgb) { commands, source, destination in
                kernel.encode(
                    into: commands, source: source, destination: destination,
                    placement: CGRect(x: 0, y: 0, width: source.width, height: 1),
                    stops: Float(EvidenceCatalog.presentStops))
            }
        }
    }

    @Test("The develop kernel matches Develop.apply, every control moved", arguments: [
        (EvidenceCatalog.develop, EvidenceCatalog.developRAW),
        (EvidenceCatalog.developHDR, EvidenceCatalog.developRAWHDR),
        (EvidenceCatalog.developFile, EvidenceCatalog.developDeveloped),
    ])
    func develop(evidenceCase: EvidenceCase, parameters: DevelopParameters) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        try run(evidenceCase) { rgb in
            try Self.throughTextures(gpu, rgb) { commands, source, destination in
                kernel.encode(into: commands, source: source, destination: destination, parameters: parameters)
            }
        }
    }

    /// Puts RGB triples in a one-row texture, runs `encode` from it into another, and reads that back.
    static func throughTextures(
        _ gpu: GPU, _ rgb: [Float], encode: (MTLCommandBuffer, MTLTexture, MTLTexture) -> Void
    ) throws -> [Float] {
        let width = rgb.count / 3
        // RGBA32Float textures, one row: the kernels read and write them as floats, as they do rgba16Float.
        func texture() throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: width, height: 1, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            // A discrete GPU (an Intel Mac's Radeon) doesn't see CPU writes to shared textures, nor the CPU its
            // writes: managed storage, synchronised explicitly. Apple GPUs share memory and need neither.
            d.storageMode = gpu.device.hasUnifiedMemory ? .shared : .managed
            guard let t = gpu.device.makeTexture(descriptor: d) else { throw RenderError.commandFailed("texture") }
            return t
        }
        let source = try texture()
        let destination = try texture()
        var rgba = [Float](repeating: 1, count: width * 4)
        for i in 0..<width {
            for c in 0..<3 { rgba[4 * i + c] = rgb[3 * i + c] }
        }
        source.replace(
            region: MTLRegionMake2D(0, 0, width, 1), mipmapLevel: 0, withBytes: rgba, bytesPerRow: width * 16)
        guard let commands = gpu.queue.makeCommandBuffer() else { throw RenderError.commandFailed("commands") }
        encode(commands, source, destination)
        if destination.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: destination)
            blit.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        var out = [Float](repeating: 0, count: width * 4)
        destination.getBytes(&out, bytesPerRow: width * 16, from: MTLRegionMake2D(0, 0, width, 1), mipmapLevel: 0)
        var result = [Float](repeating: 0, count: width * 3)
        for i in 0..<width {
            for c in 0..<3 { result[3 * i + c] = out[4 * i + c] }
        }
        return result
    }

    @Test("Fitting keeps the aspect ratio and centres the image")
    func fit() {
        let r = PresentKernel.fit(CGSize(width: 6000, height: 4000), in: CGSize(width: 1206, height: 2622))
        #expect(abs(r.width - 1206) < 1e-9 && abs(r.height - 804) < 1e-9)
        #expect(abs(r.minX) < 1e-9 && abs(r.midY - 1311) < 1e-9)
    }
}
#endif
