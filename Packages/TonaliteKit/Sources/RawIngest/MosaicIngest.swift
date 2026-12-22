// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's mosaic → camera-native linear RGB on the GPU, as Tonalité's server develops one: its ingest's own kernels
// (MetalKernels/Kernels, translated from its WGSL by naga), in the order, the sizes and with the parameters of
// tonality-editor's crates/engine/src/ingest.rs (`Ingest::encode_demosaic`). The plain Swift of RawDecode
// (Ingest.swift) is the same passes on the CPU, and what this is held to (EvidenceCatalog's `ingest.*` cases,
// docs/CI.md). RawDeveloper runs the same kernels for a take's frames, with a video's levels; this is the photo's:
// a black level a colour, the as-shot white balance, the clip level measured on the mosaic, any Bayer layout, a crop.

#if canImport(Metal)  // the GPU: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Foundation
import Metal
import MetalKernels
import RawDecode

public final class MosaicIngest {
    public let kernels: Kernels

    /// How RCD runs after the highlights (as `RawDeveloper.Schedule`).
    public enum Schedule: Sendable {
        /// The server's four full-size passes (`rcd_conv`, `rcd_green`, `rcd_rb_diag`, `rcd_rb_green`).
        case passes
        /// The same pixels a 32 × 32 tile at a time in workgroup memory (`rcd_conv_tile`, `rcd_fill`: the server's
        /// `ingest/rcd_tile.wgsl`), without the full-size green, red and blue: under half the passes' memory.
        case tiles
    }
    public var schedule = Schedule.tiles

    public init(kernels: Kernels) { self.kernels = kernels }

    /// The ingest's picture: RGBA half floats, camera-native linear RGB, alpha the clip coverage; not oriented.
    public struct Developed {
        /// The whole of the mosaic on its phase.
        public let texture: MTLTexture
        /// The picture within it (the mosaic's crop), or nil for all of it.
        public let region: RawMosaic.Rect?
        public var width: Int { region?.width ?? texture.width }
        public var height: Int { region?.height ?? texture.height }

        /// The picture's half floats, row by row.
        public func halves() -> [UInt16] {
            var out = [UInt16](repeating: 0, count: width * height * 4)
            let origin = MTLOrigin(x: region?.x ?? 0, y: region?.y ?? 0, z: 0)
            out.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: width * 8,
                                 from: MTLRegion(origin: origin, size: MTLSize(width: width, height: height, depth: 1)), mipmapLevel: 0)
            }
            return out
        }

        /// At full size, as `Ingest.demosaic` gives it.
        public func picture() -> LinearPicture {
            halves().withUnsafeBufferPointer { LinearPicture(halves: $0, width: width, height: height) }
        }

        /// The server's proxy before orientation, as `Ingest.proxy` gives it. The reduction runs on the CPU: the
        /// server's reduction kernels are not among the phone's yet (docs/PEER.md).
        public func proxy(longEdge: Int) -> LinearPicture {
            halves().withUnsafeBufferPointer { LinearPicture.reduced(halves: $0, width: width, height: height, longEdge: longEdge, storage: .reference) }
        }
    }

    /// The kernels a develop uses, to compile them ahead (`Kernels.prepare`).
    public var kernelNames: [String] {
        ["ingest_normalize", "hilite_half", "hilite_reduce", "hilite_assemble", "hilite_doub"]
            + (schedule == .tiles ? ["rcd_conv_tile", "rcd_fill"] : ["rcd_conv", "rcd_green", "rcd_rb_diag", "rcd_rb_green"])
    }

    /// The whole ingest at full size. `clip` is measured from the mosaic unless given (`Levels.clipLevel`).
    public func demosaic(_ m: RawMosaic, wb: [Float], clip: Float? = nil) throws -> Developed {
        let (phase, samples, p) = try Ingest.prepare(m, wb: wb, clip: clip)
        guard phase.sensor == 0 else { throw Ingest.Failure("an X-Trans mosaic has no kernel on the phone yet (the server's xtrans_bin)") }
        // Built before anything is encoded: a kernel this GPU cannot build is thrown here, and the decode goes another way.
        try kernels.prepare(kernelNames)
        let device = kernels.device
        let (w, h) = (p.width, p.height)
        func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat, shared: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            // Read or written from here: shared with the CPU, or on a Mac whose GPU has memory of its own, managed.
            #if os(macOS)
            d.storageMode = shared ? (device.hasUnifiedMemory ? .shared : .managed) : .private
            #else
            d.storageMode = shared ? .shared : .private
            #endif
            guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w) × \(h) texture for the ingest") }
            return t
        }
        func params(in i: (Int, Int), out o: (Int, Int)) -> Uniform {
            var u = Uniform("IngestParams")
            u.set("in_size", [UInt32(i.0), UInt32(i.1)])
            u.set("out_size", [UInt32(o.0), UInt32(o.1)])
            u.set("black", p.black)
            u.set("wb", p.wb)
            u.set("white", p.white)
            u.set("clip", p.clip)
            u.set("desat", p.desat)
            u.set("sensor", UInt32(p.sensor))
            u.set("pattern", p.pattern.map { UInt32($0) })
            return u
        }
        func run(_ label: String, _ body: (MTLComputeCommandEncoder) throws -> Void) throws {
            guard let commands = kernels.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
                throw SetupError("no command buffer for the ingest")
            }
            commands.label = label
            try body(encoder)
            encoder.endEncoding()
            try kernels.check()
            commands.commit()
            commands.waitUntilCompleted()
            if let error = commands.error { throw SetupError("the ingest (\(label)): \(error.localizedDescription)") }
        }
        let base = params(in: (w, h), out: (w, h))
        let (hw, hh) = (w / 2, h / 2)

        // The samples as a texture of 16-bit integers (the kernels read them as they would 32-bit ones).
        let mosaic = try texture(w, h, .r16Uint, shared: true)
        samples.withUnsafeBytes {
            mosaic.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 2)
        }
        let norm = try texture(w, h, .r32Float)
        let cfa = try texture(w, h, .r32Float)
        // Normalisation and the highlights' pyramid, in a command buffer of their own: the pyramid's textures (as
        // many bytes again as the mosaic's four floats) are let go before RCD's are made.
        try run("ingest: highlights") { enc in
            kernels.dispatch("ingest_normalize", enc, uniforms: [base], textures: [mosaic, norm], grid: (w, h))
            var levels = [try texture(hw, hh, .rgba32Float)]
            kernels.dispatch("hilite_half", enc, uniforms: [params(in: (w, h), out: (hw, hh))], textures: [norm, levels[0]], grid: (hw, hh))
            while let prev = levels.last, prev.width > 1, prev.height > 1, levels.count < 15 {
                let (cw, ch) = ((prev.width - 1) / 2 + 1, (prev.height - 1) / 2 + 1)
                let next = try texture(cw, ch, .rgba32Float)
                kernels.dispatch("hilite_reduce", enc, uniforms: [params(in: (prev.width, prev.height), out: (cw, ch))], textures: [prev, next], grid: (cw, ch))
                levels.append(next)
            }
            var coarse = levels.removeLast()
            while let fine = levels.popLast() {
                let out = try texture(fine.width, fine.height, .rgba32Float)
                kernels.dispatch("hilite_assemble", enc, uniforms: [params(in: (coarse.width, coarse.height), out: (fine.width, fine.height))],
                                 textures: [fine, coarse, out], grid: (fine.width, fine.height))
                coarse = out
            }
            kernels.dispatch("hilite_doub", enc, uniforms: [params(in: (w, h), out: (hw, hh))], textures: [norm, coarse, cfa], grid: (hw, hh))
        }

        let rgb = try texture(w, h, .rgba16Float, shared: true)
        try run("ingest: demosaic") { enc in
            let vh = try texture(w, h, .r32Float)
            switch schedule {
            case .passes:
                let (pq, lp, green) = (try texture(w, h, .r32Float), try texture(w, h, .r32Float), try texture(w, h, .r32Float))
                let rb = try texture(w, h, .rgba32Float)
                kernels.dispatch("rcd_conv", enc, uniforms: [base], textures: [cfa, vh, pq, lp], grid: (w, h))
                kernels.dispatch("rcd_green", enc, uniforms: [base], textures: [cfa, vh, lp, green], grid: (w, h))
                kernels.dispatch("rcd_rb_diag", enc, uniforms: [base], textures: [cfa, pq, green, rb], grid: (w, h))
                kernels.dispatch("rcd_rb_green", enc, uniforms: [base], textures: [vh, green, rb, norm, rgb], grid: (w, h))
            case .tiles:
                // A tiled kernel runs 16 × 16 invocations a tile: 32 × 32 pixels, or 32 × 16 for the discriminators,
                // which lie two to a texel.
                func tiles(_ rows: Int) -> (Int, Int) { ((w + 31) / 32 * 16, (h + rows - 1) / rows * 16) }
                let discriminators = try texture((w + 1) / 2, h, .rg32Float)
                kernels.dispatch("rcd_conv_tile", enc, uniforms: [base], textures: [cfa, vh, discriminators], grid: tiles(16))
                kernels.dispatch("rcd_fill", enc, uniforms: [base], textures: [cfa, vh, discriminators, norm, rgb], grid: tiles(32))
            }
        }
        #if os(macOS)
        // A Mac whose GPU has memory of its own: the texture's bytes are brought back before they are read.
        if rgb.storageMode == .managed, let commands = kernels.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: rgb)
            blit.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
        }
        #endif
        return Developed(texture: rgb, region: Ingest.cropRegion(m.crop, phase: phase, output: (w, h)))
    }
}
#endif
