// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// What this phone's cameras offer, written beside a camera run as `cameras.json`: every camera, back and front, and
// each of its formats. It is what answers, on a phone we have not held, which lenses give the sensor's own frames
// ('btp2'), at which rates, and what the front camera can do (Center Stage, iOS 26's smart framing and its aspect
// ratios). Asking opens no camera.

#if canImport(Metal)
#if os(iOS)
import AVFoundation
import Foundation

enum CameraFacts {
    static let fileName = "cameras.json"

    static func json() -> [String: Any] {
        let found = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera,
                          .builtInLiDARDepthCamera],
            mediaType: .video, position: .unspecified).devices
        return ["cameras": found.map(camera)]
    }

    private static func fourcc(_ c: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((c >> $0) & 0xff) }
        return bytes.allSatisfy { $0 >= 32 && $0 < 127 } ? String(bytes: bytes, encoding: .ascii) ?? "\(c)" : "\(c)"
    }

    private static func camera(_ d: AVCaptureDevice) -> [String: Any] {
        var out: [String: Any] = [
            "name": d.localizedName, "type": d.deviceType.rawValue,
            "position": d.position == .front ? "front" : d.position == .back ? "back" : "unspecified",
            "focalLength35mm": Double(d.nominalFocalLengthIn35mmFilm),
            "formats": d.formats.map(format),
        ]
        if let monitor = d.smartFramingMonitor {
            out["smartFramings"] = monitor.supportedFramings.map { ["aspectRatio": $0.aspectRatio.rawValue, "zoom": Double($0.zoomFactor)] }
        }
        return out
    }

    private static func format(_ f: AVCaptureDevice.Format) -> [String: Any] {
        let size = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        var out: [String: Any] = [
            "size": [Int(size.width), Int(size.height)],
            "pixels": fourcc(CMFormatDescriptionGetMediaSubType(f.formatDescription)),
            "rates": f.videoSupportedFrameRateRanges.map { [$0.minFrameRate, $0.maxFrameRate] },
            "fieldOfView": Double(f.videoFieldOfView),
            "binned": f.isVideoBinned,
            "besideAnotherCamera": f.isMultiCamSupported,
            "centerStage": f.isCenterStageSupported,
            "smartFraming": f.isSmartFramingSupported,
        ]
        let ratios = f.supportedDynamicAspectRatios.map(\.rawValue)
        if !ratios.isEmpty { out["aspectRatios"] = ratios }
        if !f.supportedDepthDataFormats.isEmpty { out["depth"] = true }
        return out
    }
}
#endif
#endif
