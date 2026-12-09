// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Test 4: the recorder the research points to (docs/research/OPEN-GATE.md). The main camera's open-gate 'btp2'
// frames, developed on the GPU by Tonalité's RAW ingest (OpenGateKit: the WGSL, translated by naga), written as
// 10-bit HLG by the hardware encoder in real time (HEVC or ProRes, as the settings say), with the sound, to
// `opengate.mov` in the run folder. It measures what the phone keeps up with: frames developed and written, frames
// dropped and why, the GPU's time for each frame, the encoder's, heat, memory and power (DebugLog.swift); and, before
// it records, where a frame's GPU time goes, pass by pass, under these settings and, if asked, the others.

import AVFoundation
import Metal
import OpenGateKit

final class Record: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let dir: URL
    private let settings: RecordSettings
    private let events: EventLog
    private var say: (String) -> Void = { _ in }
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
    private var camera: AVCaptureDevice?
    private var telemetry: Telemetry?
    private var developer: RawDeveloper?
    private var writer: HLGMovieWriter?
    private var latest: Btp2Frame?
    /// The latest frame, held until the developer has been profiled on it.
    private var sample: (Btp2Frame, CVPixelBuffer)?
    private var profile: RawDeveloper.Profile?
    /// The same frame under the developer's other settings, for comparison.
    private var profileOthers: [String: Any] = [:]
    private var compileSeconds = 0.0
    private var recording = false
    private var finished = false
    private var start = CMTime.invalid
    private var rotation = 0

    // Counters, under `lock`.
    private var inFlight = 0
    private var received = 0
    private var developed = 0
    private var written = 0
    private var drops: [String: Int] = [:]
    private var gpuMs: [Double] = []
    private var appendMs: [Double] = []
    private var thermal: [String: Int] = [:]
    private var gains: [Float] = []
    private var surfaceBound = 0
    private var copied = 0
    private var audioAppended = 0
    private var audioRefused = 0
    private var lastReport = 0.0

    init(dir: URL, settings: RecordSettings, say: @escaping (String) -> Void) {
        (self.dir, self.settings) = (dir, settings)
        events = EventLog(url: dir.appendingPathComponent("events.jsonl"))
        super.init()
        self.say = { [events] s in
            say(s)
            events.write("say", ["text": s])
        }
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
        defer {
            telemetry?.stop()
            events.close()
        }
        metal = MTLCreateSystemDefaultDevice()
        try Json.write(DeviceInfo.json(metal: metal), to: dir.appendingPathComponent("device.json"))
        try Json.write(Json.encodable(settings), to: dir.appendingPathComponent("settings.json"))
        say("settings: \(settings.summary)")
        guard let metal else { throw err("no Metal device") }
        guard access(.video) else { throw err("camera access refused") }
        var movie = settings.movie
        if movie.audio != .none, !access(.audio) {
            say("microphone access refused: recording without sound")
            movie.audio = .none
        }
        kernels = try Kernels(device: metal)

        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw err("no main camera") }
        camera = cam
        let fps = settings.fps
        let btp2 = fourccCode("btp2")
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        let raw = cam.formats.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 }
            .filter { f in f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) && $0.minFrameRate <= Double(fps) } }
        guard let format = raw.max(by: { area($0) < area($1) }) else { throw err("no 'btp2' format at \(fps) fps") }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        say("format \(dims.width)×\(dims.height) 'btp2' at \(fps) fps")

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        let camIn = try AVCaptureDeviceInput(device: cam)
        guard session.canAddInput(camIn) else { throw err("cannot add the camera") }
        session.addInput(camIn)
        if movie.audio != .none, let mic = AVCaptureDevice.default(for: .audio), let micIn = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micIn) {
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
        telemetry = Telemetry(log: events, folder: dir, session: session) { [weak self] in self?.tickState() ?? [:] }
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
        let dev = try settings.developer(kernels: kernels, frame: first)
        // Compiled now, so that the take does not wait for them.
        let t0 = CACurrentMediaTime()
        let names = dev.kernelNames(btp2: true, output: movie.codec.chroma)
        try kernels.prepare(names)
        compileSeconds = CACurrentMediaTime() - t0
        for k in kernels.compileTimes { events.write("compile", ["kernel": k.name, "seconds": k.seconds.rounded3]) }
        say(String(format: "%d kernels compiled in %.2f s on %@: %@", names.count, compileSeconds, metal.name, names.joined(separator: ", ")))
        events.write("developer", dev.settings)
        if settings.profileBeforeTake {
            do { try profileDeveloper(dev, chroma: movie.codec.chroma) } catch { say("profile: \(error)") }
        }
        frames.sync { sample = nil }
        // The frames come as the sensor reads them (RAW is never rotated); how the phone is held goes in the track,
        // as the Camera app does it, fixed for the take.
        let upright = AVCaptureDevice.RotationCoordinator(device: cam, previewLayer: nil).videoRotationAngleForHorizonLevelCapture
        rotation = (Int(upright.rounded()) % 360 + 360) % 360
        let w = try HLGMovieWriter(url: dir.appendingPathComponent("opengate.mov"), width: dev.outputWidth, height: dev.outputHeight,
                                   fps: fps, format: movie, realTime: true, rotation: rotation)
        for note in w.notes { say("writer: \(note)") }
        events.write("writer", ["videoSettings": w.videoSettings, "audio": movie.audio.rawValue])
        frames.sync { (developer, writer, recording) = (dev, w, true) }
        say("recording \(settings.seconds) s: \(dev.outputWidth)×\(dev.outputHeight) HLG \(movie.codec.label), turned \(rotation)°")

        _ = done.wait(timeout: .now() + .seconds(settings.seconds + 15))
        session.stopRunning()
        // Let the frames on the GPU land, then close the movie.
        for _ in 0..<200 where lock.withLock({ inFlight }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        writes.sync {}
        let t1 = CACurrentMediaTime()
        do { try w.finish() } catch { say("writer: \(error)") }
        let finishSeconds = CACurrentMediaTime() - t1
        say(String(format: "movie closed in %.2f s (%@)", finishSeconds, w.status))
        let info = MovieInfo.describe(dir.appendingPathComponent("opengate.mov"))
        events.write("movie", info)
        try writeStats(capture: dims, movie: info, finishSeconds: finishSeconds)
    }

    /// The recorder's state for the once-a-second tick.
    private func tickState() -> [String: Any] {
        var f: [String: Any] = lock.withLock {
            ["received": received, "developed": developed, "written": written, "inFlight": inFlight, "drops": drops,
             "audioAppended": audioAppended, "audioRefused": audioRefused, "gpuMsLast": gpuMs.last ?? 0, "appendMsLast": appendMs.last ?? 0]
        }
        f["sessionRunning"] = session.isRunning
        f["sessionInterrupted"] = session.isInterrupted
        f["writer"] = frames.sync { writer?.status } ?? "none"
        f["gpuAllocatedMB"] = (metal?.currentAllocatedSize ?? 0) / 1_000_000
        if let cam = camera {
            let g = cam.deviceWhiteBalanceGains
            f["camera"] = ["iso": cam.iso, "exposureMs": CMTimeGetSeconds(cam.exposureDuration) * 1000, "lens": cam.lensPosition,
                           "targetOffset": cam.exposureTargetOffset, "wb": [g.redGain, g.greenGain, g.blueGain]]
        }
        return f
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audio {
            guard lock.withLock({ recording && !finished }) else { return }
            writes.async { [self] in
                guard let ok = writer?.appendAudio(sb) else { return }
                lock.withLock { if ok { audioAppended += 1 } else { audioRefused += 1 } }
            }
            return
        }
        let arrive = CACurrentMediaTime()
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
        if elapsed >= Double(settings.seconds) {
            lock.withLock { finished = true }
            done.signal()
            return
        }
        let n = lock.withLock { () -> Int in
            received += 1
            thermal[Telemetry.thermal(), default: 0] += 1
            if let info { gains.append(info.gain) }
            return received - 1
        }
        let log = settings.frameEvents
        var event: [String: Any] = [:]
        if log {
            // The capture clock is the host clock: the frame's age when it reached the app.
            event = ["n": n, "pts": elapsed.rounded3, "ageMs": ((arrive - CMTimeGetSeconds(pts)) * 1000).rounded3,
                     "inFlight": lock.withLock { inFlight }, "encoderReady": w.isReady]
        }
        func drop(_ why: String) {
            lock.withLock { drops[why, default: 0] += 1 }
            if log { event["drop"] = why; events.write("frame", event) }
        }
        if lock.withLock({ inFlight }) >= settings.maxInFlight { return drop("gpuBusy") }
        if !w.isReady { return drop("encoderBusy") }
        guard let info else { return drop("noDescription") }
        guard let out = try? w.makeBuffer(), let planes = try? HLG.planes(of: out, device: metal) else { return drop("noOutputBuffer") }
        guard let words = wordsTexture(pb, info), let cmd = kernels.queue.makeCommandBuffer() else { return drop("noInputTexture") }
        dev.frame = info
        dev.encode(cmd, .btp2(words), luma: planes.luma, chroma: planes.chroma)
        lock.withLock { inFlight += 1 }
        let commit = CACurrentMediaTime()
        cmd.addCompletedHandler { [self] c in
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
            let ok = c.status == .completed
            lock.withLock {
                inFlight -= 1
                if ok { developed += 1; gpuMs.append(ms) } else { drops["gpuError", default: 0] += 1 }
            }
            if log {
                var g: [String: Any] = ["n": n, "start": events.time(c.gpuStartTime), "end": events.time(c.gpuEndTime), "ms": ms.rounded3,
                                        "queuedMs": ((c.gpuStartTime - commit) * 1000).rounded3]
                if !ok { g["error"] = "\(c.error.map { "\($0)" } ?? "status \(c.status.rawValue)")" }
                events.write("gpu", g)
            }
            guard ok else { return }
            let landed = CACurrentMediaTime()
            writes.async { [self] in
                // `pb` is held by this closure until the GPU is done with it.
                _ = pb
                let t = CACurrentMediaTime()
                let appended = w.append(out, at: pts)
                let ms = (CACurrentMediaTime() - t) * 1000
                lock.withLock {
                    appendMs.append(ms)
                    if appended { written += 1 } else { drops["appendRefused", default: 0] += 1 }
                }
                if log {
                    var a: [String: Any] = ["n": n, "ok": appended, "ms": ms.rounded3, "waitedMs": ((t - landed) * 1000).rounded3]
                    if !appended { a["writer"] = w.status; a["error"] = "\(w.error.map { "\($0)" } ?? "none")" }
                    events.write("append", a)
                }
            }
        }
        cmd.commit()
        if log { events.write("frame", event) }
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
        let why = "capture:\(reason ?? "unknown" as CFString)"
        lock.withLock { drops[why, default: 0] += 1 }
        events.write("drop", ["reason": why, "pts": CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))])
    }

    /// Times the developer on a frame from the camera, while the camera runs, before the take.
    private func profileDeveloper(_ dev: RawDeveloper, chroma: Chroma) throws {
        guard let (info, pb) = frames.sync(execute: { () -> (Btp2Frame, CVPixelBuffer)? in sample }),
              info.developedSize == dev.frame.developedSize, let words = wordsTexture(pb, info) else {
            return say("no frame to profile on")
        }
        dev.frame = info
        let planes = try HLG.planes(of: HLG.makeBuffer(width: dev.outputWidth, height: dev.outputHeight, chroma: chroma), device: metal)
        let p = try dev.profile(.btp2(words), luma: planes.luma, chroma: planes.chroma)
        lock.withLock { (profile, surfaceBound, copied) = (p, 0, 0) }
        events.write("profile", ["settings": dev.settings, "profile": p.json])
        say(String(format: "a frame takes %.1f ms on the GPU (slowest %.1f); pass by pass:", p.frameMs, p.frameMaxMs))
        say(p.kernels.map { String(format: "%@ %.2f", $0.name, $0.ms) }.joined(separator: ", "))
        guard settings.profileOthers else { return }
        // The other settings on the same frame: what each precision and each optimisation costs or saves on this phone
        // (docs/research/OPEN-GATE.md).
        var others: [String: Any] = [:]
        let all = RawDeveloper.Optimisations.all
        var variants: [(String, RawDeveloper.HalfFloats, RawDeveloper.Schedule, RawDeveloper.Optimisations)] =
            Precision.allCases.map { ("tiles, \($0.rawValue)", $0.halfFloats, .tiles, all) }
        for (name, o) in RawDeveloper.Optimisations.names { variants.append(("tiles without \(name)", [], .tiles, all.subtracting(o))) }
        variants += [("passes, optimised", [], .passes, all), ("passes, as Tonalité", [], .passes, [])]
        for (name, half, schedule, optimisations) in variants {
            let d = try RawDeveloper(kernels: kernels, frame: info, halfFloats: half)
            d.schedule = schedule
            d.optimisations = optimisations
            let q = try d.profile(.btp2(words), luma: planes.luma, chroma: planes.chroma)
            let mb = q.kernels.reduce(0) { $0 + $1.megabytes }
            others[name] = ["frameMs": q.frameMs, "frameMaxMs": q.frameMaxMs, "megabytes": mb]
            events.write("profile", ["settings": d.settings, "profile": q.json])
            say(String(format: "%@: %.1f ms (slowest %.1f), %.0f MB", name, q.frameMs, q.frameMaxMs, mb))
        }
        lock.withLock { profileOthers = others }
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

    private func writeStats(capture: CMVideoDimensions, movie: [String: Any], finishSeconds: Double) throws {
        let s = lock.withLock { () -> [String: Any] in
            func stats(_ v: [Double]) -> [String: Double] {
                let sorted = v.sorted()
                func q(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))] }
                return ["mean": sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count), "p50": q(0.5), "p95": q(0.95), "p99": q(0.99),
                        "max": sorted.last ?? 0]
            }
            let bytes = (movie["bytes"] as? Int) ?? 0
            return [
                "settings": Json.encodable(settings), "summary": settings.summary,
                "captureSize": [capture.width, capture.height], "developer": developer?.settings ?? [:], "rotation": rotation,
                "received": received, "developed": developed, "written": written, "dropped": drops,
                "gpuMs": stats(gpuMs), "appendMs": stats(appendMs), "finishSeconds": finishSeconds,
                "audio": ["appended": audioAppended, "refused": audioRefused],
                "inputTextures": ["iosurface": surfaceBound, "copied": copied],
                "thermalStateFrames": thermal,
                "phone": telemetry?.summary ?? [:],
                "gainFactor": ["min": gains.min() ?? 0, "max": gains.max() ?? 0],
                "kernels": ["compileSeconds": compileSeconds, "each": kernels.compileTimes.map { [$0.name: $0.seconds] }],
                "writerNotes": writer?.notes ?? [],
                "profileBeforeTake": profile?.json ?? [:],
                "profileOthers": profileOthers,
                "movie": movie,
                "movieBytes": bytes, "movieMegabitsPerSecond": Double(bytes) * 8 / Double(max(settings.seconds, 1)) / 1e6,
            ]
        }
        try Json.write(s, to: dir.appendingPathComponent("stats.json"))
        say("received \(s["received"]!), developed \(s["developed"]!), written \(s["written"]!), dropped \(s["dropped"]!)")
        say("GPU ms \(s["gpuMs"]!); append ms \(s["appendMs"]!); thermal \(s["thermalStateFrames"]!); phone \(s["phone"]!)")
    }
}
