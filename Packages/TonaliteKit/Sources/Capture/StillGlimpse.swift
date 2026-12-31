// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A camera's frame as a small grey picture (Still's Glimpse), on the frames' queue, for what follows the camera over a print
// (the app's PrintCamera.swift): read from the frame as it lies in memory, nothing kept of it.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import CoreVideo
import Foundation
import RawIngest
import Still

public enum StillGlimpse {
    /// `pb`, a frame `StillCamera.show` hands over; nil for one that is not the sensor's.
    public static func read(_ pb: CVPixelBuffer) -> Glimpse? {
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let (w, h, row) = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), CVPixelBufferGetBytesPerRow(pb))
        guard let f = try? Btp2Frame(width: w, height: h, bytesPerRow: row, attachments: attachments, stills: true) else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        return Glimpse(UnsafeRawBufferPointer(start: base, count: row * h), width: w, height: h, bytesPerRow: row, black: Double(f.black), white: Double(f.white))
    }
}
#endif
#endif
