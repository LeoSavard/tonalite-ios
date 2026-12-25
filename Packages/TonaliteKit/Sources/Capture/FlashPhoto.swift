// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's flash (the owner, 2026-12-25: "the skin preserving multi tone flash in photo mode"). iOS fires it, mixing
// its warm and cool lights for the scene, only for a photo of its own photo output: not for the 'btp2' frames photo mode
// otherwise takes, and the torch, which an app may light, has one colour. So a photo with the flash goes by that output,
// as the sensor's RAW (Bayer, 12 megapixels), written as iOS writes its DNG; its Software is made Tonalité's, so that it
// opens at the gain it states like the camera's other photos (docs/DESIGN.md, "As the preview showed it").

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import AVFoundation
import Foundation
import ImageIO

public enum FlashChoice: String, CaseIterable, Sendable { case off, auto, on }

/// The photo output of a camera opened for the flash, and one photo at a time from it.
final class FlashPhoto: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    struct Taken {
        var dng: Data
        var fired: Bool
        var exif: [String: Any]
        var width: Int, height: Int
        /// When its exposure began, on the host's clock.
        var time: Double
    }

    let output = AVCapturePhotoOutput()
    /// The sensor's RAW it gives; nil: none, and so no flash.
    private(set) var raw: OSType?
    private let lock = NSLock()
    private var done: DispatchSemaphore?
    private var taken: Taken?
    private var failure: Error?
    private var fired = false

    private static func err(_ s: String) -> NSError { NSError(domain: "Tonalite.FlashPhoto", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    /// Looks at what the output offers, once the camera's format is set and the session has the output. Why there is no
    /// flash, in plain words; nil when there is. `say`: what was found, for the log.
    func prepare(say: (String) -> Void) -> String? {
        let raws = output.availableRawPhotoPixelFormatTypes
        raw = raws.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        let flashes = output.supportedFlashModes
        say("flash: modes \(flashes.map(\.rawValue)), raw formats " + raws.map(Self.name).joined(separator: ", "))
        guard flashes.contains(.on) else { return "No flash with this lens" }
        guard raw != nil else { return "No flash here: iOS gives no RAW photo beside the camera's own frames" }
        if flashes.contains(.auto) {
            let watched = AVCapturePhotoSettings()
            watched.flashMode = .auto
            output.photoSettingsForSceneMonitoring = watched
        }
        return nil
    }

    private static func name(_ f: OSType) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: f >> $0) }, as: UTF8.self)
    }

    /// Whether Auto would fire now.
    var dark: Bool { output.isFlashScene }

    /// Takes one with the flash. Blocks until iOS hands the file over, ten seconds at most (it may light twice, to meter).
    func take(angle: CGFloat) throws -> Taken {
        guard let raw else { throw Self.err("the flash is not ready") }
        guard output.supportedFlashModes.contains(.on) else { throw Self.err("The phone keeps its flash off until it has cooled") }
        if let c = output.connection(with: .video), c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        let settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
        settings.flashMode = .on
        let wait = DispatchSemaphore(value: 0)
        lock.withLock { (done, taken, failure, fired) = (wait, nil, nil, false) }
        output.capturePhoto(with: settings, delegate: self)
        guard wait.wait(timeout: .now() + 10) == .success else { throw Self.err("no photo came with the flash") }
        return try lock.withLock {
            defer { (done, taken) = (nil, nil) }
            if let failure { throw failure }
            guard let taken else { throw Self.err("the photo with the flash is empty") }
            return taken
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willBeginCaptureFor resolved: AVCaptureResolvedPhotoSettings) {
        lock.withLock { fired = resolved.isFlashEnabled }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard photo.isRawPhoto else { return }
        if let error { return lock.withLock { failure = error } }
        guard let dng = photo.fileDataRepresentation(with: OurSoftware()) ?? photo.fileDataRepresentation() else {
            return lock.withLock { failure = Self.err("iOS wrote no file for the photo") }
        }
        let size = photo.resolvedSettings.rawPhotoDimensions
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        lock.withLock {
            taken = Taken(dng: dng, fired: fired, exif: exif, width: Int(size.width), height: Int(size.height), time: CMTimeGetSeconds(photo.timestamp))
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolved: AVCaptureResolvedPhotoSettings, error: Error?) {
        lock.withLock {
            if let error, failure == nil { failure = error }
            done?.signal()
        }
    }

    /// The file's Software, Tonalité's.
    private final class OurSoftware: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {
        func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
            var all = photo.metadata
            var tiff = all[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            tiff[kCGImagePropertyTIFFSoftware as String] = "Tonalite"
            all[kCGImagePropertyTIFFDictionary as String] = tiff
            return all
        }
    }
}
#endif
#endif
