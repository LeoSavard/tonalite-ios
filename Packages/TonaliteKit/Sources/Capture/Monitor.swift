// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The camera screen's monitor while the mosaic records (`shaders/ios/monitor.wgsl`, docs/research/OPEN-GATE.md,
// "Exposing by the sensor"): the sensor's frame shown small, in a look, with zebras or false colour judged by the
// sensels themselves; its waveforms in stops under the sensor's clip, middle grey marked; and how much of the frame
// is clipped, near the clip, or in the noise. The develop can brighten or darken a take afterwards, but not bring back
// what the sensor clipped or lift what is lost in its noise: these show where the sensor's own range sits, which is
// what the shutter, the ISO and an ND filter change.
//
// One pass from the frame as the camera gives it, every sensel read once, each pixel of the picture covering
// `scale` × `scale` of its 2 × 2 blocks. The images are a ring, as LivePreview's, so that a screen can show one while
// the next is written; the figures are read from a slot once its command buffer has completed.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import Metal
import Video
import MetalKernels
import RawIngest

public final class SensorMonitor {
    /// How the picture is shown.
    public enum Look: Int, CaseIterable, Sendable {
        /// HLG, as the develop records it.
        case hlg = 0
        /// A standard-range picture (BT.709), its highlights rolled off so that the sensor's clip reaches white.
        case standard = 1
        /// The screen's approximation of a finished rendering, with fixed values: brighter, more contrast, more colour.
        /// The recording keeps the sensor's.
        case rendered = 2
    }

    /// What covers the picture.
    public enum Overlay: Int, CaseIterable, Sendable {
        case none = 0
        /// Black stripes where a sensel is clipped, thin grey ones within half a stop of the clip.
        case zebras = 1
        /// Red clipped, yellow within half a stop of the clip, pink a stop over middle grey, green middle grey, blue
        /// three to five stops under it, purple more (the noise); the picture in grey elsewhere.
        case falseColour = 2
    }

    /// Shares of the frame, 0 to 1: its sensels at the clip and within half a stop of it, and the pixels whose luma
    /// is in the noise (under 1/512 of white).
    public struct Figures: Sendable, Equatable {
        public var clipped = 0.0, near = 0.0, dark = 0.0
        public init() {}
    }

    public static let kernelNames = ["monitor", "waveform"]
    /// Stops under the clip at the waveform's bottom (`video/waveform.wgsl`'s `WAVE_STOPS`).
    public static let stops = 12
    /// The share of a sensel's range that counts as clipped (the develop's clip).
    public static let clip: Float = 0.98

    public let kernels: Kernels
    /// The frame's 2 × 2 blocks on a side of each pixel of the picture.
    public let scale: Int
    public let width: Int
    public let height: Int
    /// The pictures (`rgba16Float`, HLG BT.2020 R′G′B′) and the waveforms (`rgba16Float`, linear), one of each per slot.
    public let images: [MTLTexture]
    public let waves: [MTLTexture]
    private let bins: MTLBuffer
    /// Four counters a slot (clipped, near, dark, unused), read on the CPU.
    private let counts: MTLBuffer
    private let sensels: Int
    private var phase: UInt32 = 0

    /// Read when a frame is encoded.
    public var look = Look.hlg
    public var overlay = Overlay.none
    public var mode: LivePreview.WaveformMode = .rgb
    /// Off: the picture alone, without counting or drawing the waveforms.
    public var waveforms = true
    /// The develop's exposure on top of the camera's gain, in stops: where middle grey and the look fall.
    public var exposure: Float = 0

    /// For frames of `frame`'s size; `scale` 2 gives 1056 × 756 for the main camera's 4224 × 3024.
    public init(kernels: Kernels, frame: Btp2Frame, scale: Int = 2, slots: Int = 3) throws {
        precondition(slots <= 4, "the kernel holds counters for four slots")
        (self.kernels, self.scale) = (kernels, scale)
        let (w, h) = (frame.width / 2 / scale, frame.height / 2 / scale)
        (width, height) = (w, h)
        sensels = w * h * 4 * scale * scale
        let device = kernels.device
        func texture(_ w: Int, _ h: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderWrite, .shaderRead]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) monitor texture") }
            return t
        }
        images = try (0..<slots).map { _ in try texture(w, h) }
        waves = try (0..<slots).map { _ in try texture(LivePreview.waveColumns, LivePreview.waveLevels) }
        guard let b = device.makeBuffer(length: 4 * LivePreview.waveLevels * LivePreview.waveColumns * 4, options: .storageModePrivate),
              let c = device.makeBuffer(length: 16 * 4, options: .storageModeShared) else {
            throw SetupError("no monitor buffers")
        }
        (bins, counts) = (b, c)
    }

    /// Encodes slot `slot`'s picture, waveforms and figures of `frame`, whose rows `words` holds as 32-bit words.
    public func encode(_ cmd: MTLCommandBuffer, words: MTLTexture, frame: Btp2Frame, slot: Int) {
        let counting = waveforms
        guard let blit = cmd.makeBlitCommandEncoder() else { return }
        if counting { blit.fill(buffer: bins, range: 0..<bins.length, value: 0) }
        blit.fill(buffer: counts, range: (16 * slot)..<(16 * slot + 16), value: 0)
        blit.endEncoding()
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        // Diffuse white is 1 over the camera's gain and the exposure, on the sensels' scale.
        let gain = frame.gain * powf(2, exposure)
        var p = Uniform("MonitorParams")
        p.set("blocks", [UInt32(frame.width / 2), UInt32(frame.height / 2)])
        p.set("size", [UInt32(width), UInt32(height)])
        p.set("scale", UInt32(scale))
        p.set("look", UInt32(look.rawValue))
        p.set("overlay", UInt32(overlay.rawValue))
        p.set("waves", UInt32(counting ? 1 : 0))
        p.set("phase", phase)
        phase &+= 1
        p.set("slot", UInt32(slot))
        p.set("black", frame.black)
        p.set("white", frame.white)
        p.set("clip", Self.clip)
        p.set("exposure_scale", 0.2647 * gain)
        p.set("clip_white", gain)
        p.set("to_output", RawDeveloper.toOutput(frame: frame, exposure: exposure))
        kernels.dispatch("monitor", enc, uniforms: [p], textures: [words, images[slot]], buffers: [bins, counts],
                         grid: (width, height))
        guard counting else { return enc.endEncoding() }
        var w = Uniform("WaveformParams")
        w.set("mode", UInt32(mode.rawValue))
        let perColumn = Float(width * height) / Float(LivePreview.waveColumns)
        w.set("gain", Float(LivePreview.waveLevels) / perColumn)
        w.set("lines", UInt32(1)) // stops under the clip
        w.set("marker", Self.waveformLevel(0.18 / gain))
        kernels.dispatch("waveform", enc, uniforms: [w], textures: [waves[slot]], buffers: [bins],
                         grid: (LivePreview.waveColumns, LivePreview.waveLevels))
        enc.endEncoding()
    }

    /// Where a level on the sensels' scale (1 at the clip) lies on the waveform, 0 at the bottom to 1 at the top.
    public static func waveformLevel(_ v: Float) -> Float {
        (log2(max(v, powf(2, -Float(stops)))) + Float(stops)) / Float(stops)
    }

    /// Middle grey as the develop will show it, in stops under the sensor's clip, for frames like `frame`.
    public func greyStops(_ frame: Btp2Frame) -> Float { log2(frame.gain * powf(2, exposure) / 0.18) }

    /// Slot `slot`'s figures, once its command buffer has completed.
    public func figures(slot: Int) -> Figures {
        let c = counts.contents().bindMemory(to: UInt32.self, capacity: 16)
        let n = Double(max(sensels, 1))
        var f = Figures()
        (f.clipped, f.near, f.dark) = (Double(c[4 * slot]) / n, Double(c[4 * slot + 1]) / n, Double(c[4 * slot + 2]) / n)
        return f
    }
}
#endif
