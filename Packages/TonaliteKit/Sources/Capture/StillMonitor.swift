// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's picture in colour: the sensor's frames as the video camera's screen draws them (SensorMonitor, in the
// look chosen there), on a layer over the camera's own preview, which in 'btp2' is flat and grey ("I would like the
// photo camera to show the colours too rather than the flat image", the owner, 2026-12-24). The camera's own stays
// under it: it is what shows until the first of ours, and what says where a point of the frame is on the screen. Ours
// covers nothing until it has something to show: its layer is clear until it is drawn on, and faint until the screen
// has shown a frame of it that is not black (the first version, black behind and drawn by the video camera's
// ScreenDriver, covered a working camera with black on the owner's phone, 2026-12-24).

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import CoreVideo
import Foundation
import Metal
import MetalKernels
import QuartzCore
import RawIngest

public final class StillMonitor: @unchecked Sendable {
    /// Its layer on the way from the main thread to `init`, which only keeps it.
    public struct Layer: @unchecked Sendable { public let layer: CAMetalLayer }

    /// The picture, as the sensor reads it: the view turns it.
    public let layer: CAMetalLayer
    private let kernels: Kernels
    private let say: @Sendable (String) -> Void
    /// Where a drawn frame waits for the screen: never on the camera's queue, which a full screen would hold up.
    private let screen = DispatchQueue(label: "still.screen", qos: .userInteractive)
    private let lock = NSLock()
    // Under `lock`.
    private var inFlight = 0
    private var ended = false
    private var showing = false
    private var uncovered = false
    private var sized = false
    private var said: Set<String> = []
    private var size = (width: 0, height: 0)
    // On the frames' queue.
    private var monitor: SensorMonitor?
    private var slot = 0
    private var failed = false

    /// The layer to give `init`. Made on the main thread, whose loop hands its changes to the screen: made on a
    /// background thread, as the first two versions were, it was drawn thirty times in two seconds and shown never
    /// (measured on the owner's phone, 2026-12-24).
    @MainActor public static func makeLayer() -> Layer {
        let layer = CAMetalLayer()
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        layer.wantsExtendedDynamicRangeContent = true
        layer.edrMetadata = CAEDRMetadata.hlg
        layer.framebufferOnly = false
        layer.contentsGravity = .resize
        layer.maximumDrawableCount = 3
        layer.isOpaque = false
        layer.backgroundColor = nil
        // Not hidden: a hidden layer's frames are never shown, and nothing would say that one was.
        layer.opacity = 0.01
        return Layer(layer: layer)
    }

    /// Nil where there is no GPU. Compiles the kernels: call it off the main thread. `say`: the log, each line once.
    public init?(on made: Layer, say: @escaping @Sendable (String) -> Void) {
        guard let device = MTLCreateSystemDefaultDevice(), let k = try? Kernels(device: device),
              (try? k.prepare(SensorMonitor.kernelNames)) != nil else { return nil }
        (kernels, self.say, layer) = (k, say, made.layer)
    }

    private func once(_ line: String) {
        if lock.withLock({ said.insert(line).inserted }) { say("photo: the colour preview: " + line) }
    }

    /// One frame, on the frames' queue. Skipped while two are still on the GPU.
    public func draw(_ pb: CVPixelBuffer) {
        guard !failed, lock.withLock({ !ended && inFlight < 2 }) else { return }
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let frame: Btp2Frame
        do {
            frame = try Btp2Frame(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), attachments: attachments, stills: true).readAsBGGR
        } catch {
            return once("a frame it cannot draw: \(error)")
        }
        if monitor == nil {
            guard let m = try? SensorMonitor(kernels: kernels, frame: frame) else {
                failed = true
                return once("no monitor for \(frame.width) × \(frame.height)")
            }
            m.waveforms = false
            // The video camera's look, as last chosen there.
            m.look = SensorMonitor.Look(rawValue: UserDefaults.standard.integer(forKey: "monitor.look")) ?? .hlg
            monitor = m
            lock.withLock { size = (frame.width, frame.height) }
            let drawn = CGSize(width: m.width, height: m.height)
            let device = kernels.device
            DispatchQueue.main.async { [self] in
                (layer.device, layer.drawableSize) = (device, drawn)
                lock.withLock { sized = true }
            }
        }
        // Another lens's frame in a size of its own (three cameras, one after another): not drawn.
        guard let monitor, lock.withLock({ size == (frame.width, frame.height) }) else { return }
        guard let words = words(pb, frame), let cmd = kernels.queue.makeCommandBuffer() else { return once("a frame the GPU cannot read") }
        let slot = slot
        self.slot = (slot + 1) % monitor.images.count
        monitor.encode(cmd, words: words, frame: frame, slot: slot)
        lock.withLock { inFlight += 1 }
        cmd.addCompletedHandler { [self] c in
            // The camera's buffer held until the monitor has read it.
            _ = (pb, words)
            let go = lock.withLock { () -> Bool in
                inFlight -= 1
                guard c.status == .completed, !ended, sized, !showing else { return false }
                showing = true
                return true
            }
            if c.status != .completed { once("the GPU failed: \(c.error.map { "\($0)" } ?? "no reason given")") }
            guard go else { return }
            let dark = monitor.figures(slot: slot).dark
            screen.async { [self] in
                autoreleasepool { show(monitor.images[slot], dark: dark) }
                lock.withLock { showing = false }
            }
        }
        cmd.commit()
    }

    /// A drawn picture to the screen, on `screen`; the layer covers the camera's own once one has been seen there.
    private func show(_ image: MTLTexture, dark: Double) {
        guard !lock.withLock({ ended }) else { return }
        guard let to = layer.nextDrawable(), to.texture.width == image.width, to.texture.height == image.height,
              let cmd = kernels.queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return once("the screen gave no room for a frame") }
        blit.copy(from: image, to: to.texture)
        blit.endEncoding()
        #if !targetEnvironment(simulator)  // which has neither this nor a camera
        to.addPresentedHandler { [weak self] d in
            // Black but for a hundredth: nothing worth covering the camera's own with.
            guard d.presentedTime > 0, dark < 0.99 else { return }
            self?.uncover()
        }
        #endif
        cmd.present(to)
        cmd.commit()
    }

    private func uncover() {
        guard lock.withLock({ () -> Bool in
            guard !uncovered, !ended else { return false }
            uncovered = true
            return true
        }) else { return }
        once("on the screen")
        DispatchQueue.main.async { [layer] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 1
            CATransaction.commit()
        }
    }

    /// The camera closed: nothing more is drawn. On the main thread.
    public func end() {
        lock.withLock { ended = true }
        layer.removeFromSuperlayer()
    }

    private func words(_ pb: CVPixelBuffer, _ f: Btp2Frame) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: f.wordsPerRow, height: f.height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        if f.firstRow == 0 {
            guard let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return nil }
            return kernels.device.makeTexture(descriptor: d, iosurface: surface, plane: 0)
        }
        // Read from its second row (`Btp2Frame.firstRow`): copied, a surface being bound whole.
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb), let t = kernels.device.makeTexture(descriptor: d) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(pb)
        t.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0, withBytes: base + f.firstRow * row, bytesPerRow: row)
        return t
    }
}
#endif
#endif
