// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Test 4: the recorder the research points to (docs/research/OPEN-GATE.md). The main camera's open-gate 'btp2'
// frames, developed on the GPU by Tonalité's RAW ingest (OpenGateKit: the WGSL, translated by naga), written as
// 10-bit HLG HEVC by the hardware encoder in real time, with the sound, to `opengate.mov` in the run folder.
// It measures what the phone keeps up with: frames developed and written, frames dropped and why, the GPU's time
// for each frame, and heat; and, before it records, where a frame's GPU time goes, pass by pass.

import AVFoundation
import Metal
import OpenGateKit

final class Record: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let dir: URL
    private let fps: Int
    private let seconds: Int
    private let megabits: Int
    private let say: (String) -> Void
    private let session = AVCaptureSession()
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private let frames = DispatchQueue(label: "record.frames")
    private let sound = DispatchQueue(label: "record.sound")
    private let writes = DispatchQueue(label: "record.writes")
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)

    private var metal: MTLDevice!
    private var kernels: Kernels!
    private var developer: RawDeveloper?
    private var writer: HLGMovieWriter?
    private var latest: Btp2Frame?
    /// The latest frame, held until the developer has been profiled on it.
    private var sample: (Btp2Frame, CVPixelBuffer)?
    private var profile: RawDeveloper.Profile?
    /// The same frame under the developer's other settings, for comparison.
    private var profileSettings: [String: Any] = [:]
    private var recording = false
    private var finished = false
    private var start = CMTime.invalid
    private var maxInFlight = 2
    private var rotation = 0

    // Counters, under `lock`.
    private var inFlight = 0
    private var received = 0
    private var developed = 0
    private var written = 0
    private var drops: [String: Int] = [:]
    private var gpuMs: [Double] = []
    private var thermal: [String: Int] = [:]
    private var gains: [Float] = []
    private var surfaceBound = 0
    private var copied = 0
    private var lastReport = 0.0

    init(dir: URL, fps: Int, seconds: Int, megabits: Int, say: @escaping (String) -> Void) {
        (self.dir, self.fps, self.seconds, self.megabits, self.say) = (dir, fps, seconds, megabits, say)
    }

    private func err(_ s: String) -> NSError { NSError(domain: "OpenGateLab", code: 4, userInfo: [NSLocalizedDescriptionKey: s]) }

    private func access(_ media: AVMediaType) -> Bool {
        let s = DispatchSemaphore(value: 0)
        var ok = false
        AVCaptureDevice.requestAccess(for: media) { ok = $0; s.signal() }
        s.wait()
        return ok
    }

    func run() throws {
        guard access(.video) else { throw err("camera access refused") }
        let withSound = access(.audio)
        if !withSound { say("microphone access refused: recording without sound") }

        // The GPU first: compiling the kernels takes a moment.
        let t0 = CACurrentMediaTime()
        guard let m = MTLCreateSystemDefaultDevice() else { throw err("no Metal device") }
        metal = m
        kernels = try Kernels(device: m)
        say(String(format: "kernels compiled in %.2f s on %@", CACurrentMediaTime() - t0, m.name))

        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw err("no main camera") }
        let btp2 = fourccCode("btp2")
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        let raw = cam.formats.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 }
            .filter { f in f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) } }
        guard let format = raw.max(by: { area($0) < area($1) }) else { throw err("no 'btp2' format at \(fps) fps") }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        say("format \(dims.width)×\(dims.height) 'btp2' at \(fps) fps")

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        let camIn = try AVCaptureDeviceInput(device: cam)
        guard session.canAddInput(camIn) else { throw err("cannot add the camera") }
        session.addInput(camIn)
        if withSound, let mic = AVCaptureDevice.default(for: .audio), let micIn = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micIn) {
            session.addInput(micIn)
            if session.canAddOutput(audio) {
                session.addOutput(audio)
                audio.setSampleBufferDelegate(self, queue: sound)
            }
        }
        guard session.canAddOutput(video) else { throw err("cannot add the data output") }
        session.addOutput(video)
        try cam.lockForConfiguration()
        cam.activeFormat = format
        let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
        cam.activeVideoMinFrameDuration = frame
        cam.activeVideoMaxFrameDuration = frame
        cam.unlockForConfiguration()
        guard video.availableVideoPixelFormatTypes.contains(btp2) else { throw err("'btp2' not offered by the data output") }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: btp2]
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: frames)
        if let c = video.connection(with: .video), c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        session.commitConfiguration()
        session.startRunning()
        say("running; letting exposure settle")
        Thread.sleep(forTimeInterval: 1.5)

        // White balance held for the take, as a camera holds it while recording.
        let wb = DispatchSemaphore(value: 0)
        try cam.lockForConfiguration()
        let g = cam.deviceWhiteBalanceGains, top = cam.maxWhiteBalanceGain
        let gains = AVCaptureDevice.WhiteBalanceGains(redGain: min(max(g.redGain, 1), top), greenGain: min(max(g.greenGain, 1), top),
                                                      blueGain: min(max(g.blueGain, 1), top))
        cam.setWhiteBalanceModeLocked(with: gains) { _ in wb.signal() }
        cam.unlockForConfiguration()
        wb.wait()

        // The developer is made from a frame's own description, and the writer at the developed size.
        let first: Btp2Frame? = frames.sync { latest }
        guard let first else { throw err("no frame arrived") }
        let dev = try RawDeveloper(kernels: kernels, frame: first)
        do { try profileDeveloper(dev) } catch { say("profile: \(error)") }
        // The frames come as the sensor reads them (RAW is never rotated); how the phone is held goes in the track,
        // as the Camera app does it, fixed for the take.
        let upright = AVCaptureDevice.RotationCoordinator(device: cam, previewLayer: nil).videoRotationAngleForHorizonLevelCapture
        rotation = (Int(upright.rounded()) % 360 + 360) % 360
        let w = try HLGMovieWriter(url: dir.appendingPathComponent("opengate.mov"), width: dev.outputWidth, height: dev.outputHeight,
                                   fps: fps, bitsPerSecond: megabits * 1_000_000, realTime: true, audio: withSound, rotation: rotation)
        frames.sync { (developer, writer, recording, sample) = (dev, w, true, nil) }
        say("recording \(seconds) s: \(dev.outputWidth)×\(dev.outputHeight) HLG HEVC, turned \(rotation)°, at \(megabits) Mbit/s\(withSound ? ", with sound" : "")")

        _ = done.wait(timeout: .now() + .seconds(seconds + 15))
        session.stopRunning()
        // Let the frames on the GPU land, then close the movie.
        for _ in 0..<200 where lock.withLock({ inFlight }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        writes.sync {}
        do { try w.finish() } catch { say("writer: \(error)") }
        try writeStats(format: format)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audio {
            if lock.withLock({ recording && !finished }) { writes.async { self.writer?.appendAudio(sb) } }
            return
        }
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let info = try? Btp2Frame(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), attachments: attachments)
        if let info {
            latest = info
            if !recording { sample = (info, pb) }
        }
        guard recording, !finished, let dev = developer, let w = writer else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if !start.isValid { start = pts }
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, start))
        if elapsed >= Double(seconds) {
            lock.withLock { finished = true }
            done.signal()
            return
        }
        lock.withLock {
            received += 1
            thermal["\(ProcessInfo.processInfo.thermalState.rawValue)", default: 0] += 1
            if let info { gains.append(info.gain) }
        }
        func drop(_ why: String) { lock.withLock { drops[why, default: 0] += 1 } }
        if lock.withLock({ inFlight }) >= maxInFlight { return drop("gpuBusy") }
        if !w.isReady { return drop("encoderBusy") }
        guard let info else { return drop("noDescription") }
        guard let out = try? w.makeBuffer(), let planes = try? HLG.planes(of: out, device: metal) else { return drop("noOutputBuffer") }
        guard let words = wordsTexture(pb, info), let cmd = kernels.queue.makeCommandBuffer() else { return drop("noInputTexture") }
        dev.frame = info
        dev.encode(cmd, .btp2(words), luma: planes.luma, chroma: planes.chroma)
        lock.withLock { inFlight += 1 }
        cmd.addCompletedHandler { [self] c in
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
            let ok = c.status == .completed
            lock.withLock {
                inFlight -= 1
                if ok { developed += 1; gpuMs.append(ms) } else { drops["gpuError", default: 0] += 1 }
            }
            guard ok else { return }
            writes.async { [self] in
                // `pb` is held by this closure until the GPU is done with it.
                _ = pb
                if w.append(out, at: pts) { lock.withLock { written += 1 } } else { drop("appendRefused") }
            }
        }
        cmd.commit()
        if elapsed - lastReport >= 1 {
            lastReport = elapsed
            let line = lock.withLock {
                String(format: "%2.0f s: received %d, developed %d, written %d, GPU %.1f ms, dropped %@", elapsed, received, developed,
                       written, gpuMs.suffix(30).reduce(0, +) / Double(max(gpuMs.suffix(30).count, 1)), "\(drops)")
            }
            say(line)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === video, lock.withLock({ recording && !finished }) else { return }
        let reason = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        lock.withLock { drops["capture:\(reason ?? "unknown" as CFString)", default: 0] += 1 }
    }

    /// Times the developer on a frame from the camera, while the camera runs, before the take.
    private func profileDeveloper(_ dev: RawDeveloper) throws {
        guard let (info, pb) = frames.sync(execute: { () -> (Btp2Frame, CVPixelBuffer)? in defer { sample = nil }; return sample }),
              info.developedSize == dev.frame.developedSize, let words = wordsTexture(pb, info) else {
            return say("no frame to profile on")
        }
        dev.frame = info
        let planes = try HLG.planes(of: HLG.makeBuffer(width: dev.outputWidth, height: dev.outputHeight), device: metal)
        let p = try dev.profile(.btp2(words), luma: planes.luma, chroma: planes.chroma)
        lock.withLock { (profile, surfaceBound, copied) = (p, 0, 0) }
        say(String(format: "a frame takes %.1f ms on the GPU (slowest %.1f); pass by pass:", p.frameMs, p.frameMaxMs))
        say(p.kernels.map { String(format: "%@ %.2f", $0.name, $0.ms) }.joined(separator: ", "))
        // Tonalité's passes, and the intermediates in 16-bit floats (RawDeveloper.HalfFloats), on the same frame:
        // what the phone gains from the tiles, and what the precision would buy (docs/research/OPEN-GATE.md).
        var others: [String: Any] = [:]
        let settings: [(String, RawDeveloper.HalfFloats, RawDeveloper.Schedule)] =
            [("passes", [], .passes), ("half pyramid", .pyramid, .tiles), ("half pyramid,rcd", [.pyramid, .rcd], .tiles),
             ("half all", .all, .tiles)]
        for (name, half, schedule) in settings {
            let d = try RawDeveloper(kernels: kernels, frame: info, halfFloats: half)
            d.schedule = schedule
            let q = try d.profile(.btp2(words), luma: planes.luma, chroma: planes.chroma)
            let mb = q.kernels.reduce(0) { $0 + $1.megabytes }
            others[name] = ["frameMs": q.frameMs, "frameMaxMs": q.frameMaxMs, "megabytes": mb]
            say(String(format: "%@: %.1f ms (slowest %.1f), %.0f MB", name, q.frameMs, q.frameMaxMs, mb))
        }
        lock.withLock { profileSettings = others }
    }

    /// The frame's rows as 32-bit words: its IOSurface bound as a texture, or else copied into one.
    private func wordsTexture(_ pb: CVPixelBuffer, _ f: Btp2Frame) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: f.wordsPerRow, height: f.height, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        if let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(),
           let t = metal.makeTexture(descriptor: d, iosurface: surface, plane: 0) {
            lock.withLock { surfaceBound += 1 }
            return t
        }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb), let t = metal.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0, withBytes: base, bytesPerRow: CVPixelBufferGetBytesPerRow(pb))
        lock.withLock { copied += 1 }
        return t
    }

    private func writeStats(format: AVCaptureDevice.Format) throws {
        let s = lock.withLock { () -> [String: Any] in
            let sorted = gpuMs.sorted()
            func q(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))] }
            let movie = dir.appendingPathComponent("opengate.mov")
            let bytes = ((try? FileManager.default.attributesOfItem(atPath: movie.path))?[.size] as? Int) ?? 0
            return [
                "fps": fps, "seconds": seconds, "megabitsAsked": megabits,
                "developedSize": [developer?.width ?? 0, developer?.height ?? 0],
                "outputSize": [developer?.outputWidth ?? 0, developer?.outputHeight ?? 0], "rotation": rotation,
                "received": received, "developed": developed, "written": written, "dropped": drops,
                "gpuMs": ["mean": sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count), "p50": q(0.5), "p95": q(0.95), "max": sorted.last ?? 0],
                "inputTextures": ["iosurface": surfaceBound, "copied": copied],
                "thermalStateFrames": thermal,
                "gainFactor": ["min": gains.min() ?? 0, "max": gains.max() ?? 0],
                "clip": developer?.clip ?? 0,
                "profileBeforeTake": profile?.json ?? [:],
                "profileSettings": profileSettings,
                "movieBytes": bytes, "movieMegabitsPerSecond": Double(bytes) * 8 / Double(max(seconds, 1)) / 1e6,
            ]
        }
        try Json.write(s, to: dir.appendingPathComponent("stats.json"))
        say("received \(s["received"]!), developed \(s["developed"]!), written \(s["written"]!), dropped \(s["dropped"]!)")
        say("GPU ms \(s["gpuMs"]!); thermal \(s["thermalStateFrames"]!); input \(s["inputTextures"]!)")
    }
}
