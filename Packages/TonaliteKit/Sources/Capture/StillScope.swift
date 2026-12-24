// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's histogram and waveform from the camera's frames (Still's SensorScope), ten times a second while one is
// shown; off, a frame costs a look at a flag.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import CoreVideo
import Foundation
import QuartzCore
import RawIngest
import Still

public final class StillScope: @unchecked Sendable {
    private let lock = NSLock()
    // Under `lock`.
    private var told: (@Sendable (SensorScope) -> Void)?
    private var turn = 90
    // On the frames' queue.
    private var last = 0.0

    public init() {}

    /// Read for `told`, from the frames' queue; nil, not at all.
    public func watch(_ told: (@Sendable (SensorScope) -> Void)?) { lock.withLock { self.told = told } }

    /// How the frames are turned on the screen, in degrees clockwise.
    public func turned(_ degrees: Int) { lock.withLock { turn = degrees } }

    /// One frame, on the frames' queue.
    public func read(_ pb: CVPixelBuffer) {
        let (told, turn) = lock.withLock { (self.told, self.turn) }
        guard let told else { return }
        let now = CACurrentMediaTime()
        guard now - last >= 0.1 else { return }
        last = now
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let (w, h, row) = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), CVPixelBufferGetBytesPerRow(pb))
        guard let f = try? Btp2Frame(width: w, height: h, bytesPerRow: row, attachments: attachments, stills: true),
              let pattern = ShotWriter.pattern(bayer: f.pattern) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let s = SensorScope(UnsafeRawBufferPointer(start: base, count: row * h), width: w, height: h, bytesPerRow: row, pattern: pattern,
                                  black: Double(f.black), white: Double(f.white), gain: Double(f.gain), turn: turn) else { return }
        told(s)
    }
}
#endif
#endif
