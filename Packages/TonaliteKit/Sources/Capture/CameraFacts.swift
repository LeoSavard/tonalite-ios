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

    /// `lidarPhoto`: also asks what the LiDAR camera would give a photo output (below); not while that camera is in use.
    static func json(lidarPhoto: Bool = false) -> [String: Any] {
        let found = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera,
                          .builtInLiDARDepthCamera],
            mediaType: .video, position: .unspecified).devices
        var out: [String: Any] = ["cameras": found.map(camera)]
        if lidarPhoto, let lidar = found.first(where: { $0.deviceType == .builtInLiDARDepthCamera }) { out["lidarPhoto"] = photo(lidar) }
        return out
    }

    /// What a photo output on `d` offers, asked of a session that is never started: the sensor's RAW, the flash, depth
    /// with the photo and depth beside the preview. For the flash's focus in the dark (docs/SENSORS.md, "The outline"):
    /// could the LiDAR's camera, the main lens with the scanner, stand in the main camera's place while the flash is
    /// ready, and show where things are?
    private static func photo(_ d: AVCaptureDevice) -> [String: Any] {
        let session = AVCaptureSession()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canSetSessionPreset(.photo) else { return ["why": "no photo preset"] }
        session.sessionPreset = .photo
        guard let input = try? AVCaptureDeviceInput(device: d), session.canAddInput(input) else { return ["why": "the session refuses the camera"] }
        session.addInput(input)
        let photo = AVCapturePhotoOutput()
        guard session.canAddOutput(photo) else { return ["why": "the session refuses a photo output"] }
        session.addOutput(photo)
        let size = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
        let raws = photo.availableRawPhotoPixelFormatTypes
        return [
            "format": [Int(size.width), Int(size.height)],
            "raw": raws.map { ["pixels": fourcc($0), "bayer": AVCapturePhotoOutput.isBayerRAWPixelFormat($0),
                               "proRAW": AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)] as [String: Any] },
            "proRAWSupported": photo.isAppleProRAWSupported,
            "flashModes": photo.supportedFlashModes.map(\.rawValue),
            "depthWithPhoto": photo.isDepthDataDeliverySupported,
            "depthBesidePreview": session.canAddOutput(AVCaptureDepthDataOutput()),
            "hasFlash": d.hasFlash, "hasTorch": d.hasTorch,
        ]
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
            "hasFlash": d.hasFlash, "hasTorch": d.hasTorch,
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
