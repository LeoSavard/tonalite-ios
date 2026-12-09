// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// One 'btp2' frame → HLG 4:2:0 planes, on the GPU: this project's unpacking, then Tonalité's RAW ingest as
// `tonality_engine::ingest::Ingest::demosaic` runs it for a Bayer sensor (normalisation, the highlight
// reconstruction pyramid, RCD), then this project's output. The order of passes, their sizes and their uniforms
// follow `third_party/tonality/crates/engine/src/ingest.rs`; a change there is a change here. The pixels are
// all the WGSL's.

import Foundation
import Metal

public final class RawDeveloper {
    public let kernels: Kernels
    /// The frame's description. Its size is fixed when the developer is made; the levels, matrix and gain may be
    /// replaced from frame to frame.
    public var frame: Btp2Frame {
        didSet { precondition(frame.developedSize == oldValue.developedSize, "a developer serves one frame size") }
    }
    /// The developed frame's size: the sensor's, less the crop to Tonalité's RGGB phase.
    public let width: Int
    public let height: Int
    /// What the output writes: the developed frame less `border` pixels on each side (RCD's outermost two rows and
    /// columns are off colour: it has no neighbours there), even in both directions for 4:2:0. 4216 × 3016 from the
    /// main camera's 4224 × 3024.
    public let outputWidth: Int
    public let outputHeight: Int
    public let border = 3
    /// `IngestParams::clip`, the normalised level a sample counts as clipped from. Tonalité measures it for each
    /// photo (`tonality_color::levels::ingest_clip`); for video it must not move from frame to frame. 0.98 is what
    /// that rule gives a frame whose channels all reach the declared white.
    public var clip: Float = 0.98
    /// Highlight desaturation, as Tonalité's ingest sets it.
    public let desat: Float = 0.3
    /// Stops of exposure on top of the camera's gain.
    public var exposure: Float = 0

    private let mosaic, norm, cfa, vh, pq, lp, green, rb: MTLTexture
    /// The developed frame: white-balanced camera RGB, 1 at the clip level (alpha: clip coverage).
    public let rgb: MTLTexture
    private var levels: [MTLTexture] = []
    private var assembled: [MTLTexture] = []

    public init(kernels: Kernels, frame: Btp2Frame) throws {
        self.kernels = kernels
        self.frame = frame
        (width, height) = frame.developedSize
        (outputWidth, outputHeight) = ((width - 2 * border) / 2 * 2, (height - 2 * border) / 2 * 2)
        let device = kernels.device
        func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw OpenGateError.setup("no \(w)×\(h) texture") }
            return t
        }
        let (w, h) = (width, height)
        mosaic = try texture(w, h, .r32Uint)
        norm = try texture(w, h, .r32Float)
        cfa = try texture(w, h, .r32Float)
        vh = try texture(w, h, .r32Float)
        pq = try texture(w, h, .r32Float)
        lp = try texture(w, h, .r32Float)
        green = try texture(w, h, .r32Float)
        rb = try texture(w, h, .rgba32Float)
        rgb = try texture(w, h, .rgba16Float)
        // The pyramid: half size, then halved (rounding up) while both sides exceed 1, fifteen levels at most.
        var (pw, ph) = (w / 2, h / 2)
        levels.append(try texture(pw, ph, .rgba32Float))
        while pw > 1, ph > 1, levels.count < 15 {
            (pw, ph) = ((pw - 1) / 2 + 1, (ph - 1) / 2 + 1)
            levels.append(try texture(pw, ph, .rgba32Float))
        }
        for level in levels.dropLast() { assembled.append(try texture(level.width, level.height, .rgba32Float)) }
    }

    /// `IngestParams` (224 bytes; `shaders/uniforms/ingest_params.wgsl`).
    private func ingestParams(in i: (Int, Int), out o: (Int, Int)) -> Data {
        var u = UniformBytes(size: 224)
        u.put([UInt32(i.0), UInt32(i.1), UInt32(o.0), UInt32(o.1)], at: 0)
        u.put([Float](repeating: frame.black, count: 4), at: 16)
        u.put([Float](repeating: 1, count: 4), at: 32) // the frames arrive white-balanced
        u.put([frame.white, clip, desat, 0], at: 48)
        u.put([UInt32(0)], at: 64) // Bayer, on the RGGB phase
        // 6 × 6 colour indices after the crop, row-major: R 0, G 1, B 2, G2 3.
        let pattern: [UInt32] = (0..<36).map { i in [[0, 1], [3, 2]][(i / 6) % 2][(i % 6) % 2] }
        u.put(pattern, at: 80)
        return u.data
    }

    /// `OutputParams` (80 bytes; `shaders/uniforms/output_params.wgsl`).
    private func outputParams() -> Data {
        // XYZ (D65) → linear BT.2020 (ITU-R BT.2020's primaries and white).
        let toBT2020: [Float] = [1.7166512, -0.3556708, -0.2533663,
                                 -0.6666844, 1.6164812, 0.0157685,
                                 0.0176399, -0.0427706, 0.9421031]
        // HLG's scale: diffuse white (1 after the camera's gain) at E = 0.2647, 75 % signal (ITU-R BT.2408).
        let scale = 0.2647 * frame.gain * powf(2, exposure)
        var m = [Float](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 { m[3 * r + c] += toBT2020[3 * r + k] * frame.cameraToXYZ[3 * k + c] } } }
        var u = UniformBytes(size: 80)
        u.put([UInt32(width), UInt32(height), UInt32(outputWidth), UInt32(outputHeight)], at: 0)
        u.put([UInt32(border), UInt32(border)], at: 16)
        for c in 0..<3 { u.put([m[c] * scale, m[3 + c] * scale, m[6 + c] * scale, 0], at: 32 + 16 * c) }
        return u.data
    }

    /// One dispatch of a frame's work.
    public struct Pass {
        public let kernel: String
        let uniform: Data
        let textures: [MTLTexture]
        let grid: (Int, Int)
    }

    /// A frame's passes, in order: `words` holds the frame's rows as 32-bit words (`r32Uint`, `wordsPerRow` wide);
    /// `luma` and `chroma` are the P010 planes (`r16Uint` at the output size, `rg16Uint` at half of it), or
    /// nil to stop at the developed frame (`rgb`).
    public func passes(words: MTLTexture, luma: MTLTexture?, chroma: MTLTexture?) -> [Pass] {
        var out: [Pass] = []
        func add(_ k: String, _ u: Data, _ t: [MTLTexture], _ g: (Int, Int)) { out.append(Pass(kernel: k, uniform: u, textures: t, grid: g)) }
        let (w, h) = (width, height)
        var unpack = UniformBytes(size: 16)
        unpack.put([UInt32(w), UInt32(h), UInt32(frame.origin.x), UInt32(frame.origin.y)], at: 0)
        add("btp2_mosaic", unpack.data, [words, mosaic], (w, h))

        let base = ingestParams(in: (w, h), out: (w, h))
        add("ingest_normalize", base, [mosaic, norm], (w, h))

        // Highlight reconstruction.
        let (hw, hh) = (w / 2, h / 2)
        add("hilite_half", ingestParams(in: (w, h), out: (hw, hh)), [norm, levels[0]], (hw, hh))
        for i in 1..<levels.count {
            let (p, c) = (levels[i - 1], levels[i])
            add("hilite_reduce", ingestParams(in: (p.width, p.height), out: (c.width, c.height)), [p, c], (c.width, c.height))
        }
        var coarse = levels[levels.count - 1]
        for i in stride(from: levels.count - 2, through: 0, by: -1) {
            let (fine, next) = (levels[i], assembled[i])
            add("hilite_assemble", ingestParams(in: (coarse.width, coarse.height), out: (fine.width, fine.height)),
                [fine, coarse, next], (fine.width, fine.height))
            coarse = next
        }
        add("hilite_doub", ingestParams(in: (w, h), out: (hw, hh)), [norm, coarse, cfa], (hw, hh))

        // RCD demosaic.
        add("rcd_conv", base, [cfa, vh, pq, lp], (w, h))
        add("rcd_green", base, [cfa, vh, lp, green], (w, h))
        add("rcd_rb_diag", base, [cfa, pq, green, rb], (w, h))
        add("rcd_rb_green", base, [vh, green, rb, norm, rgb], (w, h))

        if let luma, let chroma {
            add("hlg_p010", outputParams(), [rgb, luma, chroma], (outputWidth / 2, outputHeight / 2))
        }
        return out
    }

    public func encode(_ pass: Pass, _ enc: MTLComputeCommandEncoder) {
        kernels.dispatch(pass.kernel, enc, uniform: pass.uniform, textures: pass.textures, grid: pass.grid)
    }

    /// Encodes one frame's passes into `cmd` (see `passes`).
    public func encode(_ cmd: MTLCommandBuffer, words: MTLTexture, luma: MTLTexture?, chroma: MTLTexture?) {
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        for pass in passes(words: words, luma: luma, chroma: chroma) { encode(pass, enc) }
        enc.endEncoding()
    }

    /// Where a frame's GPU time goes.
    public struct Profile {
        public struct Kernel {
            public let name: String
            /// GPU milliseconds a frame, all its dispatches together.
            public let ms: Double
            public let dispatches: Int
            /// The textures its dispatches bind, each counted once: the least memory traffic it can have.
            public let megabytes: Double
        }
        /// In the order the frame runs them. Each pass ran in a command buffer of its own, so their sum is above
        /// `frameMs`.
        public let kernels: [Kernel]
        /// A whole frame in one command buffer, as the recorder runs it: the mean and the slowest of the rounds.
        public let frameMs: Double
        public let frameMaxMs: Double
        public let rounds: Int

        public var json: [String: Any] {
            [
                "rounds": rounds, "frameMs": frameMs, "frameMaxMs": frameMaxMs,
                "kernels": kernels.map { ["name": $0.name, "ms": $0.ms, "dispatches": $0.dispatches, "megabytes": $0.megabytes] as [String: Any] },
            ]
        }
    }

    /// Runs the frame in `words` `rounds` times as one command buffer, then `rounds` times pass by pass, and
    /// times them; it waits for the GPU, so it belongs on a thread that may block.
    public func profile(words: MTLTexture, luma: MTLTexture?, chroma: MTLTexture?, rounds: Int = 5) throws -> Profile {
        func run(_ body: (MTLComputeCommandEncoder) -> Void) throws -> Double {
            guard let cmd = kernels.queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else {
                throw OpenGateError.setup("no command encoder")
            }
            body(enc)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let e = cmd.error { throw OpenGateError.setup("GPU: \(e)") }
            return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
        }
        let all = passes(words: words, luma: luma, chroma: chroma)
        _ = try run { enc in all.forEach { encode($0, enc) } } // the first frame pays for setting up
        var frames: [Double] = []
        for _ in 0..<rounds { frames.append(try run { enc in all.forEach { encode($0, enc) } }) }
        var order: [String] = []
        var totals: [String: (ms: Double, n: Int, bytes: Int)] = [:]
        for round in 0..<rounds {
            for pass in all {
                let ms = try run { encode(pass, $0) }
                if totals[pass.kernel] == nil { order.append(pass.kernel) }
                let t = totals[pass.kernel, default: (0, 0, 0)]
                let bytes = round == 0 ? pass.textures.reduce(0) { $0 + Self.bytes($1) } : 0
                totals[pass.kernel] = (t.ms + ms, t.n + 1, t.bytes + bytes)
            }
        }
        let r = Double(rounds)
        return Profile(kernels: order.map { k in
                           let t = totals[k]!
                           return Profile.Kernel(name: k, ms: t.ms / r, dispatches: t.n / rounds, megabytes: Double(t.bytes) / 1e6)
                       },
                       frameMs: frames.reduce(0, +) / r, frameMaxMs: frames.max() ?? 0, rounds: rounds)
    }

    private static func bytes(_ t: MTLTexture) -> Int {
        let texel: Int
        switch t.pixelFormat {
        case .r16Uint: texel = 2
        case .r32Uint, .r32Float, .rg16Uint: texel = 4
        case .rgba16Float: texel = 8
        case .rgba32Float: texel = 16
        default: texel = 4
        }
        return t.width * t.height * texel
    }
}
