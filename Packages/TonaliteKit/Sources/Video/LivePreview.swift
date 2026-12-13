// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// What a camera screen shows of the output: the picture small, back in HLG R′G′B′ for a Metal layer that shows HLG
// (`shaders/ios/preview.wgsl`), and its waveforms (`shaders/ios/waveform.wgsl`). Encoded after a frame's develop,
// from the output planes the movie gets, so that what is shown is what is recorded. The images are a ring, so that
// a screen can show one while the next is written.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Metal
import MetalKernels

public final class LivePreview {
    public enum WaveformMode: Int, CaseIterable, Sendable {
        case luma = 0, rgb = 1, parade = 2
    }

    /// The waveform image's size: columns across, signal levels up (video/waveform.wgsl).
    public static let waveColumns = 512, waveLevels = 256
    static let waveBins = 4 * waveLevels * waveColumns

    public let kernels: Kernels
    /// Output pixels on a side of each preview pixel's block.
    public let scale: Int
    public let width: Int
    public let height: Int
    public let outputWidth: Int
    public let outputHeight: Int
    /// The previews (`rgba16Float`, HLG BT.2020 R′G′B′) and the waveforms (`rgba16Float`, linear), one of each per slot.
    public let images: [MTLTexture]
    public let waves: [MTLTexture]
    private let bins: MTLBuffer
    /// Read when a frame is encoded.
    public var mode: WaveformMode = .rgb
    /// Off: the picture alone, without counting or drawing the waveforms (to measure what they cost).
    public var waveforms = true

    public init(kernels: Kernels, outputWidth: Int, outputHeight: Int, scale: Int = 4, slots: Int = 3) throws {
        (self.kernels, self.scale, self.outputWidth, self.outputHeight) = (kernels, scale, outputWidth, outputHeight)
        let (w, h) = (outputWidth / scale, outputHeight / scale)
        (width, height) = (w, h)
        let device = kernels.device
        func texture(_ w: Int, _ h: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderWrite, .shaderRead]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) preview texture") }
            return t
        }
        images = try (0..<slots).map { _ in try texture(w, h) }
        waves = try (0..<slots).map { _ in try texture(LivePreview.waveColumns, LivePreview.waveLevels) }
        guard let b = device.makeBuffer(length: LivePreview.waveBins * 4, options: .storageModePrivate) else {
            throw SetupError("no waveform buffer")
        }
        bins = b
    }

    public static func kernelNames(chroma: Chroma) -> [String] { ["preview_" + chroma.kernelSuffix, "waveform"] }

    /// Encodes slot `slot`'s preview and waveforms of the output in `luma` and `chroma` (the planes the developer
    /// wrote, in `layout`).
    public func encode(_ cmd: MTLCommandBuffer, luma: MTLTexture, chroma: MTLTexture, layout: Chroma, slot: Int) {
        let counting = waveforms
        if counting {
            guard let blit = cmd.makeBlitCommandEncoder() else { return }
            blit.fill(buffer: bins, range: 0..<bins.length, value: 0)
            blit.endEncoding()
        }
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        var p = Uniform("PreviewParams")
        p.set("out_size", [UInt32(outputWidth), UInt32(outputHeight)])
        p.set("preview_size", [UInt32(width), UInt32(height)])
        p.set("scale", UInt32(scale))
        p.set("waves", UInt32(counting ? 1 : 0))
        kernels.dispatch("preview_" + layout.kernelSuffix, enc, uniforms: [p], textures: [luma, chroma, images[slot]],
                         buffers: [bins], grid: (width, height))
        guard counting else { return enc.endEncoding() }
        var w = Uniform("WaveformParams")
        w.set("mode", UInt32(mode.rawValue))
        // Bright enough that a column whose pixels spread evenly over every level comes out about half bright.
        let perColumn = Float(width * height) / Float(LivePreview.waveColumns)
        w.set("gain", Float(LivePreview.waveLevels) / perColumn)
        w.set("lines", UInt32(0)) // HLG signal
        w.set("marker", Float(-1))
        kernels.dispatch("waveform", enc, uniforms: [w], textures: [waves[slot]], buffers: [bins],
                         grid: (LivePreview.waveColumns, LivePreview.waveLevels))
        enc.endEncoding()
    }
}
#endif
