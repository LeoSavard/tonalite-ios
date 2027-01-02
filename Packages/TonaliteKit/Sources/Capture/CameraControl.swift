// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The camera's controls, as a cinema camera has them: the shutter as an angle of the frame's time or as a speed, the
// ISO, the white balance in kelvins and tint, the focus by hand, the take's orientation, and the rate the take plays
// at, which may differ from the rate it is recorded at (undercranked or overcranked). `CameraControls` is what the
// settings keep and what each take's settings.json records as the take began; `CameraControl` holds the camera to
// them while the recorder is open (Recorder.swift), and the camera screen changes them between and during takes
// (CameraScreen.swift).
//
// The camera offers its own automatic exposure, or one held by hand: a shutter and an ISO, both. With only one of the
// two held, the other is set here from the camera's own meter (`exposureTargetOffset`, which counts the exposure
// compensation), a step five times a second, as a camera's shutter priority or ISO priority does. The same step sets
// again what is held by hand if the camera has moved from it (events.jsonl's `control` events, `heldAgain`).
//
// The frames come white-balanced ('btp2', docs/research/OPEN-GATE.md): the white balance is in the mosaic, and a
// colour temperature held by hand is held in the recording.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import AVFoundation

/// How the shutter is set.
public enum ShutterMode: String, Codable, CaseIterable, Identifiable {
    /// The camera's choice (within `RecordSettings.longestExposure`, if that is set).
    case auto
    /// An angle of the frame's time: 180° exposes for half of it, 1/48 s at 24 frames a second.
    case angle
    /// A speed, 1/x of a second, whatever the frame rate.
    case speed

    public var id: String { rawValue }
}

public enum WhiteBalanceMode: String, Codable, CaseIterable, Identifiable {
    /// The camera's, held for each take as it begins.
    case auto
    /// A colour temperature and a tint, held.
    case kelvin

    public var id: String { rawValue }
}

public enum FocusMode: String, Codable, CaseIterable, Identifiable {
    /// The camera's, where the screen was tapped (a long press holds it there).
    case auto
    /// The lens held where it is set (`lensPosition`).
    case manual

    public var id: String { rawValue }
}

public struct CameraControls: Codable, Equatable {
    public var shutter = ShutterMode.auto
    /// Degrees of the frame's time, with the shutter at an angle.
    public var shutterAngle = 180.0
    /// 1/x of a second, with the shutter at a speed.
    public var shutterSpeed = 50
    /// 0: automatic.
    public var iso = 0
    public var whiteBalance = WhiteBalanceMode.auto
    public var kelvin = 5600
    /// Green to magenta, as AVFoundation counts it: below 0 greener, above more magenta.
    public var tint = 0
    public var focus = FocusMode.auto
    /// 0 the nearest the lens focuses, 1 the farthest (AVFoundation's `lensPosition`, not a distance).
    public var lensPosition: Float = 0.5
    /// Degrees clockwise a player turns the take upright: -1 as the phone is held when the take begins; else 0
    /// (landscape, the phone's top to the left), 90 (portrait), 180 (landscape, the top to the right) or 270
    /// (portrait, upside down).
    public var orientation = -1
    /// Frames a second the developed movie plays at; 0 as recorded. Fewer recorded than played (undercranked): what
    /// moves goes faster; more (overcranked): slower. The sound, at the speed it was recorded, stays in the mosaic and
    /// is left out of the movie.
    public var playbackFps = 0
    /// The phone's light (its torch), from 0, off, to 1, as bright as it goes. Off each time the camera is opened.
    public var light: Float = 0

    public init() {}

    /// Controls kept by an earlier version lack the newer fields: those take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let v = try c.decodeIfPresent(T.self, forKey: key) { value = v }
        }
        try get(.shutter, &shutter)
        try get(.shutterAngle, &shutterAngle)
        try get(.shutterSpeed, &shutterSpeed)
        try get(.iso, &iso)
        try get(.whiteBalance, &whiteBalance)
        try get(.kelvin, &kelvin)
        try get(.tint, &tint)
        try get(.focus, &focus)
        try get(.lensPosition, &lensPosition)
        try get(.orientation, &orientation)
        try get(.playbackFps, &playbackFps)
        try get(.light, &light)
    }

    /// The shutter asked for, in seconds, at `fps` frames a second; nil when the camera chooses.
    public func shutterSeconds(fps: Int) -> Double? {
        switch shutter {
        case .auto: return nil
        case .angle: return shutterAngle / 360 / Double(max(fps, 1))
        case .speed: return 1 / Double(max(shutterSpeed, 1))
        }
    }

    /// The rate the movie plays at, for a take recorded at `fps`.
    public func playsAt(_ fps: Int) -> Int { playbackFps > 0 ? playbackFps : fps }

    public static let angles: [Double] = [11.25, 22.5, 45, 90, 120, 144, 172.8, 180, 216, 270, 360]
    public static let speeds = [8, 15, 24, 25, 30, 48, 50, 60, 96, 100, 120, 125, 250, 500, 1000, 2000, 4000, 8000]
    public static let isos = [50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400]
    public static let kelvins = [2700, 3200, 4000, 4300, 5000, 5600, 6000, 6500, 7500]
    public static let orientations = [-1, 0, 90, 180, 270]
    /// Rates a take may be recorded at; the camera offers some of them (the recorder says if not).
    public static let rates = [1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 18, 20, 24, 25, 30, 48, 50, 60]
    /// Rates a movie may play at.
    public static let playbackRates = [12, 15, 18, 24, 25, 30, 48, 50, 60]

    public static func angleLabel(_ a: Double) -> String { a == a.rounded() ? String(format: "%.0f°", a) : String(format: "%g°", a) }

    public static func orientationLabel(_ o: Int) -> String {
        switch o {
        case 0: return "landscape, top to the left"
        case 90: return "portrait"
        case 180: return "landscape, top to the right"
        case 270: return "portrait, upside down"
        default: return "as the phone is held"
        }
    }

    public func shutterLabel(fps: Int) -> String {
        switch shutter {
        case .auto: return "auto"
        case .angle: return Self.angleLabel(shutterAngle)
        case .speed: return "1/\(shutterSpeed)"
        }
    }

    public var isoLabel: String { iso > 0 ? "\(iso)" : "auto" }
    public var whiteBalanceLabel: String { whiteBalance == .auto ? "auto" : "\(kelvin) K" + (tint == 0 ? "" : String(format: " %+d", tint)) }
    public var lightLabel: String { light > 0 ? String(format: "%.0f %%", light * 100) : "off" }
    public var focusLabel: String { focus == .auto ? "auto" : String(format: "%.2f", lensPosition) }

    /// What differs from the camera's own choices, for the settings' summary.
    public func summary(fps: Int) -> [String] {
        var parts: [String] = []
        if shutter != .auto { parts.append("shutter \(shutterLabel(fps: fps))") }
        if iso > 0 { parts.append("ISO \(iso)") }
        if whiteBalance == .kelvin { parts.append("white balance \(whiteBalanceLabel)") }
        if focus == .manual { parts.append("focus held at \(focusLabel)") }
        if orientation >= 0 { parts.append("turned \(orientation)°") }
        if playsAt(fps) != fps { parts.append("plays at \(playsAt(fps)) fps") }
        if light > 0 { parts.append("light \(lightLabel)") }
        return parts
    }
}

/// Holds the camera to its controls while the recorder is open.
public final class CameraControl {
    /// What the camera is doing, for the camera screen.
    public struct Reading {
        public var iso: Float = 0
        public var exposureSeconds = 0.0
        /// The meter's offset from its target, in stops (the exposure compensation counted).
        public var offset: Float = 0
        public var bias: Float = 0
        public var kelvin: Float = 0
        public var tint: Float = 0
        public var lensPosition: Float = 0
        public var whiteBalanceHeld = false
        public var exposureHeld = false
        /// The exposure held by a long press, the shutter and the ISO not by hand both.
        public var exposurePressed = false
        public var focusHeld = false
        /// The light: whether the camera has one, whether the phone allows it now (not when it is too hot), and how bright it is.
        public var hasLight = false
        public var lightAllowed = false
        public var light: Float = 0
        /// The nearest the lens focuses, in centimetres; 0 where iOS does not say.
        public var nearest = 0
    }

    private let cam: AVCaptureDevice
    /// The take's rate, by which a shutter's angle is a time.
    private let fps: Int
    /// How fast the camera runs for it (SlowRate.swift), and does now, on `queue`; `onRate` is told, there.
    private let slow: SlowRate
    private var rate: Int
    private let onRate: (Int) -> Void
    /// The longest the camera's own exposure may be (`RecordSettings.longestExposure`), if capped.
    private let longest: CMTime?
    private let queue = DispatchQueue(label: "record.camera-control")
    private let lock = NSLock()
    private let log: (String, [String: Any]) -> Void
    // Under `lock`.
    private var controls: CameraControls
    private var exposureHeld = false
    private var takeWhiteBalance = false
    /// Where a tap has the exposure read, as the frame comes, and how many stops that place is over the whole picture
    /// (SpotMeter.swift): what the camera's own meter says is moved by it while the shutter or the ISO is held by hand.
    private var spot: CGPoint?
    private var spotStops = 0.0
    /// The same place as the camera takes it, for when the exposure is all its own again.
    private var spotOnSensor: CGPoint?
    /// The last white balance the camera gave (`whiteNow`); daylight before any.
    private var lastWhite: (kelvin: Float, tint: Float) = (5500, 0)
    // On `queue`.
    private var meter: DispatchSourceTimer?
    private var drifts = 0
    /// The exposure a long press holds, as it was held, and the compensation then.
    private var heldAt: (duration: CMTime, iso: Float, bias: Float)?
    /// The light last asked of the camera.
    private var lightAsked: Float = 0
    private var lastDriftNote = Date.distantPast
    /// What the camera had as the app stopped being active, and whether iOS has it now (Settling.swift).
    private var kept: (duration: CMTime, iso: Float, white: AVCaptureDevice.WhiteBalanceGains, lens: Float)?
    private var away = false

    init(camera: AVCaptureDevice, slow: SlowRate, controls: CameraControls, longestExposure: Int, onRate: @escaping (Int) -> Void = { _ in },
         log: @escaping (String, [String: Any]) -> Void) {
        (cam, self.slow, fps, rate, self.onRate) = (camera, slow, slow.fps, slow.camera(shutter: nil), onRate)
        (self.controls, self.log) = (controls, log)
        longest = longestExposure > 0 ? CMTime(value: 1, timescale: CMTimeScale(longestExposure)) : nil
    }

    public var current: CameraControls { lock.withLock { controls } }

    /// Holds the camera to `c`, now (`wait`) or as soon as it can. `exposing` false: all but the exposure, left to the camera until
    /// its frames come (a slow take's: `Recorder.open`).
    public func apply(_ c: CameraControls, wait: Bool = false, exposing: Bool = true) {
        lock.withLock { controls = c }
        let work = { [self] in configure(c, exposing: exposing) }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    public func stop() {
        queue.sync {
            meter?.cancel()
            meter = nil
            if lightAsked > 0, (try? cam.lockForConfiguration()) != nil {
                setLight(0)
                cam.unlockForConfiguration()
            }
        }
    }

    // MARK: The light

    /// The light at `level`, the camera's configuration held: only when another is asked for, so that turning the ISO
    /// does not touch it.
    private func setLight(_ level: Float) {
        guard cam.hasTorch, level != lightAsked else { return }
        lightAsked = level
        guard level > 0 else {
            if cam.torchMode != .off { cam.torchMode = .off }
            return log("control", ["light": 0])
        }
        guard cam.isTorchAvailable, cam.isTorchModeSupported(.on) else { return log("control", ["light": level, "error": "not allowed now"]) }
        do {
            try cam.setTorchModeOn(level: min(level, 1))
        } catch {
            // Too warm for that much: as much as it gives.
            do { try cam.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel) } catch { return log("control", ["light": level, "error": "\(error)"]) }
        }
        log("control", ["light": level])
    }

    // MARK: Exposure

    private var format: AVCaptureDevice.Format { cam.activeFormat }

    /// A shutter the format allows, no longer than a frame (nor, set here rather than by hand, than `longest`).
    private func duration(_ seconds: Double, capped: Bool = false) -> CMTime {
        var top = CMTimeMinimum(format.maxExposureDuration, CMTime(value: 1, timescale: CMTimeScale(max(fps, 1))))
        if capped, let longest { top = CMTimeMinimum(top, longest) }
        let t = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
        return CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(top, t))
    }

    private func iso(_ v: Float) -> Float { min(max(v, format.minISO), format.maxISO) }

    /// The camera run as fast as a slow take lets it with this shutter; its own exposure may take as long as the take's frame, as in
    /// the dark. The camera's configuration held.
    private func run(shutter: Double?) {
        guard slow.applies else { return }
        let now = slow.camera(shutter: shutter)
        cam.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(now))
        cam.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(shutter == nil ? fps : now))
        guard now != rate else { return }
        rate = now
        pace = ExposurePace(fps: now)
        log("control", ["cameraRate": now, "takeRate": fps])
        onRate(now)
    }

    private func configure(_ c: CameraControls, exposing: Bool = true) {
        // Changed again since (a slider dragged): the latest is applied instead.
        guard lock.withLock({ controls }) == c else { return }
        guard (try? cam.lockForConfiguration()) != nil else {
            log("control", ["error": "the camera refused its configuration"])
            return
        }
        defer { cam.unlockForConfiguration() }
        let held = lock.withLock { exposureHeld }
        metered = nil
        let shutter = exposing ? c.shutterSeconds(fps: fps).map { duration($0) } : nil
        let fixedISO = exposing && c.iso > 0 ? iso(Float(c.iso)) : nil
        run(shutter: shutter.map(CMTimeGetSeconds))
        var note: [String: Any] = [:]
        switch (shutter, fixedISO) {
        case (nil, nil):
            // The cap is set in the camera's own exposure mode, then held there if a long press held it.
            // Held there already, it is left as it is: another control changed (the focus locked, the white balance).
            // So is one moved meanwhile by the compensation.
            if !(held && (cam.exposureMode == .locked || cam.exposureMode == .custom)) {
                if cam.isExposurePointOfInterestSupported { cam.exposurePointOfInterest = lock.withLock { spotOnSensor } ?? CGPoint(x: 0.5, y: 0.5) }
                if cam.isExposureModeSupported(.continuousAutoExposure) { cam.exposureMode = .continuousAutoExposure }
                cam.activeMaxExposureDuration = longest.map { duration(CMTimeGetSeconds($0)) } ?? .invalid
                if held, cam.isExposureModeSupported(.locked) { cam.exposureMode = .locked }
            }
            note["exposure"] = "the camera's" + (longest.map { String(format: ", 1/%.0f s at most", 1 / CMTimeGetSeconds($0)) } ?? "")
        case let (s?, i?):
            cam.setExposureModeCustom(duration: s, iso: i, completionHandler: nil)
            note["exposure"] = ["shutterMs": CMTimeGetSeconds(s) * 1000, "iso": Double(i)]
        case let (s?, nil):
            cam.setExposureModeCustom(duration: s, iso: iso(cam.iso), completionHandler: nil)
            note["exposure"] = ["shutterMs": CMTimeGetSeconds(s) * 1000, "iso": "from the meter"]
        case let (nil, i?):
            cam.setExposureModeCustom(duration: duration(CMTimeGetSeconds(cam.exposureDuration), capped: true), iso: i, completionHandler: nil)
            note["exposure"] = ["shutter": "from the meter", "iso": Double(i)]
        }
        // Either held by hand: a step every frame, which meters the other if it is the camera's, and holds
        // what is held by hand there. On the phone (2026-12-12) a shutter and an ISO set as the session opened were
        // the camera's own a second later, the mode still custom: set once, they do not stay.
        let byHand = shutter != nil || fixedISO != nil
        if byHand, meter == nil {
            // The place a tap gave the camera's meter stays with it: back to the whole picture, the place read from the frames.
            if cam.isExposurePointOfInterestSupported, cam.exposurePointOfInterest != CGPoint(x: 0.5, y: 0.5), cam.isExposureModeSupported(.continuousAutoExposure) {
                let (d, i) = (shutter ?? cam.exposureDuration, fixedISO ?? iso(cam.iso))
                cam.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
                cam.exposureMode = .continuousAutoExposure
                cam.setExposureModeCustom(duration: duration(CMTimeGetSeconds(d)), iso: i, completionHandler: nil)
            }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.2, repeating: pace.every)
            t.setEventHandler { [weak self] in self?.step() }
            t.resume()
            meter = t
        } else if !byHand {
            meter?.cancel()
            meter = nil
        }

        switch c.whiteBalance {
        case .auto:
            // Held for a take as it begins (`beginTake`).
            if !lock.withLock({ takeWhiteBalance }), cam.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                cam.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            note["whiteBalance"] = "the camera's"
        case .kelvin:
            let g = gains(kelvin: c.kelvin, tint: c.tint)
            cam.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            note["whiteBalance"] = ["kelvin": c.kelvin, "tint": c.tint, "gains": [g.redGain, g.greenGain, g.blueGain]]
        }

        switch c.focus {
        case .auto:
            if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
            note["focus"] = "the camera's"
        case .manual:
            if cam.isLockingFocusWithCustomLensPositionSupported {
                cam.setFocusModeLocked(lensPosition: min(max(c.lensPosition, 0), 1), completionHandler: nil)
            }
            note["focus"] = ["lensPosition": c.lensPosition]
        }
        setLight(min(max(c.light, 0), 1))
        note["orientation"] = c.orientation
        note["playbackFps"] = c.playsAt(fps)
        log("controls", note)
    }

    /// How often the camera is asked, and by how much a step moves (ExposurePace.swift). On `queue`.
    private lazy var pace = ExposurePace(fps: rate)
    /// What the metered one (the ISO beside a shutter held by hand, or the shutter beside an ISO) was last set to: the
    /// step goes on from this, not from what the camera says it has. The camera's own figure is some frames behind what
    /// was asked: stepping from it asked the same thing again for six frames, then jumped, and wavered by a twelfth
    /// of a stop every third frame between (a take of 2026-12-27, frame by frame: the owner saw it as flicker).
    /// nil: to be read from the camera once (the controls changed, the camera given back, the mode lost).
    private var metered: Double?

    /// One step a frame, while the shutter or the ISO is held by hand: the one held by hand set again
    /// if the camera has moved from it; the other, if it is the camera's, moved a small part of the way to the meter's
    /// target, so that it glides there rather than steps, and settles rather than hunts.
    private func step() {
        let (c, held, place) = lock.withLock { (controls, exposureHeld, spot == nil ? 0 : spotStops) }
        guard !held, !away else { return metered = nil }
        // Asked, and not taken yet: left to finish its frame (under 24 frames a second).
        guard pace.mayAsk(at: ProcessInfo.processInfo.systemUptime) else { return }
        let shutter = c.shutterSeconds(fps: fps).map { duration($0) }
        let fixedISO = c.iso > 0 ? iso(Float(c.iso)) : nil
        guard shutter != nil || fixedISO != nil else { return }
        let nowDuration = cam.exposureDuration, nowISO = cam.iso
        let modeOff = cam.exposureMode != .custom
        if modeOff { metered = nil }
        var wantDuration = shutter ?? nowDuration
        var wantISO = fixedISO ?? nowISO
        var meteredOff = false
        if (shutter == nil) != (fixedISO == nil) {
            let before = metered ?? (fixedISO == nil ? Double(nowISO) : CMTimeGetSeconds(nowDuration))
            var next = before
            // Where a tap asked for it, by that place.
            let offset = Double(cam.exposureTargetOffset) + place
            if offset.isFinite, abs(offset) > 0.02 {
                next = before * pow(2, max(-pace.most, min(pace.most, -offset * pace.gain)))
            }
            // Within what the camera allows: held at an end, it does not wind up beyond it.
            if fixedISO == nil {
                wantISO = iso(Float(next))
                next = Double(wantISO)
            } else {
                wantDuration = duration(next, capped: true)
                next = CMTimeGetSeconds(wantDuration)
            }
            meteredOff = metered == nil || next != before
            metered = next
        }
        // The one held by hand is off when the camera has left it by 2 %.
        let moved = { (now: Double, want: Double) in abs(now - want) > want * 0.02 }
        let durationOff = shutter != nil && moved(CMTimeGetSeconds(nowDuration), CMTimeGetSeconds(wantDuration))
        let isoOff = fixedISO != nil && moved(Double(nowISO), Double(wantISO))
        guard durationOff || isoOff || modeOff || meteredOff else { return }
        guard (try? cam.lockForConfiguration()) != nil else { return }
        defer { cam.unlockForConfiguration() }
        if pace.waits {
            pace.ask(at: ProcessInfo.processInfo.systemUptime)
            cam.setExposureModeCustom(duration: wantDuration, iso: wantISO) { [weak self] _ in
                guard let self else { return }
                queue.async { self.pace.taken() }
            }
        } else {
            cam.setExposureModeCustom(duration: wantDuration, iso: wantISO, completionHandler: nil)
        }
        // What was held by hand and found moved, written down once a second at most, with what was found.
        guard durationOff || isoOff || modeOff else { return }
        drifts += 1
        guard Date().timeIntervalSince(lastDriftNote) >= 1 else { return }
        lastDriftNote = Date()
        log("control", ["heldAgain": drifts, "mode": cam.exposureMode.rawValue,
                        "found": ["shutterMs": CMTimeGetSeconds(nowDuration) * 1000, "iso": Double(nowISO)],
                        "held": ["shutterMs": CMTimeGetSeconds(wantDuration) * 1000, "iso": Double(wantISO)]])
    }

    // MARK: Taken and given back by iOS (Settling.swift)

    /// The app is no longer active, and iOS may be about to take the camera: what it has now is what it is to have again.
    func remember() {
        queue.async { [self] in
            guard !away, cam.iso > 0, cam.exposureDuration.isNumeric, cam.exposureDuration > .zero else { return }
            kept = (cam.exposureDuration, cam.iso, cam.deviceWhiteBalanceGains, cam.lensPosition)
        }
    }

    /// iOS has the camera: what it says of itself is nothing to go by until it is given back.
    func taken() { queue.async { [self] in away = true } }

    /// The camera given back, at its own exposure: what was held, by hand, by a long press or for the take, is set again;
    /// where the exposure is the camera's own, it has a moment to find it. `settled` is told the time of the first frame that
    /// has it all.
    func restore(_ settled: @escaping (Double) -> Void) {
        queue.async { [self] in
            away = false
            metered = nil
            let (c, exposure, white) = lock.withLock { (controls, exposureHeld, takeWhiteBalance) }
            guard (try? cam.lockForConfiguration()) != nil else { return settled(CACurrentMediaTime()) }
            let group = DispatchGroup(), last = Latest()
            func wait() -> (CMTime) -> Void {
                group.enter()
                return { t in
                    last.add(CMTimeGetSeconds(t))
                    group.leave()
                }
            }
            let shutter = c.shutterSeconds(fps: fps).map { duration($0) }, fixedISO = c.iso > 0 ? iso(Float(c.iso)) : nil
            let byHand = shutter != nil || fixedISO != nil || exposure
            if byHand, let d = shutter ?? kept.map({ duration(CMTimeGetSeconds($0.duration)) }), let i = fixedISO ?? kept.map({ iso($0.iso) }) {
                cam.setExposureModeCustom(duration: d, iso: i, completionHandler: wait())
            }
            if c.whiteBalance == .kelvin {
                cam.setWhiteBalanceModeLocked(with: gains(kelvin: c.kelvin, tint: c.tint), completionHandler: wait())
            } else if white, let g = kept?.white {
                let top = cam.maxWhiteBalanceGain
                cam.setWhiteBalanceModeLocked(with: .init(redGain: min(max(g.redGain, 1), top), greenGain: min(max(g.greenGain, 1), top),
                                                          blueGain: min(max(g.blueGain, 1), top)), completionHandler: wait())
            }
            if c.focus == .manual, cam.isLockingFocusWithCustomLensPositionSupported {
                // Not waited for: the lens takes its time, and the picture may be seen meanwhile.
                cam.setFocusModeLocked(lensPosition: min(max(c.lensPosition, 0), 1), completionHandler: nil)
            }
            // The light goes out with the camera.
            if lightAsked > 0, cam.torchMode == .off {
                let level = lightAsked
                lightAsked = 0
                setLight(level)
            }
            cam.unlockForConfiguration()
            log("control", ["restored": true, "byHand": byHand])
            group.notify(queue: queue) { [self] in
                if byHand { settled(last.value) } else { findsItself(until: CACurrentMediaTime() + 0.5, after: 0.1, settled) }
            }
        }
    }

    /// The camera's own exposure found: told once it no longer moves, or at `until`.
    private func findsItself(until: Double, after: Double, _ settled: @escaping (Double) -> Void) {
        queue.asyncAfter(deadline: .now() + after) { [self] in
            let now = CACurrentMediaTime()
            if now >= until || !cam.isAdjustingExposure { return settled(now) }
            findsItself(until: until, after: 0.02, settled)
        }
    }

    /// The latest of the times several settings are told to be there from, each on a queue of AVFoundation's.
    private final class Latest: @unchecked Sendable {
        private let lock = NSLock()
        private var latest = 0.0
        func add(_ t: Double) { lock.withLock { if t.isFinite { latest = max(latest, t) } } }
        var value: Double { lock.withLock { latest } }
    }

    /// The exposure compensation: the camera's own exposure follows it, and so does the meter here.
    public func setBias(_ stops: Float) {
        queue.async { [self] in
            guard (try? cam.lockForConfiguration()) != nil else { return }
            defer { cam.unlockForConfiguration() }
            let asked = min(max(stops, cam.minExposureTargetBias), cam.maxExposureTargetBias)
            cam.setExposureTargetBias(asked)
            log("control", ["bias": stops])
            // An exposure held is moved by as much at once, by its ISO and then, where the shutter is the camera's, by its time: the
            // slider moved and nothing changed until the hold was let go of (the owner, 2027-01-02).
            guard let was = heldAt, lock.withLock({ exposureHeld }), cam.isExposureModeSupported(.custom) else { return }
            let by = pow(2, Double(asked - was.bias)), c = lock.withLock { controls }
            let sensitivity = c.iso > 0 ? was.iso : iso(Float(Double(was.iso) * by))
            let left = by * Double(was.iso) / Double(sensitivity)
            let time = c.shutter == .auto ? duration(CMTimeGetSeconds(was.duration) * left, capped: true) : was.duration
            cam.setExposureModeCustom(duration: duration(CMTimeGetSeconds(time)), iso: sensitivity, completionHandler: nil)
        }
    }

    public var biasRange: ClosedRange<Float> { cam.minExposureTargetBias...cam.maxExposureTargetBias }

    /// Where the lens is now, and whether the camera is still looking for the focus.
    public var lens: (position: Float, moving: Bool) { (cam.lensPosition, cam.isAdjustingFocus) }

    // MARK: Focus and exposure where the screen is tapped

    /// Focus (unless it is held by hand) and expose at `point` (0 to 1 across and down the frame as the sensor reads
    /// it), and keep doing so there; with `hold`, then hold the exposure where it settles, and the exposure alone: the
    /// focus has a lock of its own (FocusLock.swift; the owner, 2026-12-28: "I don't want to lock focus and exposure at
    /// the same time"). Not `exposing`: the focus alone, and the exposure as it is, held or not.
    /// `inFrame`: the same place as the frames come, where that is another (the front camera's stand).
    public func focus(at point: CGPoint, inFrame: CGPoint? = nil, hold: Bool = false, exposing: Bool = true) {
        queue.async { [self] in
            let c = lock.withLock { () -> CameraControls in
                if exposing {
                    exposureHeld = false
                    // The middle, which a double tap asks for, is the whole picture again.
                    spot = point == CGPoint(x: 0.5, y: 0.5) ? nil : inFrame ?? point
                    spotStops = 0
                    spotOnSensor = spot == nil ? nil : point
                }
                return controls
            }
            if exposing { heldAt = nil }
            guard (try? cam.lockForConfiguration()) != nil else { return }
            if c.focus == .auto {
                if cam.isFocusPointOfInterestSupported { cam.focusPointOfInterest = point }
                if cam.isFocusModeSupported(.continuousAutoFocus) { cam.focusMode = .continuousAutoFocus }
            }
            let cameraExposes = exposing && c.shutter == .auto && c.iso == 0
            // With the shutter or the ISO by hand the place is read from the frames (`spot`), and the camera's meter stays the whole
            // picture's: it takes a place only as it chooses the whole exposure.
            if cameraExposes, cam.isExposurePointOfInterestSupported { cam.exposurePointOfInterest = point }
            if cameraExposes, cam.isExposureModeSupported(.continuousAutoExposure) { cam.exposureMode = .continuousAutoExposure }
            cam.unlockForConfiguration()
            log("control", ["focus": [point.x, point.y], "hold": hold, "exposing": exposing])
            guard hold, exposing else { return }
            // Held once the camera has had a moment to expose there.
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                guard (try? cam.lockForConfiguration()) != nil else { return }
                if cameraExposes, cam.isExposureModeSupported(.locked) { cam.exposureMode = .locked }
                cam.unlockForConfiguration()
                heldAt = (cam.exposureDuration, cam.iso, cam.exposureTargetBias)
                lock.withLock { exposureHeld = true }
                log("control", ["held": "exposure", "iso": cam.iso, "exposureMs": CMTimeGetSeconds(cam.exposureDuration) * 1000])
            }
        }
    }

    /// Where the frames are to be read for a tap's exposure; nil while nothing of it is by hand, or no place was tapped.
    var spotToRead: CGPoint? {
        lock.withLock { !exposureHeld && (controls.shutter != .auto || controls.iso > 0) && !(controls.shutter != .auto && controls.iso > 0) ? spot : nil }
    }

    /// How many stops that place is over the whole picture, by one frame; the meter goes there over a few of them.
    func spotRead(_ stops: Double) { lock.withLock { spotStops += (stops - spotStops) * 0.35 } }

    // MARK: White balance

    /// The camera's gains for a colour temperature and tint, in the order they come: the least made 1, so that their
    /// ratios are kept, and none above what the camera allows.
    private func gains(kelvin: Int, tint: Int) -> AVCaptureDevice.WhiteBalanceGains {
        var g = cam.deviceWhiteBalanceGains(for: .init(temperature: Float(kelvin), tint: Float(tint)))
        let least = min(g.redGain, g.greenGain, g.blueGain)
        if least > 0, least < 1 { (g.redGain, g.greenGain, g.blueGain) = (g.redGain / least, g.greenGain / least, g.blueGain / least) }
        let top = cam.maxWhiteBalanceGain
        (g.redGain, g.greenGain, g.blueGain) = (min(max(g.redGain, 1), top), min(max(g.greenGain, 1), top), min(max(g.blueGain, 1), top))
        return g
    }

    /// The camera's white balance now, or the last it had: its gains are 0 while it is interrupted (a screenshot's
    /// preview, a call) and until it has found a white, and AVFoundation raises an exception, which ends the app, for
    /// gains outside 1 to the most (the owner's phone, 2026-12-24: a screenshot of the video camera).
    private func whiteNow() -> AVCaptureDevice.WhiteBalanceTemperatureAndTintValues {
        let g = cam.deviceWhiteBalanceGains, top = cam.maxWhiteBalanceGain
        guard [g.redGain, g.greenGain, g.blueGain].allSatisfy({ $0 >= 1 && $0 <= top }) else {
            let last = lock.withLock { lastWhite }
            return .init(temperature: last.kelvin, tint: last.tint)
        }
        let t = cam.temperatureAndTintValues(for: g)
        lock.withLock { lastWhite = (t.temperature, t.tint) }
        return t
    }

    /// The camera's white balance now, as a colour temperature (to 50 K) and a tint: what holding it by hand starts from.
    public func whiteBalanceNow() -> (kelvin: Int, tint: Int) {
        let t = whiteNow()
        let k = Int((t.temperature / 50).rounded()) * 50
        return (min(max(k, 2000), 10000), Int(t.tint.rounded()))
    }

    /// A take begins: the camera's own white balance is held for it, as a camera holds it while recording.
    public func beginTake() {
        guard current.whiteBalance == .auto else { return }
        queue.sync {
            guard (try? cam.lockForConfiguration()) != nil else { return }
            let g = cam.deviceWhiteBalanceGains, top = cam.maxWhiteBalanceGain
            let gains = AVCaptureDevice.WhiteBalanceGains(redGain: min(max(g.redGain, 1), top), greenGain: min(max(g.greenGain, 1), top),
                                                          blueGain: min(max(g.blueGain, 1), top))
            let done = DispatchSemaphore(value: 0)
            cam.setWhiteBalanceModeLocked(with: gains) { _ in done.signal() }
            cam.unlockForConfiguration()
            _ = done.wait(timeout: .now() + 1)
            lock.withLock { takeWhiteBalance = true }
        }
    }

    /// Between takes the camera's own white balance follows the scene again.
    public func endTake() {
        guard lock.withLock({ takeWhiteBalance }) else { return }
        lock.withLock { takeWhiteBalance = false }
        queue.async { [self] in
            guard current.whiteBalance == .auto, (try? cam.lockForConfiguration()) != nil else { return }
            if cam.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { cam.whiteBalanceMode = .continuousAutoWhiteBalance }
            cam.unlockForConfiguration()
        }
    }

    // MARK: Reading

    public func reading() -> Reading {
        var r = Reading()
        (r.iso, r.exposureSeconds, r.offset, r.bias) = (cam.iso, CMTimeGetSeconds(cam.exposureDuration), cam.exposureTargetOffset, cam.exposureTargetBias)
        let t = whiteNow()
        (r.kelvin, r.tint, r.lensPosition) = (t.temperature, t.tint, cam.lensPosition)
        (r.hasLight, r.light) = (cam.hasTorch, cam.hasTorch && cam.torchMode != .off ? cam.torchLevel : 0)
        r.nearest = max(0, Int((Double(cam.minimumFocusDistance) / 10).rounded()))
        r.lightAllowed = r.hasLight && cam.isTorchAvailable
        let c = current
        lock.withLock {
            r.whiteBalanceHeld = c.whiteBalance == .kelvin || takeWhiteBalance
            r.exposureHeld = exposureHeld || (c.shutter != .auto && c.iso > 0)
            r.exposurePressed = exposureHeld && !(c.shutter != .auto && c.iso > 0)
            r.focusHeld = c.focus == .manual
        }
        return r
    }
}
#endif
#endif
