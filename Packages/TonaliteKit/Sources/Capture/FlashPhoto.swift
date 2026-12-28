// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's flash (the owner, 2026-12-25: "the skin preserving multi tone flash in photo mode"). iOS fires it, mixing
// its warm and cool lights for the scene, only for a photo of its own photo output: not for the 'btp2' frames photo mode
// otherwise takes, and the torch, which an app may light, has one colour. Beside those frames that output gives no RAW
// (the owner's phone, 2026-12-25), so it takes their place for the one photo, the camera in its own photo format, and they
// come back after (`StillCamera.takeLit`). The photo is the sensor's RAW, or ProRAW where there is none, written as iOS
// writes its DNG; its Software is made Tonalité's, so that it opens at the gain it states like the camera's other photos
// (docs/DESIGN.md, "As the preview showed it").

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import AVFoundation
import Foundation
import ImageIO

public enum FlashChoice: String, CaseIterable, Sendable { case off, auto, on }

/// A photo output, and one photo with the flash from it.
final class FlashPhoto: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    struct Taken {
        var dng: Data
        var fired: Bool
        var exif: [String: Any]
        var width: Int, height: Int
        /// When its exposure began, on the host's clock.
        var time: Double
        /// iOS's own steps, in seconds after the photo was asked for: its lights' sequence begun (it meters and
        /// focuses by them), the exposure begun, the file handed over. Nil: iOS did not say.
        var began: Double?
        var exposed: Double?
        var handed: Double?
    }

    let output = AVCapturePhotoOutput()
    /// The sensor's RAW it gives; nil: none, and so no flash.
    private(set) var raw: OSType?
    private let lock = NSLock()
    private var done: DispatchSemaphore?
    private var taken: Taken?
    private var failure: Error?
    private var fired = false
    // The host's clock at each of iOS's steps, under `lock`.
    private var asked = 0.0
    private var began: Double?
    private var exposed: Double?

    private static func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }

    private static func err(_ s: String) -> NSError { NSError(domain: "Tonalite.FlashPhoto", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    /// Looks at what the output offers, once the session has it and the camera's photo format is set.
    func prepare() throws {
        let raws = output.availableRawPhotoPixelFormatTypes
        raw = raws.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        if raw == nil, output.isAppleProRAWSupported {
            output.isAppleProRAWEnabled = true
            raw = output.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        }
        let flashes = output.supportedFlashModes
        found = "flash modes \(flashes.map(\.rawValue)), RAW formats " + (raws.isEmpty ? "none" : raws.map(Self.name).joined(separator: ", "))
            + (raw.map { ", taken as " + Self.name($0) } ?? "")
        guard flashes.contains(.on) else { throw Self.err("The flash isn't available with this lens right now") }
        guard raw != nil else { throw Self.err("The flash can't be used for a RAW photo with this lens") }
    }

    /// What the output offered, for the shot's notes.
    private(set) var found = ""

    private static func name(_ f: OSType) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: f >> $0) }, as: UTF8.self)
    }

    /// Takes one with the flash. Blocks until iOS hands the file over, ten seconds at most (it may light twice, to meter).
    func take(angle: CGFloat) throws -> Taken {
        guard let raw else { throw Self.err("the flash is not ready") }
        // iOS ends the app for a photo asked for against its rules (AVCapturePhotoOutput.h): a connection that runs, a flash
        // offered now, and a sensor's RAW at the quality called speed (it is not processed at any).
        guard let c = output.connection(with: .video), c.isActive, c.isEnabled else { throw Self.err("The camera was interrupted before the flash") }
        guard output.supportedFlashModes.contains(.on) else { throw Self.err("The phone keeps its flash off for now: it may be too warm") }
        if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        let settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
        settings.photoQualityPrioritization = AVCapturePhotoOutput.isBayerRAWPixelFormat(raw) ? .speed : .balanced
        settings.flashMode = .on
        let wait = DispatchSemaphore(value: 0)
        lock.withLock {
            (done, taken, failure, fired) = (wait, nil, nil, false)
            (asked, began, exposed) = (Self.clock(), nil, nil)
        }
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
        let now = Self.clock()
        lock.withLock { (fired, began) = (resolved.isFlashEnabled, now) }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolved: AVCaptureResolvedPhotoSettings) {
        let now = Self.clock()
        lock.withLock { exposed = now }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard photo.isRawPhoto else { return }
        if let error { return lock.withLock { failure = error } }
        guard let dng = photo.fileDataRepresentation(with: OurSoftware()) ?? photo.fileDataRepresentation() else {
            return lock.withLock { failure = Self.err("iOS wrote no file for the photo") }
        }
        let size = photo.resolvedSettings.rawPhotoDimensions
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let now = Self.clock()
        lock.withLock {
            taken = Taken(dng: dng, fired: fired, exif: exif, width: Int(size.width), height: Int(size.height), time: CMTimeGetSeconds(photo.timestamp),
                          began: began.map { $0 - asked }, exposed: exposed.map { $0 - asked }, handed: now - asked)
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
