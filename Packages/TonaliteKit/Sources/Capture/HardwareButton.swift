// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Camera Control, the button on the iPhone's side (the owner, 2026-12-25: "enable camera control for exposure and focus"): a
// light press shows two sliders of ours, Exposure (the camera's compensation) and Focus (the lens by hand, far to near), a
// slide on it moves the one shown, and a full press is the shutter (`shutterButtons`), as the volume buttons are. For the photo
// and the video camera alike. The sliders are plain ones and not the system's own for exposure, which holds on to one camera:
// ours come and go within a shot (the LiDAR, the lenses, the flash). Settings, Camera has it off.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import AVFoundation
import AVKit
import UIKit

public final class HardwareButton: NSObject, AVCaptureSessionControlsDelegate, @unchecked Sendable {
    /// Whether the person wants it; on unless they turned it off.
    public static let key = "camera.hardwareButton"
    public static var wanted: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Whether this phone has the button at all: Settings says nothing of it otherwise.
    public static let present = AVCaptureSession().supportsControls

    /// The sliders are read and set on this queue alone, as AVFoundation asks.
    private let queue = DispatchQueue(label: "camera.hardware-button", qos: .userInteractive)
    private let exposure: AVCaptureSlider
    private let focus: AVCaptureSlider
    private let bias: ClosedRange<Float>
    private let now: @Sendable () -> (bias: Float, lens: Float)

    /// On `session`, its inputs set and before it runs; nil where the phone has no such button, or the session takes no control.
    /// `now`: the compensation and the lens as they are, for the sliders to begin from; `onBias`, `onLens`: moved, on the button's queue.
    public init?(on session: AVCaptureSession, bias range: ClosedRange<Float>, now: @escaping @Sendable () -> (bias: Float, lens: Float),
                 onBias: @escaping @Sendable (Float) -> Void, onLens: @escaping @Sendable (Float) -> Void, say: (String) -> Void) {
        guard Self.wanted, session.supportsControls, range.lowerBound < range.upperBound else { return nil }
        // As far as a person goes: the camera's own range is eight stops either way.
        bias = max(range.lowerBound, -3)...min(range.upperBound, 3)
        guard bias.lowerBound < bias.upperBound else { return nil }
        self.now = now
        exposure = AVCaptureSlider("Exposure", symbolName: "plusminus.circle", in: bias, step: 0.1)
        focus = AVCaptureSlider("Focus", symbolName: "scope", in: 0...1)
        super.init()
        exposure.localizedValueFormat = "%@ EV"
        exposure.setActionQueue(queue) { onBias($0) }
        focus.setActionQueue(queue) { onLens($0) }
        session.beginConfiguration()
        // What the framework raises against the controls is said, and the camera goes on without them (Raised.swift).
        defer { Raised.tried("the camera did not take the Camera Control's sliders", say) { session.commitConfiguration() } }
        guard session.controls.count + 2 <= session.maxControlsCount, session.canAddControl(exposure) else {
            say("Camera Control: the session takes no control")
            return nil
        }
        session.addControl(exposure)
        if session.canAddControl(focus) { session.addControl(focus) }
        session.setControlsDelegate(self, queue: queue)
        say("Camera Control: exposure" + (session.controls.count > 1 ? " and focus" : ""))
    }

    /// Before they are seen, the sliders are where the camera is.
    private func follow() {
        let (b, l) = now()
        if b.isFinite { exposure.value = min(max(b, bias.lowerBound), bias.upperBound) }
        if l.isFinite { focus.value = min(max(l, 0), 1) }
    }

    public func sessionControlsDidBecomeActive(_ session: AVCaptureSession) { follow() }
    public func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    public func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    public func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

extension UIView {
    /// A full press of Camera Control, or a volume button, as the shutter, while this view is on the screen and the camera
    /// runs. `press`: when the button is let go. The interaction, for the view to turn off while the buttons are wanted for the
    /// volume.
    @discardableResult public func shutterButtons(_ press: @escaping () -> Void) -> AVCaptureEventInteraction? {
        guard HardwareButton.wanted else { return nil }
        let interaction = AVCaptureEventInteraction { event in if event.phase == .ended { press() } }
        addInteraction(interaction)
        return interaction
    }
}
#endif
#endif
