// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// Photo mode's camera (docs/PHOTO-MODE.md): the same frames as a take, the sensor's whole mosaic as 'btp2', but one
// of them, kept as a DNG. With "three cameras", the main, ultra wide and telephoto cameras run in one multi-camera
// session and the shutter keeps the first frame each gives after it is pressed: the telephoto's is the detailed
// centre, the ultra wide's the context around it. With depth, the LiDAR scanner's map goes inside the main camera's
// DNG, taken the first way this phone allows (`DepthWay`): through the LiDAR camera itself where it gives 'btp2'
// frames, beside the cameras where the phone runs them together, or else alone, just after the frames. What could not
// be done, and why, goes in the shot's notes. The files are written by Still's ShotWriter (plain Swift, tested).

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only
import AVFoundation
import Catching
import CoreMedia
import CoreVideo
import ImageIO
import RawDecode
import RawIngest
import Still

public final class StillCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate,
    @unchecked Sendable {
    public struct Options: Equatable, Sendable {
        /// The ultra wide and telephoto cameras too, at the same moment.
        public var threeCameras: Bool
        /// The LiDAR's depth inside the main camera's DNG.
        public var depth: Bool
        /// The one lens to open in the main camera's place (a panorama's, or a photo's): the ultra wide or the telephoto
        /// alone, without the other cameras; the ultra wide without depth too, for the LiDAR sees the middle quarter of its
        /// picture and no more. Its photo is saved under its own name.
        public var lens: CaptureCamera
        /// For brackets and bursts (`series`): the main camera, or `lens`, alone at its full size and rate, whichever way this phone
        /// gives depth, which is then taken after the last frame.
        public var series: Bool

        public init(threeCameras: Bool = false, depth: Bool = true, lens: CaptureCamera = .main, series: Bool = false) {
            (self.threeCameras, self.depth) = (lens == .main && !series && threeCameras, lens != .ultraWide && lens != .front && depth)
            (self.lens, self.series) = (lens, series)
        }
    }

    /// How the depth is taken, the first of these the phone allows.
    public enum DepthWay: String, Sendable {
        /// The LiDAR camera gives 'btp2' frames itself: frames and depth from one camera, at once.
        case throughLidarCamera
        /// The LiDAR camera runs beside the cameras in the same session.
        case beside
        /// The LiDAR camera alone, just after the frames (the cameras' session stops for it).
        case after
        case none
    }

    /// What it was opened for, or has taken on since (`adopt`).
    public var options: Options { askedGate.withLock { asked } }
    private var asked: Options
    /// Its own, not `lock`: the options are read under that one too.
    private let askedGate = NSLock()
    private let say: (String) -> Void

    // Set by `open`, then only read.
    private var session = AVCaptureSession()
    public private(set) var cameras: [CaptureCamera] = []
    public private(set) var depthWay = DepthWay.none
    public private(set) var notes: [String] = []
    /// What the camera chose when it opened (formats, rates, the session's cost), for each shot's notes.
    private var setup: [String] = []
    private var devices: [CaptureCamera: AVCaptureDevice] = [:]
    /// Each lens's own camera, for where it sits against the main one.
    private var physical: [CaptureCamera: AVCaptureDevice] = [:]
    /// Three cameras through the triple camera: one session, the lens chosen by zoom, one after another.
    private var triple: AVCaptureDevice?
    /// Each lens's zoom factor on the triple camera.
    private var zooms: [CaptureCamera: CGFloat] = [:]
    private var outputs: [ObjectIdentifier: CaptureCamera] = [:]
    private var videoOutputs: [AVCaptureVideoDataOutput] = []
    private let depthOut = AVCaptureDepthDataOutput()
    private var lidar: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var shapeWait = ShapeWait()
    /// Held from the open to the session's stop: the video camera waits for it (CameraHandover.swift).
    private var hold: CameraHandover.Hold?
    /// What shows the session, made before it runs, until the screen takes it (`previewLayer`). Under `lock`.
    private var shownBy: AVCaptureVideoPreviewLayer?
    /// A slow shutter is set up on shorter frames (`expose`); the exposure of the shot where the picture shows another, and how many
    /// stops brighter than its frames the picture is shown for it. Under `lock`.
    private var smoothly = false
    private var unseen: (seconds: Double, iso: Double)?
    private var handLift = 0.0
    private var lowLightShown = false
    /// What a low light photo's picture is shown brighter by, now: on the frames' queue.
    private var lowLift = 0.0
    /// Its screen has gone while it was opening. Under `lock`.
    private var givenUp = false
    private let frames = DispatchQueue(label: "still.frames", qos: .userInitiated)
    /// How the phone turns, read while a map may follow a frame: by it the map is turned back to the frame's view.
    private let motion = MotionLog()

    // Under `lock`.
    private let lock = NSLock()
    private var turns = MotionTrack(capacity: 1500)
    private var pending: Pending?
    private var running = false
    /// Through the triple camera, the lens a shot waits for: its frames, and only its, are kept.
    private var sequenceLens: CaptureCamera?
    /// A long exposure being added up.
    private var stacking: StackRun?
    /// A bracket's or a burst's frames being taken.
    private var seriesRun: SeriesRun?
    /// The camera's own exposure when a hand first took it: what a shutter or an ISO alone keeps the brightness of.
    /// Its light is what the camera aimed at: in the dark it runs short of it (`exposureTargetOffset`, in stops).
    private var ownExposure: (seconds: Double, iso: Float, offset: Float)?
    /// The shutter and the ISO held by hand (`expose`), to be held again after an interruption; under `lock`.
    private var handExposed: (seconds: Double?, iso: Float?)?
    /// The longest frame time before a hand's exposure lengthened it.
    private var ownLongestFrame: CMTime?
    /// A place tapped is being metered, the shutter or the ISO by hand (`meter`), and which tap's it is; under `lock`.
    private var metering = (now: false, tap: 0)
    /// The newest frame a camera handed over: when its exposure began (the host clock) and how long it lasted.
    private var newestFrame: (time: Double, exposureSeconds: Double, iso: Double)?

    /// The cameras shot each alone after the main one, where the phone runs no two 'btp2' cameras together.
    private var lensesAfter: [CaptureCamera] = []

    // Bringing the cameras back (Still's SessionRestart), under `lock`.
    /// The frames handed over since the camera opened, whatever wanted them.
    private var frameCount = 0
    /// The session is stopped on purpose (the depth alone) or being brought back: what it says meanwhile is ours.
    private var reviving = false
    /// Why the cameras are not back, while they are not.
    private var lostReason: String?
    /// What happened to the session between shots (an error, an interruption, a restart), for the next shot's notes.
    private var events: [String] = []
    private var observers: [NSObjectProtocol] = []
    /// The camera's own white as it moved (`watchWhite`), and what the diary last said of it. Under `lock`.
    private var white = WhiteTrace()
    private var whiteSaid: WhiteTrace.Reading?
    private var whiteWatch: NSKeyValueObservation?
    private let revival = DispatchQueue(label: "still.revival", qos: .userInitiated)

    /// Called, from any queue, when the cameras could not be brought back (with why, in plain words) and when they
    /// are back (nil).
    public var onLost: (@Sendable (String?) -> Void)?
    private var shownFrame: (@Sendable (CVPixelBuffer) -> Void)?
    /// Given every frame the camera hands over, on the frames' queue, for the picture on the screen (StillMonitor);
    /// nil: none. Sendable, so that one made on the main thread is not the main thread's own: the print's was, and iOS stopped the app at
    /// its first frame (the owner's phone, 2027-01-02: "The app crashed on two separate attempts to use the printed photos scan").
    public func show(_ frame: (@Sendable (CVPixelBuffer) -> Void)?) { lock.withLock { shownFrame = frame } }
    /// Why the cameras are not running, while they are not.
    public var lost: String? { lock.withLock { lostReason } }

    private struct Pending {
        var after: Double
        var wantsDepth: Bool
        /// Only a frame that shows this exposure, where the picture on the screen has another (`unseen`).
        var asked: (seconds: Double, iso: Double)?
        var frames: [CaptureCamera: ShotWriter.Frame] = [:]
        var depth: ShotWriter.Depth?
        var failures: [String] = []
    }

    /// What makes a single photo's depth better by the photo, as it is written (`ShotWriter.Refine`); nil, nothing.
    private let refineDepth: ShotWriter.Refine?

    public init(options: Options, refineDepth: ShotWriter.Refine? = nil, say: @escaping @Sendable (String) -> Void = { _ in }) {
        asked = options
        self.refineDepth = refineDepth
        self.say = say
    }

    /// The newest frame the camera handed over, whether a shot wanted it or not: when its exposure began (the host
    /// clock, the motion's too) and how long it lasted. The preview shows the same frames, so what is drawn over it
    /// for this frame's moment moves with the picture (the panorama's points: `MotionTrack.shownMoment`).
    public var newest: (time: Double, exposureSeconds: Double)? { lock.withLock { newestFrame.map { ($0.time, $0.exposureSeconds) } } }

    /// The newest frame's exposure: how long it lasted, and its light (seconds × ISO).
    public var newestExposure: (seconds: Double, light: Double)? {
        lock.withLock { newestFrame.map { ($0.exposureSeconds, $0.exposureSeconds * $0.iso) } }
    }

    private func err(_ s: String) -> NSError { NSError(domain: "Tonalite.StillCamera", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    private static let btp2 = fourccCode("btp2")

    private static func area(_ f: AVCaptureDevice.Format) -> Int32 {
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        return d.width * d.height
    }

    /// The slowest frame rate a photo's preview may fall to in the dark, one camera only.
    private static let slowest = 15

    private static func holds(_ f: AVCaptureDevice.Format, _ rate: Int) -> Bool {
        f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(rate) && $0.minFrameRate <= Double(rate) }
    }

    /// The 'btp2' formats of `device`, largest first; only those that may run beside another camera with `multi`.
    private static func rawFormats(_ device: AVCaptureDevice, multi: Bool, depth: Bool = false) -> [AVCaptureDevice.Format] {
        device.formats
            .filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == btp2 }
            .filter { !multi || $0.isMultiCamSupported }
            .filter { !depth || !$0.supportedDepthDataFormats.isEmpty }
            // The largest first; of two as large (the front camera's lying and standing frames), the lying one, as
            // every other camera's frames are and as the picture on the screen takes them (Recorder does the same).
            .sorted { (area($0), width($0)) > (area($1), width($1)) }
    }

    private static func width(_ f: AVCaptureDevice.Format) -> Int32 { CMVideoFormatDescriptionGetDimensions(f.formatDescription).width }

    /// The largest depth map of `format`, in 16-bit floats if it has them.
    private static func largestDepth(_ format: AVCaptureDevice.Format) -> AVCaptureDevice.Format? {
        let all = format.supportedDepthDataFormats
        let float16 = all.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16 }
        return (float16.isEmpty ? all : float16).max { area($0) < area($1) }
    }

    // MARK: Opening

    /// Opens the cameras and starts them. Blocks: call it off the main thread. What fails is let go of here: nobody closes a
    /// camera that never opened, and the next one waited three seconds for it, every time (2026-12-30).
    public func open() throws {
        do { try opened() } catch {
            abandon()
            throw error
        }
    }

    /// The screen that asked for this camera has gone before it opened: it does not start. One that has started by then is
    /// closed by whoever opened it.
    public func giveUp() { lock.withLock { givenUp = true } }

    private func stillWanted() throws {
        if lock.withLock({ givenUp }) { throw err("its screen has gone") }
    }

    private func opened() throws {
        // The camera before this one lets go of its session first. Several at once is what the front camera was opened into
        // on 2026-12-30, and what the framework then raised stopped the app.
        let handed = CameraHandover.waitUntilFree()
        if !handed.free || handed.waited > 0.3 {
            say(String(format: "photo: waited %.1f s for the camera before", handed.waited) + (handed.free ? "" : ", which has not let go"))
        }
        try stillWanted()
        hold = CameraHandover.Hold()
        say("photo: opening, lens \(options.lens.label)" + (options.depth ? ", depth" : "") + (options.threeCameras ? ", three cameras" : "") + (options.series ? ", a series" : ""))
        let asked = DispatchSemaphore(value: 0)
        var allowed = false
        AVCaptureDevice.requestAccess(for: .video) { ok in
            allowed = ok
            asked.signal()
        }
        asked.wait()
        guard allowed else { throw err("camera access refused") }

        var wanted: [CaptureCamera] = [.main]
        if options.threeCameras {
            if AVCaptureMultiCamSession.isMultiCamSupported {
                wanted += [.ultraWide, .telephoto]
            } else {
                notes.append("three cameras: this phone runs one camera at a time")
            }
        }
        var found: [CaptureCamera: AVCaptureDevice] = [:]
        for c in wanted {
            if let d = (c == .main ? options.lens : c).device {
                found[c] = d
            } else {
                notes.append("no \(c.label) camera on this phone")
            }
        }
        guard found[.main] != nil else { throw err("no \(options.lens.label) camera on this phone") }
        wanted = wanted.filter { found[$0] != nil }
        physical = found
        let lidar = options.depth ? AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) : nil
        if options.depth, lidar == nil { notes.append("depth: no LiDAR camera on this phone") }
        self.lidar = lidar

        // The depth's way, the first the phone allows.
        let others = wanted.filter { $0 != .main }.compactMap { found[$0] }
        var way = DepthWay.none
        if let lidar {
            let multi = !others.isEmpty
            if options.series || options.lens != .main {
                way = .after
            } else if !Self.rawFormats(lidar, multi: multi, depth: true).isEmpty, !multi || Self.runTogether([lidar] + others) {
                way = .throughLidarCamera
                found[.main] = lidar
            } else if AVCaptureMultiCamSession.isMultiCamSupported, Self.runTogether(wanted.compactMap { found[$0] } + [lidar]),
                      lidar.formats.contains(where: { $0.isMultiCamSupported && !$0.supportedDepthDataFormats.isEmpty }) {
                way = .beside
            } else {
                way = .after
            }
        }
        if !others.isEmpty, !Self.runTogether(wanted.compactMap { found[$0] }) {
            notes.append("three cameras: the phone does not run them together; the main camera alone")
            wanted = [.main]
        }
        devices = found
        // Three cameras: the triple camera first, if it gives 'btp2' and switches lenses in it.
        if options.threeCameras, let t = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) {
            do {
                try openTriple(t, depth: lidar == nil ? .none : .after)
                return
            } catch {
                notes.append("three cameras through the triple camera: " + (error as NSError).localizedDescription)
                reset()
                triple = nil
                zooms = [:]
                devices = found
            }
        }
        // What the phone refuses, step by step: the three cameras, then the depth beside them.
        var tries: [([CaptureCamera], DepthWay)] = [(wanted, way)]
        if wanted.count > 1 { tries.append(([.main], way)) }
        if way == .beside { tries.append(([.main], .after)) }
        var lastError: Error?
        for (k, attempt) in tries.enumerated() {
            (cameras, depthWay) = attempt
            let multi = cameras.count > 1 || depthWay == .beside
            do {
                do { try configure(multi: multi) } catch let e as Refusal {
                    // Once more, from nothing: what the framework raised against a session has not come back in the next one.
                    say("photo: a second try, after what the camera raised")
                    reset()
                    try configure(multi: multi)
                }
                lastError = nil
                break
            } catch {
                lastError = error
                if k + 1 < tries.count {
                    notes.append("\(cameras.map(\.label).joined(separator: ", ")), depth \(depthWay.rawValue): "
                                 + (error as NSError).localizedDescription)
                }
                reset()
            }
        }
        if let lastError { throw lastError }
        // Three cameras the phone will not run together: the others each alone, right after the main camera's frame.
        lensesAfter = []
        if options.threeCameras, cameras == [.main] {
            lensesAfter = [CaptureCamera.ultraWide, .telephoto].filter { c in
                devices[c].map { !Self.rawFormats($0, multi: false).isEmpty } ?? false
            }
            for c in lensesAfter {
                guard let dev = devices[c], let f = Self.rawFormats(dev, multi: false).first(where: { Self.holds($0, 30) }),
                      (try? dev.lockForConfiguration()) != nil else { continue }
                try? dev.takeFormat(say) {
                    dev.activeFormat = f
                    _ = dev.askForFramesOfItsFormat()
                    dev.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
                    dev.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
                }
                dev.unlockForConfiguration()
            }
            if !lensesAfter.isEmpty {
                notes.append("three cameras: telephoto, main, ultra wide, one after another, each swapped into the session, "
                             + "at the main camera's exposure and white")
            }
        }
        say("photo: " + cameras.map(\.label).joined(separator: ", ") + "; depth " + way.rawValue + "; " + setup.joined(separator: "; "))
        let main = devices[.main]!
        rotation = AVCaptureDevice.RotationCoordinator(device: main, previewLayer: nil)
        attachButton()
        for dev in devices.values { byItself(dev) }
        // Before the session runs: added to one that does, it has the session set up again, an eighth of a second at each opening
        // (the owner, 2026-12-31: "Can the transition between camera lenses be even faster"). On the main thread, as layers are.
        if !(session is AVCaptureMultiCamSession) {
            let session = session
            let made = DispatchQueue.main.sync { Shown(AVCaptureVideoPreviewLayer(session: session)) }
            lock.withLock { shownBy = made.layer }
        }
        try stillWanted()
        say("photo: the session starts")
        try Self.caught("the camera's session did not start", say) { session.startRunning() }
        say("photo: the session runs: \(session.isRunning)")
        watchWhite(main)
        // For a series' `motion.csv`, with what came before the press; a panorama has a reader of its own.
        if options.series { motion.start() }
        lock.withLock { running = true }
        watchSession()
        if depthWay == .after { watchTurns() }
    }

    /// A layer on its way from the main thread.
    private struct Shown: @unchecked Sendable {
        let layer: AVCaptureVideoPreviewLayer
        init(_ layer: AVCaptureVideoPreviewLayer) { self.layer = layer }
    }

    /// A layer no screen took, let go of where it was made.
    private func dropLayer() {
        let left = lock.withLock { () -> Shown? in
            defer { shownBy = nil }
            return shownBy.map(Shown.init)
        }
        if let left { DispatchQueue.main.async { _ = left } }
    }

    /// The camera chooses its exposure, white and focus, for the middle of the picture: a lens keeps what the last camera held on it,
    /// and the video camera holds by hand. Its shutter, its 2800 K and its focus at the nearest were the photo camera's too (the
    /// owner's report of 2026-12-31: every low light photo with the main lens at 2800 K).
    private func byItself(_ dev: AVCaptureDevice) {
        guard (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        let middle = CGPoint(x: 0.5, y: 0.5)
        if dev.isExposurePointOfInterestSupported { dev.exposurePointOfInterest = middle }
        if dev.isFocusPointOfInterestSupported { dev.focusPointOfInterest = middle }
        if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
        if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
        if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
        dev.setExposureTargetBias(0)
    }

    /// Another mode with the lens that is open: true where the camera as it runs is what `new` would open, and is `new`'s from now
    /// on. A single photo, HDR, a burst and low light are, with the depth taken or not for both and the same way, and the flash
    /// not held ready. False: it is to be opened again. Waits for nothing, so the screen may ask it.
    public func adopt(_ new: Options) -> Bool {
        let now = options
        guard new.lens == now.lens, new.depth == now.depth, !new.threeCameras, !now.threeCameras, triple == nil, cameras == [.main], lensesAfter.isEmpty,
              depthWay == .none || depthWay == .after, flashGate.try() else { return false }
        let held = armed != nil
        flashGate.unlock()
        guard !held, lock.withLock({ running && !reviving && lostReason == nil && seriesRun == nil && pending == nil }) else { return false }
        // A single photo with the main lens may have its depth at once, on a phone whose LiDAR camera gives it: as `open` chooses.
        if depthWay == .after, !new.series, new.lens == .main {
            guard let lidar, Self.rawFormats(lidar, multi: false, depth: true).isEmpty else { return false }
            if AVCaptureMultiCamSession.isMultiCamSupported, let main = devices[.main], Self.runTogether([main, lidar]) { return false }
        }
        askedGate.withLock { asked = new }
        // For a series, with what came before its press; it goes on for a single photo, which has no use for it, until the camera closes.
        if new.series { motion.start() }
        say("photo: the camera goes on, lens \(new.lens.label)" + (new.depth ? ", depth" : "") + (new.series ? ", a series" : ""))
        return true
    }

    /// The triple camera in 'btp2': one session, the main lens shown; the shutter switches lens by zoom.
    private func openTriple(_ t: AVCaptureDevice, depth: DepthWay) throws {
        guard !Self.rawFormats(t, multi: false).isEmpty else { throw err("no 'btp2' format") }
        triple = t
        devices[.main] = t
        cameras = [.main]
        depthWay = depth
        try configure(multi: false)
        // The lenses by their angle: the ultra wide at 1, then a switch-over factor for each longer lens.
        let factors = t.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        guard factors.count >= 2 else { throw err("no lens switch in 'btp2' (switch-over factors \(factors))") }
        zooms = [.ultraWide: 1, .main: factors[0], .telephoto: factors[factors.count - 1]]
        let most = t.activeFormat.videoMaxZoomFactor
        guard zooms.values.allSatisfy({ $0 <= most }) else { throw err("zoom \(zooms[.telephoto]!) beyond the format's \(most)") }
        try t.lockForConfiguration()
        // The lens asked for, even where it is too close or too dark for it: no other lens's frame in its place.
        t.fallbackPrimaryConstituentDevices = []
        t.videoZoomFactor = zooms[.main]!
        t.unlockForConfiguration()
        lensesAfter = []
        notes.append(String(format: "three cameras: the triple camera, telephoto (zoom %.1f), main (%.1f), ultra wide (1), one after another",
                            zooms[.telephoto]!, zooms[.main]!))
        say("photo: the triple camera; depth " + depth.rawValue)
        rotation = AVCaptureDevice.RotationCoordinator(device: t, previewLayer: nil)
        attachButton()
        byItself(t)
        try Self.caught("the camera's session did not start", say) { session.startRunning() }
        lock.withLock { running = true }
        watchSession()
        if depthWay == .after { watchTurns() }
    }

    private static func runTogether(_ devices: [AVCaptureDevice]) -> Bool {
        let types = Array(Set(devices.map(\.deviceType)))
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back)
            .supportedMultiCamDeviceSets.contains { set in devices.allSatisfy { set.contains($0) } }
    }

    /// The session: each camera's largest 'btp2' format at the highest rate up to 30 they all hold; where the phone
    /// says that costs too much, a lower rate, then smaller formats for the other cameras, then fewer cameras.
    private func configure(multi: Bool) throws {
        session = multi ? AVCaptureMultiCamSession() : AVCaptureSession()
        session.beginConfiguration()
        var committed = false
        defer { if !committed { try? commit("a camera") } }
        if !multi { session.sessionPreset = .inputPriority }
        for c in cameras {
            let dev = devices[c]!
            let input = try AVCaptureDeviceInput(device: dev)
            guard session.canAddInput(input) else { throw err("the session refuses the \(c.label) camera") }
            if multi { session.addInputWithNoConnections(input) } else { session.addInput(input) }
            let out = AVCaptureVideoDataOutput()
            guard session.canAddOutput(out) else { throw err("the session refuses the \(c.label) camera's output") }
            if multi {
                session.addOutputWithNoConnections(out)
                guard let port = input.ports(for: .video, sourceDeviceType: dev.deviceType, sourceDevicePosition: dev.position).first else {
                    throw err("the \(c.label) camera has no video port")
                }
                let conn = AVCaptureConnection(inputPorts: [port], output: out)
                guard session.canAddConnection(conn) else { throw err("cannot connect the \(c.label) camera") }
                session.addConnection(conn)
            } else {
                session.addOutput(out)
            }
            // 'btp2' is asked for once the camera's format is set (`rawFrames`): the output offers it only then.
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: frames)
            if let conn = out.connection(with: .video) {
                asRead(conn)
                if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = Self.steadying?.mode ?? .off }
                if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
            }
            outputs[ObjectIdentifier(out)] = c
            videoOutputs.append(out)
            if c == .main, depthWay == .throughLidarCamera || depthWay == .beside, let lidar {
                let lidarInput: AVCaptureDeviceInput
                if depthWay == .throughLidarCamera {
                    lidarInput = input
                } else {
                    lidarInput = try AVCaptureDeviceInput(device: lidar)
                    guard session.canAddInput(lidarInput) else { throw err("the session refuses the LiDAR camera") }
                    session.addInputWithNoConnections(lidarInput)
                }
                try addDepth(from: lidarInput, multi: multi)
            }
        }
        committed = true
        try commit("its inputs and outputs")
        // Formats and rates, the cost read once each is set: the other cameras step down first, then the main one.
        var tried: [String] = []
        for rate in [30, 24, 15] {
            let counts = cameras.map { c in
                Self.rawFormats(devices[c]!, multi: multi, depth: c == .main && depthWay == .throughLidarCamera)
                    .filter { Self.holds($0, rate) }.count
            }
            if let k = counts.firstIndex(of: 0) {
                tried.append("\(rate) a second: no 'btp2' format for the \(cameras[k].label) camera"
                             + (multi ? " beside another" : ""))
                continue
            }
            for mainStep in 0..<counts[0] {
                var steps = [mainStep] + Array(repeating: 0, count: cameras.count - 1)
                while true {
                    guard try setFormats(rate: rate, steps: steps) else {
                        tried.append("\(rate) a second: no LiDAR format beside")
                        break
                    }
                    if withinCost() {
                        try rawFrames()
                        return note(rate: rate)
                    }
                    tried.append(attempt(rate: rate))
                    guard let k = (1..<cameras.count).reversed().first(where: { steps[$0] + 1 < counts[$0] }) else { break }
                    steps[k] += 1
                }
            }
        }
        // Too costly at any rate or size: `open` tries fewer cameras. The tries, the first and the last, say why.
        let shown = tried.count <= 6 ? tried : Array(tried.prefix(3)) + ["…"] + Array(tried.suffix(3))
        throw err("the phone cannot run " + cameras.map(\.label).joined(separator: ", ") + " together ("
                  + "\(tried.count) tries: " + shown.joined(separator: "; ") + ")")
    }

    /// One try's formats and cost, for the notes.
    private func attempt(rate: Int) -> String {
        let sizes = cameras.map { c -> String in
            let d = CMVideoFormatDescriptionGetDimensions(devices[c]!.activeFormat.formatDescription)
            return "\(d.width)×\(d.height)"
        }
        let cost = (session as? AVCaptureMultiCamSession).map {
            String(format: "hardware %.2f, pressure %.2f", $0.hardwareCost, $0.systemPressureCost)
        } ?? ""
        return "\(rate) a second, " + sizes.joined(separator: " + ") + ": " + cost
    }

    /// The frames as the sensor reads them, not turned on their way: RAW takes no other angle. The front camera's connection
    /// starts with one of its own, and taking its first RAW format with it raised "ProRes Raw format only supports rotation
    /// angle of 0", the first time it opened after each start of the app (the owner's phone, 2026-12-28 to 30).
    private func asRead(_ conn: AVCaptureConnection) {
        guard conn.videoRotationAngle != 0 else { return }
        let was = conn.videoRotationAngle, takes = conn.isVideoRotationAngleSupported(0)
        if takes { conn.videoRotationAngle = 0 }
        say(String(format: "photo: the connection turned its frames by %.0f°: ", was) + (takes ? "not any more" : "and takes no 0"))
    }

    /// A camera that did not open: its session stopped, its devices free for the next.
    private func abandon() {
        if session.isRunning { session.stopRunning() }
        dropLayer()
        reset()
        hold = nil
    }

    /// Back to no session, for another try.
    private func reset() {
        for out in videoOutputs { out.setSampleBufferDelegate(nil, queue: nil) }
        depthOut.setDelegate(nil, callbackQueue: nil)
        session = AVCaptureSession()
        outputs = [:]
        videoOutputs = []
    }

    /// How the three cameras asked for are taken: at one moment, one after another, or not at all (the main one alone).
    public enum Lenses: Sendable { case together, inTurn, mainAlone }
    public var lenses: Lenses { triple != nil || !lensesAfter.isEmpty ? .inTurn : cameras.count > 1 ? .together : .mainAlone }

    /// The flash (FlashPhoto.swift), for `take` with one lens and no depth. Under `lock`.
    private var flash = FlashChoice.off
    public func setFlash(_ choice: FlashChoice) {
        lock.withLock { flash = choice }
        rearm()
    }

    /// Whether the photo about to be taken is with the flash: asked for, or on Auto in a room where the camera wants
    /// more light than 1/15 s at ISO 1000 (or one lit by the preview light, which is on because it is dark). (iOS's
    /// own judgement is its photo output's, which is not there to ask.) "Wants": the exposure it has, and the stops
    /// by which that falls short of what it aims at (`exposureTargetOffset`), for an exposure may be held, by a hand
    /// or otherwise, where the room asks for far more (the owner's phone, 2026-12-26: 1/120 s at ISO 640 in pitch
    /// black, and no flash on Auto).
    private var lit: Bool {
        guard cameras == [.main], depthWay == .none, triple == nil, lensesAfter.isEmpty, options.lens != .front else { return false }
        switch lock.withLock({ (flash, light) }) {
        case (.off, _): return false
        case (.on, _): return true
        case (.auto, let light):
            // Fast flash already has the camera ready for it, the screen showing so: the room was judged dark.
            if lock.withLock({ photoFormatHeld }) {
                lock.withLock { autoNote = "Auto: fast flash had judged the room dark, and the camera was ready" }
                return true
            }
            let (wanted, short) = roomWants()
            lock.withLock { autoNote = String(format: "Auto: the room asks for %.0f (ISO × seconds; the flash from 67), the exposure %.1f stops from its aim", wanted, short) }
            return light || wanted > Self.flashFrom
        }
    }

    /// The light the room asks of the camera (ISO × seconds) from which Auto fires: more than 1/15 s at ISO 1000.
    private static let flashFrom = 1000.0 / 15

    /// The light the room asks for: the exposure the camera has, and the stops it falls short of its aim. The camera's
    /// own values, which it has in iOS's photo format as among the frames.
    private func roomWants() -> (wanted: Double, short: Double) {
        guard let dev = devices[.main] else { return (0, 0) }
        // In pitch black iOS says minus infinity: as short as it ever says otherwise.
        let offset = Double(dev.exposureTargetOffset)
        let short = offset.isNaN ? 0 : max(offset, -8)
        let seconds = dev.exposureDuration.seconds, light = (seconds.isFinite ? seconds : 0) * Double(dev.iso)
        return (light * pow(2, -short), short)
    }

    /// What Auto last judged by, for the shot's notes. Under `lock`.
    private var autoNote: String?

    /// The preview light: the phone's light held on, low, to see before the photo where the flash will fall and to
    /// tap what it should focus on (docs/PHOTO-MODE.md, "The flash"). It is not the flash: one colour, and far weaker.
    /// Under `lock`.
    private var light = false
    /// How bright, of the light's most: enough to see by across a room, little enough to hold on.
    private static let previewLight: Float = 0.3

    /// Lights it, or puts it out. False: the phone has none, or keeps it off for now (too warm).
    @discardableResult
    public func setLight(_ on: Bool) -> Bool {
        lock.withLock { light = on }
        return applyLight()
    }

    /// The light as it was asked for, set on the camera: again after a format given back to it, which puts it out.
    @discardableResult
    private func applyLight() -> Bool {
        let on = lock.withLock { light }
        guard let dev = devices[.main], dev.hasTorch, (try? dev.lockForConfiguration()) != nil else { return false }
        defer { dev.unlockForConfiguration() }
        guard on else {
            if dev.torchMode != .off { dev.torchMode = .off }
            return true
        }
        guard dev.isTorchAvailable, dev.isTorchModeSupported(.on) else { return false }
        do {
            try dev.setTorchModeOn(level: Self.previewLight)
        } catch {
            // Too warm for that much: as much as it gives.
            guard (try? dev.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)) != nil else { return false }
        }
        return true
    }

    /// The stabilising a series' frames are asked with, for a trial: `-photo.steady standard` (or `lowLatency`,
    /// `previewOptimized`, `auto`) given as the app is launched, or set by the app's own test before the camera opens
    /// (docs/PHONE-TEST.md); else none, the frames as the sensor reads them. Whether iOS
    /// then steadies the lens or cuts and bends the frames themselves is what the trial is to show: a low light shot's notes
    /// say which was in force, and its motion file with its frames how much of the hand's turn was left.
    static var steadying: (name: String, mode: AVCaptureVideoStabilizationMode)? {
        let modes: [(String, AVCaptureVideoStabilizationMode)] = [("standard", .standard), ("lowLatency", .lowLatency),
                                                                  ("previewOptimized", .previewOptimized), ("auto", .auto)]
        guard let asked = UserDefaults.standard.string(forKey: "photo.steady") else { return nil }
        return modes.first { $0.0 == asked }.map { (name: $0.0, mode: $0.1) }
    }

    private func steadyNote() -> [String] {
        guard let asked = Self.steadying else { return [] }
        let active = videoOutputs.compactMap { $0.connection(with: .video)?.activeVideoStabilizationMode.rawValue }.map(String.init).joined(separator: ", ")
        let offered = devices[.main]?.activeFormat.isVideoStabilizationModeSupported(asked.mode) == true
        return ["a trial: stabilising asked as \(asked.name) (mode \(asked.mode.rawValue)), \(offered ? "offered" : "not offered") for these frames; in force: mode \(active)"]
    }

    private func note(rate: Int) {
        setup = ["depth: " + depthWay.rawValue]
        for c in cameras {
            let dev = devices[c]!
            let d = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
            let slowest = Int((1 / dev.activeVideoMaxFrameDuration.seconds).rounded())
            setup.append("\(c.label) (\(dev.localizedName)): \(d.width)×\(d.height) 'btp2' at \(rate) a second"
                         + (slowest < rate ? ", down to \(slowest) in the dark" : ""))
        }
        if depthWay == .beside, let lidar {
            let d = lidar.activeDepthDataFormat.map { CMVideoFormatDescriptionGetDimensions($0.formatDescription) }
            setup.append("LiDAR beside: depth \(d?.width ?? 0)×\(d?.height ?? 0)")
        }
        if let several = session as? AVCaptureMultiCamSession {
            setup.append(String(format: "cost: hardware %.2f, system pressure %.2f", several.hardwareCost, several.systemPressureCost))
        }
        setup.forEach(say)
    }

    /// Each output's frames as 'btp2', which it offers once its camera runs a 'btp2' format.
    private func rawFrames() throws {
        session.beginConfiguration()
        let set = Result {
            for out in videoOutputs {
                let c = outputs[ObjectIdentifier(out)]?.label ?? "a"
                guard out.availableVideoPixelFormatTypes.contains(Self.btp2) else { throw err("'btp2' not offered for the \(c) camera") }
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Self.btp2]
            }
        }
        try commit("its frames as 'btp2'")
        try set.get()
    }

    /// The session's changes put in place. What the framework raises against them is an error here, said in the diary, and not
    /// the end of the app.
    private func commit(_ what: String) throws {
        let session = session
        try Self.caught("the camera did not take \(what)", say) { session.commitConfiguration() }
    }

    /// One call of the camera's framework: what it raises, as an error.
    private static func caught(_ what: String, _ say: (String) -> Void, _ body: () -> Void) throws {
        guard let e = TonaliteCaught(body) else { return }
        let why = "\(what): \(e.name.rawValue): \(e.reason ?? "no reason given")"
        say("photo: RAISED, " + why)
        throw Refusal(why: why)
    }

    /// What the camera's framework raised.
    private struct Refusal: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    /// The same, where the camera is being put back as it was or let go of: said, and no more (Raised.swift).
    private func tried(_ what: String, _ body: () -> Void) {
        let say = say
        Raised.tried(what, { say("photo: " + $0) }, body)
    }

    private func withinCost() -> Bool {
        guard let several = session as? AVCaptureMultiCamSession else { return true }
        return several.hardwareCost < 1 && several.systemPressureCost < 1
    }

    /// Sets each camera's format, `steps[i]` down from its largest, at `rate`; false if one has none there.
    private func setFormats(rate: Int, steps: [Int]) throws -> Bool {
        session.beginConfiguration()
        let set = Result { try formats(rate: rate, steps: steps) }
        for out in videoOutputs { out.connection(with: .video).map(asRead) }
        try commit("its format")
        return try set.get()
    }

    private func formats(rate: Int, steps: [Int]) throws -> Bool {
        let multi = session is AVCaptureMultiCamSession
        for (i, c) in cameras.enumerated() {
            let dev = devices[c]!
            let all = Self.rawFormats(dev, multi: multi, depth: c == .main && depthWay == .throughLidarCamera)
            let held = all.filter { Self.holds($0, rate) }
            guard steps[i] < held.count else { return false }
            let format = held[steps[i]]
            try dev.lockForConfiguration()
            defer { dev.unlockForConfiguration() }
            try dev.takeFormat(say) { dev.activeFormat = format }
            // A camera that cuts its frames to a ratio (the front one): the format's own, lying (FrameShape.swift).
            if let shape = dev.askForFramesOfItsFormat() {
                say("photo: \(c.label): \(shape.note)")
                if shape.asked { lock.withLock { shapeWait.asked = true } }
            }
            let each = CMTime(value: 1, timescale: CMTimeScale(rate))
            try dev.takeFormat(say) {
                dev.activeVideoMinFrameDuration = each
                // One camera: the exposure may stretch to 1/15 s in the dark rather than the ISO climbing. Several
                // cameras keep one fixed rate, so that their frames stay together.
                dev.activeVideoMaxFrameDuration = !multi && rate > Self.slowest && Self.holds(format, Self.slowest)
                    ? CMTime(value: 1, timescale: CMTimeScale(Self.slowest)) : each
                if c == .main, depthWay == .throughLidarCamera, let depth = Self.largestDepth(format) { dev.activeDepthDataFormat = depth }
            }
        }
        if depthWay == .beside, let lidar {
            let formats = lidar.formats.filter { $0.isMultiCamSupported && !$0.supportedDepthDataFormats.isEmpty && Self.holds($0, rate) }
            guard let format = formats.min(by: { Self.area($0) < Self.area($1) }), let depth = Self.largestDepth(format) else { return false }
            try lidar.lockForConfiguration()
            defer { lidar.unlockForConfiguration() }
            let each = CMTime(value: 1, timescale: CMTimeScale(rate))
            try lidar.takeFormat(say) {
                lidar.activeFormat = format
                lidar.activeDepthDataFormat = depth
                lidar.activeVideoMinFrameDuration = each
                lidar.activeVideoMaxFrameDuration = each
            }
        }
        return true
    }

    private func addDepth(from input: AVCaptureDeviceInput, multi: Bool) throws {
        guard session.canAddOutput(depthOut) else { throw err("the session refuses the depth output") }
        if multi {
            session.addOutputWithNoConnections(depthOut)
            let dev = input.device
            guard let port = input.ports(for: .depthData, sourceDeviceType: dev.deviceType, sourceDevicePosition: dev.position).first else {
                throw err("the LiDAR camera has no depth port")
            }
            let conn = AVCaptureConnection(inputPorts: [port], output: depthOut)
            guard session.canAddConnection(conn) else { throw err("the session refuses the depth connection") }
            session.addConnection(conn)
        } else {
            session.addOutput(depthOut)
        }
        depthOut.isFilteringEnabled = false
        depthOut.alwaysDiscardsLateDepthData = true
        depthOut.setDelegate(self, callbackQueue: frames)
    }

    /// The camera the screen shows, for turning its picture upright (`AVCaptureDevice.RotationCoordinator`).
    public var shownDevice: AVCaptureDevice? { devices[.main] }

    /// What the screen shows: the main camera.
    public func previewLayer() -> AVCaptureVideoPreviewLayer {
        let made = lock.withLock { () -> AVCaptureVideoPreviewLayer? in
            defer { shownBy = nil }
            return shownBy
        }
        if let made { return made }
        guard session is AVCaptureMultiCamSession else { return AVCaptureVideoPreviewLayer(session: session) }
        let layer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
        if let cam = devices[.main], let input = session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: { $0.device == cam }),
           let port = input.ports(for: .video, sourceDeviceType: cam.deviceType, sourceDevicePosition: cam.position).first {
            let c = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
            session.beginConfiguration()
            if session.canAddConnection(c) { session.addConnection(c) }
            tried("the camera did not take the picture's layer") { session.commitConfiguration() }
        }
        return layer
    }

    /// Focus and expose the main camera at `point` (0 to 1 across and down the frame as the sensor reads it).
    /// `exposing`: the exposure chosen there too; false leaves it as it is held. `focusing`: false, with the focus locked,
    /// leaves the lens where it is.
    public func focus(at point: CGPoint, exposing: Bool = true, focusing: Bool = true) {
        if focusing { lock.withLock { (handLens, tapped) = (nil, point) } }
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        if focusing, dev.isFocusPointOfInterestSupported, dev.isFocusModeSupported(.continuousAutoFocus) {
            dev.focusPointOfInterest = point
            dev.focusMode = .continuousAutoFocus
        }
        // What a hand set stays (Still's ExposureByHand.swift).
        let hand = lock.withLock { handExposed }
        let tap = exposing ? ExposureByHand.tap(seconds: hand?.seconds, iso: hand?.iso.map(Double.init)) : .nothing
        let exposes = tap != .nothing && dev.isExposurePointOfInterestSupported && dev.isExposureModeSupported(.continuousAutoExposure)
        if exposes {
            dev.exposurePointOfInterest = point
            if tap == .camera { dev.exposureMode = .continuousAutoExposure }
        }
        dev.unlockForConfiguration()
        if exposes, tap == .meters { meter(dev) }
    }

    /// The camera's own exposure for the place it is told to look at, at its own pace and not a long shutter's; then the hand's
    /// again, the one of the two not set by hand keeping that light. Waits for it: call it off the main thread.
    private func meter(_ dev: AVCaptureDevice) {
        let tap = lock.withLock { () -> Int in
            metering = (true, metering.tap + 1)
            return metering.tap
        }
        defer { lock.withLock { if metering.tap == tap { metering.now = false } } }
        guard (try? dev.lockForConfiguration()) != nil else { return }
        let longest = ownLongestFrame ?? dev.activeVideoMaxFrameDuration
        dev.activeVideoMaxFrameDuration = longest
        dev.exposureMode = .continuousAutoExposure
        dev.unlockForConfiguration()
        let until = Date().addingTimeInterval(3)
        Thread.sleep(forTimeInterval: 0.3)
        while dev.isAdjustingExposure || dev.exposureDuration.seconds > longest.seconds * 1.1, Date() < until { Thread.sleep(forTimeInterval: 0.03) }
        // Another tap's now, or the camera's own again, or both set by hand meanwhile.
        guard let hand = lock.withLock({ metering.tap == tap ? handExposed : nil }), (hand.seconds == nil) != (hand.iso == nil) else { return }
        ownExposure = Self.own(dev)
        expose(seconds: hand.seconds, iso: hand.iso)
    }

    /// A photo asked for while a tap's place is being metered: once that is done.
    private func waitForMeter() {
        let until = Date().addingTimeInterval(3.5)
        while lock.withLock({ metering.now }), Date() < until { Thread.sleep(forTimeInterval: 0.02) }
    }

    // MARK: The camera's own white

    /// Watches the white the camera chooses: a shot that holds it says how it was, and the diary has it when it changes by a
    /// tenth. On 2026-12-30 a low light shot 7 s after the camera opened was violet all over, its blue 2.1 times what the same
    /// view had 26 s later: held for every frame as the camera had it at the press, and nothing said what that was.
    private func watchWhite(_ dev: AVCaptureDevice) {
        lock.withLock { (white, whiteSaid) = (WhiteTrace(), nil) }
        readWhite(dev)
        whiteWatch = dev.observe(\.deviceWhiteBalanceGains) { [weak self] dev, _ in self?.readWhite(dev) }
    }

    private func readWhite(_ dev: AVCaptureDevice) {
        let g = dev.deviceWhiteBalanceGains
        let r = WhiteTrace.Reading(t: CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())), red: Double(g.redGain), green: Double(g.greenGain), blue: Double(g.blueGain))
        // Its gains are 0 until it has found a white.
        guard r.red > 0, r.green > 0, r.blue > 0 else { return }
        let news = lock.withLock { () -> Bool in
            white.add(r)
            if let said = whiteSaid, r.t - said.t < 1 || said.apart(r) < 0.1 { return false }
            whiteSaid = r
            return true
        }
        if news { say(String(format: "photo: the camera's white: red %.2f, green %.2f, blue %.2f", r.red, r.green, r.blue) + (Self.kelvin(dev, g).map { String(format: ", %.0f K", $0) } ?? "")) }
    }

    /// The colour temperature of a white. The conversion raises an exception for gains outside 1…the most: checked first.
    private static func kelvin(_ dev: AVCaptureDevice, _ g: AVCaptureDevice.WhiteBalanceGains) -> Double? {
        let most = dev.maxWhiteBalanceGain
        guard [g.redGain, g.greenGain, g.blueGain].allSatisfy({ $0 >= 1 && $0 <= most }) else { return nil }
        return Double(dev.temperatureAndTintValues(for: g).temperature)
    }

    /// Before a shot holds the white: what it is, for the shot's notes. `waiting`: one still moving is waited for, so many
    /// seconds at most. One held already is as it was held.
    private func heldWhite(_ dev: AVCaptureDevice, waiting: Double = 0) -> [String] {
        func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
        let began = clock()
        if dev.whiteBalanceMode != .locked {
            while clock() - began < waiting, dev.isAdjustingWhiteBalance || !lock.withLock({ white.settled(at: clock()) }) { Thread.sleep(forTimeInterval: 0.02) }
        }
        let now = clock(), trace = lock.withLock { white }
        return trace.said(at: now, waited: now - began, kelvin: Self.kelvin(dev, dev.deviceWhiteBalanceGains)).map { [$0] } ?? []
    }

    /// Holds the exposure and the white as `hold(true, focusing:)` does, the white once it stands still (`waiting`
    /// seconds at most): iOS's own can be far off for some seconds after the camera opens, and would be held so.
    /// What the white was, for the notes. Waits: call it off the main thread.
    public func holdSettled(focusing: Bool = false, waiting: Double = 1) -> [String] {
        guard let dev = devices[.main] else { return [] }
        let note = heldWhite(dev, waiting: waiting)
        hold(true, focusing: focusing)
        return note
    }

    // MARK: Exposure compensation, and Camera Control

    /// Told, from the button's queue, that Camera Control moved the compensation or the lens (HardwareButton.swift).
    public var onBias: (@Sendable (Float) -> Void)?
    public var onLens: (@Sendable (Float) -> Void)?
    private var button: HardwareButton?
    /// The compensation asked for, in stops, set again after a shot that took the camera's format away. Under `lock`.
    private var bias: Float = 0

    /// Brighter or darker than the camera would expose by itself, in stops; with a shutter and an ISO held by hand it has no say.
    public func setBias(_ stops: Float) {
        lock.withLock { bias = stops }
        guard let dev = triple ?? devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        dev.setExposureTargetBias(min(max(stops, dev.minExposureTargetBias), dev.maxExposureTargetBias))
        dev.unlockForConfiguration()
    }

    private func attachButton() {
        guard let dev = triple ?? devices[.main] else { return }
        button = HardwareButton(on: session, bias: dev.minExposureTargetBias...dev.maxExposureTargetBias,
                                now: { [weak self] in (self?.lock.withLock { self?.bias } ?? 0, dev.lensPosition) },
                                onBias: { [weak self] v in
                                    self?.setBias(v)
                                    self?.onBias?(v)
                                }, onLens: { [weak self] v in
                                    self?.focus(lens: v)
                                    self?.onLens?(v)
                                }, say: { say("photo: " + $0) })
    }

    /// The lens where a hand put it, until a tap focuses again. Under `lock`.
    private var handLens: Float?
    /// Where a tap last asked for the focus (as `focus(at:)` takes it); nil, nowhere since the camera opened: the
    /// camera's own choice. A photo with the flash focuses there, by the flash's own light (`flashSwappedIn`). Under `lock`.
    private var tapped: CGPoint?

    /// The lens moved by hand, 0 the nearest it focuses, 1 the farthest, and held there.
    public func focus(lens: Float) {
        lock.withLock { handLens = lens }
        refocus()
    }

    /// The hand's focus and the compensation set again: a format given back to a camera, after the depth or the flash, takes it away.
    public func refocus() {
        let stops = lock.withLock { bias }
        if stops != 0 { setBias(stops) }
        guard let lens = lock.withLock({ handLens }), let dev = devices[.main], dev.isLockingFocusWithCustomLensPositionSupported,
              (try? dev.lockForConfiguration()) != nil else { return }
        dev.setFocusModeLocked(lensPosition: min(max(lens, 0), 1))
        dev.unlockForConfiguration()
    }

    /// Given back by iOS after an interruption (Control Centre, a call), the camera is at its own exposure and focus: what the
    /// hand holds is set again, or the next photo is not what the screen says (Settling.swift).
    private func holdAgain() {
        refocus()
        if let hand = lock.withLock({ handExposed }) { expose(seconds: hand.seconds, iso: hand.iso) }
    }

    /// Where the lens is now, and whether the camera is still looking for the focus.
    public var lens: (position: Float, moving: Bool)? { devices[.main].map { ($0.lensPosition, $0.isAdjustingFocus) } }

    /// Where the lens is now, and the nearest it focuses in centimetres, where iOS says it.
    public var lensNow: (position: Float, nearest: Int?)? {
        devices[.main].map { ($0.lensPosition, $0.minimumFocusDistance > 0 ? Int((Double($0.minimumFocusDistance) / 10).rounded()) : nil) }
    }

    /// Holds the focus where the autofocus has it, once the lens has stopped moving (or after `timeout`): what the
    /// panorama's first photo is focused on, its others are.
    public func holdFocus(timeout: Double = 1) {
        guard let dev = devices[.main] else { return }
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, dev.isAdjustingFocus { Thread.sleep(forTimeInterval: 0.01) }
        guard (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
    }

    /// Lets go of the camera. The session first, and nothing before it that waits for anything else: a camera left running
    /// is in the way of the next.
    public func close() {
        lock.withLock { running = false; pending = nil; newestFrame = nil; photoFormatHeld = false }
        flashGate.withLock { armed = nil }
        arming.async { [weak self] in self?.watchAuto() }
        for o in lock.withLock({ observers }) { NotificationCenter.default.removeObserver(o) }
        lock.withLock { observers = [] }
        whiteWatch?.invalidate()
        whiteWatch = nil
        let began = CACurrentMediaTime()
        session.stopRunning()
        for out in videoOutputs { out.setSampleBufferDelegate(nil, queue: nil) }
        depthOut.setDelegate(nil, callbackQueue: nil)
        say(String(format: "photo: the session stopped in %.0f ms", (CACurrentMediaTime() - began) * 1000))
        hold = nil
        dropLayer()
        motion.watch(nil)
        motion.stop()
    }

    // MARK: Exposure by hand

    /// The longest exposure one frame of the running format may have: longer is a long exposure, frames added.
    public var longestFrame: Double {
        guard let f = devices[.main]?.activeFormat else { return 1.0 / 15 }
        let slowest = f.videoSupportedFrameRateRanges.map(\.minFrameRate).min() ?? 15
        return min(f.maxExposureDuration.seconds, 1 / max(slowest, 0.01))
    }

    /// The camera's own exposure now, and how far short of its aim it is (stops, within ±8).
    private static func own(_ dev: AVCaptureDevice) -> (seconds: Double, iso: Float, offset: Float) {
        let offset = dev.exposureTargetOffset
        return (dev.exposureDuration.seconds, dev.iso, offset.isFinite ? min(max(offset, -8), 8) : 0)
    }

    /// The ISOs the main camera holds.
    public var isoRange: ClosedRange<Float> {
        guard let f = devices[.main]?.activeFormat else { return 100...3200 }
        return f.minISO...f.maxISO
    }

    /// The exposure a hand asks for: `seconds` and `iso`, with only one the other keeping the brightness the camera's
    /// own exposure had (a shutter or an ISO priority), seconds over `longestFrame` given to each frame of a long
    /// exposure at the ISO that keeps it. Nil for both: the camera's own exposure.
    public func handExposure(seconds: Double?, iso: Float?, total: Double? = nil) -> (seconds: Double, iso: Float)? {
        guard seconds != nil || iso != nil, let dev = devices[.main] else { return nil }
        let own = ownExposure ?? Self.own(dev)
        let range = isoRange
        let longest = longestFrame
        let f = dev.activeFormat
        func clampS(_ s: Double) -> Double { min(max(s, f.minExposureDuration.seconds), longest) }
        func clampI(_ i: Float) -> Float { min(max(i, range.lowerBound), range.upperBound) }
        let light = own.seconds * Double(own.iso) * pow(2, -Double(own.offset))
        switch (seconds, iso) {
        case let (s?, i?): return (clampS(s), clampI(i))
        case let (s?, nil):
            // The whole exposure's light as the camera's own: a long one at a lower ISO.
            return (clampS(s), clampI(Float(light / s)))
        case let (nil, i?): return (clampS(light / Double(i)), clampI(i))
        default: return nil
        }
    }

    /// Holds the main camera's exposure as `handExposure` says, so the picture shows it (a long exposure's frames are
    /// shown one at a time); nil for both gives the camera its own exposure again.
    ///
    /// `smooth`: a shutter longer than `ExposureByHand.smooth` is not shown as it is: the picture's frames are shorter and as bright, and
    /// the shot sets its own exposure as it is taken (`unseen`). Nil: as it was last asked.
    public func expose(seconds: Double?, iso: Float?, smooth: Bool? = nil) {
        let smooth = lock.withLock { () -> Bool in
            handExposed = seconds == nil && iso == nil ? nil : (seconds, iso)
            if let smooth { smoothly = smooth }
            (unseen, handLift) = (nil, 0)
            return smoothly
        }
        // Fast flash: the photo format is iOS's to expose; the hand's is set when the frames are back (`disarm`).
        if lock.withLock({ photoFormatHeld }) { return }
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        if seconds == nil, iso == nil {
            ownExposure = nil
            if let t = ownLongestFrame { dev.activeVideoMaxFrameDuration = t }
            ownLongestFrame = nil
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            return
        }
        if ownExposure == nil {
            ownExposure = Self.own(dev)
            ownLongestFrame = dev.activeVideoMaxFrameDuration
        }
        guard var hand = handExposure(seconds: seconds, iso: iso), dev.isExposureModeSupported(.custom) else { return }
        if smooth, hand.seconds > ExposureByHand.smooth * 1.01 {
            // The light of all of it: a long exposure's frames share it.
            let shown = ExposureByHand.preview(light: max(seconds ?? 0, hand.seconds) * Double(hand.iso), isos: Double(isoRange.lowerBound)...Double(isoRange.upperBound))
            lock.withLock { (unseen, handLift) = ((hand.seconds, Double(hand.iso)), shown.lift) }
            hand = (shown.seconds, Float(shown.iso))
            if let t = ownLongestFrame, dev.activeVideoMaxFrameDuration > t { dev.activeVideoMaxFrameDuration = t }
        }
        let frame = CMTime(seconds: max(hand.seconds, 1.0 / 30), preferredTimescale: 1_000_000)
        if frame > dev.activeVideoMaxFrameDuration { dev.activeVideoMaxFrameDuration = frame }
        dev.setExposureModeCustom(duration: CMTime(seconds: hand.seconds, preferredTimescale: 1_000_000), iso: hand.iso)
    }

    /// The low light mode is on the screen: its picture is shown as bright as its photo will be (`lift`).
    public func showsLowLight(_ on: Bool) { lock.withLock { lowLightShown = on } }

    /// How many stops brighter than its frames the picture is to be shown: what a slow shutter's shorter frames lack, or a low
    /// light photo's. On the frames' queue, for each of them.
    public func lift() -> Double {
        let (hand, lowLight, byHand) = lock.withLock { (handLift, lowLightShown, handExposed != nil) }
        guard lowLight, !byHand, let dev = devices[.main] else {
            lowLift = 0
            return hand
        }
        let atItsEnd = dev.iso >= dev.activeFormat.maxISO * 0.97 && dev.exposureDuration.seconds >= dev.activeVideoMaxFrameDuration.seconds * 0.93
        // Over a third of a second, so that it glides.
        lowLift += (ExposureByHand.lowLightLift(offset: Double(dev.exposureTargetOffset), atItsEnd: atItsEnd) - lowLift) * 0.2
        return lowLift
    }

    /// A long exposure of `seconds` (Still's Stack): the main camera's frames, each as long as a frame may be, at
    /// `iso` (nil: the ISO that keeps the camera's own brightness), added until their times make `seconds` or
    /// `stopped` says so. `progress` has the share done, the frames so far and a small picture of the sum (RGB rows,
    /// as the sensor reads), a few times a second, from the camera's queue. The focus and white are held meanwhile.
    public func longExposure(seconds: Double, iso: Float?, into folder: URL, date: Date = Date(),
                             progress: @escaping @Sendable (_ share: Double, _ frames: Int, _ width: Int, _ height: Int, _ rgb: Data) -> Void,
                             stopped: @escaping @Sendable () -> Bool) throws -> Shot {
        guard let dev = devices[.main] else { throw err("no main camera") }
        let live = try ensureLive()
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        let orientation = Self.tiffOrientation(rotation: angle)
        let started = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        waitForMeter()
        // Each frame as long as it may be. A shutter alone: the ISO that gives the whole exposure the camera's own
        // light, its frames sharing it.
        let own = ownExposure ?? Self.own(dev)
        let perFrame = min(seconds, longestFrame)
        let light = own.seconds * Double(own.iso) * pow(2, -Double(own.offset))
        guard let hand = handExposure(seconds: perFrame, iso: iso ?? Float(light / seconds)) else {
            throw err("no exposure")
        }
        let frames = max(1, Int((seconds / hand.seconds - 1e-6).rounded(.up)))
        // How the phone moved meanwhile, beside the photo, as a series' (`series`).
        let motionWasOn = motion.running
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        motion.start()
        motion.begin(in: folder)
        defer {
            motion.end()
            if !motionWasOn { motion.stop() }
        }
        let whiteNote = heldWhite(dev)
        let before = (min: dev.activeVideoMinFrameDuration, max: dev.activeVideoMaxFrameDuration, exposure: dev.exposureMode,
                      duration: dev.exposureDuration, iso: dev.iso, white: dev.whiteBalanceMode, focus: dev.focusMode)
        let run = StackRun(frames: frames, asked: (hand.seconds, Double(hand.iso)), from: CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) + hand.seconds,
                           progress: progress, stopped: stopped)
        try dev.lockForConfiguration()
        let frameTime = CMTime(seconds: max(hand.seconds, 1.0 / 30), preferredTimescale: 1_000_000)
        dev.activeVideoMaxFrameDuration = max(frameTime, dev.activeVideoMaxFrameDuration)
        dev.activeVideoMinFrameDuration = frameTime
        if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
        if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
        let ask = {
            dev.setExposureModeCustom(duration: CMTime(seconds: hand.seconds, preferredTimescale: 1_000_000), iso: hand.iso) { sync in
                run.start(after: CMTimeGetSeconds(sync))
            }
        }
        ask()
        dev.unlockForConfiguration()
        lock.withLock { stacking = run }
        // A frame says of itself what it was exposed at (`ExposureByHand.counts`). For one that does not: the camera says when the
        // exposure is in place, but not when it already was, and then from two frames on.
        let asked = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        DispatchQueue.global().asyncAfter(deadline: .now() + 2 * max(hand.seconds, 1.0 / 30) + 0.2) {
            run.start(after: asked + max(hand.seconds, 1.0 / 30), unlessStarted: true)
        }
        defer {
            lock.withLock { stacking = nil }
            // Back as the screen had it: the frame times, the focus and white, the hand's exposure or the camera's own.
            if (try? dev.lockForConfiguration()) != nil {
                dev.activeVideoMinFrameDuration = before.min
                dev.activeVideoMaxFrameDuration = before.max
                if dev.isWhiteBalanceModeSupported(before.white) { dev.whiteBalanceMode = before.white }
                if dev.isFocusModeSupported(before.focus) { dev.focusMode = before.focus }
                if before.exposure == .custom {
                    dev.setExposureModeCustom(duration: before.duration, iso: before.iso)
                } else if dev.isExposureModeSupported(before.exposure) {
                    dev.exposureMode = before.exposure
                }
                dev.unlockForConfiguration()
            }
        }
        // As long as the exposure, then some (the frames' own time, and slow first ones), or until stopped, or until the camera
        // gives no frame at all any more.
        var deadline = Date().addingTimeInterval(seconds * 1.5 + Double(frames) * 0.05 + 3)
        let patience = ExposureByHand.patience(frameSeconds: hand.seconds), again = 5 * max(hand.seconds, 1.0 / 30) + 0.5
        var askAgain = Date().addingTimeInterval(again), asks = 1
        var ended = false, stoppedShort = false, gone = false
        while !ended, Date() < deadline {
            ended = run.done.wait(timeout: .now() + 0.1) == .success
            if ended { break }
            if stopped() { stoppedShort = true; break }
            let seen = run.seen
            if CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) - seen.last > patience { gone = true; break }
            // Frames, and none of the exposure asked for: asked once or twice more.
            if seen.count == 0, asks < 3, Date() > askAgain, (try? dev.lockForConfiguration()) != nil {
                ask()
                dev.unlockForConfiguration()
                asks += 1
                askAgain = Date().addingTimeInterval(again)
                deadline = max(deadline, Date().addingTimeInterval(seconds * 1.5 + Double(frames) * 0.05 + 3))
            }
        }
        let result = run.finish()
        guard let stack = result.stack, let like = result.like, stack.count > 0 else {
            throw err(stoppedShort ? "The long exposure was stopped before its first frame."
                      : gone ? "The camera stopped before the long exposure began. Try again in a moment."
                      : "The camera did not take the exposure asked for (\(result.early) frames of another). Try again.")
        }
        var notes = notes + setup + live + whiteNote
        let each = hand.seconds >= 1 ? String(format: "%.1f s", hand.seconds) : String(format: "1/%.0f s", 1 / hand.seconds)
        notes.append(String(format: "long exposure: %d frames of %@ at ISO %.0f, %.2f s in all, asked %.2f s",
                            stack.count, each, hand.iso, stack.seconds, seconds))
        if stack.count < frames {
            notes.append(gone ? ExposureByHand.stoppedNote(frames: stack.count, of: frames) : "stopped short: \(stack.count) frames of \(frames)")
        }
        if result.early > 0 { notes.append("\(result.early) frames before the exposure was in place, left out") }
        if asks > 1 { notes.append("the exposure asked for \(asks) times") }
        if result.dropped > 0 { notes.append("\(result.dropped) frames came while one was being added, and were left out") }
        let last = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        notes.append(String(format: "%.2f s from the shutter to the last frame", last - started))
        notes.append("thermal state: \(Phone.thermal)")
        var named = like
        if options.lens != .main { named.camera.name = options.lens.rawValue }
        return try ShotWriter.write(stack: stack, like: named, into: folder, date: date, orientation: orientation,
                                    notes: notes, model: Self.model)
    }

    /// A long exposure's frames as they come, on the camera's queue.
    private final class StackRun: @unchecked Sendable {
        let frames: Int
        let asked: (seconds: Double, iso: Double)
        /// A frame's length after the shutter: whichever moment of its exposure a frame's time is, none was begun before the press.
        let from: Double
        let progress: @Sendable (Double, Int, Int, Int, Data) -> Void
        let stopped: @Sendable () -> Bool
        let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var after: Double?
        private var stack: Stack?
        private var like: ShotWriter.Frame?
        private var finished = false
        private var shown = 0.0
        private(set) var dropped = 0
        /// Frames before the exposure was in place, left out.
        private(set) var early = 0
        /// When the last frame came, of any exposure, and how many were added; under `lock`.
        private var came: Double
        private var added = 0

        init(frames: Int, asked: (seconds: Double, iso: Double), from: Double, progress: @escaping @Sendable (Double, Int, Int, Int, Data) -> Void,
             stopped: @escaping @Sendable () -> Bool) {
            (self.frames, self.asked, self.from, self.progress, self.stopped) = (frames, asked, from, progress, stopped)
            came = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        }

        var seen: (last: Double, count: Int) { lock.withLock { (came, added) } }

        func start(after t: Double, unlessStarted: Bool = false) {
            lock.withLock { if !(unlessStarted && after != nil) { after = t } }
        }

        func take(_ sb: CMSampleBuffer, camera: StillCamera) {
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            let (over, placed) = lock.withLock { () -> (Bool, Double?) in
                came = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                return (finished, after)
            }
            let exif = CMGetAttachment(sb, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil) as? [String: Any]
            let seconds = (exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
            let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            guard !over, ExposureByHand.counts(seconds: seconds, iso: iso, at: t, asked: asked, from: from, placed: placed) else {
                lock.withLock { early += 1 }
                return
            }
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            if stopped() { end(); return }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
            if like == nil {
                // The first frame describes them all: levels, matrix, gain, the lens.
                guard let f = try? camera.copyFrame(pb, sb: sb, camera: .main, time: t) else { end(); return }
                like = f
                stack = Stack(width: w, height: h)
            }
            guard stack?.width == w, stack?.height == h else { dropped += 1; return }
            stack!.add(packed: UnsafeRawBufferPointer(start: base, count: bpr * h), bytesPerRow: bpr, exposure: asked.seconds)
            let n = stack!.count
            lock.withLock { added = n }
            let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
            if n >= frames || now - shown > 0.25, let like {
                shown = now
                let p = stack!.preview(edge: 480, pattern: like.pattern, black: like.black, white: like.white,
                                       cameraToXYZ: like.cameraToXYZ, gain: like.gain)
                progress(Double(n) / Double(frames), n, p.width, p.height, p.rgb)
            }
            if n >= frames { end() }
        }

        private func end() {
            let first = lock.withLock { () -> Bool in
                defer { finished = true }
                return !finished
            }
            if first { done.signal() }
        }

        /// What was added; no more after.
        func finish() -> (stack: Stack?, like: ShotWriter.Frame?, dropped: Int, early: Int) {
            lock.withLock { finished = true }
            return (stack, like, dropped, lock.withLock { early })
        }
    }

    // MARK: Brackets and bursts

    /// A bracket or a burst (Still's Bracketing; docs/PHOTO-MODE.md, "Brackets and bursts"): the main camera's frames
    /// one after another, each a DNG in `folder`, and `shot.json` with each one's time and exposure. The focus and
    /// white are held meanwhile, and the exposure, focus and white are as they were after the last frame.
    ///
    /// The first frames as the camera has them (its own exposure, or the hand's), in a row from the press; then what
    /// `Bracketing.Plan` asks for from what the first of them shows, set by the camera's custom exposure: a bracket's
    /// darker frames while something is too bright, and its brighter ones; a burst's brighter ones, where nothing is too
    /// bright for them. The first frame of an exposure asked for is taken only once its own metadata shows it
    /// (`Bracketing.shows`), and the frames are written as the camera goes on.
    ///
    /// The camera opened with depth (`Options.series`), the LiDAR's map is taken after the last frame, while the frames
    /// still to be written are, and goes into the first one's DNG. A map that does not come is a note, not an error.
    ///
    /// `progress` has the frames taken and written so far and how many there will be, from the camera's queue and
    /// the caller's. Blocks for as long as it takes: call it off the main thread.
    ///
    /// `lowLight` is its own way (`lowLight`, below): frames of one exposure chosen before the first, until `stopped`
    /// or its plan says so.
    public func series(_ kind: Shot.Series, into folder: URL, date: Date = Date(),
                       progress: @escaping @Sendable (_ taken: Int, _ written: Int, _ of: Int) -> Void = { _, _, _ in },
                       stopped: @escaping @Sendable () -> Bool = { false }) throws -> Shot {
        guard triple == nil, let dev = devices[.main] else { throw err("a \(kind.rawValue) needs the main camera running by itself") }
        if kind == .lowLight {
            do { return try lowLight(dev, asks: 2, into: folder, date: date, progress: progress, stopped: stopped) } catch let none as NoFrame where !none.stopped {
                // Measured and asked for anew, as a second press does, which worked (the owner, 2026-12-31): without waiting for one.
                say("photo: low light: \(none.why) Once more by itself.")
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("motion.csv"))
                return try lowLight(dev, asks: 3, into: folder, date: date, progress: progress, stopped: stopped)
            }
        }
        let live = try ensureLive()
        waitForMeter()
        func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
        let started = clock()
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        var shotNotes = notes + setup + live

        shotNotes += heldWhite(dev)
        // The exposure, white and focus held, to be as they were after the last frame.
        let before = (exposure: dev.exposureMode, duration: dev.exposureDuration, iso: dev.iso, white: dev.whiteBalanceMode, focus: dev.focusMode)
        try dev.lockForConfiguration()
        if dev.exposureMode != .custom, dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
        if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
        if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
        dev.unlockForConfiguration()
        let putBack: @Sendable () -> Void = {
            guard (try? dev.lockForConfiguration()) != nil else { return }
            if dev.isWhiteBalanceModeSupported(before.white) { dev.whiteBalanceMode = before.white }
            if dev.isFocusModeSupported(before.focus) { dev.focusMode = before.focus }
            if before.exposure == .custom {
                dev.setExposureModeCustom(duration: before.duration, iso: before.iso)
            } else if dev.isExposureModeSupported(before.exposure) {
                dev.exposureMode = before.exposure
            }
            dev.unlockForConfiguration()
        }
        let restored = Once()
        let restore: @Sendable () -> Void = { if restored.first() { putBack() } }
        let run = SeriesRun()
        lock.withLock { seriesRun = run }
        defer {
            lock.withLock { seriesRun = nil }
            restore()
        }

        let wantsDepth = depthWay == .after
        var writer = try ShotWriter.Series(kind, into: folder, date: date, orientation: Self.tiffOrientation(rotation: angle), model: Self.model,
                                           depthToCome: wantsDepth)
        // How the phone moved meanwhile, beside the frames (`motion.csv`, Motion.swift), from a second and a half before the press:
        // what the hand's shake did to each frame (the owner, 2026-12-30: "Integrate the motion sensors if it helps to counteract
        // some motion blur by ignoring moments when the camera was moving").
        motion.begin(in: folder)
        let moved = Once()
        let endMotion: @Sendable () -> String? = { [motion] in moved.first() ? Self.motionNote(motion.end()) : nil }
        defer { _ = endMotion() }
        // The first frame as the camera has it: the moment the shutter was pressed, and what the others are exposed
        // from and held against. Those after it are asked for with it, so that none is missed while it is looked at.
        run.want(Bracketing.burstFrames, after: started)
        guard let first = run.next(seconds: 3) else { throw err("no frame came from the main camera" + run.said) }
        // Its own metadata's time and ISO, or else what the camera said it held (`copyFrame`).
        guard let seconds = first.frame.camera.exposureSeconds, let iso = first.frame.camera.iso, seconds > 0, iso > 0 else {
            throw err("the camera does not say how its frame was exposed")
        }
        let format = dev.activeFormat
        let limits = Bracketing.Limits(
            iso: Double(format.minISO)...Double(format.maxISO), shortest: format.minExposureDuration.seconds,
            longest: max(seconds, min(format.maxExposureDuration.seconds, dev.activeVideoMaxFrameDuration.seconds)))
        let seen = Bracketing.Seen(first.frame)
        // The lens's focal length in a frame's pixels: what the frame says, else from its length on 35 mm film (the main
        // lens's 24 mm is 0.7 of a frame's width), else the lens's own.
        let film = first.frame.camera.focalLength35 ?? (options.lens == .ultraWide ? 13 : options.lens == .telephoto ? 100 : options.lens == .front ? 20 : 24)
        let focal = first.frame.camera.intrinsics?.first ?? 0.7 * film / 24 * Double(first.frame.camera.width)
        var plan = Bracketing.Plan(kind, seconds: seconds, iso: iso, recorded: first.frame.recorded ?? seconds * iso, seen: seen, limits: limits,
                                   focal: focal, byHand: before.exposure == .custom)
        let own = run.settle(plan.own)
        var said = [String(format: "%d frames of %@ at ISO %.0f, the first %.0f ms after the shutter; its brightest at %.2f of white, %.3f %% of it lost",
                           own, Self.shutterLabel(seconds), iso, (first.frame.camera.time - started) * 1000, seen.bright, seen.lost * 100)]
        // Taken and still to be written, in order, each with the stops it was asked for.
        var ready: [(frame: ShotWriter.Frame, step: Double?)] = [(first.frame, kind == .bracket ? 0 : nil)]
        var written = 0, last = first.frame.camera.time
        func write(_ most: Int) throws {
            for f in ready.prefix(most) {
                progress(min(max(run.count, written + 1), plan.count), written, plan.count)
                // One lens alone in the main camera's place: the files are that lens's.
                var frame = f.frame
                frame.camera = named(frame.camera)
                try writer.add(frame, step: f.step)
                written += 1
                progress(min(max(run.count, written), plan.count), written, plan.count)
            }
            ready.removeFirst(min(most, ready.count))
        }
        func fetch(_ step: Double?) throws -> SeriesRun.Taken {
            guard let got = run.next(seconds: 4) else {
                throw err("frame \(written + ready.count + 1) of the \(kind.rawValue)'s \(plan.count) did not come" + run.said)
            }
            ready.append((got.frame, step))
            last = got.frame.camera.time
            progress(min(max(run.count, written), plan.count), written, plan.count)
            return got
        }
        for _ in 1..<own { _ = try fetch(kind == .bracket ? 0 : nil) }
        var next = plan.next()
        while let ask = next {
            // Within what the camera takes, exactly: it refuses any other.
            let duration = min(max(CMTime(seconds: ask.seconds, preferredTimescale: 1_000_000_000), format.minExposureDuration), format.maxExposureDuration)
            let askedISO = min(max(Float(ask.iso), format.minISO), format.maxISO)
            let at = clock()
            try dev.lockForConfiguration()
            dev.setExposureModeCustom(duration: duration, iso: askedISO) { sync in run.inPlace(from: CMTimeGetSeconds(sync)) }
            dev.unlockForConfiguration()
            run.want(ask.frames, after: at, asked: (duration.seconds, Double(askedISO)), giveUp: at + 1.5)
            // One of those before it, written while the camera changes.
            try write(1)
            let got = try fetch(ask.stops), f = got.frame.camera, shows = Bracketing.Seen(got.frame)
            plan.came(recorded: got.frame.recorded, seen: shows)
            var line = String(format: "%d at %+.1f EV: %@ at ISO %.0f, %.0f ms after it was asked", ask.frames, ask.stops,
                              Self.shutterLabel(f.exposureSeconds ?? 0), f.iso ?? 0, (f.time - at) * 1000)
            if let r = got.frame.recorded, let r0 = first.frame.recorded { line += String(format: ", %+.1f EV of light", log2(r / r0)) }
            line += String(format: ", its brightest at %.2f of white", shows.bright)
            if got.passed > 0 { line += ", \(got.passed) frames let go before" }
            if !got.stated { line += "; the frame does not say its exposure: taken once the camera said it was in place" }
            if got.stated, !got.shown {
                line += String(format: "; asked %@ at ISO %.0f, which no frame showed in time", Self.shutterLabel(duration.seconds), Double(askedISO))
            }
            said.append(line)
            for _ in 1..<max(ask.frames, 1) { _ = try fetch(ask.stops) }
            next = plan.next()
        }
        // The camera is the screen's again while the files are written.
        restore()
        // The depth meanwhile, on a thread of its own: it changes only the session. Waited for whatever becomes of the
        // files, for the camera is not back before it ends.
        let after = DepthAfter()
        if wantsDepth {
            lock.withLock { seriesRun = nil }
            DispatchQueue.global(qos: .userInitiated).async {
                let came = self.depthAloneAndBack()
                // The camera's format set again puts its exposure, white and focus to the camera's own: a hand's is
                // set again.
                putBack()
                after.end(came.depth, came.notes)
            }
        }
        let files = Result { try write(ready.count) }
        let motionSaid = endMotion()
        var depth: (depth: ShotWriter.Depth?, notes: [String]) = wantsDepth ? after.wait() : (nil, [])
        depth.depth = turned(depth.depth, since: first.frame.camera)
        try files.get()
        shotNotes.append("\(kind.rawValue): " + said.joined(separator: "; "))
        shotNotes.append(String(format: "%.0f ms from the shutter to the last frame", (last - started) * 1000))
        if let motionSaid { shotNotes.append(motionSaid) }
        shotNotes += depth.notes
        if let d = depth.depth {
            shotNotes.append(Self.turnNote(d))
            shotNotes.append(String(format: "depth %.0f ms from the first frame, %.0f ms from the last",
                                    (d.time - first.frame.camera.time) * 1000, (d.time - last) * 1000))
        }
        if run.failures.count > 0 { shotNotes += run.failures }
        shotNotes.append("thermal state: \(Phone.thermal)")
        return try writer.finish(reference: 0, depth: depth.depth, notes: shotNotes)
    }

    /// Low light (Still's LowLightPlan; docs/PHOTO-MODE.md, "Low light"): frames of one exposure, each as long as
    /// the hand read just before the press allows, as bright as the camera's own exposure, written as they come,
    /// until enough are in, the plan's limits, or `stopped`. Only frames whose own metadata shows the exposure asked
    /// for are taken (or, of frames that state none, those from when the camera says it is in place).
    ///
    /// The frame time is changed as a long exposure's is and no other way (`longExposure`: the longest frame time
    /// raised first, then the shortest, then the exposure; asked again twice at most; a camera that gives no frame
    /// for `ExposureByHand.patience` has stopped): changing to frames of 1 s is where iOS's camera service hung on
    /// the owner (docs/PHOTO-MODE.md, "What spoiled some of them").
    ///
    /// Held at most: the frame being written and those that came meanwhile, 19 MB each as the sensor packs them
    /// (4224 × 3024 at 12 bits), and one unpacked for its DNG (25 MB). A frame is written in less time than the
    /// next takes, so two or three; all sixteen (310 MB) only if the files stood still. No depth is taken.
    ///
    /// `asks`: how many times the exposure is asked for before the shot is given up (`NoFrame`).
    private func lowLight(_ dev: AVCaptureDevice, asks most: Int, into folder: URL, date: Date,
                          progress: @escaping @Sendable (_ taken: Int, _ written: Int, _ of: Int) -> Void,
                          stopped: @escaping @Sendable () -> Bool) throws -> Shot {
        let live = try ensureLive()
        waitForMeter()
        func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
        let started = clock()
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        var shotNotes = notes + setup + live
        let format = dev.activeFormat
        // The lens's focal length in a frame's sensels, before any frame says its own: from its length on 35 mm film.
        let film: Double = options.lens == .ultraWide ? 13 : options.lens == .telephoto ? 100 : options.lens == .front ? 20 : 24
        let wide = Double(max(CMVideoFormatDescriptionGetDimensions(format.formatDescription).width, CMVideoFormatDescriptionGetDimensions(format.formatDescription).height))
        var focal = 0.7 * film / 24 * wide
        // The hand over the second before the finger, the camera's own exposure, and what a hand set.
        let hand = LowLightPlan.hand(motion.rates(since: started - LowLightPlan.finger - LowLightPlan.listens - 0.4), before: started, focal: focal)
        let own = ownExposure ?? Self.own(dev)
        let byHand = lock.withLock { handExposed }
        let limits = Bracketing.Limits(iso: Double(format.minISO)...Double(format.maxISO), shortest: format.minExposureDuration.seconds, longest: longestFrame)
        let choice = LowLightPlan.choose(hand: hand, focal35: film, own: (own.seconds * pow(2, -Double(own.offset)), Double(own.iso)), limits: limits,
                                         seconds: byHand?.seconds, iso: byHand?.iso.map(Double.init))
        // Within what the camera takes, exactly: it refuses any other.
        let duration = min(max(CMTime(seconds: choice.seconds, preferredTimescale: 1_000_000), format.minExposureDuration), format.maxExposureDuration)
        let iso = min(max(Float(choice.iso), format.minISO), format.maxISO)
        progress(0, 0, choice.frames)

        // The white is held for every frame: one the camera is still looking for is waited for, a second at most.
        shotNotes += heldWhite(dev, waiting: 1) + steadyNote()
        let before = (max: dev.activeVideoMaxFrameDuration, exposure: dev.exposureMode,
                      duration: dev.exposureDuration, iso: dev.iso, white: dev.whiteBalanceMode, focus: dev.focusMode)
        let run = SeriesRun()
        try dev.lockForConfiguration()
        // The longest frame time raised, then the exposure, as a shutter set by hand is (`expose`): each of the owner's long
        // shutters chosen so was taken. The shortest is left alone: set to the same as the longest at the moment of the press,
        // with the exposure the camera's own until then, is how iOS's camera service hung three times on 2026-12-29.
        let frameTime = CMTime(seconds: max(duration.seconds, 1.0 / 30), preferredTimescale: 1_000_000)
        if frameTime > dev.activeVideoMaxFrameDuration { dev.activeVideoMaxFrameDuration = frameTime }
        if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
        if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
        let ask = { dev.setExposureModeCustom(duration: duration, iso: iso) { sync in run.inPlace(from: CMTimeGetSeconds(sync)) } }
        ask()
        dev.unlockForConfiguration()
        // Back as the screen had it: the frame times, the focus and white, the hand's exposure or the camera's own.
        let restored = Once()
        let restore: @Sendable () -> Void = {
            guard restored.first(), (try? dev.lockForConfiguration()) != nil else { return }
            dev.activeVideoMaxFrameDuration = before.max
            if dev.isWhiteBalanceModeSupported(before.white) { dev.whiteBalanceMode = before.white }
            if dev.isFocusModeSupported(before.focus) { dev.focusMode = before.focus }
            if before.exposure == .custom {
                dev.setExposureModeCustom(duration: before.duration, iso: before.iso)
            } else if dev.isExposureModeSupported(before.exposure) {
                dev.exposureMode = before.exposure
            }
            dev.unlockForConfiguration()
        }
        // Only frames that show the exposure asked for, from the press on: none is given up for.
        run.want(choice.frames + (choice.atRest ? LowLightPlan.letsGo : 0), after: started, asked: (duration.seconds, Double(iso)), giveUp: .infinity)
        lock.withLock { seriesRun = run }
        defer {
            lock.withLock { seriesRun = nil }
            restore()
        }
        var writer = try ShotWriter.Series(.lowLight, into: folder, date: date, orientation: Self.tiffOrientation(rotation: angle), model: Self.model)
        motion.begin(in: folder)
        let moved = Once()
        let endMotion: @Sendable () -> String? = { [motion] in moved.first() ? Self.motionNote(motion.end()) : nil }
        defer { _ = endMotion() }

        var frames: [Shot.Camera] = [], shakes: [Double?] = [], gone: [Double] = []
        func shake(_ f: Shot.Camera) -> Double? {
            let at = Shake.exposed(time: f.time, seconds: f.exposureSeconds ?? duration.seconds)
            return Shake.blur(motion.rates(since: at.from - 0.2), from: at.from, to: at.to, focal: f.intrinsics?.first ?? focal)
        }
        func keep(_ got: SeriesRun.Taken) throws {
            var frame = got.frame
            frame.camera = named(frame.camera)
            if let f = frame.camera.intrinsics?.first, f > 0 { focal = f }
            // More are asked for than are wanted, on a rest: for a first one the finger jolted.
            guard frames.count < choice.frames else { return }
            let moved = shake(frame.camera)
            if let moved, LowLightPlan.lets(go: moved, choice: choice, taken: frames.count, gone: gone.count) {
                gone.append(moved)
                return
            }
            frames.append(frame.camera)
            shakes.append(moved)
            progress(min(max(run.count - gone.count, frames.count), choice.frames), frames.count - 1, choice.frames)
            try writer.add(frame)
            progress(min(max(run.count - gone.count, frames.count), choice.frames), frames.count, choice.frames)
        }
        let again = 5 * max(duration.seconds, 1.0 / 30) + 0.5
        var askAgain = clock() + again, asks = 1
        var why: LowLightPlan.Stop?
        while why == nil {
            if let got = run.next(seconds: 0.1, goingOn: true) { try keep(got) }
            let now = clock()
            let first = frames.first.map { Shake.exposed(time: $0.time, seconds: duration.seconds).from } ?? now
            let ended = frames.last.map { Shake.exposed(time: $0.time, seconds: duration.seconds).to } ?? now
            // A shake not known when its frame came (the gyroscope's last samples come after it) may be by now.
            for i in shakes.indices where shakes[i] == nil { shakes[i] = shake(frames[i]) }
            why = LowLightPlan.stop(shakes: shakes, choice: choice, ended: ended - first, elapsed: now - first, tapped: stopped(), silent: now - run.lastCame)
            // Frames, and none of the exposure asked for: asked once or twice more, as a long exposure does.
            if why == nil, run.count == 0, now > askAgain {
                guard asks < most else { break }
                if (try? dev.lockForConfiguration()) != nil {
                    ask()
                    dev.unlockForConfiguration()
                }
                asks += 1
                askAgain = now + again
            }
        }
        // No more are taken; those that came while one was written are of the exposure asked for, and kept.
        run.stop()
        restore()
        while let got = run.next(seconds: 0, goingOn: true) { try keep(got) }
        let motionSaid = endMotion()
        guard let last = frames.last, let first = frames.first else {
            throw NoFrame(stopped: why == .tapped, why: why == .tapped ? "Low light was stopped before its first frame."
                          : why == .camera ? "The camera stopped before the first frame. Try again in a moment."
                          : "The camera did not take the exposure asked for (\(run.passedInAll) frames of another\(run.lastOther.map { ", the last " + $0 } ?? ""); asked \(asks) times for \(Self.shutterLabel(duration.seconds)) at ISO \(Int(iso)))\(run.said). Try again.")
        }
        for i in shakes.indices where shakes[i] == nil { shakes[i] = shake(frames[i]) }
        let began = Shake.exposed(time: first.time, seconds: duration.seconds).from, ended = Shake.exposed(time: last.time, seconds: duration.seconds).to
        shotNotes += LowLightPlan.notes(hand: hand, choice: choice, shakes: shakes, stop: why ?? .camera, first: began - started, all: ended - started,
                                        passed: run.passedInAll, gone: gone)
        if why == .camera { shotNotes.append(ExposureByHand.stoppedNote(frames: frames.count, of: choice.frames)) }
        if asks > 1 { shotNotes.append("the exposure asked for \(asks) times") }
        if let motionSaid { shotNotes.append(motionSaid) }
        if depthWay == .after { shotNotes.append("depth: not taken in low light") }
        if run.failures.count > 0 { shotNotes += run.failures }
        shotNotes.append("thermal state: \(Phone.thermal)")
        return try writer.finish(reference: LowLightPlan.reference(shakes), notes: shotNotes)
    }

    /// Low light ended with no frame: why, and whether by a tap.
    private struct NoFrame: LocalizedError {
        let stopped: Bool
        let why: String
        var errorDescription: String? { why }
    }

    /// The depth taken on another thread while a series' files are written.
    private final class DepthAfter: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var came: (depth: ShotWriter.Depth?, notes: [String]) = (nil, [])

        func end(_ depth: ShotWriter.Depth?, _ notes: [String]) {
            came = (depth, notes)
            done.signal()
        }

        /// Once: `end` came before it returns.
        func wait() -> (depth: ShotWriter.Depth?, notes: [String]) {
            done.wait()
            return came
        }
    }

    /// What `motion.csv` holds, for the shot's notes.
    private static func motionNote(_ said: [String: Any]) -> String? {
        guard let n = said["samples"] as? Int, n > 0, let rate = said["rate"] as? Double else { return nil }
        return String(format: "motion: %d samples, %.0f a second", n, rate)
    }

    /// A shutter as the screen writes it: `1/60 s`, `2.0 s`.
    private static func shutterLabel(_ seconds: Double) -> String {
        seconds >= 1 ? String(format: "%.1f s", seconds) : String(format: "1/%.0f s", 1 / max(seconds, 1e-9))
    }

    /// Something done once, whichever queue asks first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool {
            lock.withLock {
                defer { done = true }
                return !done
            }
        }
    }

    /// A bracket's or a burst's frames as they come, on the camera's queue: those asked for (`want`) are copied and
    /// kept until the caller takes them (`next`).
    private final class SeriesRun: @unchecked Sendable {
        /// A frame, whether its own metadata states its exposure, whether that is the exposure asked for, and how
        /// many frames were let go before it.
        typealias Taken = (frame: ShotWriter.Frame, stated: Bool, shown: Bool, passed: Int)

        private let lock = NSLock()
        private let came = DispatchSemaphore(value: 0)
        private var left = 0
        private var after = 0.0
        private var asked: (seconds: Double, iso: Double)?
        private var giveUp = Double.infinity
        /// From when the camera says the exposure asked for is in place.
        private var placed: Double?
        private var passed = 0
        private var taken: [Taken] = []
        private var total = 0
        private var problems: [String] = []
        /// When the camera's last frame came, of any exposure (the host clock), and how many frames of another
        /// exposure have been let go since the run began.
        private var cameAt = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        private var letGo = 0
        var lastCame: Double { lock.withLock { cameAt } }
        var passedInAll: Int { lock.withLock { letGo } }
        /// The exposure of the last frame let go, as it says it.
        private var other: (seconds: Double, iso: Double)?
        var lastOther: String? { lock.withLock { other }.map { String(format: "%.4f s at ISO %.0f", $0.seconds, $0.iso) } }

        /// No more frames are taken; those taken already stay to be fetched.
        func stop() { lock.withLock { left = 0 } }

        /// How many frames have been taken in all.
        var count: Int { lock.withLock { total } }
        var failures: [String] { lock.withLock { problems } }
        /// What went wrong, for an error's sentence.
        var said: String { lock.withLock { problems.isEmpty ? "" : ": " + problems.joined(separator: "; ") } }

        /// Asks for the next `n` frames from `after`. With `asked`, only a frame whose metadata shows that exposure;
        /// from `giveUp`, should none have, the first the camera says has it.
        func want(_ n: Int, after: Double, asked: (seconds: Double, iso: Double)? = nil, giveUp: Double = .infinity) {
            lock.withLock {
                (left, self.after, self.asked, self.giveUp, passed) = (n, after, asked, giveUp, 0)
                // The camera may have answered before this: what it said then stands if it is of this change.
                if let t = placed, t < after { placed = nil }
            }
        }

        /// No more than `n` frames in all of what was asked for, or as many as were taken already: how many it will be.
        func settle(_ n: Int) -> Int {
            lock.withLock {
                left = min(left, max(0, n - total))
                return max(n, total)
            }
        }

        /// The camera's word that the exposure asked for is in place from the frame at `time`.
        func inPlace(from time: Double) {
            // A change the next one overtook has no time.
            if time.isFinite { lock.withLock { placed = time } }
        }

        func take(_ sb: CMSampleBuffer, camera: StillCamera) {
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            guard let want = lock.withLock({ () -> (asked: (seconds: Double, iso: Double)?, giveUp: Double, placed: Double?)? in
                cameAt = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                return left > 0 && t >= after ? (asked, giveUp, placed) : nil
            }) else { return }
            // How this frame says it was exposed.
            let exif = CMGetAttachment(sb, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil) as? [String: Any]
            let seconds = (exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
            let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            let stated = (seconds ?? 0) > 0 && (iso ?? 0) > 0
            var shown = true
            if let asked = want.asked {
                shown = Bracketing.shows(seconds: seconds, iso: iso, asked: asked)
                // A frame that states no exposure is taken on the camera's word; one that states another, only when
                // no frame has shown the one asked for in time, and then on the camera's word too.
                let onItsWord = want.placed.map { t >= $0 } ?? false
                guard shown || (onItsWord && (!stated || t >= want.giveUp)) || t >= want.giveUp + 1 else {
                    lock.withLock { passed += 1; letGo += 1; other = (seconds ?? 0, iso ?? 0) }
                    return
                }
            }
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            do {
                let frame = try camera.copyFrame(pb, sb: sb, camera: .main, time: t)
                lock.withLock {
                    taken.append((frame, stated, shown, passed))
                    left -= 1
                    total += 1
                }
                came.signal()
            } catch {
                lock.withLock { problems.append("a frame could not be kept: \((error as NSError).localizedDescription)") }
            }
        }

        /// The next frame taken, waiting up to `seconds` for it. When none came the run takes no more, unless
        /// `goingOn` (the low light mode looks every tenth of a second, and ends the run itself).
        func next(seconds: Double, goingOn: Bool = false) -> Taken? {
            guard came.wait(timeout: .now() + seconds) == .success else {
                if !goingOn { lock.withLock { left = 0 } }
                return nil
            }
            return lock.withLock { taken.isEmpty ? nil : taken.removeFirst() }
        }
    }

    // MARK: Panoramas

    /// One frame, the first after now, of the lens open (`Options.lens`, by its name), and how it turns upright.
    /// Blocks for a frame or two: call it off the main thread.
    public func grab() throws -> (frame: ShotWriter.Frame, orientation: UInt16) {
        _ = try ensureLive()
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        lock.withLock { pending = Pending(after: now, wantsDepth: false) }
        defer { lock.withLock { pending = nil } }
        for _ in 0..<100 {
            if let frame = lock.withLock({ pending?.frames[.main] }) {
                var f = frame
                f.camera.name = options.lens.rawValue
                return (f, Self.tiffOrientation(rotation: angle))
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let failures = lock.withLock { pending?.failures ?? [] }
        throw err("no frame came from the \(options.lens.label) camera" + (failures.isEmpty ? "" : ": " + failures.joined(separator: "; ")))
    }

    /// Holds the exposure, white and focus as they are now (a panorama's frames alike), or lets the camera choose
    /// them again (an exposure by hand stays as it was set).
    /// `focusing`: the autofocus goes on (held later, by `holdFocus`).
    public func hold(_ on: Bool, focusing: Bool = false) {
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        if on {
            if dev.exposureMode != .custom, dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
            if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
            if !focusing, dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
        } else {
            if dev.exposureMode == .locked, dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
        }
    }

    /// `count` frames in a row of the lens open, the first after now, as fast as the camera gives them, and how they
    /// turn upright: one direction of a panorama, to be merged into one frame (Still's BurstMerge). Fewer if the camera
    /// stopped giving them. Blocks until they came: call it off the main thread.
    public func burst(_ count: Int) throws -> (frames: [ShotWriter.Frame], orientation: UInt16) {
        guard count > 1 else {
            let one = try grab()
            return ([one.frame], one.orientation)
        }
        return try burst(count) { run, now in run.want(count, after: now) }
    }

    /// The same, each exposed `seconds` at `iso`, the white and the focus held as they are: a direction of a panorama
    /// whose directions are each exposed on their own. As a bracket's, a frame is one of them only once its own metadata
    /// shows that exposure (or, where it shows none, once the camera says it is in place).
    public func burst(_ count: Int, seconds: Double, iso: Float) throws -> (frames: [ShotWriter.Frame], orientation: UInt16) {
        guard let dev = devices[.main], dev.isExposureModeSupported(.custom) else {
            hold(true)
            return try burst(count)
        }
        return try burst(count) { run, now in
            let f = dev.activeFormat
            let wanted = CMTime(seconds: min(seconds, max(dev.activeVideoMaxFrameDuration.seconds, f.minExposureDuration.seconds)),
                                preferredTimescale: 1_000_000_000)
            let duration = min(max(wanted, f.minExposureDuration), f.maxExposureDuration)
            let iso = min(max(iso, f.minISO), f.maxISO)
            try dev.lockForConfiguration()
            defer { dev.unlockForConfiguration() }
            if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
            if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
            dev.setExposureModeCustom(duration: duration, iso: iso) { sync in run.inPlace(from: CMTimeGetSeconds(sync)) }
            run.want(count, after: now, asked: (duration.seconds, Double(iso)), giveUp: now + 0.8)
        }
    }

    /// `count` frames of the lens open as `ask`, given the host clock's time, asks the run for them.
    private func burst(_ count: Int, ask: (SeriesRun, Double) throws -> Void) throws -> (frames: [ShotWriter.Frame], orientation: UInt16) {
        _ = try ensureLive()
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        let run = SeriesRun()
        lock.withLock { seriesRun = run }
        defer { lock.withLock { seriesRun = nil } }
        try ask(run, now)
        var frames: [ShotWriter.Frame] = []
        for _ in 0..<count {
            guard let got = run.next(seconds: 2) else { break }
            var f = got.frame
            f.camera.name = options.lens.rawValue
            frames.append(f)
        }
        guard !frames.isEmpty else { throw err("no frame came from the \(options.lens.label) camera" + run.said) }
        return (frames, Self.tiffOrientation(rotation: angle))
    }

    /// What one frame may be exposed with (Still's Bracketing.Limits): the ISOs, the shortest exposure, and the
    /// longest the stream gives without slowing.
    public var limits: Bracketing.Limits? {
        guard let dev = devices[.main] else { return nil }
        let f = dev.activeFormat
        return Bracketing.Limits(iso: Double(f.minISO)...Double(f.maxISO), shortest: f.minExposureDuration.seconds,
                                 longest: min(f.maxExposureDuration.seconds, dev.activeVideoMaxFrameDuration.seconds))
    }

    /// Holds the exposure a survey chose (`seconds` at `iso`), the white as it is now, and the focus at
    /// `lensPosition` (0 nearest to 1 farthest; nil, where it is): every frame of a panorama alike. `focusing`: the
    /// autofocus goes on (held later, by `holdFocus`).
    public func hold(seconds: Double, iso: Float, lensPosition: Float?, focusing: Bool = false) {
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        let f = dev.activeFormat
        if dev.isExposureModeSupported(.custom) {
            let longest = min(f.maxExposureDuration.seconds, dev.activeVideoMaxFrameDuration.seconds)
            let s = min(max(seconds, f.minExposureDuration.seconds), longest)
            dev.setExposureModeCustom(duration: CMTime(seconds: s, preferredTimescale: 1_000_000), iso: min(max(iso, f.minISO), f.maxISO))
        } else if dev.isExposureModeSupported(.locked) {
            dev.exposureMode = .locked
        }
        if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
        if focusing { return }
        if let lensPosition, dev.isLockingFocusWithCustomLensPositionSupported {
            dev.setFocusModeLocked(lensPosition: min(max(lensPosition, 0), 1))
        } else if dev.isFocusModeSupported(.locked) {
            dev.focusMode = .locked
        }
    }

    /// Waits until the camera is exposing as `hold(seconds:iso:lensPosition:)` asked, or for `timeout`: an exposure
    /// set takes a few frames to be the stream's, and a burst begun at once would have frames of the exposure before
    /// among its first. Then two frames more, those under way when it changed. Blocks: call it off the main thread.
    public func settle(seconds: Double, timeout: Double = 0.6) {
        guard let dev = devices[.main] else { return }
        let f = dev.activeFormat
        let asked = min(max(seconds, f.minExposureDuration.seconds), min(f.maxExposureDuration.seconds, dev.activeVideoMaxFrameDuration.seconds))
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, dev.isAdjustingExposure || abs(dev.exposureDuration.seconds - asked) > 0.02 * asked {
            Thread.sleep(forTimeInterval: 0.01)
        }
        Thread.sleep(forTimeInterval: 2 * max(asked, dev.activeVideoMinFrameDuration.seconds))
    }

    /// The camera chooses its exposure again, by the whole of what it sees, the white and the focus staying as they are:
    /// between the directions of a panorama each exposed on its own.
    public func meter() {
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        guard dev.isExposureModeSupported(.continuousAutoExposure) else { return }
        // Not where a tap put it for the first photo.
        if dev.isExposurePointOfInterestSupported { dev.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        dev.exposureMode = .continuousAutoExposure
    }

    /// The exposure the camera chose for what it sees, once it has settled on it (or after `timeout`): how long its
    /// frame is, and the light it aims at (seconds × ISO), which in the dark is more than it gives. Blocks: call it off
    /// the main thread.
    public func metered(timeout: Double = 0.5) -> (seconds: Double, light: Double)? {
        guard let dev = devices[.main] else { return nil }
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, dev.isAdjustingExposure { Thread.sleep(forTimeInterval: 0.01) }
        let own = Self.own(dev)
        let light = own.seconds * Double(own.iso) * pow(2, -Double(own.offset))
        guard light > 0, light.isFinite else { return nil }
        return (own.seconds, light)
    }

    /// Lets go of a survey's hold: the camera chooses its exposure, white and focus again.
    public func letGo() {
        guard let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
        defer { dev.unlockForConfiguration() }
        if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
        if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
        if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
    }

    /// The exposure, focus and white the camera has now: what a panorama's frames are held at.
    public var held: (seconds: Double, iso: Double, lensPosition: Double, whiteBalanceGains: [Double])? {
        guard let dev = devices[.main] else { return nil }
        let g = dev.deviceWhiteBalanceGains
        return (dev.exposureDuration.seconds, Double(dev.iso), Double(dev.lensPosition),
                [Double(g.redGain), Double(g.greenGain), Double(g.blueGain)])
    }

    /// The frames' size, as the sensor reads them.
    public var frameSize: (width: Int, height: Int) {
        guard let f = devices[.main]?.activeFormat else { return (4032, 3024) }
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        return (Int(d.width), Int(d.height))
    }

    /// The lens's field of view across its long side, degrees.
    public var fieldOfView: Double { Double(devices[.main]?.activeFormat.videoFieldOfView ?? 70) }

    // MARK: The shutter

    /// Takes a shot into `folder`: the first frame of each camera after now, the depth, and `shot.json`. Blocks for
    /// as long as it takes (a frame or two, the depth alone a second more, then the files): call it off the main thread.
    public func take(into folder: URL, date: Date = Date()) throws -> Shot {
        let withFlash = lit
        let live = try ensureLive(lit: withFlash)
        waitForMeter()
        if triple != nil { return try takeSequence(into: folder, date: date, live: live) }
        if !lensesAfter.isEmpty { return try takeSwapping(into: folder, date: date, live: live) }
        let judged = lock.withLock { () -> [String] in
            defer { autoNote = nil }
            return autoNote.map { [$0] } ?? []
        }
        if withFlash { return try takeLit(into: folder, date: date, live: live + judged) }
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        let orientation = Self.tiffOrientation(rotation: angle)
        let inSession = depthWay == .throughLidarCamera || depthWay == .beside
        // A slow shutter the picture is not showing: set for the shot, and the picture's again after it.
        let slow = lock.withLock { unseen }
        lock.withLock { pending = Pending(after: now, wantsDepth: inSession, asked: slow) }
        func setSlow() {
            guard let slow, let dev = devices[.main], (try? dev.lockForConfiguration()) != nil else { return }
            defer { dev.unlockForConfiguration() }
            let frame = CMTime(seconds: slow.seconds, preferredTimescale: 1_000_000)
            if frame > dev.activeVideoMaxFrameDuration { dev.activeVideoMaxFrameDuration = frame }
            dev.setExposureModeCustom(duration: frame, iso: min(max(Float(slow.iso), isoRange.lowerBound), isoRange.upperBound))
        }
        setSlow()
        defer { if slow != nil, let hand = lock.withLock({ handExposed }) { expose(seconds: hand.seconds, iso: hand.iso) } }
        var got: Pending?
        // Two seconds, and for a slow shutter as long as six of its frames more; asked for again halfway.
        let looks = 100 + Int((slow?.seconds ?? 0) * 6 / 0.02)
        for look in 0..<looks {
            if slow != nil, look == looks / 2 { setSlow() }
            got = lock.withLock { () -> Pending? in
                guard let p = pending, p.frames.count == cameras.count, !p.wantsDepth || p.depth != nil else { return nil }
                pending = nil
                return p
            }
            if got != nil { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        var shotNotes = notes + setup + live + judged
        if got == nil {
            // Two seconds: what came, and a note of what did not.
            got = lock.withLock { () -> Pending? in
                defer { pending = nil }
                return pending
            }
            guard let g = got, g.frames[.main] != nil else {
                throw err(slow == nil ? "no frame came from the main camera" : "The camera did not take the shutter asked for. Try again.")
            }
            for c in cameras where g.frames[c] == nil { shotNotes.append("no frame came from the \(c.label) camera") }
            if g.wantsDepth, g.depth == nil { shotNotes.append("depth: no map came") }
        }
        var p = got!
        shotNotes += p.failures
        if depthWay == .after {
            let after = depthAloneAndBack()
            p.depth = p.frames[.main].map { turned(after.depth, since: $0.camera) } ?? after.depth
            if let d = p.depth { shotNotes.append(Self.turnNote(d)) }
            shotNotes += after.notes
        }
        var frames = cameras.compactMap { p.frames[$0] }
        // Where each camera sits against the main one.
        placeAgainstMain(&frames)
        let mainTime = frames.first { $0.camera.name == CaptureCamera.main.rawValue }?.camera.time ?? now
        let spread = frames.map { abs($0.camera.time - mainTime) }.max() ?? 0
        let together: Shot.Together = spread <= 0.001 ? .synchronised : .nearest
        shotNotes.append(String(format: "the %@ camera's frame %.0f ms after the shutter", options.lens.label, (mainTime - now) * 1000))
        if frames.count > 1 { shotNotes.append(String(format: "frames within %.1f ms of the main camera's", spread * 1000)) }
        if let d = p.depth { shotNotes.append(String(format: "depth %.0f ms from the main camera's frame", (d.time - mainTime) * 1000)) }
        shotNotes.append("thermal state: \(Phone.thermal)")
        // One lens alone in the main camera's place: the file is that lens's.
        if options.lens != .main { for i in frames.indices { frames[i].camera = named(frames[i].camera) } }
        return try ShotWriter.write(frames, depth: p.depth, into: folder, date: date, orientation: orientation, together: together,
                                    notes: shotNotes, model: Self.model, refine: refineDepth)
    }

    private func watchTurns() {
        motion.watch { [weak self] time, quaternion, gravity, rate in
            self?.lock.withLock { self?.turns.add(time: time, quaternion: quaternion, gravity: gravity, rate: rate) }
        }
        motion.start()
    }

    /// `depth` with how the phone turned from `frame`'s moment to its own, where the motion says.
    private func turned(_ depth: ShotWriter.Depth?, since frame: Shot.Camera) -> ShotWriter.Depth? {
        guard var depth else { return nil }
        let two = lock.withLock { (turns.rotation(at: frame.time), turns.rotation(at: depth.time)) }
        if let a = two.0, let b = two.1 { depth.turned = (b * a.transposed).m }
        return depth
    }

    /// How far that is, for the shot's notes.
    private static func turnNote(_ depth: ShotWriter.Depth) -> String {
        guard let m = depth.turned else { return "depth: the phone's motion does not say how it turned before the map" }
        return String(format: "depth: the phone turned %.2f° before the map, turned back", acos(max(-1, min(1, (m[0] + m[4] + m[8] - 1) / 2))) * 180 / .pi)
    }

    /// The one lens opened in the main camera's place: its frames under its name, with where it sits against the main one.
    private func named(_ camera: Shot.Camera) -> Shot.Camera {
        guard options.lens != .main else { return camera }
        var c = camera
        c.name = options.lens.rawValue
        if let main = AVCaptureDevice.default(CaptureCamera.main.deviceType, for: .video, position: .back), let own = devices[.main] {
            c.fromMain = Self.place(from: main, to: own)
        }
        return c
    }

    /// Where a camera sits against another: row-major 3 × 4, rotation then translation in millimetres.
    private static func place(from a: AVCaptureDevice, to b: AVCaptureDevice) -> [Double]? {
        guard let data = AVCaptureDevice.extrinsicMatrix(from: a, to: b), data.count >= MemoryLayout<matrix_float4x3>.size else { return nil }
        let m = data.withUnsafeBytes { $0.loadUnaligned(as: matrix_float4x3.self) }
        let cols = [m.columns.0, m.columns.1, m.columns.2, m.columns.3]
        return (0..<3).flatMap { r in cols.map { Double($0[r]) } }
    }

    /// Where each lens sits against the main one (`AVCaptureDevice.extrinsicMatrix`), into each frame's camera.
    private func placeAgainstMain(_ frames: inout [ShotWriter.Frame]) {
        guard let main = physical[.main] else { return }
        for i in frames.indices where frames[i].camera.name != CaptureCamera.main.rawValue {
            guard let c = CaptureCamera(rawValue: frames[i].camera.name), let dev = physical[c], let place = Self.place(from: main, to: dev) else { continue }
            frames[i].camera.fromMain = place
        }
    }

    /// The lenses one after another in the one session, each one's input swapped in: the telephoto, the main lens,
    /// the ultra wide, all at the exposure and white the main camera had when the shutter was pressed; then the main
    /// camera back on its own, and the depth.
    private func takeSwapping(into folder: URL, date: Date, live: [String]) throws -> Shot {
        guard let main = devices[.main], let out = videoOutputs.first,
              let mainInput = session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: { $0.device == main }) else {
            throw err("no main camera in the session")
        }
        func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
        let now = clock()
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        let orientation = Self.tiffOrientation(rotation: angle)
        var shotNotes = notes + setup + live
        // What the main camera has now. Its gains are 0 until it has found a white: up to half a second for it.
        let seconds = main.exposureDuration.seconds, iso = main.iso
        let most = main.maxWhiteBalanceGain
        func fits(_ g: AVCaptureDevice.WhiteBalanceGains) -> Bool {
            [g.redGain, g.greenGain, g.blueGain].allSatisfy { $0 >= 1 && $0 <= most }
        }
        var g = main.deviceWhiteBalanceGains
        for _ in 0..<25 where !fits(g) {
            Thread.sleep(forTimeInterval: 0.02)
            g = main.deviceWhiteBalanceGains
        }
        // The conversion raises an exception for gains outside 1…the most: checked first.
        let white = fits(g) ? main.temperatureAndTintValues(for: g) : nil
        if let white {
            shotNotes.append(String(format: "white: the main camera's, %.0f K, tint %.0f, for the three", white.temperature, white.tint))
        } else {
            shotNotes.append("white: the main camera had none yet; each lens its own")
        }

        var shown = mainInput
        func swapIn(_ dev: AVCaptureDevice) throws {
            guard shown.device != dev else { return }
            let input = dev == main ? mainInput : try AVCaptureDeviceInput(device: dev)
            session.beginConfiguration()
            session.removeInput(shown)
            guard session.canAddInput(input) else {
                session.addInput(shown)
                tried("the camera did not take its lens back") { session.commitConfiguration() }
                throw err("the session refuses it")
            }
            session.addInput(input)
            try commit("the next lens")
            shown = input
            if let conn = out.connection(with: .video) {
                if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
                if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
            }
            if (out.videoSettings?[kCVPixelBufferPixelFormatTypeKey as String] as? OSType) != Self.btp2 {
                guard out.availableVideoPixelFormatTypes.contains(Self.btp2) else { throw err("'btp2' not offered") }
                out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Self.btp2]
            }
        }
        var restored = false
        func backToMain() {
            guard !restored else { return }
            restored = true
            lock.withLock { sequenceLens = nil; pending = nil }
            try? swapIn(main)
            if (try? main.lockForConfiguration()) != nil {
                if main.isExposureModeSupported(.continuousAutoExposure) { main.exposureMode = .continuousAutoExposure }
                if main.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { main.whiteBalanceMode = .continuousAutoWhiteBalance }
                main.unlockForConfiguration()
            }
        }
        defer { backToMain() }

        var frames: [ShotWriter.Frame] = []
        for c in [CaptureCamera.telephoto, .main, .ultraWide] where c == .main || lensesAfter.contains(c) {
            guard let dev = devices[c] else { continue }
            let asked = clock()
            do {
                try swapIn(dev)
            } catch {
                shotNotes.append("\(c.label): \((error as NSError).localizedDescription)")
                continue
            }
            // The main camera's exposure and white, within what this lens holds; kept from the first frame with both.
            let syncs = Syncs()
            try dev.lockForConfiguration()
            if dev.isExposureModeSupported(.custom) {
                let f = dev.activeFormat
                let d = CMTime(seconds: min(max(seconds, f.minExposureDuration.seconds), f.maxExposureDuration.seconds), preferredTimescale: 1_000_000)
                syncs.expect()
                dev.setExposureModeCustom(duration: d, iso: min(max(iso, f.minISO), f.maxISO)) { syncs.set($0) }
            }
            if let white, dev.isLockingWhiteBalanceWithCustomDeviceGainsSupported, dev.maxWhiteBalanceGain >= 1 {
                var gains = dev.deviceWhiteBalanceGains(for: white)
                let top = dev.maxWhiteBalanceGain
                (gains.redGain, gains.greenGain, gains.blueGain) = (min(max(gains.redGain, 1), top), min(max(gains.greenGain, 1), top),
                                                                    min(max(gains.blueGain, 1), top))
                syncs.expect()
                dev.setWhiteBalanceModeLocked(with: gains) { syncs.set($0) }
            }
            dev.unlockForConfiguration()
            let ready = clock()
            var after = syncs.wait(seconds: 1) ?? ready
            if !(after > now - 1 && after < ready + 1) { after = ready + 1.0 / 15 }  // another clock: two frames on
            lock.withLock {
                sequenceLens = c
                pending = Pending(after: after, wantsDepth: false)
            }
            var frame: ShotWriter.Frame?
            for _ in 0..<100 {
                frame = lock.withLock { pending?.frames[c] }
                if frame != nil { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            shotNotes += lock.withLock { () -> [String] in
                defer { pending = nil; sequenceLens = nil }
                return pending?.failures ?? []
            }
            guard let frame else {
                shotNotes.append("\(c.label): no frame came in a second")
                continue
            }
            frames.append(frame)
            shotNotes.append(String(format: "%@: in %.0f ms, its frame %.0f ms after the shutter, 1/%.0f s, ISO %.0f",
                                    c.label, (ready - asked) * 1000, (frame.camera.time - now) * 1000,
                                    1 / (frame.camera.exposureSeconds ?? 1), frame.camera.iso ?? 0))
        }
        backToMain()
        return try finishSequence(frames, now: now, orientation: orientation, notes: shotNotes, into: folder, date: date)
    }

    /// Settings a lens is waiting for, and the time from which its frames have them all.
    private final class Syncs: @unchecked Sendable {
        private let lock = NSLock()
        private let done = DispatchSemaphore(value: 0)
        private var left = 0
        private var expected = 0
        private var latest = 0.0

        func expect() { lock.withLock { left += 1; expected += 1 } }

        func set(_ time: CMTime) {
            lock.withLock {
                latest = max(latest, time.seconds.isFinite ? time.seconds : 0)
                left -= 1
                if left == 0 { done.signal() }
            }
        }

        /// The time, or nil if the settings did not all apply in `seconds`; nil at once if none was asked.
        func wait(seconds: Double) -> Double? {
            guard lock.withLock({ expected }) > 0, done.wait(timeout: .now() + seconds) == .success else { return nil }
            return lock.withLock { latest }
        }
    }

    /// Through the triple camera: the telephoto, the main lens, the ultra wide, each the first frame it gives once
    /// the zoom has switched to it; then the depth, the LiDAR camera alone.
    private func takeSequence(into folder: URL, date: Date, live: [String]) throws -> Shot {
        guard let t = triple else { throw err("no triple camera") }
        func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
        let now = clock()
        let angle = rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) } ?? 90
        let orientation = Self.tiffOrientation(rotation: angle)
        var shotNotes = notes + setup + live
        var frames: [ShotWriter.Frame] = []
        defer {
            lock.withLock { sequenceLens = nil; pending = nil }
            if (try? t.lockForConfiguration()) != nil {
                t.videoZoomFactor = zooms[.main] ?? 1
                t.unlockForConfiguration()
            }
        }
        for c in [CaptureCamera.telephoto, .main, .ultraWide] {
            guard let zoom = zooms[c] else { continue }
            let asked = clock()
            try t.lockForConfiguration()
            t.videoZoomFactor = zoom
            t.unlockForConfiguration()
            var switched: Double?
            for _ in 0..<150 {
                if t.activePrimaryConstituent?.deviceType == c.deviceType { switched = clock(); break }
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard let switched else {
                shotNotes.append("\(c.label): the triple camera did not switch to it in 0.75 s (on \(t.activePrimaryConstituent?.localizedName ?? "none"))")
                continue
            }
            // A frame begun before the switch may still come: from the next frame on.
            lock.withLock {
                sequenceLens = c
                pending = Pending(after: switched + 1.0 / 60, wantsDepth: false)
            }
            var frame: ShotWriter.Frame?
            for _ in 0..<50 {
                frame = lock.withLock { pending?.frames[c] }
                if frame != nil { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            let failures = lock.withLock { () -> [String] in
                defer { pending = nil; sequenceLens = nil }
                return pending?.failures ?? []
            }
            shotNotes += failures
            guard let frame else {
                shotNotes.append("\(c.label): no frame came in 0.5 s after the switch")
                continue
            }
            frames.append(frame)
            shotNotes.append(String(format: "%@: switched %.0f ms after asked, its frame %.0f ms after the shutter, 1/%.0f s, ISO %.0f",
                                    c.label, (switched - asked) * 1000, (frame.camera.time - now) * 1000,
                                    1 / (frame.camera.exposureSeconds ?? 1), frame.camera.iso ?? 0))
        }
        return try finishSequence(frames, now: now, orientation: orientation, notes: shotNotes, into: folder, date: date)
    }

    /// One after another's end: the depth, the lenses placed, the files.
    private func finishSequence(_ frames: [ShotWriter.Frame], now: Double, orientation: UInt16, notes: [String],
                                into folder: URL, date: Date) throws -> Shot {
        var frames = frames, shotNotes = notes
        guard frames.contains(where: { $0.camera.name == CaptureCamera.main.rawValue }) else { throw err("no frame came from the main camera") }
        var depth: ShotWriter.Depth?
        if depthWay == .after {
            let after = depthAloneAndBack()
            depth = frames.first { $0.camera.name == CaptureCamera.main.rawValue }.map { turned(after.depth, since: $0.camera) } ?? after.depth
            if let d = depth { shotNotes.append(Self.turnNote(d)) }
            shotNotes += after.notes
        }
        placeAgainstMain(&frames)
        let times = frames.map(\.camera.time)
        let spread = (times.max() ?? 0) - (times.min() ?? 0)
        shotNotes.append(String(format: "the three frames within %.0f ms", spread * 1000))
        let mainTime = frames.first { $0.camera.name == CaptureCamera.main.rawValue }!.camera.time
        if let d = depth { shotNotes.append(String(format: "depth %.0f ms from the main camera's frame", (d.time - mainTime) * 1000)) }
        shotNotes.append("thermal state: \(Phone.thermal)")
        // The main camera's first: the file names and the depth follow it.
        let isMain = { (f: ShotWriter.Frame) in f.camera.name == CaptureCamera.main.rawValue }
        frames = frames.filter(isMain) + frames.filter { !isMain($0) }
        return try ShotWriter.write(frames, depth: depth, into: folder, date: date, orientation: orientation,
                                    together: spread <= 0.001 ? .synchronised : .nearest, notes: shotNotes, model: Self.model,
                                    refine: refineDepth)
    }

    /// The phone's model, as the system names it ("iPhone18,1").
    /// The phone's model (`iPhone18,1`), for the DNGs.
    public static let model: String = {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    /// TIFF's orientation for a picture the sensor reads that must turn `rotation` degrees clockwise to stand upright.
    /// One photo with the flash, and the camera back as it was: the photo output in the frames' place, in the running
    /// session, as the LiDAR camera takes the camera's for the depth (`depthSwappedIn`).
    /// What a photo with the flash needs kept from the moment the photo output took the frames' place.
    private struct FlashIn {
        let flash: FlashPhoto
        let kept: CameraFormat
        let video: AVCaptureVideoDataOutput
        let camera: AVCaptureDevice
        let fits: Bool
        let began: Double
        let swapped: Double
        let focus: String
        let capped: Bool
        let exposedBefore: String
        let lens: Float?
        let place: CGPoint?
        let lightOn: Bool
    }

    private static func hostClock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }

    /// A camera's exposure and white, for the notes.
    private static func exposure(_ camera: AVCaptureDevice) -> String {
        let g = camera.deviceWhiteBalanceGains
        return String(format: "1/%.0f s, ISO %.0f, white %.2f %.2f %.2f", 1 / max(camera.exposureDuration.seconds, 1e-6), camera.iso,
                      g.redGain, g.greenGain, g.blueGain)
    }

    /// The preview light out: the flash's own lights meter and take the photo.
    private func lightOut(_ camera: AVCaptureDevice) {
        guard (try? camera.lockForConfiguration()) != nil else { return }
        if camera.hasTorch, camera.torchMode != .off { camera.torchMode = .off }
        camera.unlockForConfiguration()
    }

    /// The photo output in the frames' place, the camera in iOS's photo format: for one photo (`forTake`), or to stay
    /// (fast flash). Nil: the camera is not running as that needs.
    private func flashIn(forTake: Bool) -> FlashIn? {
        func clock() -> Double { Self.hostClock() }
        func exposure() -> String { devices[.main].map(Self.exposure) ?? "" }
        guard session.isRunning, videoOutputs.count == 1, let video = videoOutputs.first, let camera = devices[.main] else {
            return nil
        }
        lock.withLock { reviving = true }
        let began = clock(), kept = CameraFormat(camera), flash = FlashPhoto()
        let (lens, place, lightOn) = lock.withLock { (handLens, tapped, light) }
        // Where the lens is, and whether it has stopped: a tap's focus found by the preview light is held as it is.
        let lensWas = camera.lensPosition, steady = !camera.isAdjustingFocus
        let exposedBefore = exposure()
        if forTake, lightOn { lightOut(camera) }
        session.beginConfiguration()
        session.removeOutput(video)
        let fits = session.canAddOutput(flash.output)
        if fits { session.addOutput(flash.output) }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        tried("the camera did not take the flash's photo format") { session.commitConfiguration() }
        // No RAW photo of a zoomed picture, nor any photo in Apple Log. And the focus, which the photo format took away:
        // the lens where a hand holds it; else the place tapped, else the camera's own choice, either found by the
        // flash's first lights, which is when there is light to focus by (the owner, 2026-12-26: "prioritize a manual
        // tap on the screen and fall back to automatic").
        var focus = "the camera's own", capped = false
        if (try? camera.lockForConfiguration()) != nil {
            if camera.videoZoomFactor != 1 { camera.videoZoomFactor = 1 }
            if [.appleLog, .appleLog2].contains(camera.activeColorSpace), camera.activeFormat.supportedColorSpaces.contains(.P3_D65) { camera.activeColorSpace = .P3_D65 }
            // A frame no longer than 1/30 s, only with `-photo.flash.cap YES`: tried on the owner's phone on 2026-12-27,
            // iOS's lights were shorter with it (about 1.25 s, from 2.4 to 2.7 s), but the files' white was no longer the
            // flash's (AsShotNeutral 0.544, 1, 0.427 in every photo without it; a different one in each with it).
            let cap = CMTime(value: 1, timescale: 30)
            // Second trial, 2026-12-27 (`-photo.flash.cap NO` leaves the frames alone): held again, and the photo asked
            // for only once the white has stopped moving (below). Without it iOS's lights took 2.04 to 2.17 s in six
            // photos, whether the focus was held or not: their time goes by the frames.
            // That trial (six photos, 11:49): the white moved again (the owner: "a little too cold"; AsShotNeutral from
            // 0.45, 1, 0.52 to 0.59, 1, 0.39) and iOS's lights took 1.9 to 2.5 s, no shorter. So only when asked for.
            if UserDefaults.standard.bool(forKey: "photo.flash.cap"), camera.activeVideoMaxFrameDuration > cap,
               camera.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameDuration <= cap && cap <= $0.maxFrameDuration }) {
                if camera.activeVideoMinFrameDuration > cap { camera.activeVideoMinFrameDuration = cap }
                camera.activeVideoMaxFrameDuration = cap
                capped = true
            }
            if let lens, camera.isLockingFocusWithCustomLensPositionSupported {
                camera.setFocusModeLocked(lensPosition: min(max(lens, 0), 1))
                focus = "held by hand"
            } else if place != nil, lightOn, steady, camera.isLockingFocusWithCustomLensPositionSupported {
                // Found before the shutter, with light to find it by: nothing left for the flash's first lights to look for.
                camera.setFocusModeLocked(lensPosition: lensWas)
                focus = String(format: "held where the tap had focused by the preview light (lens %.2f)", lensWas)
            } else if let place, camera.isFocusPointOfInterestSupported, camera.isFocusModeSupported(.continuousAutoFocus) {
                camera.focusPointOfInterest = place
                camera.focusMode = .continuousAutoFocus
                if camera.isExposurePointOfInterestSupported, camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposurePointOfInterest = place
                    camera.exposureMode = .continuousAutoExposure
                }
                focus = String(format: "on the place tapped (%.2f, %.2f)", place.x, place.y)
            }
            camera.unlockForConfiguration()
        }
        let stops = lock.withLock { bias }
        if stops != 0 { setBias(stops) }
        return FlashIn(flash: flash, kept: kept, video: video, camera: camera, fits: fits, began: began, swapped: clock(), focus: focus,
                       capped: capped, exposedBefore: exposedBefore, lens: lens, place: place, lightOn: lightOn)
    }

    /// The frames back in the photo output's place, the camera as it was: `flashIn` undone. Adds what happened to `said`.
    private func flashOut(_ f: FlashIn, said: inout [String]) {
        func clock() -> Double { Self.hostClock() }
        let left = clock()
        session.beginConfiguration()
        if session.outputs.contains(f.flash.output) { session.removeOutput(f.flash.output) }
        session.sessionPreset = .inputPriority
        let writes = session.canAddOutput(f.video)
        if writes { session.addOutput(f.video) }
        f.kept.restore(say)
        tried("the camera did not take its frames back after the flash") { session.commitConfiguration() }
        if let conn = f.video.connection(with: .video) {
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
            if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
        }
        var back = false
        do {
            guard writes else { throw err("the session refuses its frames back") }
            try rawFrames()
            let before = lock.withLock { frameCount }, put = clock()
            while !back, clock() - put < 1.5 {
                back = lock.withLock { frameCount } > before
                if !back { Thread.sleep(forTimeInterval: 0.01) }
            }
            said.append(String(format: back ? "after the flash: frames again %.0f ms after the photo format was left" : "after the flash: no frame in 1.5 s",
                               (clock() - left) * 1000))
        } catch {
            said.append("after the flash: \((error as NSError).localizedDescription)")
        }
        if back {
            lock.withLock { reviving = false }
        } else {
            session.stopRunning()
            f.kept.restore(say)
            do { try rawFrames() } catch { said.append("after the flash: \((error as NSError).localizedDescription)") }
            said.append("after the flash: " + bringBack(why: "after the flash").note)
        }
        // The camera's own exposure running again, unless a hand holds it (the app sets that one again).
        if ownExposure == nil, (try? f.camera.lockForConfiguration()) != nil {
            if f.camera.isExposureModeSupported(.continuousAutoExposure) { f.camera.exposureMode = .continuousAutoExposure }
            f.camera.unlockForConfiguration()
        }
        // The format given back took the focus and the preview light away: both as they were asked for.
        if f.lens == nil, let place = f.place { self.focus(at: place, exposing: ownExposure == nil) }
        if f.lightOn { applyLight() }
    }

    /// One photo with the flash, and the camera back as it was: the photo output in the frames' place, in the running
    /// session, as the LiDAR camera takes the camera's for the depth (`depthSwappedIn`).
    private func flashSwappedIn() -> (taken: Result<FlashPhoto.Taken, Error>, notes: [String]) {
        guard let f = flashIn(forTake: true) else { return (.failure(err("The flash needs the camera running")), []) }
        func clock() -> Double { Self.hostClock() }
        func exposure() -> String { Self.exposure(f.camera) }
                var metered = f.swapped, settled = true, exposedAsked = ""
        let taken = Result { () throws -> FlashPhoto.Taken in
            guard f.fits, ![.appleLog, .appleLog2].contains(f.camera.activeColorSpace) else { throw err("The camera refuses a photo with the flash") }
            try f.flash.prepare()
            // The camera meters again in its photo format, what the flash is weighed against: a moment for that, no
            // more (it was 1.2 s from the shutter until 2026-12-26), for iOS meters and focuses again by the flash's
            // first lights. `-photo.flash.settle <seconds>` sets the moment, for a comparison.
            let most = (UserDefaults.standard.object(forKey: "photo.flash.settle") as? NSNumber)?.doubleValue ?? (f.capped ? 0.6 : 0.3)
            while clock() - f.swapped < most {
                settled = !f.camera.isAdjustingExposure && !(f.capped && f.camera.isAdjustingWhiteBalance)
                if settled, clock() - f.swapped >= 0.05 { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            metered = clock()
            exposedAsked = exposure()
            return try f.flash.take(angle: rotation?.videoRotationAngleForHorizonLevelCapture ?? 90)
        }
        let photographed = clock(), exposedAfter = exposure()
        var said = f.flash.found.isEmpty ? [] : [f.flash.found]
        said.append("the flash's focus: " + f.focus)
        // Which exposure is whose: the camera's before the change of format, in the photo format as the photo was asked
        // for, and as iOS left it once the photo was in hand (the file says its own).
        said.append("the camera's exposure and white: \(f.exposedBefore) before, \(exposedAsked) as the photo was asked for, \(exposedAfter) after it"
                    + (f.capped ? "; frames held to 1/30 s" : "; frames not held to 1/30 s")
                    + (f.lightOn ? "; the preview light was on" : "; the preview light was off"))
        // Where the time went (the owner, 2026-12-26: "reduce the time taken for each step").
        var steps = String(format: "the flash's steps: the camera in its photo format after %.0f ms, metering %.0f ms%@",
                           (f.swapped - f.began) * 1000, (metered - f.swapped) * 1000, settled ? "" : " (still adjusting)")
        if case .success(let t) = taken {
            if let b = t.began, let e = t.exposed {
                steps += String(format: ", iOS's lights before the exposure %.0f ms (begun %.0f ms after asked)", (e - b) * 1000, b * 1000)
            }
            if let e = t.exposed, let h = t.handed { steps += String(format: ", the file %.0f ms after the exposure began", (h - e) * 1000) }
        }
        steps += String(format: ", in all %.0f ms to the photo in hand", (photographed - f.began) * 1000)
        said.append(steps)

        flashOut(f, said: &said)
        said.append(String(format: "after the flash: the camera as it was %.0f ms after the photo", (clock() - photographed) * 1000))
        for line in said { say("photo: " + line) }
        return (taken, said)
    }

    // MARK: Fast flash

    /// Fast flash (Settings, Camera; the owner, 2026-12-27: "a separate option called fast flash ... not set by default"):
    /// while the flash is On the camera stays in iOS's photo format, the photo output in the frames' place, so that the
    /// shutter only asks for the photo. The change of format, and the camera's metering in it, are done before the
    /// shutter instead of after it (measured without it on the owner's phone: 2.5 to 2.8 s from the shutter to the flash,
    /// of which 0.3 s the change and the rest iOS's lights, longer for a camera that has not yet settled in the format).
    /// Meanwhile no 'btp2' frame comes: the picture on the screen is iOS's own preview, and the scope and the exposure by
    /// hand wait. Auto, and every other kind of photo, are as without it. Under `lock`.
    private var fastFlash = false
    /// The camera held in iOS's photo format for it; nil, not held. Under `flashGate`, which every change of it and every
    /// photo with the flash holds; `photoFormatHeld`, under `lock`, says the same to whoever must not wait for the gate.
    private var armed: FlashIn?
    private var photoFormatHeld = false
    private let flashGate = NSLock()
    private let arming = DispatchQueue(label: "still.arming", qos: .userInitiated)
    /// Told, from any queue, when the camera goes into iOS's photo format to stay (true) and when it is back (false):
    /// the screen shows iOS's own preview meanwhile.
    public var onFastFlash: (@Sendable (Bool) -> Void)?

    public func setFastFlash(_ on: Bool) {
        lock.withLock { fastFlash = on }
        rearm()
    }

    private var wantsArmed: Bool {
        guard cameras == [.main], depthWay == .none, triple == nil, lensesAfter.isEmpty else { return false }
        return lock.withLock { fastFlash && running && lostReason == nil && (flash == .on || (flash == .auto && autoDark)) }
    }

    /// On Auto, fast flash readies the camera once the room is dark enough for the flash, and gives the frames back
    /// once it is not (the owner, 2026-12-27: "have auto mode switch to the iOS preview if the auto mode detects a flash
    /// is needed"). Looked at twice a second, on `arming`; dark after a second of it, bright again only after two, and
    /// from well under the mark, so that the screen does not go back and forth. Under `lock`.
    private var autoDark = false
    private var autoCount = 0
    private var brightByLightAt: Double?
    private var lightFooled = false
    private var autoWatch: DispatchSourceTimer?

    /// The watch running while fast flash is on Auto, and not otherwise. On `arming`.
    private func watchAuto() {
        let wanted = lock.withLock { fastFlash && flash == .auto && running }
        if !wanted {
            autoWatch?.cancel()
            autoWatch = nil
            lock.withLock { (autoDark, autoCount, brightByLightAt, lightFooled) = (false, 0, nil, false) }
            return
        }
        guard autoWatch == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: arming)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.judgeAuto() }
        autoWatch = t
        t.resume()
    }

    /// On `arming`.
    private func judgeAuto() {
        // A photo being taken, or the camera changing format: not a moment to judge by.
        guard flashGate.try() else { return }
        defer { flashGate.unlock() }
        let (wanted, _) = roomWants()
        let changed = lock.withLock { () -> Bool in
            guard fastFlash, flash == .auto, running else { return false }
            let now = Self.hostClock()
            if autoDark {
                // With the light on the room measures brighter by it: bright again only from far under the mark (a
                // lit room; the light on a subject across a dark one asks for about 100), and not at all once the
                // light alone has been taken for a bright room (`lightFooled`).
                let bright = light ? !lightFooled && wanted < Self.flashFrom * 0.15 : wanted < Self.flashFrom * 0.6
                autoCount = bright ? autoCount + 1 : 0
                if autoCount >= 4 {
                    (autoDark, autoCount) = (false, 0)
                    brightByLightAt = light ? now : nil
                    return true
                }
            } else {
                autoCount = light || wanted > Self.flashFrom * 1.5 ? autoCount + 1 : 0
                if autoCount >= 2 {
                    (autoDark, autoCount) = (true, 0)
                    // Dark again within moments of the light going out: it was the light, close on its subject.
                    if let t = brightByLightAt, now - t < 6 { lightFooled = true }
                    return true
                }
            }
            return false
        }
        if changed {
            say(String(format: "photo: fast flash on Auto: the room asks for %.0f, %@", wanted, lock.withLock { autoDark } ? "dark" : "bright again"))
            settleArmed()
        }
    }

    /// The camera into the photo format or out of it, as the flash and the setting now ask, off the caller's thread.
    private func rearm() {
        arming.async { [weak self] in
            guard let self else { return }
            self.watchAuto()
            self.flashGate.withLock { self.settleArmed() }
        }
    }

    /// Under `flashGate`.
    private func settleArmed() {
        let want = wantsArmed
        if want, armed == nil {
            guard let f = flashIn(forTake: false) else { return }
            do {
                guard f.fits, ![.appleLog, .appleLog2].contains(f.camera.activeColorSpace) else { throw err("The camera refuses a photo with the flash") }
                try f.flash.prepare()
                // The camera's own exposure, in this format: the flash is weighed against it.
                if (try? f.camera.lockForConfiguration()) != nil {
                    if f.camera.isExposureModeSupported(.continuousAutoExposure) { f.camera.exposureMode = .continuousAutoExposure }
                    f.camera.unlockForConfiguration()
                }
                armed = f
                lock.withLock { photoFormatHeld = true }
                if f.lightOn { applyLight() }
                say(String(format: "photo: fast flash: the camera in its photo format after %.0f ms, to stay", (f.swapped - f.began) * 1000))
                onFastFlash?(true)
            } catch {
                var said = ["fast flash: " + (error as NSError).localizedDescription]
                flashOut(f, said: &said)
                for line in said { say("photo: " + line) }
            }
        } else if !want, let f = armed {
            disarm(f)
        }
    }

    /// Under `flashGate`.
    private func disarm(_ f: FlashIn) {
        armed = nil
        lock.withLock { photoFormatHeld = false }
        var said = ["fast flash: the camera back to its frames"]
        flashOut(f, said: &said)
        // What a hand holds, set again in the frames' format.
        holdAgain()
        for line in said { say("photo: " + line) }
        onFastFlash?(false)
    }

    /// One photo with the flash from the camera held in its photo format. Under `flashGate`.
    private func takeArmed(_ f: FlashIn) -> (taken: Result<FlashPhoto.Taken, Error>, notes: [String]) {
        func clock() -> Double { Self.hostClock() }
        var said = f.flash.found.isEmpty ? [] : [f.flash.found]
        if !session.isRunning, lock.withLock({ running }) { tried("the camera's session did not start for the flash") { session.startRunning() } }
        guard session.isRunning else {
            disarm(f)
            return (.failure(err("The camera had stopped. Take the photo again.")), said)
        }
        let (lens, place, lightOn) = lock.withLock { (handLens, tapped, light) }
        if lightOn { lightOut(f.camera) }
        said.append("the flash's focus: " + (lens != nil ? "held by hand" : place.map { String(format: "on the place tapped (%.2f, %.2f)", $0.x, $0.y) } ?? "the camera's own"))
        let asked = clock(), exposedAsked = Self.exposure(f.camera)
            + (f.camera.isAdjustingExposure ? " (still adjusting)" : " (steady)") + String(format: ", the format's ISO to %.0f", f.camera.activeFormat.maxISO)
        let taken = Result { try f.flash.take(angle: rotation?.videoRotationAngleForHorizonLevelCapture ?? 90) }
        let photographed = clock()
        said.append("the camera's exposure and white: \(exposedAsked) as the photo was asked for, \(Self.exposure(f.camera)) after it"
                    + (lightOn ? "; the preview light was on" : "; the preview light was off"))
        var steps = String(format: "the flash's steps, fast flash: the camera in its photo format since %.1f s", asked - f.swapped)
        if case .success(let t) = taken {
            if let b = t.began, let e = t.exposed {
                steps += String(format: ", iOS's lights before the exposure %.0f ms (begun %.0f ms after asked)", (e - b) * 1000, b * 1000)
            }
            if let e = t.exposed, let h = t.handed { steps += String(format: ", the file %.0f ms after the exposure began", (h - e) * 1000) }
        }
        steps += String(format: ", in all %.0f ms to the photo in hand", (photographed - asked) * 1000)
        said.append(steps)
        if lightOn { applyLight() }
        for line in said { say("photo: " + line) }
        return (taken, said)
    }

    /// One photo with the flash: from the camera held for it (fast flash), or with the photo output swapped in and out.
    private func flashPhoto() -> (taken: Result<FlashPhoto.Taken, Error>, notes: [String]) {
        flashGate.withLock {
            settleArmed()
            if let f = armed { return takeArmed(f) }
            return flashSwappedIn()
        }
    }

    /// `take` with the flash: iOS's own RAW of the lens, and `shot.json`.
    private func takeLit(into folder: URL, date: Date, live: [String]) throws -> Shot {
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        let swapped = flashPhoto()
        let lit = try swapped.taken.get()
        var camera = Shot.Camera(name: CaptureCamera.main.rawValue, file: "", width: lit.width, height: lit.height, time: lit.time)
        camera.exposureSeconds = (lit.exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue
        camera.iso = (lit.exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
        camera.focalLength = (lit.exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue
        camera.focalLength35 = (lit.exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.doubleValue
        if options.lens != .main { camera = named(camera) }
        camera.file = Shot.fileName(camera.name, takenAt: date)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try lit.dng.write(to: folder.appendingPathComponent(camera.file), options: .atomic)
        var shot = Shot(taken: ISO8601DateFormatter().string(from: date), together: .single, cameras: [camera])
        shot.notes = notes + setup + live + swapped.notes
            + [lit.fired ? "with the flash" : "the flash did not fire", String(format: "the photo %.0f ms after the shutter", (lit.time - now) * 1000)]
        if let own = DNGFile.ownExposure(lit.dng) {
            shot.notes.append(String(format: "opens at the %.2f stops it states", own))
        } else {
            shot.notes.append("the file is not marked as ours, or states no exposure: it opens at the editor's own")
        }
        try shot.write(folder)
        return shot
    }

    public static func tiffOrientation(rotation: Int) -> UInt16 {
        switch ((rotation % 360) + 360) % 360 {
        case 90: 6
        case 180: 3
        case 270: 8
        default: 1
        }
    }

    // MARK: Frames

    public func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard var camera = outputs[ObjectIdentifier(output)] else { return }
        let began = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        // The first frame, said once: what it is, for a report of a camera that goes no further (the app's diary).
        if lock.withLock({ frameCount += 1; return frameCount == 1 }), let pb = CMSampleBufferGetImageBuffer(sb) {
            let pattern = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any])?["ProResRAW_BayerPattern"]
            say("photo: first frame, \(camera.label): \(CVPixelBufferGetWidth(pb))×\(CVPixelBufferGetHeight(pb)), "
                + "\(CVPixelBufferGetBytesPerRow(pb)) bytes a row, Bayer pattern \(pattern.map { "\($0)" } ?? "not said")")
            say("photo: \(camera.label): " + frameFacts(triple ?? devices[camera], connection, pb))
        }
        // A camera that cuts its frames to a ratio (the front one), not yet at the one asked for: let go, for a moment
        // (FrameShape.swift).
        if let pb = CMSampleBufferGetImageBuffer(sb), let dev = devices[camera], triple == nil, began.isFinite,
           !dev.activeFormat.supportedDynamicAspectRatios.isEmpty {
            let wanted = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
            let (wide, high) = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb))
            let (taken, first) = lock.withLock { () -> (Bool, Bool) in
                let before = shapeWait.letGo
                let taken = shapeWait.takes(width: wide, height: high, wanted: wanted, at: began)
                return (taken, !taken && before == 0)
            }
            if first { say("photo: \(camera.label): frames of \(wide)×\(high) where the format is \(wanted.width)×\(wanted.height): let go until they are") }
            guard taken else { return }
        }
        if began.isFinite {
            let device = triple ?? devices[camera]
            let exposure = device.map { CMTimeGetSeconds($0.exposureDuration) } ?? 0, iso = device.map { Double($0.iso) } ?? 0
            lock.withLock { newestFrame = (began, exposure.isFinite ? exposure : 0, iso) }
        }
        if let pb = CMSampleBufferGetImageBuffer(sb), let show = lock.withLock({ shownFrame }) { show(pb) }
        if let run = lock.withLock({ stacking }) {
            run.take(sb, camera: self)
            return
        }
        if let run = lock.withLock({ seriesRun }) {
            if camera == .main { run.take(sb, camera: self) }
            return
        }
        if let triple {
            // Through the triple camera: only the lens a shot waits for, and only while it is the one running.
            guard let lens = lock.withLock({ sequenceLens }), triple.activePrimaryConstituent?.deviceType == lens.deviceType else { return }
            camera = lens
        } else if let lens = lock.withLock({ sequenceLens }) {
            // Lenses swapped in: only a frame from the lens a shot waits for.
            guard (connection.inputPorts.first?.input as? AVCaptureDeviceInput)?.device == devices[lens] else { return }
            camera = lens
        }
        let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        let (wanted, asked) = lock.withLock { (pending.map { $0.frames[camera] == nil && t >= $0.after } ?? false, pending?.asked) }
        if wanted, let asked {
            let exif = CMGetAttachment(sb, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil) as? [String: Any]
            guard Bracketing.shows(seconds: (exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
                                   iso: (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue, asked: asked) else { return }
        }
        guard wanted, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        do {
            let frame = try copyFrame(pb, sb: sb, camera: camera, time: t)
            lock.withLock { pending?.frames[camera] = frame }
        } catch {
            lock.withLock {
                pending?.failures.append("\(camera.label): \((error as NSError).localizedDescription)")
                pending?.frames[camera] = nil
            }
        }
    }

    fileprivate func copyFrame(_ pb: CVPixelBuffer, sb: CMSampleBuffer, camera: CaptureCamera, time: Double) throws -> ShotWriter.Frame {
        var attachments = (CVBufferCopyAttachments(pb, .shouldPropagate) as? [String: Any]) ?? [:]
        for (k, v) in (CVBufferCopyAttachments(pb, .shouldNotPropagate) as? [String: Any]) ?? [:] { attachments[k] = v }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let info = try Btp2Frame(width: w, height: h, bytesPerRow: bpr, attachments: attachments, stills: true)
        guard let pattern = ShotWriter.pattern(bayer: info.pattern) else { throw err("Bayer pattern \(info.pattern)") }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { throw err("the frame has no bytes") }
        let packed = Data(bytes: base, count: bpr * h)
        var cam = Shot.Camera(name: camera.rawValue, file: "", width: w, height: h, time: time)
        if let dev = triple ?? devices[camera] {
            cam.exposureSeconds = CMTimeGetSeconds(dev.exposureDuration)
            cam.iso = Double(dev.iso)
            cam.lensPosition = Double(dev.lensPosition)
        }
        if let exif = CMGetAttachment(sb, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil) as? [String: Any] {
            cam.focalLength = (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue
            cam.focalLength35 = (exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.doubleValue
            if let e = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue { cam.exposureSeconds = e }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue { cam.iso = iso }
        }
        if let d = CMGetAttachment(sb, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
           d.count >= MemoryLayout<matrix_float3x3>.size {
            let m = d.withUnsafeBytes { $0.loadUnaligned(as: matrix_float3x3.self) }
            let cols = [m.columns.0, m.columns.1, m.columns.2]
            cam.intrinsics = (0..<3).flatMap { r in cols.map { Double($0[r]) } }
        }
        return ShotWriter.Frame(camera: cam, packed: packed, bytesPerRow: bpr, pattern: pattern, black: info.black, white: info.white,
                                cameraToXYZ: info.cameraToXYZ, gain: info.gain)
    }

    public func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        let t = CMTimeGetSeconds(timestamp)
        let wanted = lock.withLock { pending.map { $0.wantsDepth && $0.depth == nil && t >= $0.after } ?? false }
        guard wanted, let depth = Self.depth(depthData, time: t) else { return }
        lock.withLock { pending?.depth = depth }
    }

    /// The map in metres, rows from the top as the sensor reads them, and what places it.
    static func depth(_ data: AVDepthData, time: Double) -> ShotWriter.Depth? {
        let d = data.depthDataType == kCVPixelFormatType_DepthFloat32 ? data : data.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let pb = d.depthDataMap
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        var metres = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float.self)
            for x in 0..<w { metres[y * w + x] = row[x].isFinite ? row[x] : 0 }
        }
        var out = ShotWriter.Depth(map: DepthMap(width: w, height: h, metres: metres), time: time)
        if let c = d.cameraCalibrationData {
            let k = c.intrinsicMatrix
            let cols = [k.columns.0, k.columns.1, k.columns.2]
            out.intrinsics = (0..<3).flatMap { r in cols.map { Double($0[r]) } }
            out.referenceWidth = Int(c.intrinsicMatrixReferenceDimensions.width)
            out.referenceHeight = Int(c.intrinsicMatrixReferenceDimensions.height)
        }
        return out
    }

    // MARK: Depth alone

    /// The depth just after the frames (`DepthWay.after`), and the cameras brought back after it: the map, or why
    /// none came, and what the cameras did, for the shot's notes.
    private func depthAloneAndBack() -> (depth: ShotWriter.Depth?, notes: [String]) {
        lock.withLock { reviving = true }
        let format = (session.inputs.first as? AVCaptureDeviceInput).map { CameraFormat($0.device) }
        let swapped = depthSwappedIn()
        if swapped.back {
            lock.withLock { reviving = false }
            for line in swapped.notes { say("photo: " + line) }
            return (swapped.depth, swapped.notes)
        }
        var said = swapped.notes
        var depth = swapped.depth
        session.stopRunning()
        if depth == nil {
            do {
                depth = try depthAlone()
                said.append("depth: the LiDAR camera alone, just after the frames")
            } catch {
                said.append("depth: \((error as NSError).localizedDescription)")
            }
        }
        // The LiDAR's session is gone (released at the end of `depthAlone`) before the cameras' starts again, in the
        // format they had, their frames 'btp2' again.
        if depthWay == .after {
            format?.restore(say)
            do { try rawFrames() } catch { said.append("after the depth: \((error as NSError).localizedDescription)") }
        }
        said.append("after the depth: " + bringBack(why: "after the depth").note)
        return (depth, said)
    }

    /// The LiDAR camera swapped into the running session in the camera's place, as the lenses are (`takeSwapping`),
    /// for one map, then the camera and its output put back. The session never stops: on the owner's phone
    /// (2026-12-24) one stopped for the LiDAR camera did not start again in five shots of five, where every lens
    /// swapped in came back in under half a second. `back`: the camera gives frames again.
    private func depthSwappedIn() -> (depth: ShotWriter.Depth?, back: Bool, notes: [String]) {
        guard !(session is AVCaptureMultiCamSession), session.isRunning, let lidar, videoOutputs.count == 1, let video = videoOutputs.first,
              session.inputs.count == 1, let camera = session.inputs.first as? AVCaptureDeviceInput,
              let input = try? AVCaptureDeviceInput(device: lidar) else {
            return (nil, false, ["depth: the LiDAR camera could not be swapped in"])
        }
        func clock() -> Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }
        let began = clock()
        var notes: [String] = []
        // The LiDAR camera is the main camera too: the format set for it takes the main camera's own ('btp2') away,
        // and the main camera came back in one with no 'btp2' (the owner's phone, 2026-12-24).
        let kept = CameraFormat(camera.device)
        let out = AVCaptureDepthDataOutput()
        let catcher = DepthCatcher()
        if let best = lidar.formats.filter({ Self.largestDepth($0) != nil }).min(by: { Self.area($0) < Self.area($1) }),
           let format = Self.largestDepth(best), (try? lidar.lockForConfiguration()) != nil {
            try? lidar.takeFormat(say) {
                lidar.activeFormat = best
                lidar.activeDepthDataFormat = format
            }
            lidar.unlockForConfiguration()
        }
        // The camera's own output goes too: the LiDAR camera's format has no 'btp2' for it.
        session.beginConfiguration()
        session.removeOutput(video)
        session.removeInput(camera)
        var asked = false
        if session.canAddInput(input) {
            session.addInput(input)
            if session.canAddOutput(out) {
                session.addOutput(out)
                out.isFilteringEnabled = false
                out.alwaysDiscardsLateDepthData = true
                out.setDelegate(catcher, callbackQueue: catcher.queue)
                asked = true
            }
        }
        tried("the camera did not take the LiDAR camera") { session.commitConfiguration() }
        var depth: ShotWriter.Depth?
        if asked, catcher.done.wait(timeout: .now() + 3) == .success { depth = catcher.queue.sync { catcher.kept } }
        notes.append(depth != nil ? "depth: the LiDAR camera swapped into the session, just after the frames"
                     : asked ? "depth: no map came from the LiDAR camera swapped in" : "depth: the session refuses the LiDAR camera")

        out.setDelegate(nil, callbackQueue: nil)
        session.beginConfiguration()
        if session.outputs.contains(out) { session.removeOutput(out) }
        if session.inputs.contains(input) { session.removeInput(input) }
        let fits = session.canAddInput(camera)
        if fits { session.addInput(camera) }
        let writes = session.canAddOutput(video)
        if writes { session.addOutput(video) }
        kept.restore(say)
        // What a hand holds of the exposure went with the format.
        if let hand = lock.withLock({ handExposed }) { expose(seconds: hand.seconds, iso: hand.iso) }
        tried("the camera did not take its own camera back after the depth") { session.commitConfiguration() }
        guard fits, writes else { return (depth, false, notes + ["after the depth: the session refuses its camera back"]) }
        if let conn = video.connection(with: .video) {
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
            if conn.isCameraIntrinsicMatrixDeliverySupported { conn.isCameraIntrinsicMatrixDeliveryEnabled = true }
        }
        if (video.videoSettings?[kCVPixelBufferPixelFormatTypeKey as String] as? OSType) != Self.btp2 {
            guard video.availableVideoPixelFormatTypes.contains(Self.btp2) else {
                return (depth, false, notes + ["after the depth: 'btp2' not offered"])
            }
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Self.btp2]
        }
        let before = lock.withLock { frameCount }
        let put = clock()
        while clock() - put < 1.5 {
            if lock.withLock({ frameCount }) > before {
                notes.append(String(format: "after the depth: the camera swapped back, frames again %.0f ms after it left", (clock() - began) * 1000))
                return (depth, true, notes)
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return (depth, false, notes + ["after the depth: swapped back, but no frame in 1.5 s"])
    }

    /// A camera's format and frame times, to be given back to it.
    private struct CameraFormat {
        let device: AVCaptureDevice
        let format: AVCaptureDevice.Format
        let shortest: CMTime
        let longest: CMTime

        init(_ d: AVCaptureDevice) {
            (device, format, shortest, longest) = (d, d.activeFormat, d.activeVideoMinFrameDuration, d.activeVideoMaxFrameDuration)
        }

        func restore(_ say: (String) -> Void) {
            guard (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            try? device.takeFormat(say) {
                device.activeFormat = format
                _ = device.askForFramesOfItsFormat()
                device.activeVideoMinFrameDuration = shortest
                device.activeVideoMaxFrameDuration = longest
            }
        }
    }

    /// One map from the LiDAR camera alone, the cameras' session stopped. Its session is let go of, its camera
    /// taken out, before this returns.
    private func depthAlone() throws -> ShotWriter.Depth {
        guard let lidar else { throw err("no LiDAR camera") }
        let alone = AVCaptureSession()
        let out = AVCaptureDepthDataOutput()
        let catcher = DepthCatcher()
        alone.beginConfiguration()
        alone.sessionPreset = .inputPriority
        let input = try AVCaptureDeviceInput(device: lidar)
        guard alone.canAddInput(input), alone.canAddOutput(out) else {
            tried("the LiDAR camera alone was not let go of") { alone.commitConfiguration() }
            throw err("the LiDAR camera cannot run alone")
        }
        alone.addInput(input)
        alone.addOutput(out)
        if let best = lidar.formats.filter({ Self.largestDepth($0) != nil }).min(by: { Self.area($0) < Self.area($1) }),
           let depth = Self.largestDepth(best) {
            try lidar.lockForConfiguration()
            try lidar.takeFormat(say) {
                lidar.activeFormat = best
                lidar.activeDepthDataFormat = depth
            }
            lidar.unlockForConfiguration()
        }
        out.isFilteringEnabled = false
        out.alwaysDiscardsLateDepthData = true
        out.setDelegate(catcher, callbackQueue: catcher.queue)
        defer {
            alone.stopRunning()
            out.setDelegate(nil, callbackQueue: nil)
            // The LiDAR camera (and the main camera inside it) let go of before the cameras' session starts again.
            alone.beginConfiguration()
            alone.removeOutput(out)
            alone.removeInput(input)
            tried("the LiDAR camera alone was not let go of") { alone.commitConfiguration() }
        }
        try Self.caught("the LiDAR camera alone was not set up", say) { alone.commitConfiguration() }
        try Self.caught("the LiDAR camera alone did not start", say) { alone.startRunning() }
        // The scanner's first maps are thin: the fourth is kept.
        guard catcher.done.wait(timeout: .now() + 3) == .success, let d = catcher.queue.sync(execute: { catcher.kept }) else {
            throw err("no map came from the LiDAR camera alone")
        }
        return d
    }

    // MARK: The cameras back

    /// Starts the cameras' session and waits for a frame; once more if none came (Still's SessionRestart). Says what
    /// happened in the log, keeps it for the next shot's notes, and tells `onLost`. Blocks up to about 3.5 s.
    @discardableResult
    private func bringBack(why: String) -> SessionRestart.Outcome {
        lock.withLock { reviving = true }
        let s = session
        let hooks = SessionRestart.Hooks(
            // Never started again once the camera is closed (photo mode left mid-shot).
            start: { if self.lock.withLock({ self.running }) { self.tried("the camera's session did not start again") { s.startRunning() } } }, stop: { s.stopRunning() },
            isRunning: { s.isRunning },
            frames: { self.lock.withLock { self.frameCount } },
            clock: { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) },
            sleep: { Thread.sleep(forTimeInterval: $0) })
        let out = SessionRestart.run(hooks, wait: 1.5, pause: 0.3, tries: 2)
        let reason = out.back ? nil
            : "The camera did not come back \(why). Tap Start the camera again, or leave photo mode and come back to it."
        let (open, wasLost) = lock.withLock { () -> (Bool, Bool) in
            reviving = false
            let was = lostReason != nil
            lostReason = running ? reason : nil
            return (running, was)
        }
        say("photo: \(why): " + out.note)
        if open, reason != nil || wasLost { onLost?(reason) }
        return out
    }

    /// Before a shot: a session that stopped giving frames (stopped, interrupted, an error) brought back first; if
    /// it cannot be, a plain error rather than a shutter that waits for nothing. Returns what to note in the shot.
    private func ensureLive(lit: Bool = false) throws -> [String] {
        // Fast flash holds the camera where no frame comes: its own photo is taken from there; anything else has the
        // frames back first.
        let inPhotoFormat = flashGate.withLock { () -> Bool in
            if lit { settleArmed() } else if let f = armed { disarm(f) }
            return armed != nil
        }
        if inPhotoFormat {
            return lock.withLock {
                defer { events = [] }
                return events
            }
        }
        let now = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        // A frame may be as long as the format allows (a hand's exposure): stalled only well past that.
        let stale = max(1.0, 3 * longestFrame)
        var said = lock.withLock { () -> [String] in
            defer { events = [] }
            return events
        }
        let (newest, wasLost) = lock.withLock { (newestFrame?.time, lostReason != nil) }
        guard wasLost || !session.isRunning || SessionRestart.stalled(newest: newest, now: now, stale: stale) else { return said }
        let out = bringBack(why: "before the shot")
        said.append("before the shot: " + out.note)
        guard out.back else { throw err(lost ?? "the camera did not come back: " + out.note) }
        return said
    }

    /// Watches the cameras' session: after an error, or an interruption's end, while the camera is open and no one is
    /// bringing it back, it is brought back; what happened goes in the log and the next shot's notes.
    private func watchSession() {
        let center = NotificationCenter.default
        var added: [NSObjectProtocol] = []
        let names: [Notification.Name] = [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification,
                                          AVCaptureSession.interruptionEndedNotification]
        for name in names {
            added.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard let self, let s = note.object as? AVCaptureSession, s === self.session else { return }
                var line: String
                switch note.name {
                case AVCaptureSession.runtimeErrorNotification:
                    let e = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                    line = "the session stopped on an error: " + (e?.localizedDescription ?? "no reason given")
                        + (e.map { " (\($0.code))" } ?? "")
                case AVCaptureSession.wasInterruptedNotification:
                    let r = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
                    line = "the session was interrupted" + (r.map { " (reason \($0))" } ?? "")
                default:
                    line = "the session's interruption ended"
                }
                let (open, busy) = self.lock.withLock { () -> (Bool, Bool) in
                    self.events.append(line)
                    return (self.running, self.reviving)
                }
                self.say("photo: " + line + (busy ? ", while it was being brought back" : ""))
                // An interruption is iOS's to end (a call, another app on the camera): only the error and the end.
                guard open, !busy, note.name != AVCaptureSession.wasInterruptedNotification else { return }
                self.revival.async { [weak self] in
                    guard let self, self.lock.withLock({ self.running && !self.reviving }) else { return }
                    let out = self.bringBack(why: note.name == AVCaptureSession.runtimeErrorNotification ? "after an error" : "after an interruption")
                    self.lock.withLock { self.events.append("brought back: " + out.note) }
                    self.holdAgain()
                }
            })
        }
        lock.withLock { observers = added }
    }

    private final class DepthCatcher: NSObject, AVCaptureDepthDataOutputDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "still.depth")
        let done = DispatchSemaphore(value: 0)
        var seen = 0
        var kept: ShotWriter.Depth?

        func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime,
                             connection: AVCaptureConnection) {
            seen += 1
            guard seen == 4, let d = StillCamera.depth(depthData, time: CMTimeGetSeconds(timestamp)) else { return }
            kept = d
            done.signal()
        }
    }
}
#endif
#endif
