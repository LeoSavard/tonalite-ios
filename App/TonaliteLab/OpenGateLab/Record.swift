// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The recorder the research points to (docs/research/OPEN-GATE.md). The main camera's open-gate 'btp2' frames,
// developed on the GPU by Tonalité's RAW ingest (OpenGateKit: the WGSL, translated by naga), written as 10-bit HLG
// by the hardware encoder in real time (HEVC or ProRes, as the settings say), with the sound, to `opengate.mov`. It
// measures what the phone keeps up with: frames developed and written, frames dropped and why, the GPU's time for
// each frame, the encoder's, heat, memory and power (DebugLog.swift); and, before it records, where a frame's GPU time
// goes, pass by pass, under these settings and, if asked, the others.
//
// Test 4 records one take of a set length (`run`). The camera screen (CameraView.swift) keeps the recorder open
// (`open`): between takes it still develops every frame, for the preview and its waveforms (OpenGateKit's `LivePreview`,
// encoded after each frame's develop from the planes the movie gets), and the user starts and stops takes
// (`beginTake`, `endTake`), each in a folder of its own, while one `events.jsonl` logs the whole session.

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
    private let control = DispatchQueue(label: "record.control")
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)

    private var metal: MTLDevice!
    private var kernels: Kernels!
    private var camera: AVCaptureDevice?
    private var telemetry: Telemetry?
    private var developer: RawDeveloper?
    private var writer: HLGMovieWriter?
    private var movie = MovieFormat()
    private var captureSize = CMVideoDimensions(width: 0, height: 0)
    private var latest: Btp2Frame?
    /// The latest frame, held until the developer has been profiled on it.
    private var sample: (Btp2Frame, CVPixelBuffer)?
    private var keepSample = true
    private var profile: RawDeveloper.Profile?
    /// The same frame under the developer's other settings, for comparison.
    private var profileOthers: [String: Any] = [:]
    private var compileSeconds = 0.0
    private var recording = false
    private var finished = false
    private var start = CMTime.invalid
    private var rotation = 0

    // The camera screen's: the preview, the output buffers developed into between takes, and who is told.
    private let showsPreview: Bool
    private(set) var preview: LivePreview?
    /// Told, on a Metal thread, each preview slot whose image and waveforms are ready.
    var onPreview: ((Int) -> Void)?
    /// The screen's own measurements, for the once-a-second tick: frames shown, the display's pace.
    var screenStats: (() -> [String: Any])?
    private var standby: [CVPixelBuffer] = []
    private var standbyNext = 0
    private var previewSlot = 0

    // The take: its folder, its limit, its number in the session.
    private var takeDir: URL
    private var takeSeconds = 0
    private var takes = 0
    private var lastElapsed = 0.0

    // Counters, under `lock`. The take's are reset when one begins.
    private var phase = "setup"
    private var inFlight = 0
    private var received = 0
    private var developed = 0
    private var written = 0
    private var drops: [String: Int] = [:]
    private var gpuMs: [Double] = []
    private var previewMs: [Double] = []
    private var passMs: [String: [Double]] = [:]
    private var appendMs: [Double] = []
    private var thermal: [String: Int] = [:]
    private var gains: [Float] = []
    private var audioAppended = 0
    private var audioRefused = 0
    private var lastReport = 0.0
    // The session's, whatever the phase.
    private var surfaceBound = 0
    private var copied = 0
    private var frameCount = 0
    private var standbyDeveloped = 0
    private var standbyDrops: [String: Int] = [:]
    private var previewsInFlight = 0
    private var previewsDone = 0
    private var previewsSkipped = 0
    private var recentGpuMs: [Double] = []
    private var recentPreviewMs: [Double] = []
    private var busyMs = 0.0
    private var lastTick = CACurrentMediaTime()
    private var busyPercent = 0.0
    private var whiteBalanceLocked = false

    /// Recorders not yet freed, this one included: 1 at each take's start, or a take's memory is still held.
    private static let alive = NSLock()
    private static var count = 0

    init(dir: URL, settings: RecordSettings, showsPreview: Bool = false, say: @escaping (String) -> Void) {
        (self.dir, self.settings, self.showsPreview, takeDir) = (dir, settings, showsPreview, dir)
        events = EventLog(url: dir.appendingPathComponent("events.jsonl"))
        Record.alive.withLock { Record.count += 1 }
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

    deinit { Record.alive.withLock { Record.count -= 1 } }

    /// Test 4: one take of the set length, in the run's folder.
    func run() throws {
        defer { close() }
        try open()
        try beginTake(in: dir, seconds: settings.seconds)
        _ = done.wait(timeout: .now() + .seconds(settings.seconds + 15))
        try endTake()
    }

    /// Starts the camera and makes the developer from its first frame; with a preview, starts developing for it.
    func open() throws {
        events.write("recorders", ["alive": Record.alive.withLock { Record.count }, "footprintMB": Telemetry.footprint() / 1_000_000])
        metal = MTLCreateSystemDefaultDevice()
        try Json.write(DeviceInfo.json(metal: metal), to: dir.appendingPathComponent("device.json"))
        try Json.write(Json.encodable(settings), to: dir.appendingPathComponent("settings.json"))
        say("settings: \(settings.summary)")
        guard let metal else { throw err("no Metal device") }
        guard access(.video) else { throw err("camera access refused") }
        movie = settings.movie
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
        captureSize = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        say("format \(captureSize.width)×\(captureSize.height) 'btp2' at \(fps) fps")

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

        // The developer is made from a frame's own description, and the writer at the developed size.
        let first: Btp2Frame? = frames.sync { latest }
        guard let first else { throw err("no frame arrived") }
        let dev = try settings.developer(kernels: kernels, frame: first)
        // Compiled now, so that the take does not wait for them.
        let t0 = CACurrentMediaTime()
        var names = dev.kernelNames(btp2: true, output: movie.codec.chroma)
        if showsPreview { names += LivePreview.kernelNames(chroma: movie.codec.chroma) }
        try kernels.prepare(names)
        compileSeconds = CACurrentMediaTime() - t0
        for k in kernels.compileTimes { events.write("compile", ["kernel": k.name, "seconds": k.seconds.rounded3]) }
        say(String(format: "%d kernels compiled in %.2f s on %@: %@", names.count, compileSeconds, metal.name, names.joined(separator: ", ")))
        events.write("developer", dev.settings)
        if settings.profileBeforeTake {
            do { try profileDeveloper(dev, chroma: movie.codec.chroma) } catch { say("profile: \(error)") }
        }
        frames.sync { (sample, keepSample) = (nil, false) }
        var p: LivePreview?
        if showsPreview {
            p = try LivePreview(kernels: kernels, outputWidth: dev.outputWidth, outputHeight: dev.outputHeight)
            // Enough that a buffer is never written while the frame before it is still on the GPU or being shown.
            standby = try (0..<(settings.maxInFlight + 2)).map { _ in
                try HLG.makeBuffer(width: dev.outputWidth, height: dev.outputHeight, chroma: movie.codec.chroma)
            }
            say("preview \(p!.width)×\(p!.height) from the output, waveforms \(LivePreview.waveColumns)×\(LivePreview.waveLevels)")
        }
        frames.sync { (developer, preview) = (dev, p) }
        lock.withLock { phase = showsPreview ? "standby" : "ready" }
        events.write("phase", ["phase": showsPreview ? "standby" : "ready"])
    }

    /// Starts writing a take into `dir`, for `seconds` at most.
    func beginTake(in dir: URL, seconds: Int) throws {
        guard let dev = frames.sync(execute: { developer }), let cam = camera else { throw err("the recorder is not open") }
        lockWhiteBalance(cam)
        // The frames come as the sensor reads them (RAW is never rotated); how the phone is held goes in the track,
        // as the Camera app does it, fixed for the take.
        let upright = AVCaptureDevice.RotationCoordinator(device: cam, previewLayer: nil).videoRotationAngleForHorizonLevelCapture
        rotation = (Int(upright.rounded()) % 360 + 360) % 360
        if dir != self.dir { try Json.write(Json.encodable(settings), to: dir.appendingPathComponent("settings.json")) }
        let w = try HLGMovieWriter(url: dir.appendingPathComponent("opengate.mov"), width: dev.outputWidth, height: dev.outputHeight,
                                   fps: settings.fps, format: movie, realTime: true, rotation: rotation)
        for note in w.notes { say("writer: \(note)") }
        events.write("writer", ["videoSettings": w.videoSettings, "audio": movie.audio.rawValue])
        lock.withLock {
            (received, developed, written, drops, gpuMs, previewMs, passMs, appendMs) = (0, 0, 0, [:], [], [], [:], [])
            (thermal, gains, audioAppended, audioRefused, lastReport, lastElapsed) = ([:], [], 0, 0, 0, 0)
            takes += 1
            phase = "recording"
        }
        frames.sync {
            (takeDir, takeSeconds, writer, start) = (dir, seconds, w, .invalid)
            lock.withLock { (recording, finished) = (true, false) }
        }
        events.write("take", ["phase": "start", "take": takes, "folder": dir.lastPathComponent, "seconds": seconds])
        say("recording \(seconds < 3600 ? "\(seconds) s" : "until stopped"): \(dev.outputWidth)×\(dev.outputHeight) HLG \(movie.codec.label), turned \(rotation)°")
    }

    /// Whether the take has reached its length (the camera screen then ends it).
    var takeTimeIsUp: Bool { lock.withLock { recording && finished } }

    /// Stops the take, closes its movie and writes its `stats.json`.
    func endTake() throws {
        guard let w = frames.sync(execute: { writer }) else { return }
        lock.withLock { finished = true }
        // Let the frames on the GPU land, then close the movie.
        for _ in 0..<200 where lock.withLock({ inFlight }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        writes.sync {}
        let t1 = CACurrentMediaTime()
        do { try w.finish() } catch { say("writer: \(error)") }
        let finishSeconds = CACurrentMediaTime() - t1
        say(String(format: "movie closed in %.2f s (%@)", finishSeconds, w.status))
        let folder = frames.sync { takeDir }
        let info = MovieInfo.describe(folder.appendingPathComponent("opengate.mov"))
        events.write("movie", info)
        try writeStats(to: folder, movie: info, finishSeconds: finishSeconds)
        frames.sync {
            writer = nil
            lock.withLock { (recording, phase) = (false, showsPreview ? "standby" : "ready") }
        }
        events.write("take", ["phase": "end", "take": lock.withLock { takes }])
        // Between takes the camera screen shows the scene as the camera sees it, white balance included.
        if showsPreview, let cam = camera { unlockWhiteBalance(cam) }
    }

    /// Ends the session: the camera, the log, and everything held on the GPU.
    func close() {
        telemetry?.stop()
        events.close()
        release()
    }

    /// White balance held for the take, as a camera holds it while recording.
    private func lockWhiteBalance(_ cam: AVCaptureDevice) {
        let wb = DispatchSemaphore(value: 0)
        guard (try? cam.lockForConfiguration()) != nil else { return }
        let g = cam.deviceWhiteBalanceGains, top = cam.maxWhiteBalanceGain
        let gains = AVCaptureDevice.WhiteBalanceGains(redGain: min(max(g.redGain, 1), top), greenGain: min(max(g.greenGain, 1), top),
                                                      blueGain: min(max(g.blueGain, 1), top))
        cam.setWhiteBalanceModeLocked(with: gains) { _ in wb.signal() }
        cam.unlockForConfiguration()
        _ = wb.wait(timeout: .now() + 1)
        lock.withLock { whiteBalanceLocked = true }
    }

    private func unlockWhiteBalance(_ cam: AVCaptureDevice) {
        guard (try? cam.lockForConfiguration()) != nil else { return }
        if cam.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { cam.whiteBalanceMode = .continuousAutoWhiteBalance }
        cam.unlockForConfiguration()
        lock.withLock { whiteBalanceLocked = false }
    }

    // MARK: The camera screen's controls

    /// The exposure compensation the camera allows, in stops.
    var biasRange: ClosedRange<Float> {
        guard let cam = camera else { return -2...2 }
        return cam.minExposureTargetBias...cam.maxExposureTargetBias
    }

    /// Focus and expose at `point` (0 to 1 across and down the frame as the sensor reads it), and keep doing so there;
    /// with `hold`, then hold both where they settle.
    func focus(at point: CGPoint, hold: Bool = false) {
        control.async { [self] in
            guard let cam = camera, (try? cam.lockForConfiguration()) != nil else { return }
            if cam.isFocusPointOfInterestSupported { cam.focusPointOfInterest = point }
            if cam.isExposurePointOfInterestSupported { cam.exposurePointOfInterest = point }
            if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
            if cam.isExposureModeSupported(.continuousAutoExposure) { cam.exposureMode = .continuousAutoExposure }
            cam.unlockForConfiguration()
            events.write("control", ["focus": [point.x, point.y], "hold": hold])
            guard hold else { return }
            // Held once the camera has had a moment to focus and expose there.
            control.asyncAfter(deadline: .now() + 1) { [self] in
                guard (try? cam.lockForConfiguration()) != nil else { return }
                if cam.isFocusModeSupported(.locked) { cam.focusMode = .locked }
                if cam.isExposureModeSupported(.locked) { cam.exposureMode = .locked }
                cam.unlockForConfiguration()
                events.write("control", ["held": true, "lens": cam.lensPosition, "iso": cam.iso,
                                         "exposureMs": CMTimeGetSeconds(cam.exposureDuration) * 1000])
            }
        }
    }

    func setBias(_ stops: Float) {
        control.async { [self] in
            guard let cam = camera, (try? cam.lockForConfiguration()) != nil else { return }
            cam.setExposureTargetBias(min(max(stops, cam.minExposureTargetBias), cam.maxExposureTargetBias))
            cam.unlockForConfiguration()
            events.write("control", ["bias": stops])
        }
    }

    func setWaveform(_ mode: LivePreview.WaveformMode) {
        frames.async { [self] in preview?.mode = mode }
        events.write("control", ["waveform": mode.rawValue])
    }

    /// What the camera screen shows of the recorder's state.
    struct Status {
        var phase = "setup"
        var take = 0
        var elapsed = 0.0
        var received = 0, developed = 0, written = 0, dropped = 0
        var gpuMs = 0.0, previewMs = 0.0, busyPercent = 0.0
        var iso: Float = 0, exposureMs = 0.0, bias: Float = 0
        var whiteBalanceLocked = false
        var held = false
    }

    func status() -> Status {
        var s = lock.withLock { () -> Status in
            func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
            var s = Status()
            (s.phase, s.take, s.elapsed) = (phase, takes, lastElapsed)
            (s.received, s.developed, s.written) = (received, developed, written)
            s.dropped = drops.values.reduce(0, +)
            (s.gpuMs, s.previewMs, s.busyPercent) = (mean(recentGpuMs), mean(recentPreviewMs), busyPercent)
            s.whiteBalanceLocked = whiteBalanceLocked
            return s
        }
        if let cam = camera {
            (s.iso, s.exposureMs, s.bias) = (cam.iso, CMTimeGetSeconds(cam.exposureDuration) * 1000, cam.exposureTargetBias)
            s.held = cam.focusMode == .locked
        }
        return s
    }

    // MARK: Teardown and the tick

    /// Lets go of the camera and of everything a take holds on the GPU, whoever still holds the recorder: the sweeps
    /// of 2026-12-09 lost about 280 MB a take (the kernels and the developer's textures) until the phone ran out.
    private func release() {
        session.stopRunning()
        video.setSampleBufferDelegate(nil, queue: nil)
        audio.setSampleBufferDelegate(nil, queue: nil)
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        session.commitConfiguration()
        frames.sync { (developer, writer, sample, latest, preview, standby) = (nil, nil, nil, nil, nil, []) }
        writes.sync {}
        for _ in 0..<100 where lock.withLock({ previewsInFlight }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        onPreview = nil
        screenStats = nil
        kernels = nil
        telemetry = nil
        camera = nil
    }

    /// The recorder's state for the once-a-second tick.
    private func tickState() -> [String: Any] {
        let now = CACurrentMediaTime()
        var f: [String: Any] = lock.withLock {
            // How much of the last second the GPU spent on this app's frames: the develop's and the preview's.
            busyPercent = busyMs / max((now - lastTick) * 1000, 1) * 100
            (busyMs, lastTick) = (0, now)
            return ["phase": phase, "received": received, "developed": developed, "written": written, "inFlight": inFlight, "drops": drops,
                    "audioAppended": audioAppended, "audioRefused": audioRefused, "gpuMsLast": gpuMs.last ?? recentGpuMs.last ?? 0,
                    "appendMsLast": appendMs.last ?? 0, "gpuBusyPercent": busyPercent.rounded(),
                    "standbyDeveloped": standbyDeveloped, "standbyDrops": standbyDrops,
                    "previews": ["done": previewsDone, "skipped": previewsSkipped, "msLast": recentPreviewMs.last ?? 0],
                    "whiteBalanceLocked": whiteBalanceLocked]
        }
        f["sessionRunning"] = session.isRunning
        f["sessionInterrupted"] = session.isInterrupted
        f["writer"] = frames.sync { writer?.status } ?? "none"
        f["gpuAllocatedMB"] = (metal?.currentAllocatedSize ?? 0) / 1_000_000
        if let cam = camera {
            let g = cam.deviceWhiteBalanceGains
            f["camera"] = ["iso": cam.iso, "exposureMs": CMTimeGetSeconds(cam.exposureDuration) * 1000, "lens": cam.lensPosition,
                           "targetOffset": cam.exposureTargetOffset, "bias": cam.exposureTargetBias, "wb": [g.redGain, g.greenGain, g.blueGain],
                           "focusMode": cam.focusMode.rawValue, "exposureMode": cam.exposureMode.rawValue]
        }
        if let screen = screenStats?() { f["screen"] = screen }
        return f
    }

    // MARK: Frames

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
            if keepSample { sample = (info, pb) }
        }
        let take = lock.withLock { recording && !finished }
        guard let dev = developer, take || preview != nil else { return }
        let w = take ? writer : nil
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        var n = -1, elapsed = 0.0
        if take {
            if !start.isValid { start = pts }
            elapsed = CMTimeGetSeconds(CMTimeSubtract(pts, start))
            if elapsed >= Double(takeSeconds) {
                lock.withLock { finished = true }
                done.signal()
                return
            }
            n = lock.withLock { () -> Int in
                received += 1
                lastElapsed = elapsed
                thermal[Telemetry.thermal(), default: 0] += 1
                if let info { gains.append(info.gain) }
                return received - 1
            }
        }
        let log = settings.frameEvents && take
        var event: [String: Any] = [:]
        if log {
            // The capture clock is the host clock: the frame's age when it reached the app.
            event = ["n": n, "pts": elapsed.rounded3, "ageMs": ((arrive - CMTimeGetSeconds(pts)) * 1000).rounded3,
                     "inFlight": lock.withLock { inFlight }, "encoderReady": w?.isReady ?? false]
        }
        func drop(_ why: String) {
            lock.withLock { if take { drops[why, default: 0] += 1 } else { standbyDrops[why, default: 0] += 1 } }
            if log { event["drop"] = why; events.write("frame", event) }
        }
        if lock.withLock({ inFlight }) >= settings.maxInFlight { return drop("gpuBusy") }
        if let w, !w.isReady { return drop("encoderBusy") }
        guard let info else { return drop("noDescription") }
        let out: CVPixelBuffer
        if let w {
            guard let b = try? w.makeBuffer() else { return drop("noOutputBuffer") }
            out = b
        } else {
            out = standby[standbyNext]
            standbyNext = (standbyNext + 1) % standby.count
        }
        guard let planes = try? HLG.planes(of: out, device: metal) else { return drop("noOutputBuffer") }
        guard let words = wordsTexture(pb, info) else { return drop("noInputTexture") }
        dev.frame = info

        // Now and then each pass in a command buffer of its own, to see which slow down as the phone warms.
        frameCount += 1
        let split = settings.passTimingEvery > 0 && frameCount % settings.passTimingEvery == 0
        var cmds: [MTLCommandBuffer] = []
        var kernelOf: [String] = []
        if split {
            for p in dev.passes(.btp2(words), luma: planes.luma, chroma: planes.chroma) {
                guard let c = kernels.queue.makeCommandBuffer(), let e = c.makeComputeCommandEncoder() else { return drop("noCommandBuffer") }
                dev.encode(p, e)
                e.endEncoding()
                cmds.append(c)
                kernelOf.append(p.kernel)
            }
        } else {
            guard let c = kernels.queue.makeCommandBuffer() else { return drop("noCommandBuffer") }
            dev.encode(c, .btp2(words), luma: planes.luma, chroma: planes.chroma)
            cmds.append(c)
        }
        guard let last = cmds.last else { return drop("noCommandBuffer") }
        lock.withLock { inFlight += 1 }
        let commit = CACurrentMediaTime()
        let phaseName = take ? "recording" : "standby"
        last.addCompletedHandler { [self] c in
            // The command buffers of one queue run in order: when the last is done, so are the others.
            let ms = cmds.reduce(0) { $0 + ($1.gpuEndTime - $1.gpuStartTime) } * 1000
            let ok = cmds.allSatisfy { $0.status == .completed }
            var byKernel: [String: Double] = [:]
            if split { for (k, b) in zip(kernelOf, cmds) { byKernel[k, default: 0] += (b.gpuEndTime - b.gpuStartTime) * 1000 } }
            lock.withLock {
                inFlight -= 1
                if ok {
                    busyMs += ms
                    recentGpuMs.append(ms)
                    if recentGpuMs.count > 30 { recentGpuMs.removeFirst() }
                    if take {
                        developed += 1
                        gpuMs.append(ms)
                        for (k, v) in byKernel { passMs[k, default: []].append(v) }
                    } else {
                        standbyDeveloped += 1
                    }
                } else if take {
                    drops["gpuError", default: 0] += 1
                } else {
                    standbyDrops["gpuError", default: 0] += 1
                }
            }
            if settings.frameEvents {
                var g: [String: Any] = ["n": n, "start": events.time(cmds[0].gpuStartTime), "end": events.time(c.gpuEndTime), "ms": ms.rounded3,
                                        "queuedMs": ((cmds[0].gpuStartTime - commit) * 1000).rounded3]
                if !take { g["phase"] = phaseName }
                if split { g["passes"] = byKernel.mapValues { $0.rounded3 } }
                if !ok { g["error"] = "\(cmds.compactMap(\.error).first.map { "\($0)" } ?? "status \(c.status.rawValue)")" }
                events.write("gpu", g)
            } else if split {
                events.write("passes", ["phase": phaseName, "ms": ms.rounded3, "passes": byKernel.mapValues { $0.rounded3 }])
            }
            guard ok, let w else { return }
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
        cmds.forEach { $0.commit() }
        if let preview { encodePreview(preview, planes, holding: out, camera: pb, take: take) }
        if log { events.write("frame", event) }
        if take, elapsed - lastReport >= 1 {
            lastReport = elapsed
            let line = lock.withLock {
                String(format: "%2.0f s: received %d, developed %d, written %d, GPU %.1f ms, dropped %@", elapsed, received, developed,
                       written, gpuMs.suffix(30).reduce(0, +) / Double(max(gpuMs.suffix(30).count, 1)), "\(drops)")
            }
            say(line)
        }
    }

    /// The preview and its waveforms of the frame just developed, in a command buffer of their own after the develop's,
    /// so that the GPU's time for each is known apart. Skipped while two are still on the GPU.
    private func encodePreview(_ preview: LivePreview, _ planes: (luma: MTLTexture, chroma: MTLTexture), holding out: CVPixelBuffer,
                               camera pb: CVPixelBuffer, take: Bool) {
        guard lock.withLock({ previewsInFlight < 2 }), let cmd = kernels.queue.makeCommandBuffer() else {
            lock.withLock { previewsSkipped += 1 }
            return
        }
        let slot = previewSlot
        previewSlot = (previewSlot + 1) % preview.images.count
        preview.encode(cmd, luma: planes.luma, chroma: planes.chroma, layout: movie.codec.chroma, slot: slot)
        lock.withLock { previewsInFlight += 1 }
        cmd.addCompletedHandler { [self] c in
            // The output buffer (and the camera's) held until the preview has read it.
            _ = (out, pb)
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
            let ok = c.status == .completed
            lock.withLock {
                previewsInFlight -= 1
                guard ok else { return }
                previewsDone += 1
                busyMs += ms
                recentPreviewMs.append(ms)
                if recentPreviewMs.count > 30 { recentPreviewMs.removeFirst() }
                if take { previewMs.append(ms) }
            }
            if ok { onPreview?(slot) }
        }
        cmd.commit()
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === video else { return }
        let reason = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        let why = "capture:\(reason ?? "unknown" as CFString)"
        let take = lock.withLock { () -> Bool in
            let take = recording && !finished
            if take { drops[why, default: 0] += 1 } else if phase == "standby" { standbyDrops[why, default: 0] += 1 }
            return take
        }
        events.write("drop", ["reason": why, "pts": CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), "phase": take ? "recording" : "standby"])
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

    private func writeStats(to folder: URL, movie info: [String: Any], finishSeconds: Double) throws {
        let s = lock.withLock { () -> [String: Any] in
            func stats(_ v: [Double]) -> [String: Double] {
                let sorted = v.sorted()
                func q(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(p * Double(sorted.count)))] }
                return ["mean": sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count), "p50": q(0.5), "p95": q(0.95), "p99": q(0.99),
                        "max": sorted.last ?? 0]
            }
            let bytes = (info["bytes"] as? Int) ?? 0
            let seconds = (info["seconds"] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? max(lastElapsed, 1)
            var out: [String: Any] = [
                "settings": Json.encodable(settings), "summary": settings.summary,
                "captureSize": [captureSize.width, captureSize.height], "developer": developer?.settings ?? [:], "rotation": rotation,
                "received": received, "developed": developed, "written": written, "dropped": drops,
                "gpuMs": stats(gpuMs), "appendMs": stats(appendMs), "finishSeconds": finishSeconds,
                "passMs": passMs.mapValues(stats),
                "audio": ["appended": audioAppended, "refused": audioRefused],
                "inputTextures": ["iosurface": surfaceBound, "copied": copied],
                "thermalStateFrames": thermal,
                "phone": telemetry?.summary ?? [:],
                "gainFactor": ["min": gains.min() ?? 0, "max": gains.max() ?? 0],
                "kernels": ["compileSeconds": compileSeconds, "each": kernels.compileTimes.map { [$0.name: $0.seconds] }],
                "writerNotes": writer?.notes ?? [],
                "profileBeforeTake": profile?.json ?? [:],
                "profileOthers": profileOthers,
                "movie": info,
                "movieBytes": bytes, "movieMegabitsPerSecond": Double(bytes) * 8 / seconds / 1e6,
            ]
            if showsPreview {
                out["camera"] = ["take": takes, "session": dir.lastPathComponent, "events": "../events.jsonl"]
                out["previewMs"] = stats(previewMs)
            }
            return out
        }
        try Json.write(s, to: folder.appendingPathComponent("stats.json"))
        say("received \(s["received"]!), developed \(s["developed"]!), written \(s["written"]!), dropped \(s["dropped"]!)")
        say("GPU ms \(s["gpuMs"]!); append ms \(s["appendMs"]!); thermal \(s["thermalStateFrames"]!); phone \(s["phone"]!)")
    }
}
