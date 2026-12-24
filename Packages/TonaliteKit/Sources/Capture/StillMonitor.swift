// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's picture in colour: the sensor's frames as the video camera's screen draws them (SensorMonitor, in the
// look chosen there), on a layer over the camera's own preview, which in 'btp2' is flat and grey ("I would like the
// photo camera to show the colours too rather than the flat image", the owner, 2026-12-24). The camera's own stays
// under it: it is what shows until the first of ours, and what says where a point of the frame is on the screen.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import CoreVideo
import Foundation
import Metal
import MetalKernels
import QuartzCore
import RawIngest

public final class StillMonitor: @unchecked Sendable {
    /// Drawn on the main thread, as the video camera's.
    private let screen = ScreenDriver()
    private let kernels: Kernels
    private let lock = NSLock()
    // Under `lock`.
    private var inFlight = 0
    private var ended = false
    private var started = false
    // On the frames' queue.
    private var monitor: SensorMonitor?
    private var size = (width: 0, height: 0)
    private var slot = 0
    private var failed = false

    /// The picture, as the sensor reads it: the view turns it. Hidden until the first one is drawn.
    public var layer: CALayer { screen.image }

    /// Nil where there is no GPU. Compiles the kernels: call it off the main thread.
    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let k = try? Kernels(device: device),
              (try? k.prepare(SensorMonitor.kernelNames)) != nil else { return nil }
        kernels = k
        screen.image.isHidden = true
    }

    /// One frame, on the frames' queue. Skipped while two are still on the GPU.
    public func draw(_ pb: CVPixelBuffer) {
        guard !failed, lock.withLock({ !ended && inFlight < 2 }) else { return }
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        guard let frame = try? Btp2Frame(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                                         bytesPerRow: CVPixelBufferGetBytesPerRow(pb), attachments: attachments, stills: true) else { return }
        if monitor == nil {
            guard let m = try? SensorMonitor(kernels: kernels, frame: frame) else { failed = true; return }
            m.waveforms = false
            // The video camera's look, as last chosen there.
            m.look = SensorMonitor.Look(rawValue: UserDefaults.standard.integer(forKey: "monitor.look")) ?? .hlg
            (monitor, size) = (m, (frame.width, frame.height))
            DispatchQueue.main.async { [self] in
                guard !lock.withLock({ ended }) else { return }
                screen.attach(m, fps: 30)
            }
        }
        // Another lens's frame in a size of its own (three cameras, one after another): not drawn.
        guard let monitor, size == (frame.width, frame.height), let words = words(pb, frame),
              let cmd = kernels.queue.makeCommandBuffer() else { return }
        let slot = slot
        self.slot = (slot + 1) % monitor.images.count
        monitor.encode(cmd, words: words, frame: frame, slot: slot)
        lock.withLock { inFlight += 1 }
        cmd.addCompletedHandler { [self] c in
            // The camera's buffer held until the monitor has read it.
            _ = (pb, words)
            let first = lock.withLock { () -> Bool in
                inFlight -= 1
                guard c.status == .completed, !ended, !started else { return false }
                started = true
                return true
            }
            guard c.status == .completed else { return }
            screen.frameReady(slot)
            if first {
                DispatchQueue.main.async { [self] in
                    guard !lock.withLock({ ended }) else { return }
                    screen.image.isHidden = false
                }
            }
        }
        cmd.commit()
    }

    /// The camera closed: nothing more is drawn. On the main thread.
    public func end() {
        lock.withLock { ended = true }
        screen.detach()
        screen.image.removeFromSuperlayer()
    }

    private func words(_ pb: CVPixelBuffer, _ f: Btp2Frame) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: f.wordsPerRow, height: f.height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return nil }
        return kernels.device.makeTexture(descriptor: d, iosurface: surface, plane: 0)
    }
}
#endif
#endif
