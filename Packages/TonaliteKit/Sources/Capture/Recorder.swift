// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The recorder the research points to (docs/research/OPEN-GATE.md). The main camera's open-gate 'btp2' frames,
// developed on the GPU by Tonalité's RAW ingest (TonalityRaw: the WGSL, translated by naga), written as 10-bit HLG
// by the hardware encoder in real time (HEVC or ProRes, as the settings say), with the sound, to `opengate.mov`. It
// measures what the phone keeps up with: frames developed and written, frames dropped and why, the GPU's time for
// each frame, the encoder's, heat, memory and power (SessionLog.swift); and, before it records, where a frame's GPU time
// goes, pass by pass, under these settings and, if asked, the others.
//
// Test 4 records one take of a set length (`run`). The camera screen (CameraScreen.swift) keeps the recorder open
// (`open`): between takes it still develops every frame, for the preview and its waveforms (NLEVideo's `LivePreview`,
// encoded after each frame's develop from the planes the movie gets), unless the settings ask for the camera's own
// preview or none; the user starts and stops takes (`beginTake`, `endTake`), each in a folder of its own, while one
// `events.jsonl` logs the whole session. Beside each take's movie go the phone's motion and each frame's metadata, for
// stabilisation later (NLECapture's Motion.swift).
//
// With the settings' capture stage `mosaic` (the default), a take keeps the sensor's mosaic instead (NLECapture's
// MosaicCodec.swift): each frame packed on the GPU into a 4:2:2 buffer (`mosaic_pack`, about 1 ms) and encoded by the
// hardware HEVC encoder into `mosaic.mov`, with `mosaic.json` and each frame's gain and matrix beside it, to be
// developed on the phone later (NLECapture's Develop.swift). Nothing is developed while it records; the camera screen
// shows the sensor's frame through the monitor (NLECapture's SensorMonitor: the picture small in a look, zebras or false
// colour, waveforms in stops under the sensor's clip, and the share of the frame clipped), between takes and during
// them, or the camera's own preview if the settings ask. Unless the settings ask for the half size beside it
// (`halfBesideMosaic`): then
// each frame is also developed at half size, in the same command buffer as its packing (`btp2_half_hlg`, one pass),
// into `developed-half.mov` with the sound: the two tracks at once (docs/research/OPEN-GATE.md, "Two tracks"). A frame
// the half size's encoder cannot take is dropped from it alone; the mosaic keeps it. If the settings ask, a frame now
// and then is also kept as the camera gave it (`ref/`), for the quality check (NLECapture's MosaicQuality.swift).
//
// Anywhere, on the phone's own storage or its battery, a take stops itself while its movie can still close whole:
// when less than 2 GB is left where it records, or the battery is under 5 % and not charging.
//
// The settings choose the camera that records (main, telephoto or ultra-wide: each offers the open gate), cap or hold
// its exposure, and choose the develop's size: at half size the live develop is one pass with no demosaic
// (TonalityRaw's RawDeveloper, `onePass`). With Depth: LiDAR, the scanner's own camera runs beside the one that
// records, in a session of several cameras, and its depth maps go beside each take (NLECapture's Depth.swift). Whether
// the phone lets a RAW format and the LiDAR camera run together is found out when the recorder opens (`lidarPlan`):
// if it does not, the recorder says why, records two seconds of the LiDAR's depth on its own before the session opens
// (`depth-before/`, DepthPass.swift), and then records without depth.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import AVFoundation
import Metal
import Video
import MetalKernels
import RawIngest
import Still
import UIKit

public final class Recorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate,
    AVCaptureDepthDataOutputDelegate {
    private let dir: URL
    private let settings: RecordSettings
    private let events: EventLog
    private var say: (String) -> Void = { _ in }
    /// One camera's session; with depth, replaced when the recorder opens by a session of several cameras.
    private var session = AVCaptureSession()
    /// Held from before the session starts until it has stopped: the photo camera waits for it, as this one does for that.
    private var hold: CameraHandover.Hold?
    private let video = AVCaptureVideoDataOutput()
    private let audio = AVCaptureAudioDataOutput()
    private let depthOut = AVCaptureDepthDataOutput()
    private let depthQueue = DispatchQueue(label: "record.depth", qos: .utility)
    private let frames = DispatchQueue(label: "record.frames")
    private let sound = DispatchQueue(label: "record.sound")
    private let writes = DispatchQueue(label: "record.writes")
    /// Reference frames go to storage here, off the writer's queue.
    private let refs = DispatchQueue(label: "record.refs", qos: .utility)
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)

    private var metal: MTLDevice!
    private var kernels: Kernels!
    private var camera: AVCaptureDevice?
    private var telemetry: Telemetry?
    private var developer: RawDeveloper?
    /// The capture stage's packer, instead of the developer, when the settings record the mosaic.
    private var packer: MosaicPacker?
    /// The half size beside the mosaic (`halfBesideMosaic`): its developer, and its movie while a take records.
    private var halfDeveloper: RawDeveloper?
    private var halfWriter: HLGMovieWriter?
    /// The half size's frames written and dropped in the take, under `lock`.
    private var halfWritten = 0
    private var halfDrops: [String: Int] = [:]
    private var halfAudio = 0
    private var mosaicLog: MosaicFrameLog?
    private var writer: HLGMovieWriter?
    private var movie = MovieFormat()
    private var captureSize = CMVideoDimensions(width: 0, height: 0)
    private var shapeWait = ShapeWait()
    private var shapeSaid = false
    private var latest: Btp2Frame?
    /// The latest frame, held until the developer has been profiled on it.
    private var sample: (Btp2Frame, CVPixelBuffer)?
    private var keepSample = true
    private var profile: RawDeveloper.Profile?
    /// The same frame under the developer's other settings, for comparison.
    private var profileOthers: [String: Any] = [:]
    private var compileSeconds = 0.0
    /// Whether a kernel's failure (`Kernels.firstFailure`) has been said; frames are dropped while it lasts.
    private var kernelFailureSaid = false
    private var recording = false
    private var finished = false
    private var start = CMTime.invalid
    /// Which of the camera's frames a slow take keeps (SlowRate.swift): on the frames' queue, made as the take begins.
    private var picker: FramePicker?
    /// How fast the camera runs: the take's rate, but for a slow one. Under `lock`.
    private var cameraRate = 0
    /// The same, for the screen.
    public var runsAt: Int { lock.withLock { cameraRate } }
    private var rotation = 0

    // The camera screen's: the preview, the output buffers developed into between takes, and who is told.
    private let cameraScreen: Bool
    /// The camera screen shows the developed output (else the camera's preview, or none).
    private var developsPreview: Bool { cameraScreen && settings.shownPreview == .developed }
    private var mosaic: Bool { settings.capture == .mosaic }
    /// The take's movie: the mosaic's (named for when its take began, `MosaicLayout.movie`), or the developed picture's.
    /// Takes the lock: never read under it (`lock` is not recursive; `movieNameLocked` there).
    private var movieName: String { mosaic ? lock.withLock { mosaicMovie } : "opengate.mov" }
    /// `movieName` for a caller already holding `lock`. Reading `movieName` under the lock deadlocked the camera's
    /// queue, and every thread after it, in `writeStats` at the end of a take (2026-12-13, 20:33 and 20:35: the
    /// watchdog killed the app with its main thread waiting in `status()`).
    private var movieNameLocked: String { mosaic ? mosaicMovie : "opengate.mov" }
    /// The mosaic movie's name in the take being recorded, or the last one.
    private var mosaicMovie = MosaicLayout.legacyMovieName
    /// The half size developed beside the mosaic (`halfBesideMosaic`), as `nle-develop` names a take's half size.
    public static let halfMovieName = "developed-half.mov"
    private(set) var preview: LivePreview?
    /// The camera screen's monitor of the sensor's frame while the mosaic records (on `frames`), and its figures for
    /// the last frame it showed (under `lock`).
    private(set) var monitor: SensorMonitor?
    private var monitorFigures: SensorMonitor.Figures?
    private var monitorGrey: Float?
    /// The developed output's size, once open.
    private(set) var outputSize = CGSize(width: 4216, height: 3016)
    /// Told, on a Metal thread, each preview slot whose image and waveforms are ready.
    public var onPreview: ((Int) -> Void)?
    /// The screen's own measurements, for the once-a-second tick: frames shown, the display's pace.
    public var screenStats: (() -> [String: Any])?
    private var standby: [CVPixelBuffer] = []
    private var standbyNext = 0
    private var previewSlot = 0

    // For stabilisation later: the phone's motion, each frame of the take, and where the movie's time starts.
    private var motion: MotionLog?
    /// Where the people are, for a framing made when editing (People.swift).
    private var people: PeopleLog?
    private var frameLog: FrameLog?
    private var intrinsicsDelivered = false
    private var movieStart: Double?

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
    private var referencesKept = 0
    /// Why the take stopped itself (storage, battery), if it did.
    private var guardStop: String?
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
    /// The GPU's spans of work for this app since the last tick (start, end, host seconds): command buffers overlap on
    /// the GPU, so their sum overstates how busy it is, and the union is what counts.
    private var busySpans: [(Double, Double)] = []
    private var lastTick = CACurrentMediaTime()
    private var busyPercent = 0.0
    /// The shutter, ISO, white balance and focus, held to the settings' controls or the camera screen's.
    private(set) var cameraControl: CameraControl?
    /// Bytes free where the session records, at the last tick.
    private var freeBytes = -1
    // Depth: whether the LiDAR camera runs beside the one that records, why not if it was asked for and does not, the
    // take's log (under `lock`), and the session's counts.
    private var depthActive = false
    private var depthNote: String?
    private var depthLog: DepthLog?
    private var depthReceived = 0
    private var depthDropped = 0
    /// Maps recorded before the session opened, where depth could not be recorded beside the frames.
    private var depthBeforeMaps = 0

    /// The LiDAR camera as it will run beside the one that records.
    private struct LidarPlan {
        public let device: AVCaptureDevice
        public let format: AVCaptureDevice.Format
        public let depth: AVCaptureDevice.Format
        public let fps: Int
    }
    public static let reserveBytes = 2_000_000_000

    /// Recorders not yet freed, this one included: 1 at each take's start, or a take's memory is still held.
    private static let alive = NSLock()
    private static var count = 0

    public init(dir: URL, settings: RecordSettings, cameraScreen: Bool = false, say: @escaping (String) -> Void) {
        (self.dir, self.settings, self.cameraScreen, takeDir) = (dir, settings, cameraScreen, dir)
        events = EventLog(url: dir.appendingPathComponent("events.jsonl"))
        Recorder.alive.withLock { Recorder.count += 1 }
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

    deinit { Recorder.alive.withLock { Recorder.count -= 1 } }

    /// Test 4: one take of the set length, in the run's folder.
    public func run() throws {
        defer { close() }
        try open()
        try beginTake(in: dir, seconds: settings.seconds)
        _ = done.wait(timeout: .now() + .seconds(settings.seconds + 15))
        try endTake()
    }

    /// Starts the camera and makes the developer from its first frame; with a preview, starts developing for it.
    /// Why the camera's frames are not read, if they are not (on the frames' queue).
    private var refusedFrame: String?
    /// The frames counted for a tap's exposure (`meterSpot`), on the frames' queue.
    private var spotCount = 0

    public func open() throws {
        events.write("recorders", ["alive": Recorder.alive.withLock { Recorder.count }, "footprintMB": Telemetry.footprint() / 1_000_000])
        metal = MTLCreateSystemDefaultDevice()
        try Json.write(DeviceInfo.json(metal: metal), to: dir.appendingPathComponent("device.json"))
        // The phone's cameras and their formats, beside it; off this thread, the camera not waiting for it.
        let facts = dir.appendingPathComponent(CameraFacts.fileName)
        let lidarFree = settings.depth != .lidar
        DispatchQueue.global(qos: .utility).async { try? Json.write(CameraFacts.json(lidarPhoto: lidarFree), to: facts) }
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
        // The photo camera, just left, may still be letting go of this lens (CameraHandover.swift).
        let handed = CameraHandover.waitUntilFree()
        if handed.waited > 0.05 || !handed.free {
            say(String(format: "waited %.0f ms for the camera before to let go", handed.waited * 1000) + (handed.free ? "" : ": it still holds on"))
        }
        hold = CameraHandover.Hold()

        guard let cam = settings.camera.device else {
            throw err("no \(settings.camera.label) camera on this phone")
        }
        camera = cam
        let fps = settings.fps
        let btp2 = fourccCode("btp2")
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        // A slow take's camera runs faster than the take (SlowRate.swift).
        var slow = SlowRate(fps: fps)
        let raw = cam.formats.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 }
            .filter { f in f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) && $0.minFrameRate <= Double(fps) } }
        guard !raw.isEmpty else { throw err("The \(settings.camera.label) lens doesn't record at \(fps) frames a second. Choose another rate in the camera's settings.") }
        // Depth beside the frames: the LiDAR scanner's camera in the same session, if the phone lets the two run
        // together; if not, the take is recorded without it and the log says why.
        var lidar: LidarPlan?
        if settings.depth == .lidar, settings.camera == .front {
            depthNote = "the LiDAR looks the other way"
            say("depth: \(depthNote ?? ""); the front camera records without it")
            events.write("depth", ["asked": "lidar", "recording": false, "why": depthNote ?? ""])
        } else if settings.depth == .lidar {
            do {
                lidar = try lidarPlan(beside: cam, raw: raw)
            } catch {
                depthNote = (error as NSError).localizedDescription
                say("depth: \(depthNote ?? ""); not beside the frames, so before them")
                events.write("depth", ["asked": "lidar", "recording": false, "why": depthNote ?? ""])
                depthBefore()
            }
        }
        let multi = lidar != nil
        // The largest; of two as large (the front camera's lying and standing frames), the lying one, as every
        // other camera's frames are: the screen and the movie turn it as the phone is held.
        func wide(_ f: AVCaptureDevice.Format) -> Int32 { CMVideoFormatDescriptionGetDimensions(f.formatDescription).width }
        guard let format = (multi ? raw.filter(\.isMultiCamSupported) : raw).max(by: { (area($0), wide($0)) < (area($1), wide($1)) }) else {
            throw err("This lens doesn't record at \(fps) frames a second. Choose another rate in the camera's settings.")
        }
        captureSize = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        say("\(settings.camera.label) camera: \(captureSize.width)×\(captureSize.height) 'btp2' at \(fps) fps")

        if multi { session = AVCaptureMultiCamSession() }
        session.beginConfiguration()
        // A session of several cameras has no preset but this one, and is not told it.
        if !multi { session.sessionPreset = .inputPriority }
        let camIn = try AVCaptureDeviceInput(device: cam)
        guard session.canAddInput(camIn) else { throw err("cannot add the camera") }
        if multi { session.addInputWithNoConnections(camIn) } else { session.addInput(camIn) }
        if movie.audio != .none, let mic = AVCaptureDevice.default(for: .audio), let micIn = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micIn) {
            // Stereo where the phone's microphones give it (the sound's level shows on the camera screen, a meter
            // a channel).
            if micIn.isMultichannelAudioModeSupported(.stereo) { micIn.multichannelAudioMode = .stereo }
            say("sound: " + (micIn.multichannelAudioMode == .stereo ? "stereo" : "mono"))
            session.addInput(micIn)
            if session.canAddOutput(audio) {
                session.addOutput(audio)
                audio.setSampleBufferDelegate(self, queue: sound)
            }
        }
        guard session.canAddOutput(video) else { throw err("cannot add the data output") }
        if multi {
            // With several cameras the session is told which feeds which.
            session.addOutputWithNoConnections(video)
            guard let port = camIn.ports(for: .video, sourceDeviceType: cam.deviceType, sourceDevicePosition: cam.position).first else {
                throw err("the camera has no video port")
            }
            let c = AVCaptureConnection(inputPorts: [port], output: video)
            guard session.canAddConnection(c) else { throw err("cannot connect the camera to the data output") }
            session.addConnection(c)
        } else {
            session.addOutput(video)
        }
        try cam.lockForConfiguration()
        do { try cam.takeFormat(say) { cam.activeFormat = format } } catch {
            cam.unlockForConfiguration()
            throw error
        }
        // A camera that cuts its frames to a ratio (the front one): the format's own, lying (FrameShape.swift).
        if let shape = cam.askForFramesOfItsFormat() {
            say("\(settings.camera.label) camera: \(shape.note)")
            events.write("frameShape", ["note": shape.note])
            lock.withLock { shapeWait.asked = shape.asked }
        }
        slow.limit = Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 60)
        let runs = slow.camera(shutter: nil)
        lock.withLock { cameraRate = runs }
        cam.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(runs))
        cam.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        if slow.applies { say("the camera runs at \(runs) frames a second, the take keeps \(fps)") }
        var exposureNote: [String: Any] = [:]
        if settings.noiseReduction == .off { exposureNote["processing"] = refuseProcessing(cam, format) }
        cam.unlockForConfiguration()
        if !exposureNote.isEmpty {
            events.write("exposure", exposureNote)
            say("exposure: \(exposureNote)")
        }
        // The shutter, ISO, white balance and focus, as the settings have them (CameraControl.swift).
        let control = CameraControl(camera: cam, slow: slow, controls: settings.controls, longestExposure: settings.longestExposure, onRate: { [weak self] now in
            self?.lock.withLock { self?.cameraRate = now }
        }) { [weak self] kind, note in
            self?.events.write(kind, note)
        }
        // A slow take's exposure by hand waits for the camera's frames, below: asked before them, the owner's phone never took it.
        control.apply(settings.controls, wait: true, exposing: !slow.applies)
        cameraControl = control
        let summary = settings.controls.summary(fps: fps)
        say("controls: " + (summary.isEmpty ? "the camera's own" : summary.joined(separator: ", ")))
        guard video.availableVideoPixelFormatTypes.contains(btp2) else { throw err("'btp2' not offered by the data output") }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: btp2]
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: frames)
        if let c = video.connection(with: .video), c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        // The frames are wanted as the sensor reads them: no stabilisation is asked for, and what the camera applies
        // regardless is written down.
        if let c = video.connection(with: .video) {
            if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
            events.write("stabilisation", ["supported": c.isVideoStabilizationSupported, "active": c.activeVideoStabilizationMode.rawValue])
            // The system's low-light noise reduction on these frames: what it is, and refused if the settings say so.
            let found = noiseReduction(c, refuse: settings.noiseReduction == .off)
            events.write("noiseReduction", ["lowLightNoiseReduction": found])
            say("low-light noise reduction: \(found)")
        }
        // Where the people are, beside the take (People.swift), if the camera's detector looks at these frames. One
        // camera only: beside the LiDAR's the session is told its connections one by one, and this one is left out.
        if settings.motion, !multi {
            let p = PeopleLog()
            if session.canAddOutput(p.output) {
                session.addOutput(p.output)
                let kinds = p.ask()
                if kinds.isEmpty { session.removeOutput(p.output) } else { people = p }
                events.write("people", ["finds": kinds])
                say("people: " + (kinds.isEmpty ? "the detector does not look at these frames" : kinds.joined(separator: ", ")))
            } else {
                events.write("people", ["finds": [String](), "why": "the session refuses the output"])
            }
        }
        // The lens's focal length and centre in pixels, frame by frame, if the camera gives them for RAW.
        if settings.motion, let c = video.connection(with: .video), c.isCameraIntrinsicMatrixDeliverySupported {
            c.isCameraIntrinsicMatrixDeliveryEnabled = true
            intrinsicsDelivered = true
        }
        if let lidar {
            do {
                try addLidar(lidar)
                depthActive = true
                let d = CMVideoFormatDescriptionGetDimensions(lidar.depth.formatDescription)
                let v = CMVideoFormatDescriptionGetDimensions(lidar.format.formatDescription)
                events.write("depth", ["asked": "lidar", "recording": true, "width": d.width, "height": d.height, "perSecond": lidar.fps,
                                       "type": fourcc(CMFormatDescriptionGetMediaSubType(lidar.depth.formatDescription)),
                                       "cameraFormat": [v.width, v.height], "filtered": settings.depthFiltered])
                say("depth: LiDAR, \(d.width)×\(d.height) maps, \(lidar.fps) a second" + (settings.depthFiltered ? ", filtered" : ""))
            } catch {
                depthNote = (error as NSError).localizedDescription
                say("depth: \(depthNote ?? ""); recording without it")
                events.write("depth", ["asked": "lidar", "recording": false, "why": depthNote ?? ""])
            }
        }
        // What the framework raises against the session here is an error the screen says (Raised.swift): the photo camera's
        // did so on 2026-12-30, and the app stopped.
        try Raised.caught("the camera did not take its inputs and outputs", say) { session.commitConfiguration() }
        if let several = session as? AVCaptureMultiCamSession {
            // Each must stay under 1 for the session to run, and to go on running as the phone warms.
            events.write("multicam", ["hardwareCost": several.hardwareCost, "systemPressureCost": several.systemPressureCost])
            say(String(format: "two cameras: hardware cost %.2f, system pressure cost %.2f (each must stay under 1)",
                       several.hardwareCost, several.systemPressureCost))
        }
        telemetry = Telemetry(log: events, folder: dir, session: session) { [weak self] in self?.tickState() ?? [:] }
        if onLens != nil {
            button = HardwareButton(on: session, bias: biasRange, now: { (cam.exposureTargetBias, cam.lensPosition) }, onBias: { [weak self] v in
                self?.setBias(v)
                self?.onBias?(v)
            }, onLens: { [weak self] v in self?.onLens?(v) }, say: say)
        }
        watchInterruptions()
        try Raised.caught("the camera's session did not start", say) { session.startRunning() }
        if settings.motion {
            let m = MotionLog()
            m.start()
            motion = m
            events.write("motion", ["deviceMotion": m.available, "askedRate": MotionLog.askedRate, "intrinsics": intrinsicsDelivered])
        }
        say("running; letting exposure settle")
        Thread.sleep(forTimeInterval: 1.5)
        // In the dark a slow take's first may not be there yet.
        let last = Date().addingTimeInterval(fps < 24 ? 4 / Double(max(fps, 1)) : 0)
        while Date() < last, frames.sync(execute: { latest == nil && refusedFrame == nil }) { Thread.sleep(forTimeInterval: 0.05) }

        // The developer is made from a frame's own description, and the writer at the developed size.
        let first: Btp2Frame? = frames.sync { latest }
        if slow.applies { control.apply(control.current, wait: true) }
        guard let first else { throw err(frames.sync { refusedFrame }.map { "no frame could be read: \($0)" } ?? "no frame arrived") }
        if mosaic { return try openMosaic(first) }
        let dev = try settings.developer(kernels: kernels, frame: first)
        // Compiled now, so that the take does not wait for them.
        let t0 = CACurrentMediaTime()
        var names = dev.kernelNames(btp2: true, output: movie.codec.chroma)
        if developsPreview { names += LivePreview.kernelNames(chroma: movie.codec.chroma) }
        try kernels.prepare(names)
        compileSeconds = CACurrentMediaTime() - t0
        for k in kernels.compileTimes { events.write("compile", ["kernel": k.name, "seconds": k.seconds.rounded3, "archived": k.archived]) }
        say(String(format: "%d kernels compiled in %.2f s on %@: %@", names.count, compileSeconds, metal.name, names.joined(separator: ", ")))
        events.write("developer", dev.settings)
        if settings.profileBeforeTake {
            do { try profileDeveloper(dev, chroma: movie.codec.chroma) } catch { say("profile: \(error)") }
        }
        frames.sync { (sample, keepSample) = (nil, false) }
        outputSize = CGSize(width: dev.outputWidth, height: dev.outputHeight)
        var p: LivePreview?
        if developsPreview {
            p = try LivePreview(kernels: kernels, outputWidth: dev.outputWidth, outputHeight: dev.outputHeight)
            p?.waveforms = settings.waveforms
            // Enough that a buffer is never written while the frame before it is still on the GPU or being shown.
            standby = try (0..<(settings.maxInFlight + 2)).map { _ in
                try HLG.makeBuffer(width: dev.outputWidth, height: dev.outputHeight, chroma: movie.codec.chroma)
            }
            say("preview \(p!.width)×\(p!.height) from the output" + (settings.waveforms
                ? ", waveforms \(LivePreview.waveColumns)×\(LivePreview.waveLevels)" : ", no waveforms"))
        } else if cameraScreen {
            say(settings.preview == .camera ? "preview: the camera's own" : "preview: none")
        }
        frames.sync { (developer, preview) = (dev, p) }
        lock.withLock { phase = cameraScreen ? "standby" : "ready" }
        events.write("phase", ["phase": cameraScreen ? "standby" : "ready"])
    }

    /// The rest of `open` for the capture stage: the packer, compiled and timed, and no develop between takes.
    private func openMosaic(_ first: Btp2Frame) throws {
        let picture = settings.mosaicArrangement == .picture
        let layout = MosaicLayout(frame: first, fps: settings.fps, rotation: 0, codec: picture ? .hevc : .hevc422,
                                  bitsPerSecond: settings.mosaicBitsPerSecond, chroma: settings.mosaicChroma,
                                  arrangement: settings.mosaicArrangement)
        let p = MosaicPacker(kernels: kernels, layout: layout)
        // The half size beside it: one pass from the same frame, without the highlight reconstruction.
        var half: RawDeveloper?
        if settings.halfBesideMosaic {
            var choice = settings.develop
            (choice.size, choice.highlights) = (.half, false)
            half = try choice.developer(kernels: kernels, frame: first)
        }
        // The camera screen's monitor, unless the settings ask for the camera's own preview or none.
        var m: SensorMonitor?
        if cameraScreen && settings.shownPreview == .developed {
            m = try SensorMonitor(kernels: kernels, frame: first)
            m?.waveforms = settings.waveforms
        }
        let t0 = CACurrentMediaTime()
        try kernels.prepare(MosaicPacker.kernelNames + (half?.kernelNames(btp2: true, output: movie.codec.chroma) ?? [])
                            + (m == nil ? [] : SensorMonitor.kernelNames))
        compileSeconds = CACurrentMediaTime() - t0
        for k in kernels.compileTimes { events.write("compile", ["kernel": k.name, "seconds": k.seconds.rounded3, "archived": k.archived]) }
        events.write("packer", ["layout": Json.encodable(layout), "halfBeside": half?.settings ?? NSNull()])
        if settings.profileBeforeTake {
            do { try profilePacker(p) } catch { say("profile: \(error)") }
        }
        frames.sync { (sample, keepSample) = (nil, false) }
        outputSize = CGSize(width: first.developedSize.width - 6, height: first.developedSize.height - 6)
        if let m {
            say("preview: the sensor's, \(m.width)×\(m.height)" + (settings.waveforms
                ? ", waveforms in stops under the clip" : ", no waveforms"))
        } else if cameraScreen {
            say(settings.shownPreview == .none ? "preview: none" : "preview: the camera's own")
        }
        frames.sync { (packer, halfDeveloper, monitor) = (p, half, m) }
        if let half { say("the half size beside the mosaic: \(half.outputWidth)×\(half.outputHeight) HLG \(movie.codec.label)") }
        lock.withLock { phase = cameraScreen ? "standby" : "ready" }
        events.write("phase", ["phase": cameraScreen ? "standby" : "ready"])
    }

    /// Starts writing a take into `dir`, for `seconds` at most.
    public func beginTake(in dir: URL, seconds: Int) throws {
        sound.sync { steady.reset() }
        lock.withLock { microphoneChanges = [] }
        if let p = frames.sync(execute: { packer }) { return try beginMosaicTake(p, in: dir, seconds: seconds) }
        guard let dev = frames.sync(execute: { developer }), let cam = camera else { throw err("the recorder is not open") }
        let controls = startControls(cam)
        if dir != self.dir { try Json.write(Json.encodable(takeSettings(controls)), to: dir.appendingPathComponent("settings.json")) }
        let w = try HLGMovieWriter(url: dir.appendingPathComponent("opengate.mov"), width: dev.outputWidth, height: dev.outputHeight,
                                   fps: settings.fps, format: movie, realTime: true, rotation: rotation,
                                   playbackFps: controls.playsAt(settings.fps))
        for note in w.notes { say("writer: \(note)") }
        events.write("writer", ["videoSettings": w.videoSettings, "audio": movie.audio.rawValue])
        lock.withLock {
            (received, developed, written, drops, gpuMs, previewMs, passMs, appendMs) = (0, 0, 0, [:], [], [], [:], [])
            (thermal, gains, audioAppended, audioRefused, lastReport, lastElapsed) = ([:], [], 0, 0, 0, 0)
            (referencesKept, guardStop) = (0, nil)
            takes += 1
            phase = "recording"
        }
        motion?.begin(in: dir)
        people?.begin(in: dir)
        let depth = depthActive ? DepthLog(folder: dir) : nil
        lock.withLock { depthLog = depth }
        let fl = settings.motion ? FrameLog(folder: dir) : nil
        writes.sync { movieStart = nil }
        frames.sync {
            (takeDir, takeSeconds, writer, start, frameLog) = (dir, seconds, w, .invalid, fl)
            picker = nil
            lock.withLock { (recording, finished) = (true, false) }
        }
        events.write("take", ["phase": "start", "take": takes, "folder": dir.lastPathComponent, "seconds": seconds])
        say("recording \(seconds < 3600 ? "\(seconds) s" : "until stopped"): \(dev.outputWidth)×\(dev.outputHeight) HLG \(movie.codec.label), turned \(rotation)°")
    }

    /// A take of the mosaic: its movie, its layout, and each frame's gain and matrix (MosaicCodec.swift).
    private func beginMosaicTake(_ p: MosaicPacker, in dir: URL, seconds: Int) throws {
        guard let cam = camera else { throw err("the recorder is not open") }
        let controls = startControls(cam)
        if dir != self.dir { try Json.write(Json.encodable(takeSettings(controls)), to: dir.appendingPathComponent("settings.json")) }
        var layout = p.layout
        layout.rotation = rotation
        // The mosaic keeps the frames' own times and the sound; the developed movie plays at this rate.
        let plays = controls.playsAt(settings.fps)
        layout.playbackFps = plays == settings.fps ? nil : plays
        layout.movie = MosaicLayout.movieName(recordedAt: Date())
        lock.withLock { mosaicMovie = layout.movieName }
        try layout.write(dir)
        // Not a picture: no colour is claimed for it, and it is never turned (the layout says how the developed one is).
        let format = MosaicLayout.movieFormat(bitsPerSecond: settings.mosaicBitsPerSecond, audio: movie.audio,
                                              keyFrameSeconds: settings.mosaicKeyFrameSeconds, arrangement: layout.arrangement ?? .planes)
        let w = try HLGMovieWriter(url: layout.movieURL(dir), width: layout.movieWidth, height: layout.movieHeight,
                                   fps: settings.fps, format: format, realTime: true, hlg: false)
        for note in w.notes { say("writer: \(note)") }
        events.write("writer", ["videoSettings": w.videoSettings, "audio": movie.audio.rawValue, "capture": "mosaic"])
        var hw: HLGMovieWriter?
        if let h = frames.sync(execute: { halfDeveloper }) {
            hw = try HLGMovieWriter(url: dir.appendingPathComponent(Self.halfMovieName), width: h.outputWidth, height: h.outputHeight,
                                    fps: settings.fps, format: movie, realTime: true, rotation: rotation, playbackFps: plays)
            for note in hw!.notes { say("half size's writer: \(note)") }
            events.write("writer", ["videoSettings": hw!.videoSettings, "audio": movie.audio.rawValue, "capture": "half beside the mosaic"])
        }
        lock.withLock {
            (halfWritten, halfDrops, halfAudio) = (0, [:], 0)
            (received, developed, written, drops, gpuMs, previewMs, passMs, appendMs) = (0, 0, 0, [:], [], [], [:], [])
            (thermal, gains, audioAppended, audioRefused, lastReport, lastElapsed) = ([:], [], 0, 0, 0, 0)
            (referencesKept, guardStop) = (0, nil)
            takes += 1
            phase = "recording"
        }
        motion?.begin(in: dir)
        people?.begin(in: dir)
        let depth = depthActive ? DepthLog(folder: dir) : nil
        lock.withLock { depthLog = depth }
        let fl = settings.motion ? FrameLog(folder: dir) : nil
        let ml = MosaicFrameLog(take: dir)
        writes.sync { (movieStart, mosaicLog) = (nil, ml) }
        frames.sync {
            (takeDir, takeSeconds, writer, start, frameLog, halfWriter) = (dir, seconds, w, .invalid, fl, hw)
            picker = nil
            lock.withLock { (recording, finished) = (true, false) }
        }
        events.write("take", ["phase": "start", "take": takes, "folder": dir.lastPathComponent, "seconds": seconds, "capture": "mosaic"])
        say("recording \(seconds < 3600 ? "\(seconds) s" : "until stopped"): the mosaic, \(layout.movieWidth)×\(layout.movieHeight) "
            + "\(format.codec.label) at \(settings.mosaicBitsPerSecond / 1_000_000) Mbit/s"
            + (layout.isPicture ? ", as a picture" : "") + ", turned \(rotation)° when developed"
            + (hw == nil ? "" : "; and the half size beside it"))
    }

    /// Whether the take has reached its length (the camera screen then ends it).
    public var takeTimeIsUp: Bool { lock.withLock { recording && finished } }

    /// Stops the take, closes its movie and writes its `stats.json`.
    public func endTake() throws {
        guard let w = frames.sync(execute: { writer }) else { return }
        lock.withLock { finished = true }
        // Let the frames on the GPU land, then close the movie.
        for _ in 0..<200 where lock.withLock({ inFlight }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        writes.sync {}
        refs.sync {}
        let t1 = CACurrentMediaTime()
        do { try w.finish() } catch { say("writer: \(error)") }
        let finishSeconds = CACurrentMediaTime() - t1
        say(String(format: "movie closed in %.2f s (%@)", finishSeconds, w.status))
        var halfInfo: [String: Any]?
        if let hw = frames.sync(execute: { () -> HLGMovieWriter? in defer { halfWriter = nil }; return halfWriter }) {
            do { try hw.finish() } catch { say("half size's writer: \(error)") }
            let folder = frames.sync { takeDir }
            halfInfo = lock.withLock { ["written": halfWritten, "dropped": halfDrops, "audioAppended": halfAudio] }
            halfInfo?["movie"] = MovieInfo.describe(folder.appendingPathComponent(Self.halfMovieName))
            halfInfo?["developer"] = frames.sync { halfDeveloper?.settings } ?? [:]
            say("the half size beside it: \(halfInfo?["written"] ?? 0) frames written, dropped \(halfInfo?["dropped"] ?? [:]) (\(hw.status))")
        }
        let (folder, fl) = frames.sync { () -> (URL, FrameLog?) in
            defer { frameLog = nil }
            return (takeDir, frameLog)
        }
        var sidecars: [String: Any] = [:]
        if let fl {
            sidecars = ["frames": fl.close(), "motion": motion?.end() ?? [:], "people": people?.end() ?? [:], "intrinsics": intrinsicsDelivered,
                        "movieStart": writes.sync { movieStart } ?? NSNull()]
        }
        if let halfInfo { sidecars["halfBeside"] = halfInfo }
        if let n = writes.sync(execute: { () -> Int? in
            defer { mosaicLog = nil }
            mosaicLog?.close()
            return mosaicLog?.count
        }) {
            sidecars["mosaicFrames"] = n
        }
        if let depth = lock.withLock({ () -> DepthLog? in
            defer { depthLog = nil }
            return depthLog
        }) {
            // Closed on the queue that writes it, after the map it may be writing.
            sidecars["depth"] = depthQueue.sync { depth.close() }
        }
        let info = MovieInfo.describe(folder.appendingPathComponent(movieName))
        events.write("movie", info)
        try writeStats(to: folder, movie: info, finishSeconds: finishSeconds, sidecars: sidecars)
        frames.sync {
            writer = nil
            lock.withLock { (recording, phase) = (false, cameraScreen ? "standby" : "ready") }
        }
        events.write("take", ["phase": "end", "take": lock.withLock { takes }])
        events.flush()
        // Between takes the camera screen shows the scene as the camera sees it, white balance included.
        if cameraScreen { cameraControl?.endTake() }
    }

    /// The capture session, for the camera's own preview.
    public var captureSession: AVCaptureSession { session }

    /// The camera's own preview of the camera that records. With several cameras in the session, the layer is told
    /// which one to show.
    public func previewLayer() -> AVCaptureVideoPreviewLayer {
        guard session is AVCaptureMultiCamSession else { return AVCaptureVideoPreviewLayer(session: session) }
        let layer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        if let cam = camera, let input = session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: { $0.device == cam }),
           let port = input.ports(for: .video, sourceDeviceType: cam.deviceType, sourceDevicePosition: cam.position).first {
            let c = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
            session.beginConfiguration()
            if session.canAddConnection(c) { session.addConnection(c) }
            Raised.tried("the camera did not take the picture's layer", say) { session.commitConfiguration() }
        }
        return layer
    }

    // MARK: Depth

    /// What recording the LiDAR scanner's depth beside `cam`'s frames takes, or why this phone cannot.
    private func lidarPlan(beside cam: AVCaptureDevice, raw: [AVCaptureDevice.Format]) throws -> LidarPlan {
        guard AVCaptureMultiCamSession.isMultiCamSupported else { throw err("this phone runs one camera at a time") }
        guard let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) else {
            throw err("no LiDAR camera on this phone")
        }
        guard raw.contains(where: \.isMultiCamSupported) else {
            throw err("no 'btp2' format of the \(settings.camera.label) camera may run beside another camera")
        }
        let sets = AVCaptureDevice.DiscoverySession(deviceTypes: [cam.deviceType, .builtInLiDARDepthCamera], mediaType: .video, position: .back)
            .supportedMultiCamDeviceSets
        guard sets.contains(where: { $0.contains(cam) && $0.contains(lidar) }) else {
            throw err("the \(settings.camera.label) camera and the LiDAR camera do not run together on this phone "
                      + "(the LiDAR camera sees through the main camera's lens: try another camera)")
        }
        let rate = settings.depthFps > 0 ? settings.depthFps : settings.fps
        func area(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width * d.height
        }
        func holds(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
            f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(rate) && $0.minFrameRate <= Double(rate) }
        }
        // The camera's smallest picture that comes with depth: only the depth is kept.
        let formats = lidar.formats.filter { $0.isMultiCamSupported && !$0.supportedDepthDataFormats.isEmpty && holds($0, rate) }
        guard let format = formats.min(by: { area($0) < area($1) }) else {
            throw err("no format of the LiDAR camera gives depth \(rate) times a second beside another camera")
        }
        // Its largest map, in 16-bit floats if it has them (any other type is converted as it is written).
        let depths = format.supportedDepthDataFormats
        let float16 = depths.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16 }
        guard let depth = (float16.isEmpty ? depths : float16).max(by: { area($0) < area($1) }) else { throw err("the LiDAR camera's format has no depth") }
        return LidarPlan(device: lidar, format: format, depth: depth, fps: rate)
    }

    /// Adds the LiDAR camera and its depth output to the session being configured; on any refusal, takes them out
    /// again and says why.
    private func addLidar(_ plan: LidarPlan) throws {
        let input = try AVCaptureDeviceInput(device: plan.device)
        guard session.canAddInput(input) else { throw err("the session refuses the LiDAR camera") }
        session.addInputWithNoConnections(input)
        do {
            guard session.canAddOutput(depthOut) else { throw err("the session refuses the depth output") }
            session.addOutputWithNoConnections(depthOut)
            guard let port = input.ports(for: .depthData, sourceDeviceType: plan.device.deviceType, sourceDevicePosition: plan.device.position).first else {
                throw err("the LiDAR camera has no depth port")
            }
            let c = AVCaptureConnection(inputPorts: [port], output: depthOut)
            guard session.canAddConnection(c) else { throw err("the session refuses the depth connection") }
            session.addConnection(c)
            try plan.device.lockForConfiguration()
            try? plan.device.takeFormat(say) {
                plan.device.activeFormat = plan.format
                plan.device.activeDepthDataFormat = plan.depth
            }
            let each = CMTime(value: 1, timescale: CMTimeScale(plan.fps))
            plan.device.activeVideoMinFrameDuration = each
            plan.device.activeVideoMaxFrameDuration = each
            if plan.depth.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(plan.fps) && Double(plan.fps) <= $0.maxFrameRate }) {
                plan.device.activeDepthDataMinFrameDuration = each
            }
            plan.device.unlockForConfiguration()
            depthOut.isFilteringEnabled = settings.depthFiltered
            depthOut.alwaysDiscardsLateDepthData = true
            depthOut.setDelegate(self, callbackQueue: depthQueue)
        } catch {
            if session.outputs.contains(depthOut) { session.removeOutput(depthOut) }
            session.removeInput(input)
            throw error
        }
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        let log = lock.withLock { () -> DepthLog? in
            depthReceived += 1
            return recording && !finished ? depthLog : nil
        }
        log?.write(depthData, t: CMTimeGetSeconds(timestamp))
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didDrop depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection,
                         reason: AVCaptureOutput.DataDroppedReason) {
        lock.withLock { depthDropped += 1 }
    }

    /// With the system's noise reduction refused (the settings): switches off what this iOS lets an app switch off
    /// between the sensor and the frames, and says what it found, for the log. Called with the camera locked for
    /// configuration, its format set.
    private func refuseProcessing(_ cam: AVCaptureDevice, _ format: AVCaptureDevice.Format) -> [String: String] {
        var note: [String: String] = [:]
        // The low-light boost: more gain, and frames merged, in the dark.
        if cam.isLowLightBoostSupported {
            cam.automaticallyEnablesLowLightBoostWhenAvailable = false
            note["lowLightBoost"] = "offered; no longer switched on by the system"
        } else {
            note["lowLightBoost"] = "not offered"
        }
        // Video HDR: two exposures merged in each frame.
        if format.isVideoHDRSupported {
            cam.automaticallyAdjustsVideoHDREnabled = false
            cam.isVideoHDREnabled = false
            note["videoHDR"] = "offered; off"
        } else {
            note["videoHDR"] = "not offered for this format"
        }
        return note
    }

    /// The system's noise reduction for video in low light on the frames' connection: what it is and, with
    /// `refuse`, switched off. It came with iOS 27 (AVCaptureConnection's `isLowLightVideoNoiseReductionSupported`,
    /// `automaticallyEnablesLowLightVideoNoiseReduction` and `isLowLightVideoNoiseReductionEnabled`); the names are
    /// asked of the object itself, so that the app builds and runs against an iOS without them.
    private func noiseReduction(_ c: AVCaptureConnection, refuse: Bool) -> String {
        guard c.responds(to: NSSelectorFromString("isLowLightVideoNoiseReductionSupported")) else { return "no switch in this iOS (it came with iOS 27)" }
        guard (c.value(forKey: "lowLightVideoNoiseReductionSupported") as? Bool) == true else { return "not offered for these frames" }
        let on = (c.value(forKey: "lowLightVideoNoiseReductionEnabled") as? Bool) == true
        let automatic = (c.value(forKey: "automaticallyEnablesLowLightVideoNoiseReduction") as? Bool) == true
        let was = "offered; \(on ? "on" : "off")\(automatic ? ", switched by the system" : "")"
        guard refuse else { return was }
        guard c.responds(to: NSSelectorFromString("setAutomaticallyEnablesLowLightVideoNoiseReduction:")),
              c.responds(to: NSSelectorFromString("setLowLightVideoNoiseReductionEnabled:")) else { return was + "; no switch this app knows" }
        // In this order: switching it off while the system may still switch it on raises an exception.
        c.setValue(false, forKey: "automaticallyEnablesLowLightVideoNoiseReduction")
        c.setValue(false, forKey: "lowLightVideoNoiseReductionEnabled")
        return was + "; now off, and no longer switched by the system"
    }

    /// The LiDAR's depth before the frames, where it cannot be recorded beside them: two seconds of the LiDAR camera
    /// alone (DepthPass.swift), in the run's `depth-before/`, before the session opens.
    private func depthBefore() {
        let folder = dir.appendingPathComponent("depth-before")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stats = try DepthPass.run(to: folder, seconds: 2, filtered: settings.depthFiltered, say: say)
            depthBeforeMaps = (stats["maps"] as? Int) ?? 0
            events.write("depthBefore", stats)
        } catch {
            say("depth before the frames: \((error as NSError).localizedDescription)")
            events.write("depthBefore", ["failed": (error as NSError).localizedDescription])
        }
    }

    /// Writes what the event log holds so far (the app may be stopped before it closes).
    public func flushLog() { events.flush() }

    /// A camera that failed to open after its session had started: nobody else would stop it.
    public func abandon() {
        if session.isRunning { close() }
        hold = nil
    }

    /// Ends the session: the camera, the log, and everything held on the GPU.
    public func close() {
        telemetry?.stop()
        events.close()
        release()
    }

    /// A take begins: the controls as they are now, the camera's own white balance held for it, and how it is turned:
    /// the frames come as the sensor reads them (RAW is never rotated), so how the phone is held goes in the track,
    /// as the Camera app does it, fixed for the take, unless the controls fix it.
    private func startControls(_ cam: AVCaptureDevice) -> CameraControls {
        let controls = cameraControl?.current ?? settings.controls
        cameraControl?.beginTake()
        if controls.orientation >= 0 {
            rotation = controls.orientation % 360
        } else {
            let upright = AVCaptureDevice.RotationCoordinator(device: cam, previewLayer: nil).videoRotationAngleForHorizonLevelCapture
            rotation = (Int(upright.rounded()) % 360 + 360) % 360
        }
        return controls
    }

    /// The settings a take was recorded with: the controls as they were when it began.
    private func takeSettings(_ controls: CameraControls) -> RecordSettings {
        var s = settings
        s.controls = controls
        return s
    }

    // MARK: The camera screen's controls

    /// The exposure compensation the camera allows, in stops.
    public var biasRange: ClosedRange<Float> { cameraControl?.biasRange ?? -2...2 }

    /// Focus and expose at `point` (0 to 1 across and down the frame as the sensor reads it), and keep doing so there;
    /// with `hold`, then hold the exposure where it settles (the focus has its own lock).
    /// Not `exposing`: the focus alone.
    public func focus(at point: CGPoint, hold: Bool = false, exposing: Bool = true) {
        cameraControl?.focus(at: Self.sensorPoint(point, framesStand: outputSize.width < outputSize.height), inFrame: point, hold: hold, exposing: exposing)
    }

    /// A place in the frame as it comes, as the camera wants it: across and down its sensor lying, the phone's top to
    /// the left. Every camera's frames are that but the front one's, which stand, upright with the phone upright
    /// (FrameShape.swift): a lying frame turned a quarter clockwise, so its place across is the sensor's place down
    /// from the other side. Reasoned from how iOS turns a front camera's lying frames; not yet tried on the phone.
    static func sensorPoint(_ p: CGPoint, framesStand: Bool) -> CGPoint {
        framesStand ? CGPoint(x: p.y, y: 1 - p.x) : p
    }

    /// Where the lens is now, and whether the camera is still looking for the focus; nil until it is open.
    public var lens: (position: Float, moving: Bool)? { cameraControl?.lens }

    public func setBias(_ stops: Float) { cameraControl?.setBias(stops) }

    /// Told that Camera Control moved the compensation, or the lens, which the screen's controls then set (HardwareButton.swift). Set
    /// before `open`: without them there is no such control.
    public var onBias: (@Sendable (Float) -> Void)?
    public var onLens: (@Sendable (Float) -> Void)?
    private var button: HardwareButton?

    /// The shutter, ISO, white balance, focus, and how the next take is turned and plays.
    public func setControls(_ c: CameraControls) { cameraControl?.apply(c) }

    /// The camera's white balance now, as a colour temperature and tint.
    public func whiteBalanceNow() -> (kelvin: Int, tint: Int)? { cameraControl?.whiteBalanceNow() }

    public func setWaveform(_ mode: LivePreview.WaveformMode) {
        frames.async { [self] in
            preview?.mode = mode
            monitor?.mode = mode
        }
        events.write("control", ["waveform": mode.rawValue])
    }

    // On the sound's queue.
    private let steady = SteadySound()
    private var silence = SilenceWatch()
    /// An external microphone is recorded: its silence is told (`onSilence`). Under `lock`.
    private var externalMicrophone = false
    /// The camera and the microphone after iOS had them (Settling.swift), under `lock`; and what watches for that.
    private var settling = Settling()
    private var soundSettling = SoundSettling()
    private var lastChannels = 2
    private var interruptions: [NSObjectProtocol] = []

    /// Control Centre, a call, another app: iOS takes the camera and gives it back at its own exposure.
    private func watchInterruptions() {
        let center = NotificationCenter.default
        interruptions = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.cameraControl?.remember() },
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                lock.withLock {
                    self.settling.interrupted(at: CACurrentMediaTime())
                    self.soundSettling.interrupted()
                }
                cameraControl?.taken()
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                guard let self else { return }
                lock.withLock { self.soundSettling.givenBack(at: CACurrentMediaTime()) }
            },
        ]
    }
    private var microphoneChanges: [[String: Any]] = []

    /// The external microphone has gone silent (true), or is heard again; from the sound's queue.
    public var onSilence: ((Bool) -> Void)?

    public func recordsExternal(_ on: Bool) {
        lock.withLock { externalMicrophone = on }
        sound.async { [self] in silence.reset() }
    }

    private func listenForSilence(_ sb: CMSampleBuffer) {
        guard lock.withLock({ externalMicrophone }), let peak = SteadySound.peak(sb) else { return }
        let was = silence.gone
        let gone = silence.hear(peak: peak, seconds: CMSampleBufferGetDuration(sb).seconds)
        if gone { onSilence?(true) } else if was, !silence.gone { onSilence?(false) }
    }

    /// A change of microphone during a take, for its record.
    public func note(microphone from: String, to: String, why: String) {
        let e: [String: Any] = ["from": from, "to": to, "why": why, "hostTime": CACurrentMediaTime()]
        lock.withLock { microphoneChanges.append(e) }
        events.write("microphone", e)
        say("sound: \(from) \(why): recording \(to)")
    }

    /// The sound in headphones and the microphone recorded (SoundMonitor.swift): the camera screen's, set before `open`.
    public var soundMonitor: SoundMonitor?

    /// The microphone's level now, a pair a channel: its mean and its peak held, in dB under full scale.
    public func audioLevels() -> [(average: Float, peak: Float)] {
        let all = audio.connection(with: .audio)?.audioChannels.map { ($0.averagePowerLevel, $0.peakHoldLevel) } ?? []
        return lock.withLock {
            // As many bars as there were, and nothing on them.
            guard let shown = soundSettling.shown(all, at: CACurrentMediaTime()) else { return Array(repeating: (-120, -120), count: lastChannels) }
            if !shown.isEmpty { lastChannels = shown.count }
            return shown
        }
    }

    /// Whether the preview counts and draws its waveforms, from the next frame.
    public func setWaveforms(_ on: Bool) {
        frames.async { [self] in
            preview?.waveforms = on
            monitor?.waveforms = on
        }
        events.write("control", ["waveforms": on])
    }

    /// How the monitor shows the frame, and what covers it.
    public func setMonitor(look: SensorMonitor.Look, overlay: SensorMonitor.Overlay) {
        frames.async { [self] in
            monitor?.look = look
            monitor?.overlay = overlay
        }
        events.write("control", ["monitor": ["look": look.rawValue, "overlay": overlay.rawValue]])
    }

    /// What the camera screen shows of the recorder's state.
    public struct Status {
        public var phase = "setup"
        public var take = 0
        public var elapsed = 0.0
        public var received = 0, developed = 0, written = 0, dropped = 0
        public var gpuMs = 0.0, previewMs = 0.0, busyPercent = 0.0
        public var iso: Float = 0, exposureMs = 0.0, bias: Float = 0
        /// The meter's offset from its target, in stops; the white balance now, and the lens.
        public var offset: Float = 0, kelvin: Float = 0, tint: Float = 0, lensPosition: Float = 0
        public var exposureHeld = false
        /// The exposure held by a long press on the picture.
        public var exposurePressed = false
        /// Bytes free where the takes go (-1 unknown), and why the last take stopped itself, if it did.
        public var freeBytes = -1
        public var stopped: String?
        public var whiteBalanceLocked = false
        /// The focus locked, or set by hand.
        public var held = false
        /// The light: the camera has one, the phone allows it now, how bright it is.
        public var hasLight = false, lightAllowed = false, light: Float = 0
        /// The nearest the lens focuses, in centimetres; 0 unknown.
        public var nearest = 0
        /// The monitor's figures for the last frame it showed, while it shows, and where middle grey falls as the
        /// develop will show it, in stops under the sensor's clip.
        public var exposure: SensorMonitor.Figures?
        public var greyStops: Float?
    }

    public func status() -> Status {
        var s = lock.withLock { () -> Status in
            func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
            var s = Status()
            (s.phase, s.take, s.elapsed) = (phase, takes, lastElapsed)
            (s.received, s.developed, s.written) = (received, developed, written)
            s.dropped = drops.values.reduce(0, +)
            (s.gpuMs, s.previewMs, s.busyPercent) = (mean(recentGpuMs), mean(recentPreviewMs), busyPercent)
            (s.freeBytes, s.stopped) = (freeBytes, guardStop)
            (s.exposure, s.greyStops) = (monitorFigures, monitorGrey)
            return s
        }
        if let r = cameraControl?.reading() {
            (s.iso, s.exposureMs, s.bias, s.offset) = (r.iso, r.exposureSeconds * 1000, r.bias, r.offset)
            (s.kelvin, s.tint, s.lensPosition) = (r.kelvin, r.tint, r.lensPosition)
            (s.whiteBalanceLocked, s.held, s.exposureHeld, s.exposurePressed) = (r.whiteBalanceHeld, r.focusHeld, r.exposureHeld, r.exposurePressed)
            (s.hasLight, s.lightAllowed, s.light) = (r.hasLight, r.lightAllowed, r.light)
            s.nearest = r.nearest
        }
        return s
    }

    // MARK: Teardown and the tick

    /// Lets go of the camera and of everything a take holds on the GPU, whoever still holds the recorder: the sweeps
    /// of 2026-12-09 lost about 280 MB a take (the kernels and the developer's textures) until the phone ran out.
    private func release() {
        interruptions.forEach(NotificationCenter.default.removeObserver)
        interruptions = []
        cameraControl?.stop()
        motion?.stop()
        motion = nil
        _ = people?.end()
        people = nil
        let began = CACurrentMediaTime()
        session.stopRunning()
        say(String(format: "camera: the session stopped in %.0f ms", (CACurrentMediaTime() - began) * 1000))
        hold = nil
        video.setSampleBufferDelegate(nil, queue: nil)
        audio.setSampleBufferDelegate(nil, queue: nil)
        depthOut.setDelegate(nil, callbackQueue: nil)
        lock.withLock { depthLog = nil }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        Raised.tried("the camera was not let go of", say) { session.commitConfiguration() }
        frames.sync {
            (developer, packer, writer, sample, latest, preview, standby) = (nil, nil, nil, nil, nil, nil, [])
            (halfDeveloper, halfWriter, monitor) = (nil, nil, nil)
        }
        writes.sync {}
        for _ in 0..<100 where lock.withLock({ previewsInFlight }) > 0 { Thread.sleep(forTimeInterval: 0.01) }
        onPreview = nil
        screenStats = nil
        kernels = nil
        telemetry = nil
        camera = nil
    }

    /// Stops the take, as its length does, when storage or the battery is about to run out.
    private func guardTake() {
        let free = Telemetry.freeDisk(dir)
        let (battery, state) = onMain { (UIDevice.current.batteryLevel, UIDevice.current.batteryState) }
        var why: String?
        if free >= 0, free < Recorder.reserveBytes { why = "storage" }
        if battery >= 0, battery < 0.05, state == .unplugged { why = "battery" }
        let stop = lock.withLock { () -> Bool in
            freeBytes = free
            guard let why, recording, !finished else { return false }
            (finished, guardStop) = (true, why)
            return true
        }
        guard stop, let why else { return }
        done.signal()
        events.write("guard", ["stop": why, "freeDiskGB": Double(free) / 1e9, "battery": battery])
        say(why == "storage" ? "less than 2 GB left: the take stops here" : "the battery is nearly empty: the take stops here")
    }

    /// The recorder's state for the once-a-second tick.
    private func tickState() -> [String: Any] {
        guardTake()
        let now = CACurrentMediaTime()
        var f: [String: Any] = lock.withLock {
            // How much of the last second the GPU spent on this app's frames, the develop's and the preview's: the
            // union of their spans, and their sum (over 100 % when they overlap).
            let window = max(now - lastTick, 1e-3)
            var union = 0.0, sum = 0.0, end = lastTick
            for (a, b) in busySpans.sorted(by: { $0.0 < $1.0 }) {
                let (a, b) = (max(a, lastTick), min(b, now))
                guard b > a else { continue }
                sum += b - a
                if b > end {
                    union += b - max(a, end)
                    end = b
                }
            }
            busyPercent = union / window * 100
            let spanPercent = sum / window * 100
            busySpans.removeAll(keepingCapacity: true)
            lastTick = now
            return ["phase": phase, "gpuSpanSumPercent": spanPercent.rounded(), "received": received, "developed": developed, "written": written, "inFlight": inFlight, "drops": drops,
                    "audioAppended": audioAppended, "audioRefused": audioRefused, "gpuMsLast": gpuMs.last ?? recentGpuMs.last ?? 0,
                    "appendMsLast": appendMs.last ?? 0, "gpuBusyPercent": busyPercent.rounded(),
                    "standbyDeveloped": standbyDeveloped, "standbyDrops": standbyDrops,
                    "previews": ["done": previewsDone, "skipped": previewsSkipped, "msLast": recentPreviewMs.last ?? 0],
                    "whiteBalanceLocked": cameraControl?.reading().whiteBalanceHeld ?? false, "depthMaps": ["received": depthReceived, "dropped": depthDropped]]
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
            // The camera's own heat ladder, beside the phone's thermal state: at "shutdown" the system stops the
            // capture, so a recorder built for the worst case has to see it coming.
            let pressure = cam.systemPressureState
            var factors: [String] = []
            if pressure.factors.contains(.systemTemperature) { factors.append("systemTemperature") }
            if pressure.factors.contains(.peakPower) { factors.append("peakPower") }
            if pressure.factors.contains(.depthModuleTemperature) { factors.append("depthModuleTemperature") }
            if pressure.factors.contains(.cameraTemperature) { factors.append("cameraTemperature") }
            f["pressure"] = ["level": pressure.level.rawValue, "factors": factors]
        }
        if let screen = screenStats?() { f["screen"] = screen }
        if let m = lock.withLock({ monitorFigures }) {
            f["monitor"] = ["clippedPercent": (m.clipped * 1e5).rounded() / 1e3, "nearPercent": (m.near * 1e5).rounded() / 1e3,
                            "darkPercent": (m.dark * 1e3).rounded() / 10]
        }
        return f
    }

    // MARK: Frames

    public func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audio {
            soundMonitor?.hear(sb)
            listenForSilence(sb)
            if let peak = SteadySound.peak(sb) {
                lock.withLock { soundSettling.hear(peak: 20 * log10(max(peak, 1e-6)), at: CACurrentMediaTime()) }
            }
            guard lock.withLock({ recording && !finished }) else { return }
            // As the take's sound began, whatever the microphone now (SteadySound).
            for whole in steady.take(sb) {
                writes.async { [self] in
                    if halfWriter?.appendAudio(whole) == true { lock.withLock { halfAudio += 1 } }
                    guard let ok = writer?.appendAudio(whole) else { return }
                    lock.withLock { if ok { audioAppended += 1 } else { audioRefused += 1 } }
                }
            }
            return
        }
        let arrive = CACurrentMediaTime()
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        // Given back by iOS, and not yet at the exposure held: let go, from the picture and from the take.
        let answer = lock.withLock { settling.frame(at: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))) }
        if answer != .show {
            if case .restore(let number) = answer {
                cameraControl?.restore { [weak self] t in
                    guard let self else { return }
                    lock.withLock { self.settling.settled(from: t, for: number) }
                    events.write("control", ["settledFrom": events.time(t)])
                }
            }
            let recording = lock.withLock { () -> Bool in
                let take = self.recording && !finished
                if take { drops["settling", default: 0] += 1 } else { standbyDrops["settling", default: 0] += 1 }
                return take
            }
            if recording, let fl = frameLog {
                fl.write(FrameLog.Info(n: nil, t: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), attachments: [:], lens: nil,
                                       intrinsics: nil), status: "settling")
            }
            return
        }
        // Not yet of the shape asked for (FrameShape.swift): let go, for a moment.
        let (wide, high) = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb))
        let shaped = lock.withLock { () -> (taken: Bool, said: Bool) in
            let taken = shapeWait.takes(width: wide, height: high, wanted: captureSize,
                                        at: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)))
            let say = !shapeSaid && (!taken || wide != Int(captureSize.width) || high != Int(captureSize.height) || settings.camera == .front)
            if say { shapeSaid = true }
            return (taken, say)
        }
        if shaped.said {
            let note = frameFacts(camera, video.connection(with: .video), pb) + (shaped.taken ? "; taken as it is" : "; let go")
            events.write("frameShape", ["note": note])
            say("camera: \(note)")
        }
        guard shaped.taken else { return }
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        var info: Btp2Frame?
        do {
            info = try Btp2Frame(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(pb), attachments: attachments)
        } catch {
            // Said once, and given as the reason if no frame is ever taken (the telephoto's Bayer pattern, 2026-12-27:
            // the run's events ended without a word of why).
            if refusedFrame == nil {
                refusedFrame = "\(error)"
                events.write("frameRefused", ["why": "\(error)"])
            }
        }
        if let info {
            if latest == nil, info.sensorPattern != 3 {
                events.write("sensor", ["pattern": info.sensorPattern, "readAs": "BGGR", "fromRow": info.firstRow,
                                        "redAndBlueChangedOver": Btp2Frame.reading(pattern: info.sensorPattern)?.turned ?? false])
            }
            latest = info
            meterSpot(pb, info)
            if keepSample { sample = (info, pb) }
        }
        var take = lock.withLock { recording && !finished }
        // Of a slow take, the frames its rate asks for; the camera's others are for the screen alone, as between takes.
        if take, SlowRate(fps: settings.fps).applies {
            let rate = lock.withLock { cameraRate }
            if picker == nil { picker = FramePicker(fps: settings.fps) }
            take = picker?.takes(at: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), rate: rate) ?? true
        }
        // The monitor: between takes on its own, during one after the take's own work.
        let monitorWords = monitor != nil ? info.flatMap { wordsTexture(pb, $0) } : nil
        guard developer != nil || packer != nil, take || preview != nil else {
            if let monitor, let info, let monitorWords { encodeMonitor(monitor, words: monitorWords, frame: info, camera: pb, take: false) }
            return
        }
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
                thermal[Phone.thermal, default: 0] += 1
                if let info { gains.append(info.gain) }
                return received - 1
            }
        }
        // For stabilisation later: the frame as it arrived (NLECapture's Motion.swift).
        let fl = take ? frameLog : nil
        let fi = fl.map { _ in
            FrameLog.Info(n: n, t: CMTimeGetSeconds(pts), attachments: attachments, lens: camera?.lensPosition,
                          intrinsics: intrinsicsDelivered ? FrameLog.intrinsics(of: sb) : nil)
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
            if let fl, let fi { fl.write(fi, status: why) }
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
        guard let planes = try? Biplanar.planes(of: out, device: metal) else { return drop("noOutputBuffer") }
        guard let words = monitorWords ?? wordsTexture(pb, info) else { return drop("noInputTexture") }

        // Now and then each pass in a command buffer of its own, to see which slow down as the phone warms.
        frameCount += 1
        var cmds: [MTLCommandBuffer] = []
        var kernelOf: [String] = []
        let split: Bool
        // The half size beside the mosaic: its own buffer, developed in the same command buffer as the packing.
        var halfOut: (writer: HLGMovieWriter, buffer: CVPixelBuffer)?
        if let packer {
            split = false
            guard let c = kernels.queue.makeCommandBuffer() else { return drop("noCommandBuffer") }
            packer.encode(c, words: words, luma: planes.luma, chroma: planes.chroma)
            if take, let h = halfDeveloper, let hw = halfWriter {
                func halfDrop(_ why: String) { lock.withLock { halfDrops[why, default: 0] += 1 } }
                if !hw.isReady {
                    halfDrop("encoderBusy")
                } else if let b = try? hw.makeBuffer(), let hp = try? Biplanar.planes(of: b, device: metal) {
                    h.frame = info
                    h.encode(c, .btp2(words), luma: hp.luma, chroma: hp.chroma)
                    halfOut = (hw, b)
                } else {
                    halfDrop("noOutputBuffer")
                }
            }
            cmds.append(c)
        } else if let dev = developer, settings.passTimingEvery > 0, frameCount % settings.passTimingEvery == 0 {
            split = true
            dev.frame = info
            for p in dev.passes(.btp2(words), luma: planes.luma, chroma: planes.chroma) {
                guard let c = kernels.queue.makeCommandBuffer(), let e = c.makeComputeCommandEncoder() else { return drop("noCommandBuffer") }
                dev.encode(p, e)
                e.endEncoding()
                cmds.append(c)
                kernelOf.append(p.kernel)
            }
        } else if let dev = developer {
            split = false
            dev.frame = info
            guard let c = kernels.queue.makeCommandBuffer() else { return drop("noCommandBuffer") }
            dev.encode(c, .btp2(words), luma: planes.luma, chroma: planes.chroma)
            cmds.append(c)
        } else {
            return drop("noDeveloper")
        }
        guard let last = cmds.last else { return drop("noCommandBuffer") }
        // A kernel that could not be built encoded nothing: the frame is dropped, and why said once.
        if let failure = kernels.firstFailure {
            if !kernelFailureSaid {
                kernelFailureSaid = true
                say("\(failure)")
                events.write("kernel", ["kernel": failure.kernel, "error": failure.reason])
            }
            return drop("noKernel")
        }
        // A reference frame for the quality check: the camera's own, kept once the movie has the frame.
        let reference = take && packer != nil && settings.referenceEvery > 0 && n % settings.referenceEvery == 0 ? takeDir : nil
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
                for b in cmds { busySpans.append((b.gpuStartTime, b.gpuEndTime)) }
                if ok {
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
            if !ok, let fl, let fi { fl.write(fi, status: "gpuError") }
            if !ok, halfOut != nil { lock.withLock { halfDrops["gpuError", default: 0] += 1 } }
            guard ok, let w else { return }
            let landed = CACurrentMediaTime()
            writes.async { [self] in
                // `pb` is held by this closure until the GPU is done with it.
                _ = pb
                let t = CACurrentMediaTime()
                let appended = w.append(out, at: pts)
                let ms = (CACurrentMediaTime() - t) * 1000
                if let (hw, b) = halfOut {
                    let ok = hw.append(b, at: pts)
                    lock.withLock { if ok { halfWritten += 1 } else { halfDrops["appendRefused", default: 0] += 1 } }
                }
                lock.withLock {
                    appendMs.append(ms)
                    if appended { written += 1 } else { drops["appendRefused", default: 0] += 1 }
                }
                // The movie's time starts at its first frame's.
                let at = CMTimeGetSeconds(pts)
                if appended, movieStart == nil { movieStart = at }
                if appended, let ml = mosaicLog { ml.write(MosaicFrame(t: at - (movieStart ?? at), frame: info)) }
                if appended, let reference {
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    let rows = CVPixelBufferGetBaseAddress(pb).map { Data(bytes: $0, count: info.bytesPerRow * info.height) }
                    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
                    let t = at - (movieStart ?? at)
                    if let rows {
                        refs.async { [self] in
                            do {
                                try MosaicQuality.write(take: reference, n: n, t: t, frame: info, rows: rows)
                                lock.withLock { referencesKept += 1 }
                            } catch {
                                events.write("reference", ["n": n, "error": "\(error)"])
                            }
                        }
                    }
                }
                if let fl, let fi { fl.write(fi, status: appended ? "written" : "refused", movie: appended ? at - (movieStart ?? at) : nil) }
                if log {
                    var a: [String: Any] = ["n": n, "ok": appended, "ms": ms.rounded3, "waitedMs": ((t - landed) * 1000).rounded3]
                    if !appended { a["writer"] = w.status; a["error"] = "\(w.error.map { "\($0)" } ?? "none")" }
                    events.write("append", a)
                }
            }
        }
        cmds.forEach { $0.commit() }
        if let preview { encodePreview(preview, planes, holding: out, camera: pb, take: take) }
        if let monitor { encodeMonitor(monitor, words: words, frame: info, camera: pb, take: take) }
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
                busySpans.append((c.gpuStartTime, c.gpuEndTime))
                recentPreviewMs.append(ms)
                if recentPreviewMs.count > 30 { recentPreviewMs.removeFirst() }
                if take { previewMs.append(ms) }
            }
            if ok { onPreview?(slot) }
        }
        cmd.commit()
    }

    /// The monitor's picture, waveforms and figures of the frame as the camera gave it, in a command buffer of its own,
    /// counted as the preview's. Skipped while two are still on the GPU.
    private func encodeMonitor(_ monitor: SensorMonitor, words: MTLTexture, frame: Btp2Frame, camera pb: CVPixelBuffer, take: Bool) {
        guard lock.withLock({ previewsInFlight < 2 }), let cmd = kernels.queue.makeCommandBuffer() else {
            lock.withLock { previewsSkipped += 1 }
            return
        }
        let slot = previewSlot
        previewSlot = (previewSlot + 1) % monitor.images.count
        monitor.encode(cmd, words: words, frame: frame, slot: slot)
        let grey = monitor.greyStops(frame)
        lock.withLock { previewsInFlight += 1 }
        cmd.addCompletedHandler { [self] c in
            // The camera's buffer held until the monitor has read it.
            _ = (pb, words)
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
            let ok = c.status == .completed
            let figures = ok ? monitor.figures(slot: slot) : nil
            lock.withLock {
                previewsInFlight -= 1
                guard ok else { return }
                previewsDone += 1
                busySpans.append((c.gpuStartTime, c.gpuEndTime))
                recentPreviewMs.append(ms)
                if recentPreviewMs.count > 30 { recentPreviewMs.removeFirst() }
                if take { previewMs.append(ms) }
                (monitorFigures, monitorGrey) = (figures, grey)
            }
            if ok { onPreview?(slot) }
        }
        cmd.commit()
    }

    public func captureOutput(_ output: AVCaptureOutput, didDrop sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === video else { return }
        let reason = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        let why = "capture:\(reason ?? "unknown" as CFString)"
        // Of a slow take, one of the camera's frames lost is none of the take's: it keeps the next, a twenty-fourth of a second later.
        let slow = SlowRate(fps: settings.fps).applies
        let take = lock.withLock { () -> Bool in
            let take = recording && !finished && !slow
            if take { drops[why, default: 0] += 1 } else if phase == "standby" { standbyDrops[why, default: 0] += 1 }
            return take
        }
        if take, let fl = frameLog {
            fl.write(FrameLog.Info(n: nil, t: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), attachments: [:], lens: nil,
                                   intrinsics: nil), status: why)
        }
        events.write("drop", ["reason": why, "pts": CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)), "phase": take ? "recording" : "standby"])
    }

    /// The place a tap gave, read on one frame in four (SpotMeter.swift), on the frames' queue.
    private func meterSpot(_ pb: CVPixelBuffer, _ f: Btp2Frame) {
        spotCount &+= 1
        guard spotCount % 4 == 0, let control = cameraControl, let at = control.spotToRead else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let (w, h, row) = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), CVPixelBufferGetBytesPerRow(pb))
        // Only its greens are read: on the one diagonal of each block or on the other, by the sensor's pattern.
        let pattern: [UInt8] = f.sensorPattern == 1 || f.sensorPattern == 2 ? [1, 0, 2, 1] : [2, 1, 1, 0]
        guard let base = CVPixelBufferGetBaseAddress(pb),
              let stops = SpotMeter.stops(UnsafeRawBufferPointer(start: base, count: row * h), width: w, height: h, bytesPerRow: row, pattern: pattern,
                                          black: Double(f.black), white: Double(f.white), at: (Double(at.x), Double(at.y))) else { return }
        control.spotRead(stops)
    }

    /// Times the capture stage's packing on a frame from the camera, before the take.
    private func profilePacker(_ p: MosaicPacker) throws {
        guard let (info, pb) = frames.sync(execute: { () -> (Btp2Frame, CVPixelBuffer)? in sample }), let words = wordsTexture(pb, info) else {
            return say("no frame to profile on")
        }
        let planes = try Biplanar.planes(of: HLG.makeBuffer(width: p.layout.movieWidth, height: p.layout.movieHeight, chroma: p.layout.movieChroma),
                                         device: metal)
        var ms: [Double] = []
        for _ in 0..<6 {
            guard let cmd = kernels.queue.makeCommandBuffer() else { throw err("no command buffer") }
            p.encode(cmd, words: words, luma: planes.luma, chroma: planes.chroma)
            cmd.commit()
            cmd.waitUntilCompleted()
            if let e = cmd.error { throw err("GPU: \(e)") }
            ms.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
        }
        ms.removeFirst() // the first pays for setting up
        let mean = ms.reduce(0, +) / Double(ms.count)
        lock.withLock { (surfaceBound, copied) = (0, 0) }
        events.write("profile", ["capture": "mosaic", "packMs": ms, "meanMs": mean])
        say(String(format: "packing a frame takes %.2f ms on the GPU (slowest %.2f)", mean, ms.max() ?? 0))
    }

    /// Times the developer on a frame from the camera, while the camera runs, before the take.
    private func profileDeveloper(_ dev: RawDeveloper, chroma: Chroma) throws {
        guard let (info, pb) = frames.sync(execute: { () -> (Btp2Frame, CVPixelBuffer)? in sample }),
              info.developedSize == dev.frame.developedSize, let words = wordsTexture(pb, info) else {
            return say("no frame to profile on")
        }
        dev.frame = info
        let planes = try Biplanar.planes(of: HLG.makeBuffer(width: dev.outputWidth, height: dev.outputHeight, chroma: chroma), device: metal)
        let p = try dev.profile(.btp2(words), luma: planes.luma, chroma: planes.chroma)
        lock.withLock { (profile, surfaceBound, copied) = (p, 0, 0) }
        events.write("profile", ["settings": dev.settings, "profile": p.json])
        say(String(format: "a frame takes %.1f ms on the GPU (slowest %.1f); pass by pass:", p.frameMs, p.frameMaxMs))
        say(p.kernels.map { String(format: "%@ %.2f", $0.name, $0.ms) }.joined(separator: ", "))
        guard settings.profileOthers else { return }
        // The other settings are the full size's; the half size has none to compare.
        guard dev.size == .full else { return say("the other settings are not profiled at half size") }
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
        // A frame read from its second row (`Btp2Frame.firstRow`) is copied: a surface is bound whole.
        if f.firstRow == 0, let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue(),
           let t = metal.makeTexture(descriptor: d, iosurface: surface, plane: 0) {
            lock.withLock { surfaceBound += 1 }
            return t
        }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb), let t = metal.makeTexture(descriptor: d) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(pb)
        t.replace(region: MTLRegionMake2D(0, 0, f.wordsPerRow, f.height), mipmapLevel: 0, withBytes: base + f.firstRow * row, bytesPerRow: row)
        lock.withLock { copied += 1 }
        return t
    }

    private func writeStats(to folder: URL, movie info: [String: Any], finishSeconds: Double, sidecars: [String: Any] = [:]) throws {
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
                "captureCamera": settings.camera.rawValue,
                "depth": ["asked": settings.depth.rawValue, "recording": depthActive, "why": depthNote ?? "",
                          "mapsInSession": depthReceived, "droppedInSession": depthDropped, "mapsBefore": depthBeforeMaps] as [String: Any],
                "capture": settings.capture.rawValue, "movieName": movieNameLocked, "references": referencesKept,
                "stoppedBy": guardStop ?? "user or length",
                "received": received, "developed": developed, "written": written, "dropped": drops,
                "gpuMs": stats(gpuMs), "appendMs": stats(appendMs), "finishSeconds": finishSeconds,
                "passMs": passMs.mapValues(stats),
                "audio": ["appended": audioAppended, "refused": audioRefused, "microphones": microphoneChanges,
                          "silenceFilled": steady.filled, "converted": steady.converted] as [String: Any],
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
            if cameraScreen {
                out["camera"] = ["take": takes, "session": dir.lastPathComponent, "events": "../events.jsonl",
                                 "preview": settings.shownPreview.rawValue, "waveforms": settings.waveforms]
                out["previewMs"] = stats(previewMs)
            }
            if !sidecars.isEmpty { out["sidecars"] = sidecars }
            return out
        }
        try Json.write(s, to: folder.appendingPathComponent("stats.json"))
        say("received \(s["received"]!), developed \(s["developed"]!), written \(s["written"]!), dropped \(s["dropped"]!)")
        say("GPU ms \(s["gpuMs"]!); append ms \(s["appendMs"]!); thermal \(s["thermalStateFrames"]!); phone \(s["phone"]!)")
    }
}
#endif
#endif
