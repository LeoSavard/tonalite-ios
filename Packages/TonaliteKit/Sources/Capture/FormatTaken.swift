// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A camera given another format. An exposure held by hand goes with the camera from one format to the next, and where the new one
// does not reach its ISO or its time, the framework raises as the format, or its frame times, are set: the photo camera
// opened after the video camera, which held ISO 12096 in the dark, stopped the app (the owner's phone, 2027-01-01). So the exposure is
// the camera's own first, and what it still raises is an error to who asked. No web counterpart.

#if canImport(Metal)  // Apple's platforms only, as the cameras are; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import AVFoundation

extension AVCaptureDevice {
    /// Runs `body`, which sets this camera's format and frame times, its configuration held by the caller. The exposure is the
    /// camera's own after it: what a hand holds is set again by who opened the camera.
    func takeFormat(_ say: (String) -> Void, _ body: () -> Void) throws {
        if exposureMode == .custom || exposureMode == .locked, isExposureModeSupported(.continuousAutoExposure) { exposureMode = .continuousAutoExposure }
        try Raised.caught("the camera did not take its format", say, body)
    }
}
#endif
#endif
