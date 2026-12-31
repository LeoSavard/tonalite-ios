// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The LiDAR's depth on its own (docs/research/OPEN-GATE.md, "Two tracks"): the LiDAR depth camera alone, in a session
// of one camera, for a few seconds. It answers what the scanner sees at the distance the phone is used at, whatever
// the phone allows beside the open gate; and it is what a take falls back on when its depth cannot be recorded
// beside its frames (Recorder.swift, `depthBefore`).
//
// Into the folder given: the maps as a take keeps them (`depth.bin`, `depth.jsonl`, `depth.json`: NLECapture's
// Depth.swift), one picture from the same camera a second in, for placing the maps on a take's frames
// (`picture.bin`, 8-bit luma rows from the top, and `picture.json`), and `depth-pass.json`: what was chosen and
// counted.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import AVFoundation
import CoreMedia
import CoreVideo

public final class DepthPass: NSObject, AVCaptureDepthDataOutputDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let folder: URL
    private let log: DepthLog
    private let queue = DispatchQueue(label: "depth.pass", qos: .utility)
    // On `queue`.
    private var dropped = 0
    private var pictureAfter = Double.infinity
    private var picture: [String: Any]?

    private init(folder: URL) {
        self.folder = folder
        log = DepthLog(folder: folder)
    }

    private static func failure(_ s: String) -> NSError { NSError(domain: "OpenGateLab", code: 6, userInfo: [NSLocalizedDescriptionKey: s]) }

    /// `seconds` of the LiDAR's depth into `dir`; what was recorded, for a log.
    @discardableResult
    public static func run(to dir: URL, seconds: Double, filtered: Bool, say: (String) -> Void) throws -> [String: Any] {
        let asked = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in asked.signal() }
        asked.wait()
        guard let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) else {
            throw failure("no LiDAR camera on this phone")
        }
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        func largestDepth(_ f: AVCaptureDevice.Format) -> AVCaptureDevice.Format? {
            // In 16-bit floats if the format has them: any other type is converted as it is written.
            let all = f.supportedDepthDataFormats
            let float16 = all.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16 }
            return (float16.isEmpty ? all : float16).max { area($0) < area($1) }
        }
        // The format with the largest depth map; among those, the smallest picture.
        var best: (format: AVCaptureDevice.Format, depth: AVCaptureDevice.Format)?
        for f in lidar.formats {
            guard let d = largestDepth(f) else { continue }
            if let b = best, (area(d), -area(f)) <= (area(b.depth), -area(b.format)) { continue }
            best = (f, d)
        }
        guard let best else { throw failure("no format of the LiDAR camera comes with depth") }

        let pass = DepthPass(folder: dir)
        let session = AVCaptureSession()
        let depthOut = AVCaptureDepthDataOutput()
        let videoOut = AVCaptureVideoDataOutput()
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        let input = try AVCaptureDeviceInput(device: lidar)
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw failure("cannot add the LiDAR camera")
        }
        session.addInput(input)
        guard session.canAddOutput(depthOut) else {
            session.commitConfiguration()
            throw failure("cannot add the depth output")
        }
        session.addOutput(depthOut)
        // The camera's picture beside the depth, as Apple's own depth samples connect it; one frame of it is kept.
        var pictureNote = "none: the session refuses a picture output beside the depth"
        if session.canAddOutput(videoOut) {
            session.addOutput(videoOut)
            videoOut.alwaysDiscardsLateVideoFrames = true
            if videoOut.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
                videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                videoOut.setSampleBufferDelegate(pass, queue: pass.queue)
                pictureNote = "one frame's luma, a second in"
            } else {
                pictureNote = "none: no 8-bit format for it"
            }
        }
        try lidar.lockForConfiguration()
        lidar.activeFormat = best.format
        lidar.activeDepthDataFormat = best.depth
        lidar.unlockForConfiguration()
        depthOut.isFilteringEnabled = filtered
        depthOut.alwaysDiscardsLateDepthData = true
        depthOut.setDelegate(pass, callbackQueue: pass.queue)
        // What the framework raises here is an error, not the app's end (Raised.swift).
        try Raised.caught("the LiDAR camera was not set up", say) { session.commitConfiguration() }

        let v = CMVideoFormatDescriptionGetDimensions(best.format.formatDescription)
        let d = CMVideoFormatDescriptionGetDimensions(best.depth.formatDescription)
        say("LiDAR depth alone: \(d.width)×\(d.height) maps beside a \(v.width)×\(v.height) picture, \(seconds) s" + (filtered ? ", filtered" : ""))
        try Raised.caught("the LiDAR camera did not start", say) { session.startRunning() }
        let started = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        pass.queue.sync { pass.pictureAfter = started + 1 }
        Thread.sleep(forTimeInterval: seconds)
        session.stopRunning()
        depthOut.setDelegate(nil, callbackQueue: nil)
        videoOut.setSampleBufferDelegate(nil, queue: nil)
        var stats: [String: Any] = pass.queue.sync {
            var s = pass.log.close()
            s["dropped"] = pass.dropped
            if let p = pass.picture { s["picture"] = p }
            return s
        }
        stats["askedSeconds"] = seconds
        stats["filtered"] = filtered
        stats["cameraFormat"] = [v.width, v.height]
        stats["depthFormat"] = [d.width, d.height]
        if stats["picture"] == nil, !pictureNote.hasPrefix("none") { pictureNote = "none arrived" }
        stats["pictureKept"] = pictureNote
        try Json.write(stats, to: dir.appendingPathComponent("depth-pass.json"))
        say("LiDAR depth alone: \(stats["maps"] ?? 0) maps, \(((stats["bytes"] as? Int) ?? 0) / 1000) kB")
        return stats
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        log.write(depthData, t: CMTimeGetSeconds(timestamp))
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didDrop depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection,
                         reason: AVCaptureOutput.DataDroppedReason) {
        dropped += 1
    }

    /// One frame of the camera's picture, once exposure has had a second: its luma, rows from the top.
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard picture == nil, t >= pictureAfter, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let (w, h, stride) = (CVPixelBufferGetWidthOfPlane(pb, 0), CVPixelBufferGetHeightOfPlane(pb, 0), CVPixelBufferGetBytesPerRowOfPlane(pb, 0))
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0), w > 0, h > 0, stride >= w else { return }
        var rows = Data(capacity: w * h)
        for y in 0..<h { rows.append(base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), count: w) }
        let about: [String: Any] = ["width": w, "height": h, "t": t, "what": "the LiDAR camera's picture: 8-bit luma, full range, rows from the top, never turned",
                                    "file": "picture.bin"]
        do {
            try rows.write(to: folder.appendingPathComponent("picture.bin"))
            try Json.write(about, to: folder.appendingPathComponent("picture.json"))
            picture = about
        } catch {
            pictureAfter = .infinity
        }
    }
}
#endif
#endif
