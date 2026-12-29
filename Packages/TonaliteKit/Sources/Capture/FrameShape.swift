// SPDX-License-Identifier: Apache-2.0
//
// The shape of a camera's frames. A camera whose sensor is square (the front camera of the phones of 2025 on) cuts
// its frames to an aspect ratio of its own choosing (AVFoundation's "dynamic aspect ratio", iOS 26): its first is
// standing, 3024×4224, whatever format is active, and its rows are padded (4608 bytes for 3024 sensels). Every other
// camera's frames lie, as their format says, and the screen, the movie and the photo are turned from that: so this
// camera is asked for the ratio of its format (found from a tester's report, 2026-12-28: the front camera started in
// neither the photo camera nor the video one).

#if os(iOS)
import AVFoundation

extension AVCaptureDevice {
    /// Asks for frames of the active format's own shape, where the camera cuts them to a ratio. The device is locked
    /// for configuration and its format set. What was done, for the run's notes; nil where the camera has no such choice.
    func askForFramesOfItsFormat() -> String? {
        let ratios = activeFormat.supportedDynamicAspectRatios
        guard !ratios.isEmpty else { return nil }
        let d = CMVideoFormatDescriptionGetDimensions(activeFormat.formatDescription)
        let was = dynamicDimensions, before = dynamicAspectRatio
        var note = "frames cut to a ratio: \(ratios.map(\.rawValue).joined(separator: ", ")); it was \(before?.rawValue ?? "none"), \(was.width)×\(was.height)"
        guard was.width != d.width || was.height != d.height else { return note + ", the format's own" }
        let wanted = Double(d.width) / Double(d.height)
        // The ratio nearest the format's, among those of its side (lying for a lying format).
        func value(_ r: AVCaptureDevice.AspectRatio) -> Double? {
            let parts = r.rawValue.lowercased().split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
            return parts.count == 2 && parts[1] > 0 ? parts[0] / parts[1] : nil
        }
        guard let best = ratios.compactMap({ r in value(r).map { (r, abs($0 - wanted)) } }).min(by: { $0.1 < $1.1 }), best.1 < 0.2 else {
            return note + "; none is the format's \(d.width)×\(d.height)"
        }
        setDynamicAspectRatio(best.0, completionHandler: nil)
        let now = dynamicDimensions
        note += "; asked for \(best.0.rawValue), now \(now.width)×\(now.height)"
        return note
    }
}

/// Frames that are not yet of the shape asked for are let go, for a moment: the camera changes its ratio a few frames
/// after it is asked. After that, whatever comes is taken as it is.
struct ShapeWait {
    private var first: Double?
    private(set) var letGo = 0
    static let longest = 1.5

    /// Whether a frame of this size, at this time, is taken.
    mutating func takes(width: Int, height: Int, wanted: CMVideoDimensions, at t: Double) -> Bool {
        if width == Int(wanted.width) && height == Int(wanted.height) || wanted.width == 0 { return true }
        let began = first ?? t
        first = began
        if t - began < Self.longest { letGo += 1; return false }
        return true
    }
}
#endif
