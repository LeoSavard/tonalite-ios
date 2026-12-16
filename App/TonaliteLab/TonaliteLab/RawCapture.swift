// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// Test 2: the main camera in its open-gate Bayer format ('btp2', 12-bit packed), frames received in memory through
// AVCaptureVideoDataOutput. The same frames are written to a ProRes RAW movie by Apple's own encoder, and a few of
// them are dumped as their raw buffers with every attachment, so that the packing can be worked out off the phone
// by comparing the dumps with the movie's decode. Timing and dropped frames are measured.

import AVFoundation
import CoreMedia
import CoreVideo
import Capture

final class RawCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let dir: URL
    private let fps: Int
    private let seconds: Int
    private let say: (String) -> Void
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let frames = DispatchQueue(label: "raw.frames")
    private let disk = DispatchQueue(label: "raw.disk")
    private var device: AVCaptureDevice!
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var started = false
    private var startTime = CMTime.invalid
    private var received = 0
    private var appended = 0
    private var notReady = 0
    private var dropped: [String: Int] = [:]
    private var arrivals: [Double] = []
    private var timestamps: [Double] = []
    private let dumpAt: Set<Int> = [0, 1, 2, 30, 60]
    private let done = DispatchSemaphore(value: 0)
    private var finished = false

    init(dir: URL, fps: Int, seconds: Int, say: @escaping (String) -> Void) {
        (self.dir, self.fps, self.seconds, self.say) = (dir, fps, seconds, say)
    }

    func run() throws {
        let granted = DispatchSemaphore(value: 0)
        var ok = false
        AVCaptureDevice.requestAccess(for: .video) { ok = $0; granted.signal() }
        granted.wait()
        guard ok else { throw err("camera access refused") }
        guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw err("no main camera") }
        device = d
        let btp2 = fourccCode("btp2")
        let raw = d.formats.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 }
        guard !raw.isEmpty else { throw err("the main camera offers no 'btp2' Bayer format") }
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let x = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return x.width * x.height
        }
        let canDo = raw.filter { f in f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) } }
        guard let format = (canDo.isEmpty ? raw : canDo).max(by: { area($0) < area($1) }) else { throw err("no format") }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let rate = min(Double(fps), format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)
        say("format \(dims.width)×\(dims.height) 'btp2', \(rate) fps, binned \(format.isVideoBinned)")

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        let camIn = try AVCaptureDeviceInput(device: d)
        guard session.canAddInput(camIn) else { throw err("cannot add the camera") }
        session.addInput(camIn)
        guard session.canAddOutput(output) else { throw err("cannot add the data output") }
        session.addOutput(output)
        try d.lockForConfiguration()
        d.activeFormat = format
        let frame = CMTime(value: 1, timescale: CMTimeScale(rate))
        d.activeVideoMinFrameDuration = frame
        d.activeVideoMaxFrameDuration = frame
        d.unlockForConfiguration()
        let pixelFormats = output.availableVideoPixelFormatTypes.map(fourcc)
        say("data output offers: \(pixelFormats)")
        guard output.availableVideoPixelFormatTypes.contains(btp2) else { throw err("'btp2' not offered by the data output") }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: btp2]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frames)
        if let c = output.connection(with: .video), c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        session.commitConfiguration()
        session.startRunning()
        say("running; letting exposure settle")
        Thread.sleep(forTimeInterval: 1.5)

        // White balance must be locked before the ProRes RAW metadata can be asked for (AVCaptureVideoDataOutput.h).
        let wb = DispatchSemaphore(value: 0)
        try d.lockForConfiguration()
        let g = d.deviceWhiteBalanceGains
        let m = d.maxWhiteBalanceGain
        let gains = AVCaptureDevice.WhiteBalanceGains(redGain: min(max(g.redGain, 1), m), greenGain: min(max(g.greenGain, 1), m), blueGain: min(max(g.blueGain, 1), m))
        d.setWhiteBalanceModeLocked(with: gains) { _ in wb.signal() }
        d.unlockForConfiguration()
        wb.wait()
        say("white balance locked: R \(gains.redGain) G \(gains.greenGain) B \(gains.blueGain); ISO \(d.iso), exposure \(CMTimeGetSeconds(d.exposureDuration)) s")

        let codecs = output.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
        say("asset-writer codecs offered: \(codecs.map(\.rawValue))")
        var settings = output.recommendedVideoSettingsForAssetWriter(writingTo: .mov) ?? [:]
        say("recommended settings: \(settings)")
        // The recommended codec (ProRes RAW HQ on the iPhone 17 Pro) keeps the movie closest to the buffers, for the
        // comparison. The writer refuses to start without the movie-level metadata (ISO, white balance, colour
        // matrices), which only the data output can give.
        let recommended = (settings[AVVideoCodecKey] as? String).map(AVVideoCodecType.init(rawValue:))
        guard let codec = recommended.flatMap({ codecs.contains($0) ? $0 : nil }) ?? codecs.first else { throw err("no ProRes RAW codec offered") }
        settings[AVVideoCodecKey] = codec.rawValue
        let w = try AVAssetWriter(outputURL: dir.appendingPathComponent("raw.mov"), fileType: .mov)
        w.metadata = output.recommendedMovieMetadata(forVideoCodecType: codec, assetWriterOutputFileType: .mov) ?? []
        say("codec \(codec.rawValue); movie metadata: \(w.metadata.map { $0.identifier?.rawValue ?? "?" })")
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        i.expectsMediaDataInRealTime = true
        i.mediaTimeScale = output.recommendedMediaTimeScaleForAssetWriter
        guard w.canAdd(i) else { throw err("the writer refuses the input") }
        w.add(i)
        guard w.startWriting() else { throw err("writer: \(String(describing: w.error))") }
        frames.sync { (writer, input) = (w, i) }
        say("recording \(seconds) s")
        _ = done.wait(timeout: .now() + .seconds(seconds + 10))
        session.stopRunning()
        let fin = DispatchSemaphore(value: 0)
        frames.sync { input?.markAsFinished() }
        w.finishWriting { fin.signal() }
        fin.wait()
        disk.sync {}
        say("writer: \(w.status.rawValue) \(w.error.map { "\($0)" } ?? "ok")")
        try writeStats(format: format, rate: rate, gains: gains)
    }

    private func err(_ s: String) -> NSError { NSError(domain: "TonaliteLab", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let w = writer, let i = input, !finished else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if !started {
            w.startSession(atSourceTime: pts)
            (started, startTime) = (true, pts)
        }
        let n = received
        received += 1
        arrivals.append(CACurrentMediaTime())
        timestamps.append(CMTimeGetSeconds(pts))
        if dumpAt.contains(n), let pb = CMSampleBufferGetImageBuffer(sb) { dump(pb, sb, n) }
        if i.isReadyForMoreMediaData { i.append(sb) ? (appended += 1) : (notReady += 1) } else { notReady += 1 }
        if CMTimeGetSeconds(CMTimeSubtract(pts, startTime)) >= Double(seconds) {
            finished = true
            done.signal()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        let reason = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        dropped["\(reason ?? "unknown" as CFString)", default: 0] += 1
    }

    /// The buffer's bytes as they lie in memory (every plane, padding included) and its description.
    private func dump(_ pb: CVPixelBuffer, _ sb: CMSampleBuffer, _ n: Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        var info: [String: Any] = [
            "frame": n, "pts": CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)),
            "pixelFormat": fourcc(CVPixelBufferGetPixelFormatType(pb)),
            "width": CVPixelBufferGetWidth(pb), "height": CVPixelBufferGetHeight(pb),
            "bytesPerRow": CVPixelBufferGetBytesPerRow(pb), "dataSize": CVPixelBufferGetDataSize(pb),
            "planar": CVPixelBufferIsPlanar(pb), "planes": CVPixelBufferGetPlaneCount(pb),
        ]
        var l = 0, r = 0, t = 0, b = 0
        CVPixelBufferGetExtendedPixels(pb, &l, &r, &t, &b)
        info["extendedPixels"] = [l, r, t, b]
        var blobs: [(String, Data)] = []
        if CVPixelBufferIsPlanar(pb) {
            var planes: [[String: Any]] = []
            for p in 0..<CVPixelBufferGetPlaneCount(pb) {
                let h = CVPixelBufferGetHeightOfPlane(pb, p), bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, p)
                planes.append(["width": CVPixelBufferGetWidthOfPlane(pb, p), "height": h, "bytesPerRow": bpr])
                if let base = CVPixelBufferGetBaseAddressOfPlane(pb, p) { blobs.append(("plane\(p)", Data(bytes: base, count: h * bpr))) }
            }
            info["planeInfo"] = planes
        } else if let base = CVPixelBufferGetBaseAddress(pb) {
            blobs.append(("data", Data(bytes: base, count: CVPixelBufferGetDataSize(pb))))
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        info["attachments"] = [
            "propagate": (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:],
            "doNotPropagate": (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:],
        ]
        let dir = self.dir
        disk.async {
            for (name, data) in blobs { try? data.write(to: dir.appendingPathComponent(String(format: "frame%04d.%@.bin", n, name))) }
            try? Json.write(info, to: dir.appendingPathComponent(String(format: "frame%04d.json", n)))
        }
        say("dumped frame \(n): \(info["width"]!)×\(info["height"]!) \(info["pixelFormat"]!), \(info["bytesPerRow"]!) bytes a row")
    }

    private func writeStats(format: AVCaptureDevice.Format, rate: Double, gains: AVCaptureDevice.WhiteBalanceGains) throws {
        var gaps: [Double] = []
        for k in 1..<max(arrivals.count, 1) where k < arrivals.count { gaps.append((timestamps[k] - timestamps[k - 1]) * 1000) }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let stats: [String: Any] = [
            "format": ["width": dims.width, "height": dims.height, "fps": rate, "binned": format.isVideoBinned],
            "received": received, "appendedToMovie": appended, "notReadyOrRefused": notReady, "dropped": dropped,
            "frameIntervalMs": ["min": gaps.min() ?? 0, "max": gaps.max() ?? 0, "mean": gaps.isEmpty ? 0 : gaps.reduce(0, +) / Double(gaps.count)],
            "measuredFps": timestamps.count > 1 ? Double(timestamps.count - 1) / (timestamps.last! - timestamps.first!) : 0,
            "whiteBalanceGains": [gains.redGain, gains.greenGain, gains.blueGain],
            "iso": device.iso, "exposureSeconds": CMTimeGetSeconds(device.exposureDuration),
            "lensPosition": device.lensPosition,
        ]
        try Json.write(stats, to: dir.appendingPathComponent("stats.json"))
        say("received \(received), into the movie \(appended), refused \(notReady), dropped \(dropped)")
    }
}
