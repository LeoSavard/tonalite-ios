// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Test 3: can the phone's hardware encoder take 10-bit HEVC at open-gate sizes, and how fast. Synthetic frames
// (a moving pattern, made once) are encoded as fast as the encoder takes them; the result says whether a session
// could be made with the hardware encoder required, the frames per second, and the bitrate at 60 fps.

import CoreMedia
import QuartzCore
import CoreVideo
import Foundation
import VideoToolbox

enum EncoderTest {
    static func run(to dir: URL, say: (String) -> Void) throws {
        var results: [[String: Any]] = []
        for (w, h) in [(4224, 3024), (4032, 3024), (3840, 2160)] {
            let r = encode(width: w, height: h, frames: 240)
            results.append(r)
            say("HEVC Main 10 \(w)×\(h): \(r["result"]!)")
        }
        try Json.write(["hevcMain10": results], to: dir.appendingPathComponent("encoder.json"))
        say("wrote encoder.json")
    }

    static func encode(width w: Int, height h: Int, frames: Int) -> [String: Any] {
        var out: [String: Any] = ["width": w, "height": h]
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let attrs = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var session: VTCompressionSession?
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC,
                                            encoderSpecification: spec, imageBufferAttributes: attrs, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        out["createStatus"] = st
        guard st == noErr, let s = session else {
            out["result"] = "no hardware session (status \(st))"
            return out
        }
        defer { VTCompressionSessionInvalidate(s) }
        func set(_ k: CFString, _ v: CFTypeRef) -> OSStatus { VTSessionSetProperty(s, key: k, value: v) }
        out["profileStatus"] = set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main10_AutoLevel)
        _ = set(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse)
        _ = set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        _ = set(kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber)
        _ = set(kVTCompressionPropertyKey_AverageBitRate, 150_000_000 as CFNumber)
        _ = set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 60 as CFNumber)
        out["prepareStatus"] = VTCompressionSessionPrepareToEncodeFrames(s)
        guard let pool = VTCompressionSessionGetPixelBufferPool(s) else {
            out["result"] = "no pixel buffer pool"
            return out
        }
        var bufs: [CVPixelBuffer] = []
        for k in 0..<4 {
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let b = pb else { break }
            fill(b, phase: k)
            bufs.append(b)
        }
        guard bufs.count == 4 else {
            out["result"] = "no pixel buffers"
            return out
        }
        let lock = NSLock()
        var bytes = 0, encoded = 0, failures = 0
        let t0 = CACurrentMediaTime()
        for i in 0..<frames {
            let pts = CMTime(value: CMTimeValue(i), timescale: 60)
            let e = VTCompressionSessionEncodeFrame(s, imageBuffer: bufs[i % 4], presentationTimeStamp: pts, duration: .invalid,
                                                    frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
                lock.lock()
                if status == noErr, let sb = sample { bytes += CMSampleBufferGetTotalSampleSize(sb); encoded += 1 } else { failures += 1 }
                lock.unlock()
            }
            if e != noErr { failures += 1 }
        }
        VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
        let dt = CACurrentMediaTime() - t0
        let fps = Double(encoded) / dt
        out["encodedFrames"] = encoded
        out["failures"] = failures
        out["seconds"] = dt
        out["fps"] = fps
        out["mbitPerSecondAt60"] = encoded > 0 ? Double(bytes) * 8 / Double(encoded) * 60 / 1e6 : 0
        out["result"] = String(format: "%d frames in %.2f s = %.1f fps (hardware), %d failures", encoded, dt, fps, failures)
        return out
    }

    /// A gradient that moves with `phase`, in 10-bit video range, so that frames differ.
    static func fill(_ pb: CVPixelBuffer, phase: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        for p in 0..<2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, p) else { continue }
            let h = CVPixelBufferGetHeightOfPlane(pb, p), w = CVPixelBufferGetWidthOfPlane(pb, p)
            let bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, p)
            for y in 0..<h {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
                for x in 0..<(p == 0 ? w : w * 2) {
                    let v = p == 0 ? 64 + ((x + y + phase * 37) % 876) : 512 + ((x * 3 + phase * 11) % 200) - 100
                    row[x] = UInt16(v) << 6
                }
            }
        }
    }
}
