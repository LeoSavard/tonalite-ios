// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Test 1: every format of every back camera, as AVFoundation describes it.

import AVFoundation
import CoreMedia
import NLECapture

enum Survey {
    static func write(to dir: URL, say: (String) -> Void) throws {
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: kinds, mediaType: .video, position: .back).devices
        var out: [[String: Any]] = []
        for d in devices {
            var formats: [[String: Any]] = []
            for f in d.formats {
                let desc = f.formatDescription
                let dims = CMVideoFormatDescriptionGetDimensions(desc)
                formats.append([
                    "subtype": fourcc(CMFormatDescriptionGetMediaSubType(desc)),
                    "width": dims.width, "height": dims.height,
                    "fps": f.videoSupportedFrameRateRanges.map { [$0.minFrameRate, $0.maxFrameRate] },
                    "colorSpaces": f.supportedColorSpaces.map { $0.rawValue },
                    "binned": f.isVideoBinned,
                    "hdr": f.isVideoHDRSupported,
                    "fieldOfView": f.videoFieldOfView,
                    "maxPhoto": f.supportedMaxPhotoDimensions.map { [$0.width, $0.height] },
                    "extensions": (CMFormatDescriptionGetExtensions(desc) as? [String: Any]) ?? [:],
                ])
            }
            let raw = formats.filter { $0["subtype"] as? String == "btp2" }
            say("\(d.localizedName): \(formats.count) formats, \(raw.count) with Bayer 'btp2'")
            for r in raw { say("  btp2 \(r["width"]!)×\(r["height"]!) fps \(r["fps"]!) colour spaces \(r["colorSpaces"]!)") }
            out.append(["name": d.localizedName, "type": d.deviceType.rawValue, "uniqueID": d.uniqueID, "formats": formats])
        }
        try Json.write(["devices": out], to: dir.appendingPathComponent("formats.json"))
        say("wrote formats.json")
    }
}
