// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// Test 3: can the phone's hardware encoder take 10-bit HEVC at open-gate sizes, and how fast. Synthetic frames
// (a moving pattern, made once) are encoded as fast as the encoder takes them; the result says whether a session
// could be made with the hardware encoder required, the frames per second, and the bitrate at 60 fps.
//
// The first run (2026-12-09) gave about 600 million pixels a second at every size (47 fps at 4224 × 3024, 71 at
// 3840 × 2160), below what the phone's own 4K 120 fps recording needs. So each size is also tried in real-time mode,
// with speed put before quality, and as two sessions at once (a second engine would double the total).
//
// Then every codec test 4 offers (Video's `Codec`), at the developed output's size, as fast as it goes and in
// real-time mode: what each costs the encoder, and the data rate it makes from the same frames.

import CoreMedia
import CoreVideo
import Foundation
import Capture
import Video
import QuartzCore
import VideoToolbox

enum EncoderTest {
    struct Mode {
        let name: String
        var realTime = false
        var speedOverQuality = false
        var sessions = 1
    }

    static let modes = [
        Mode(name: "as first run"),
        Mode(name: "real time", realTime: true),
        Mode(name: "speed over quality", speedOverQuality: true),
        Mode(name: "two sessions at once", sessions: 2),
    ]

    static func run(to dir: URL, say: (String) -> Void) throws {
        var results: [[String: Any]] = []
        for (w, h) in [(4224, 3024), (4032, 3024), (3840, 2160)] {
            for mode in modes {
                var each = [[String: Any]](repeating: [:], count: mode.sessions)
                let lock = NSLock()
                let t0 = CACurrentMediaTime()
                DispatchQueue.concurrentPerform(iterations: mode.sessions) { k in
                    let r = encode(width: w, height: h, frames: 240, mode: mode)
                    lock.lock(); each[k] = r; lock.unlock()
                }
                let dt = CACurrentMediaTime() - t0
                let frames = each.reduce(0) { $0 + (($1["encodedFrames"] as? Int) ?? 0) }
                let fps = Double(frames) / dt
                let line = mode.sessions == 1 ? "\(each[0]["result"]!)" : String(format: "%d frames in %.2f s = %.1f fps together; %@", frames, dt, fps, each.map { "\($0["result"]!)" }.joined(separator: "; "))
                results.append(["width": w, "height": h, "mode": mode.name, "sessions": each, "totalFps": fps,
                                "megapixelsPerSecond": fps * Double(w * h) / 1e6])
                say("HEVC Main 10 \(w)×\(h), \(mode.name): \(line)")
            }
        }
        try Json.write(["hevcMain10": results], to: dir.appendingPathComponent("encoder.json"))
        var codecs: [[String: Any]] = []
        let (w, h) = (4216, 3016)
        for codec in Codec.allCases {
            for mode in modes.prefix(2) {
                let r = encode(width: w, height: h, frames: 120, mode: mode, codec: codec)
                codecs.append(["codec": codec.rawValue, "mode": mode.name, "result": r])
                say("\(codec.label) \(w)×\(h), \(mode.name): \(r["result"]!)")
                try Json.write(["hevcMain10": results, "codecs": codecs], to: dir.appendingPathComponent("encoder.json"))
            }
        }
        say("wrote encoder.json")
    }

    static func encode(width w: Int, height h: Int, frames: Int, mode: Mode, codec: Codec = .hevc) -> [String: Any] {
        var out: [String: Any] = ["width": w, "height": h, "codec": codec.rawValue]
        var spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let attrs = [
            kCVPixelBufferPixelFormatTypeKey: codec.chroma.pixelFormat,
            kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var session: VTCompressionSession?
        func create() -> OSStatus {
            VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: codec.codecType,
                                       encoderSpecification: spec, imageBufferAttributes: attrs, compressedDataAllocator: nil,
                                       outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        }
        var st = create()
        out["createStatus"] = st
        var hardware = true
        if st != noErr, !codec.isHEVC {
            // ProRes without the hardware requirement: the phone may encode it some other way; the result says so.
            spec = [:] as CFDictionary
            st = create()
            out["createStatusWithoutHardware"] = st
            hardware = false
        }
        guard st == noErr, let s = session else {
            out["result"] = "no session (status \(st))"
            return out
        }
        var usingHardware: Unmanaged<CFTypeRef>?
        VTSessionCopyProperty(s, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder, allocator: nil, valueOut: &usingHardware)
        out["usingHardware"] = (usingHardware?.takeRetainedValue() as? Bool) ?? hardware
        defer { VTCompressionSessionInvalidate(s) }
        func set(_ k: CFString, _ v: CFTypeRef) -> OSStatus { VTSessionSetProperty(s, key: k, value: v) }
        if let profile = codec.profileLevel { out["profileStatus"] = set(kVTCompressionPropertyKey_ProfileLevel, profile) }
        out["realTimeStatus"] = set(kVTCompressionPropertyKey_RealTime, mode.realTime ? kCFBooleanTrue : kCFBooleanFalse)
        if mode.speedOverQuality {
            out["speedOverQualityStatus"] = set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue)
        }
        _ = set(kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber)
        if codec.isHEVC {
            _ = set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
            _ = set(kVTCompressionPropertyKey_AverageBitRate, 150_000_000 as CFNumber)
            _ = set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 60 as CFNumber)
        }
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
        out["result"] = String(format: "%d frames in %.2f s = %.1f fps (%@), %.0f Mbit/s at 60 fps, %d failures", encoded, dt, fps,
                               (out["usingHardware"] as? Bool) == false ? "software" : "hardware",
                               (out["mbitPerSecondAt60"] as? Double) ?? 0, failures)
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
