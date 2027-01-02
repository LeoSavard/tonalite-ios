// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's picture in colour: the sensor's frames developed as the editor develops the photo (Render's LiveDevelop),
// with the look chosen on the camera ("a preview of […] what a developed frame would look like", the owner, 2026-12-27;
// until then, as the video camera's screen draws them), on a layer over the camera's own preview, which in 'btp2' is flat
// and grey ("I would like the photo camera to show the colours too rather than the flat image", the owner, 2026-12-24).
// The camera's own stays
// under it: it is what shows until the first of ours, and what says where a point of the frame is on the screen. Ours
// covers nothing until it has something to show: its layer is clear until it is drawn on, and faint until the screen
// has shown a frame of it that is not black (the first version, black behind and drawn by the video camera's
// ScreenDriver, covered a working camera with black on the owner's phone, 2026-12-24).

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import CoreVideo
import Foundation
import Metal
import QuartzCore
import RawIngest
import Render

public final class StillMonitor: @unchecked Sendable {
    /// Its layer on the way from the main thread to `init`, which only keeps it.
    public struct Layer: @unchecked Sendable {
        public let layer: CAMetalLayer
        /// Its pictures' size, where it was known as it was made.
        let size: CGSize?
    }

    /// The picture, as the sensor reads it: the view turns it.
    public let layer: CAMetalLayer
    private let live: LiveDevelop
    private let say: @Sendable (String) -> Void
    private let shown: @Sendable () -> Void
    /// Where a drawn frame waits for the screen: never on the camera's queue, which a full screen would hold up.
    private let screen = DispatchQueue(label: "still.screen", qos: .userInteractive)
    private let lock = NSLock()
    // Under `lock`.
    private var inFlight = 0
    private var ended = false
    private var showing = false
    private var uncovered = false
    private var darkShown = 0
    private var sized = false
    private var said: Set<String> = []
    private var size = (width: 0, height: 0)
    /// What the look has cost since it was chosen: the frames drawn with it, their time on the GPU, those let go meanwhile.
    private var spent = (frames: 0, seconds: 0.0, skipped: 0)
    private var frames = 0
    // On the frames' queue.
    private var slot = 0

    /// The layer to give `init`. Made on the main thread, whose loop hands its changes to the screen: made on a
    /// background thread, as the first two versions were, it was drawn thirty times in two seconds and shown never
    /// (measured on the owner's phone, 2026-12-24).
    ///
    /// Ready for the frames every camera of the phone gives (4224 × 3024): sized once the first had come, it let that one go.
    @MainActor public static func makeLayer() -> Layer {
        let layer = CAMetalLayer()
        // As the editor's view (PhotoRenderer.attach): what is drawn is the editor's picture.
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.framebufferOnly = false
        layer.contentsGravity = .resize
        layer.maximumDrawableCount = 3
        layer.isOpaque = false
        layer.backgroundColor = nil
        // Not hidden: a hidden layer's frames are never shown, and nothing would say that one was.
        layer.opacity = 0.01
        guard let device = MTLCreateSystemDefaultDevice() else { return Layer(layer: layer, size: nil) }
        let size = CGSize(width: 4224 / 2 / LiveDevelop.scale, height: 3024 / 2 / LiveDevelop.scale)
        (layer.device, layer.drawableSize) = (device, size)
        return Layer(layer: layer, size: size)
    }

    /// Nil where there is no GPU. Compiles the kernels: call it off the main thread. `say`: the log, each line once. `shown`: its
    /// picture is on the screen, said once, on the main thread.
    public init?(on made: Layer, say: @escaping @Sendable (String) -> Void, shown: @escaping @Sendable () -> Void = {}) {
        do {
            live = try LiveDevelop(gpu: GPU())
        } catch {
            say("photo: the colour preview: no kernels: \(error)")
            return nil
        }
        (self.say, self.shown, layer) = (say, shown, made.layer)
        sized = made.size != nil
    }

    /// The GPU, for what a look brings to it (a LUT's table).
    public var gpu: GPU { live.gpu }

    /// What the frames are developed with from the next one on; from any thread.
    public func show(look: LiveDevelop.Look) {
        live.look = look
        lock.withLock { spent = (0, 0, 0) }
    }

    /// What the look costs, in words, for the notes of the photo taken with it: known on the phone alone. Nil before its
    /// first second.
    public var cost: String? {
        let s = lock.withLock { spent }
        guard s.frames >= 30 else { return nil }
        return String(format: "the look on the screen: %.1f ms on the GPU a frame, %d of %d frames let go", s.seconds / Double(s.frames) * 1000,
                      s.skipped, s.frames + s.skipped)
    }

    /// How much brighter than SDR white the screen can show now.
    public func screen(headroom: Double) { live.headroom = headroom }

    private func once(_ line: String) {
        if lock.withLock({ said.insert(line).inserted }) { say("photo: the colour preview: " + line) }
    }

    /// One frame, on the frames' queue. Skipped while two are still on the GPU.
    /// `lift`: shown that many stops brighter than it is.
    public func draw(_ pb: CVPixelBuffer, lift: Double = 0) {
        guard lock.withLock({ () -> Bool in
            if !ended, inFlight >= 2 { spent.skipped += 1 }
            return !ended && inFlight < 2
        }) else { return }
        // Thirty frames a second of textures and command buffers: let go at each, not when the queue pleases.
        autoreleasepool { develop(pb, lift: lift) }
    }

    private func develop(_ pb: CVPixelBuffer, lift: Double) {
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let frame: Btp2Frame
        do {
            frame = try Btp2Frame(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), attachments: attachments, stills: true).readAsBGGR
        } catch {
            return once("a frame it cannot draw: \(error)")
        }
        let first = lock.withLock { () -> Bool in
            guard size == (0, 0) else { return false }
            size = (frame.width, frame.height)
            return true
        }
        // Another lens's frame in a size of its own (three cameras, one after another): not drawn.
        guard lock.withLock({ size == (frame.width, frame.height) }) else { return }
        guard let words = words(pb, frame), let cmd = live.gpu.queue.makeCommandBuffer() else { return once("a frame the GPU cannot read") }
        let slot = slot
        self.slot = (slot + 1) % LiveDevelop.slots
        let said = LiveDevelop.Frame(width: frame.width, height: frame.height, black: frame.black, white: frame.white,
                                     cameraToXYZ: frame.cameraToXYZ, gain: frame.gain)
        guard live.encode(into: cmd, words: words, frame: said, slot: slot, lift: lift) else {
            if first { lock.withLock { size = (0, 0) } }
            return once("no room for \(frame.width) × \(frame.height)")
        }
        let image = live.images[slot]
        if first, lock.withLock({ !sized || Int(layer.drawableSize.width) != image.width || Int(layer.drawableSize.height) != image.height }) {
            let (drawn, device) = (CGSize(width: image.width, height: image.height), live.gpu.device)
            DispatchQueue.main.async { [self] in
                (layer.device, layer.drawableSize) = (device, drawn)
                // The view that holds it fits it by its frames' shape (the front camera's stand).
                layer.superlayer?.setNeedsLayout()
                lock.withLock { sized = true }
            }
        }
        lock.withLock { inFlight += 1 }
        cmd.addCompletedHandler { [self] c in
            // The camera's buffer held until the frame has been read.
            _ = (pb, words)
            lock.withLock { (spent.frames, spent.seconds, frames) = (spent.frames + 1, spent.seconds + c.gpuEndTime - c.gpuStartTime, frames + 1) }
            let go = lock.withLock { () -> Bool in
                inFlight -= 1
                guard c.status == .completed, !ended, sized, !showing else { return false }
                showing = true
                return true
            }
            if c.status != .completed { once("the GPU failed: \(c.error.map { "\($0)" } ?? "no reason given")") }
            guard go else { return }
            let dark = live.dark(slot: slot)
            screen.async { [self] in
                autoreleasepool { show(image, dark: dark) }
                lock.withLock { showing = false }
            }
        }
        cmd.commit()
    }

    /// A drawn picture to the screen, on `screen`; the layer covers the camera's own once one has been seen there.
    private func show(_ image: MTLTexture, dark: Double) {
        guard !lock.withLock({ ended }) else { return }
        guard let to = layer.nextDrawable(), to.texture.width == image.width, to.texture.height == image.height,
              let cmd = live.gpu.queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return once("the screen gave no room for a frame") }
        blit.copy(from: image, to: to.texture)
        blit.endEncoding()
        #if !targetEnvironment(simulator)  // which has neither this nor a camera
        to.addPresentedHandler { [weak self] d in
            // Black but for a hundredth: nothing worth covering the camera's own with, for four frames; then it is the
            // scene that is dark (the front camera in a dark room, the owner's report of 2026-12-28: no picture until
            // the camera was left and opened again), and the picture is shown as it is. It was thirty frames, which at the
            // dark's fifteen a second was two seconds at every change of lens (the phone's own test, 2027-01-01).
            guard let self, d.presentedTime > 0 else { return }
            let darkOnes = self.lock.withLock { () -> Int in
                self.darkShown = dark < 0.99 ? 0 : self.darkShown + 1
                return self.darkShown
            }
            guard dark < 0.99 || darkOnes >= 4 else { return }
            self.uncover()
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
        DispatchQueue.main.async { [layer, shown] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 1
            CATransaction.commit()
            shown()
        }
    }

    /// The camera closed: nothing more is drawn. On the main thread. `leaving`: its layer stays where it is with the last frame on it,
    /// for the screen to show until the next camera's picture comes, and to take away.
    public func end(leaving: Bool = false) {
        lock.withLock { ended = true }
        if !leaving { layer.removeFromSuperlayer() }
    }

    /// How many frames it has drawn: it goes up while the camera gives any.
    public var drawn: Int { lock.withLock { frames } }

    /// Whether its picture is on the screen.
    public var isShown: Bool { lock.withLock { uncovered && !ended } }

    private func words(_ pb: CVPixelBuffer, _ f: Btp2Frame) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: f.wordsPerRow, height: f.height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        // Bound as it is only where its rows are a multiple of 16 bytes: Metal stops the app at any other, as it would at the
        // rows of 4536 bytes that 3024 sensels fill.
        if f.firstRow == 0, CVPixelBufferGetBytesPerRow(pb) % 16 == 0 {
            guard let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return nil }
            return live.gpu.device.makeTexture(descriptor: d, iosurface: surface, plane: 0)
        }
        // Such rows, or a frame read from its second (`Btp2Frame.firstRow`; a surface is bound whole): copied.
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb), let t = live.gpu.device.makeTexture(descriptor: d) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(pb)
        t.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0, withBytes: base + f.firstRow * row, bytesPerRow: row)
        return t
    }
}
#endif
#endif
