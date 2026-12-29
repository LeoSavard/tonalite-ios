// SPDX-License-Identifier: Apache-2.0
//
// The shape of a camera's frames. The front camera of the phones of 2025 on has a square sensor, and its frames did
// not come in the shape of its format: with the 4224×3024 'btp2' format active they were 3024×4224, in rows of 4608
// bytes for 3024 sensels (a tester's report, 2026-12-28: that camera started in neither the photo camera nor the
// video one, `Btp2Frame` refusing such rows). Why is not known yet. Its processed formats are cut to an aspect ratio
// the app may choose (AVFoundation's "dynamic aspect ratio", iOS 26); by that report its 'btp2' formats offer none.
// Here: a camera that does offer the choice is asked for the ratio of its format, and what a camera's first frame is
// beside its format is said in the run's notes, with everything iOS says of how it is turned.

#if os(iOS)
import AVFoundation

extension AVCaptureDevice {
    /// Asks for frames of the active format's own shape, where the camera cuts them to a ratio. The device is locked
    /// for configuration and its format set. What was done, for the run's notes; nil where the camera has no such choice.
    func askForFramesOfItsFormat() -> (note: String, asked: Bool)? {
        let ratios = activeFormat.supportedDynamicAspectRatios
        guard !ratios.isEmpty else { return nil }
        let d = CMVideoFormatDescriptionGetDimensions(activeFormat.formatDescription)
        let was = dynamicDimensions, before = dynamicAspectRatio
        var note = "frames cut to a ratio: \(ratios.map(\.rawValue).joined(separator: ", ")); it was \(before?.rawValue ?? "none"), \(was.width)×\(was.height)"
        guard was.width != d.width || was.height != d.height else { return (note + ", the format's own", false) }
        let wanted = Double(d.width) / Double(d.height)
        // The ratio nearest the format's, among those of its side (lying for a lying format).
        func value(_ r: AVCaptureDevice.AspectRatio) -> Double? {
            let parts = r.rawValue.lowercased().split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
            return parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : nil
        }
        guard let best = ratios.compactMap({ r in value(r).map { (r, abs($0 - wanted)) } }).min(by: { $0.1 < $1.1 }), best.1 < 0.2 else {
            return (note + "; none is the format's \(d.width)×\(d.height)", false)
        }
        setDynamicAspectRatio(best.0, completionHandler: nil)
        let now = dynamicDimensions
        note += "; asked for \(best.0.rawValue), now \(now.width)×\(now.height)"
        return (note, true)
    }
}

/// What the first frame of a camera is, beside what was asked: for a report of frames in another shape, or another way
/// up, than their format's. One line.
func frameFacts(_ device: AVCaptureDevice?, _ connection: AVCaptureConnection?, _ pb: CVPixelBuffer) -> String {
    var parts = ["a frame of \(CVPixelBufferGetWidth(pb))×\(CVPixelBufferGetHeight(pb)), \(CVPixelBufferGetBytesPerRow(pb)) bytes a row"]
    if let d = device {
        let f = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
        parts.append("the format now \(f.width)×\(f.height), its ratios \(d.activeFormat.supportedDynamicAspectRatios.map(\.rawValue))")
        let turn = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
        parts.append("level when turned \(turn.videoRotationAngleForHorizonLevelCapture)° (capture), \(turn.videoRotationAngleForHorizonLevelPreview)° (preview)")
        parts.append("Center Stage \(AVCaptureDevice.isCenterStageEnabled ? "on" : "off") (mode \(AVCaptureDevice.centerStageControlMode.rawValue)), active \(d.isCenterStageActive)")
    }
    if let c = connection {
        let angles = [0, 90, 180, 270].filter { c.isVideoRotationAngleSupported(CGFloat($0)) }
        parts.append("the connection turns \(c.videoRotationAngle)° of \(angles), mirrored \(c.isVideoMirrored)"
                     + (c.automaticallyAdjustsVideoMirroring ? " by itself" : ""))
    }
    return parts.joined(separator: "; ")
}

/// Frames that are not yet of the shape asked for are let go, for a moment: the camera changes its ratio a few frames
/// after it is asked. After that, whatever comes is taken as it is.
struct ShapeWait {
    /// Whether the camera was asked for another shape: only then is there one to wait for.
    var asked = false
    private var first: Double?
    private(set) var letGo = 0
    static let longest = 1.5

    /// Whether a frame of this size, at this time, is taken.
    mutating func takes(width: Int, height: Int, wanted: CMVideoDimensions, at t: Double) -> Bool {
        if !asked || width == Int(wanted.width) && height == Int(wanted.height) { return true }
        let began = first ?? t
        first = began
        if t - began < Self.longest { letGo += 1; return false }
        return true
    }
}
#endif
