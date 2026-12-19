// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// Test 1: every format of every back camera, as AVFoundation describes it, the LiDAR camera's among them; and what
// the recorder's settings depend on: which cameras the phone lets run together, which formats may, what depth each
// format comes with, the exposure each allows, the stabilisation each offers, and whether this iOS lets an app refuse
// the system's noise reduction. Its last lines say, camera by camera, whether the open gate can be recorded with the
// LiDAR's depth beside it (Settings, Depth).

import AVFoundation
import CoreMedia
import Capture

enum Survey {
    private static let stabilisations: [(String, AVCaptureVideoStabilizationMode)] = [
        ("standard", .standard), ("cinematic", .cinematic), ("cinematicExtended", .cinematicExtended),
        ("previewOptimized", .previewOptimized), ("cinematicExtendedEnhanced", .cinematicExtendedEnhanced), ("lowLatency", .lowLatency),
    ]

    /// Whether the format has the system's low-light noise reduction for video (iOS 27's
    /// `isLowLightVideoNoiseReductionSupported`). The name is asked of the object itself, so that the app builds and
    /// runs against an iOS without it, which answers "unknown".
    private static func noiseReduction(_ f: AVCaptureDevice.Format) -> String {
        guard f.responds(to: NSSelectorFromString("isLowLightVideoNoiseReductionSupported")) else { return "unknown to this iOS (it came with iOS 27)" }
        return (f.value(forKey: "lowLightVideoNoiseReductionSupported") as? Bool) == true ? "offered" : "not offered"
    }

    static func write(to dir: URL, say: (String) -> Void) throws {
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera,
                                                   .builtInLiDARDepthCamera]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: kinds, mediaType: .video, position: .back)
        let devices = discovery.devices
        let btp2 = fourccCode("btp2")
        var out: [[String: Any]] = []
        for d in devices {
            var formats: [[String: Any]] = []
            for f in d.formats {
                let desc = f.formatDescription
                let dims = CMVideoFormatDescriptionGetDimensions(desc)
                let depth: [[String: Any]] = f.supportedDepthDataFormats.map { m in
                    let s = CMVideoFormatDescriptionGetDimensions(m.formatDescription)
                    return ["subtype": fourcc(CMFormatDescriptionGetMediaSubType(m.formatDescription)), "width": s.width, "height": s.height,
                            "fps": m.videoSupportedFrameRateRanges.map { [$0.minFrameRate, $0.maxFrameRate] }]
                }
                // Worked out first, so that the description below stays a plain list.
                let steady: [String] = stabilisations.filter { f.isVideoStabilizationModeSupported($0.1) }.map { $0.0 }
                let exposureMs: [Double] = [CMTimeGetSeconds(f.minExposureDuration) * 1000, CMTimeGetSeconds(f.maxExposureDuration) * 1000]
                let rates: [[Double]] = f.videoSupportedFrameRateRanges.map { [$0.minFrameRate, $0.maxFrameRate] }
                formats.append([
                    "subtype": fourcc(CMFormatDescriptionGetMediaSubType(desc)),
                    "width": dims.width, "height": dims.height,
                    "fps": rates,
                    "colorSpaces": f.supportedColorSpaces.map { $0.rawValue },
                    "binned": f.isVideoBinned,
                    "hdr": f.isVideoHDRSupported,
                    "fieldOfView": f.videoFieldOfView,
                    "maxPhoto": f.supportedMaxPhotoDimensions.map { [$0.width, $0.height] },
                    "multiCam": f.isMultiCamSupported,
                    "iso": [f.minISO, f.maxISO],
                    "exposureMs": exposureMs,
                    "stabilisation": steady,
                    "depth": depth,
                    "noiseReduction": noiseReduction(f),
                    "extensions": (CMFormatDescriptionGetExtensions(desc) as? [String: Any]) ?? [:],
                ])
            }
            let raw = formats.filter { $0["subtype"] as? String == "btp2" }
            say("\(d.localizedName): \(formats.count) formats, \(raw.count) with Bayer 'btp2'")
            for r in raw {
                say("  btp2 \(r["width"]!)×\(r["height"]!) fps \(r["fps"]!) colour spaces \(r["colorSpaces"]!), beside another camera: "
                    + "\(r["multiCam"] as? Bool == true ? "yes" : "no"), ISO \(r["iso"]!), noise reduction \(r["noiseReduction"]!)")
            }
            if d.deviceType == .builtInLiDARDepthCamera {
                var maps: Set<String> = []
                for f in formats {
                    for m in f["depth"] as? [[String: Any]] ?? [] { maps.insert("\(m["subtype"]!) \(m["width"]!)×\(m["height"]!)") }
                }
                say("  depth maps: \(maps.sorted().joined(separator: ", "))")
            }
            out.append(["name": d.localizedName, "type": d.deviceType.rawValue, "uniqueID": d.uniqueID, "lowLightBoost": d.isLowLightBoostSupported,
                        "formats": formats])
        }

        // Which cameras run together, and so whether the LiDAR's depth can be recorded beside the open gate.
        let sets = discovery.supportedMultiCamDeviceSets
        let lidar = devices.first { $0.deviceType == .builtInLiDARDepthCamera }
        var beside: [String: Any] = [:]
        say("several cameras at once: \(AVCaptureMultiCamSession.isMultiCamSupported ? "yes" : "no"), in \(sets.count) sets")
        for d in devices where d.deviceType != .builtInLiDARDepthCamera {
            let rawTogether = d.formats.contains { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 && $0.isMultiCamSupported }
            var together = false
            if let lidar { together = sets.contains { $0.contains(d) && $0.contains(lidar) } }
            let answer: String
            if lidar == nil {
                answer = "no LiDAR camera"
            } else if !together {
                answer = "no: the two cameras do not run together"
            } else if !rawTogether {
                answer = "no: its 'btp2' formats do not run beside another camera"
            } else {
                answer = "yes"
            }
            beside[d.localizedName] = ["runsWithLidar": together, "btp2BesideAnotherCamera": rawTogether, "answer": answer] as [String: Any]
            say("open gate from the \(d.localizedName) with LiDAR depth beside it: \(answer)")
        }
        let names: [[String]] = sets.map { set in set.map(\.localizedName).sorted() }
        let several: [String: Any] = ["supported": AVCaptureMultiCamSession.isMultiCamSupported, "sets": names, "openGateWithLidar": beside]
        try Json.write(["devices": out, "severalCameras": several], to: dir.appendingPathComponent("formats.json"))
        say("wrote formats.json")
    }
}
