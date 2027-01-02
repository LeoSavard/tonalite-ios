// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The camera screen: the recorder (Recorder.swift) as a camera is used. It shows what is being recorded, in HDR on a
// Metal layer that shows HLG, with its waveforms (Y′, or R′G′B′ over one another or side by side): recording the
// mosaic, the sensor's frame through the monitor (NLECapture's SensorMonitor), in a look (HLG, or a standard-range
// picture), with zebras or false colour judged by the sensels, its waveforms in stops under the sensor's clip with
// middle grey marked, and the share of the frame clipped; recording developed, the output developed small. Tap to
// focus and expose there, hold to keep the exposure where it settles, double-tap to go back to the
// centre; exposure compensation; record and stop. Two layouts: the full one, the picture as large as it fits over a
// grid of the controls, each two taps deep as in Final Cut Camera (CameraControlsView.swift), the tools among them
// (the waveform, zebras or false colour, the look; the chosen one tapped again is off), the settings as a sheet; and the monitoring
// view, the same but for the grid, whose place a waveform and what the camera reads take. It measures what all this costs on top of the recorder: the
// preview's GPU time, how busy the GPU is, the frames shown and how evenly (logged each second with the rest). The
// settings may ask for the camera's own preview instead (the screen offers ours back), or none, to measure what ours
// costs; and the autopilot
// (Autopilot.swift) may run the screen from a script, takes and all.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)  // the camera: the iPhone only (the package also builds for the Mac, for opengate-develop)
import AVFoundation
import AVKit
import Metal
import Video
import QuartzCore
import SwiftUI
import MetalKernels
import UIKit

/// Where the camera screen keeps its sessions and says what happens: the app's (OpenGateLab's `Lab`). Each session
/// is a run folder of its own, with the log's lines from its start written into it when it ends.
public protocol CameraHost: AnyObject {
    func say(_ s: String)
    func runFolder(_ what: String, in parent: URL?) throws -> URL
    func beginSession() -> Int
    func endSession(log folder: URL?, from mark: Int)
    func writeLog(to folder: URL, from mark: Int)
}

/// What the screen shows: a preview's pictures and waveforms, one of each per slot (NLEVideo's LivePreview, of the
/// developed output; NLECapture's SensorMonitor, of the sensor's frame while the mosaic records).
public protocol ScreenImages: AnyObject {
    var kernels: Kernels { get }
    var width: Int { get }
    var height: Int { get }
    var images: [MTLTexture] { get }
    var waves: [MTLTexture] { get }
}

extension LivePreview: ScreenImages {}
extension SensorMonitor: ScreenImages {}

/// Shows the recorder's preview images and waveforms on two Metal layers, as the frames come, and measures the screen.
public final class ScreenDriver: NSObject {
    public let image = CAMetalLayer()
    public let wave = CAMetalLayer()
    private var preview: ScreenImages?
    private var queue: MTLCommandQueue?
    private var link: CADisplayLink?
    private let lock = NSLock()
    private var ready: Int?
    // Since the last `stats()`, under `lock`.
    private var shown = 0, ticks = 0, missed = 0
    private var maxGap = 0.0, lastTimestamp = 0.0
    private var brightness = 0.0

    public override init() {
        super.init()
        image.pixelFormat = .rgba16Float
        image.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        image.wantsExtendedDynamicRangeContent = true
        image.edrMetadata = CAEDRMetadata.hlg
        wave.pixelFormat = .rgba16Float
        wave.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        for l in [image, wave] {
            l.framebufferOnly = false
            l.contentsGravity = .resize
            l.maximumDrawableCount = 3
            l.isOpaque = true
            l.backgroundColor = UIColor.black.cgColor
        }
    }

    /// Starts showing `preview`'s images as they come, the screen refreshed at the rate the camera records (`fps`);
    /// without one, only measures the display's pace.
    public func attach(_ preview: ScreenImages?, fps: Int) {
        self.preview = preview
        if let preview {
            queue = preview.kernels.device.makeCommandQueue()
            image.device = preview.kernels.device
            wave.device = preview.kernels.device
            image.drawableSize = CGSize(width: preview.width, height: preview.height)
            wave.drawableSize = CGSize(width: LivePreview.waveColumns, height: LivePreview.waveLevels)
        }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        let f = Float(fps)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: min(f, 24), maximum: max(f, 24), preferred: f)
        l.add(to: .main, forMode: .common)
        link = l
    }

    public func detach() {
        link?.invalidate()
        link = nil
        lock.withLock { ready = nil }
        preview = nil
    }

    /// A slot the recorder has finished (any thread).
    public func frameReady(_ slot: Int) {
        lock.withLock {
            if ready != nil { missed += 1 }
            ready = slot
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let slot = lock.withLock { () -> Int? in
            ticks += 1
            if lastTimestamp > 0 { maxGap = max(maxGap, l.timestamp - lastTimestamp) }
            lastTimestamp = l.timestamp
            defer { ready = nil }
            return ready
        }
        brightness = Double(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.brightness }.first ?? 0)
        guard let slot, let preview, let queue else { return }
        // The drawables are the layers' fixed sizes; a layout may have reset them.
        if image.drawableSize.width != CGFloat(preview.width) {
            image.drawableSize = CGSize(width: preview.width, height: preview.height)
            wave.drawableSize = CGSize(width: LivePreview.waveColumns, height: LivePreview.waveLevels)
        }
        guard let a = image.nextDrawable(), let b = wave.nextDrawable(), let cmd = queue.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else { return }
        blit.copy(from: preview.images[slot], to: a.texture)
        blit.copy(from: preview.waves[slot], to: b.texture)
        blit.endEncoding()
        cmd.present(a)
        cmd.present(b)
        cmd.commit()
        lock.withLock { shown += 1 }
    }

    /// The screen since the last call: frames shown, display ticks, frames replaced before they were shown, the longest
    /// gap between ticks (the main thread's worst stall, at least), the screen's brightness.
    public func stats() -> [String: Any] {
        lock.withLock {
            defer { (shown, ticks, missed, maxGap) = (0, 0, 0, 0) }
            return ["shown": shown, "ticks": ticks, "replaced": missed, "maxGapMs": (maxGap * 1000).rounded(),
                    "brightness": (brightness * 100).rounded() / 100]
        }
    }
}

/// What was set on the video camera's screen and is in no settings, kept while the app runs: the camera left and opened again
/// is as it was (the owner, 2026-12-25). Its light is not: it is out each time.
@MainActor enum CameraMemory {
    static var bias: Float = 0
    static var waveform = LivePreview.WaveformMode.rgb
    static var monitorView = false
}

/// The camera screen's state, and the recorder behind it.
public final class CameraModel: ObservableObject {
    public enum State: Equatable { case starting, standby, recording, busy, failed(String) }

    /// The camera last opened on a screen, while it is there, for the app's own test of it (docs/PHONE-TEST.md). On the main thread.
    nonisolated(unsafe) public private(set) static weak var onScreen: CameraModel?

    @Published public var state = State.starting
    @Published public var status = Recorder.Status()
    @Published public var bias: Float = 0
    @Published public var biasRange: ClosedRange<Float> = -2...2
    @Published public var waveform = LivePreview.WaveformMode.rgb
    /// The monitor's look and overlay, kept between sessions; whether the monitor shows (recording the mosaic).
    @Published public var look = SensorMonitor.Look(rawValue: UserDefaults.standard.integer(forKey: "monitor.look")) ?? .hlg
    @Published public var overlay = SensorMonitor.Overlay(rawValue: UserDefaults.standard.integer(forKey: "monitor.overlay")) ?? .none
    @Published public var monitoring = false
    /// Whether the waveforms show (and are counted): the settings' at first, then the screen's.
    @Published public var waveformsOn = true
    /// The sound's level, a pair a channel (mean and peak held, dB under full scale), fifteen times a second.
    @Published public var levels: [(average: Float, peak: Float)] = []
    /// The output's width over its height, as the sensor reads it.
    @Published public var aspect: CGFloat = 4216.0 / 3016.0
    /// The preview's turn on screen, in degrees, for how the interface is held.
    @Published public var turn = 90
    /// The camera's frames stand: they come already turned a quarter, upright with the phone upright.
    @Published public var framesStand = false
    @Published public var mark: (point: CGPoint, held: Bool)?
    /// The shutter, ISO, white balance, focus, orientation and playback rate, as the screen has set them.
    @Published public var controls = CameraControls()
    /// The frame rate the camera records at.
    @Published public var fps = 30
    /// The lens the camera was opened with.
    @Published public var lens = CaptureCamera.main
    /// What stopped the camera when it did not start, as the camera said it.
    @Published public var failure: String?
    /// Whether the camera may be opened again with other settings: between takes, and when it did not start, so that
    /// a lens or a rate it refused can be changed without leaving the screen (the owner, 2026-12-27).
    public var canOpenAgain: Bool {
        switch state {
        case .standby, .failed: return true
        default: return false
        }
    }
    /// Where the takes are kept: the folder this camera's is in.
    public var takesFolder: URL? { dir?.deletingLastPathComponent() }
    /// Told when the screen changes the controls (to keep them in the settings), unless a plan runs the screen.
    public var onControls: ((CameraControls) -> Void)?
    public var onWaveforms: ((Bool) -> Void)?
    @Published public var thermal = Phone.thermal
    @Published public var battery: Float = 0

    public let screen = ScreenDriver()
    /// The camera's own preview, when the settings ask for it.
    @Published public var cameraLayer: AVCaptureVideoPreviewLayer?
    @Published public var previewMode = PreviewMode.developed
    /// What the preview's view shows.
    public var shownLayer: CALayer { cameraLayer ?? screen.image }
    private var record: Recorder?
    /// Hearing the sound in headphones, and the microphone (SoundMonitor.swift).
    private var sound: SoundMonitor?
    private var routeWatch: NSObjectProtocol?
    @Published public var listening = UserDefaults.standard.bool(forKey: SoundMonitor.listenKey)
    /// The headphones it is heard in; nil while there are none.
    @Published public var headphones: String?
    @Published public var microphones: [Microphone] = []
    @Published public var microphone: Microphone?
    /// What is wrong with the external microphone, said on the screen: silent, or gone and the phone's recorded.
    @Published public var microphoneTrouble: String?
    /// The external microphone the phone's own took over from in this take.
    private var fellBackFrom: Microphone?
    /// The one chosen, kept; nil, iOS's choice.
    @Published public var chosenMicrophone = UserDefaults.standard.string(forKey: SoundMonitor.microphoneKey)
    private let work = DispatchQueue(label: "camera.work")
    private var lab: CameraHost?
    private var dir: URL?
    private var logMark = 0
    private var timer: Timer?
    private var meterTimer: Timer?
    private var closing = false

    public func start(lab: CameraHost, settings: RecordSettings) {
        guard record == nil, !closing else { return }
        Self.onScreen = self
        #if targetEnvironment(simulator)
        // No microphone is read there: a level that stands still, so that the meter has its place on the screen.
        levels = [(-24, -11), (-27, -13)]
        // Nor is there a camera: the picture's place is the one the lens's frames have on the phone, once it has opened.
        DispatchQueue.main.async { [self] in
            (aspect, framesStand) = settings.camera == .front ? (3018.0 / 4218.0, true) : (4216.0 / 3016.0, false)
        }
        #endif
        self.lab = lab
        previewMode = settings.shownPreview
        waveformsOn = settings.waveforms
        (controls, fps, lens) = (settings.controls, settings.fps, settings.camera)
        // Called on the main thread, as the camera's screen opens.
        MainActor.assumeIsolated { ScreenAwake.set("video camera", true) }
        UIDevice.current.isBatteryMonitoringEnabled = true
        logMark = lab.beginSession()
        work.async { [self] in
            do {
                let d = try lab.runFolder("camera-\(settings.tag)", in: nil)
                lab.say("== camera → \(d.lastPathComponent)")
                let r = Recorder(dir: d, settings: settings, cameraScreen: true, say: lab.say)
                r.onPreview = { [weak self] slot in self?.screen.frameReady(slot) }
                r.screenStats = { [weak self] in self?.screen.stats() ?? [:] }
                let heard = SoundMonitor(say: lab.say)
                r.soundMonitor = heard
                r.onBias = { [weak self] v in DispatchQueue.main.async { self?.bias = v } }
                r.onLens = { [weak self] v in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        (self.focusing, self.focusTaps) = (true, self.focusTaps + 1)
                        self.focus(lens: v)
                    }
                }
                r.onSilence = { [weak self] silent in DispatchQueue.main.async { self?.externalSilent(silent) } }
                do { try r.open() } catch {
                    r.abandon()
                    throw error
                }
                let range = r.biasRange
                DispatchQueue.main.async { [self] in
                    failure = nil
                    // Closed while the camera was starting: let it go at once.
                    if closing {
                        work.async {
                            r.close()
                            lab.endSession(log: d, from: self.logMark)
                        }
                        return
                    }
                    (record, dir, biasRange) = (r, d, range)
                    aspect = r.outputSize.width / r.outputSize.height
                    // The front camera's frames stand, upright as the phone is held upright (FrameShape.swift).
                    framesStand = r.outputSize.width < r.outputSize.height
                    if settings.shownPreview == .camera {
                        // As the sensor reads it, like ours: the view turns it for how the phone is held.
                        let l = r.previewLayer()
                        l.videoGravity = .resizeAspect
                        if let c = l.connection, c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
                        cameraLayer = l
                    }
                    if let m = r.monitor {
                        r.setMonitor(look: look, overlay: overlay)
                        r.setWaveform(waveform)
                        screen.attach(m, fps: r.runsAt)
                    } else {
                        screen.attach(r.preview, fps: r.runsAt)
                    }
                    monitoring = r.monitor != nil
                    // Opened again, for a new rate or after the photo camera: at the compensation the screen shows.
                    if bias != 0 { setBias(min(max(bias, range.lowerBound), range.upperBound)) }
                    if settings.movie.audio != .none { startSound(heard) }
                    state = .standby
                    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
                    meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                        guard let self, let record = self.record else { return }
                        self.levels = record.audioLevels()
                    }
                }
            } catch {
                lab.say("camera FAILED: \(error)")
                // In plain words; what iOS said is in the log.
                let why = (error as NSError).localizedDescription
                let lens = settings.camera
                DispatchQueue.main.async {
                    self.state = .failed(why.contains("frames a second") ? why
                        : lens == .main ? "The camera didn't start. Leave it and open it again."
                        : "The \(lens.label) camera didn't start. Choose another lens, or leave and open it again.")
                    // What stopped it, as the camera said it: small under the message, for a report of it.
                    self.failure = why.contains("frames a second") ? nil : why
                }
            }
        }
    }

    // MARK: Sound

    private func startSound(_ heard: SoundMonitor) {
        sound = heard
        routeWatch = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.routeChanged()
        }
        if let chosenMicrophone { heard.choose(chosenMicrophone) }
        if listening { heard.listen(true) }
        routeChanged()
        lab?.say("sound: " + SoundMonitor.route())
    }

    private func routeChanged() {
        let before = microphone
        (microphones, microphone, headphones) = (SoundMonitor.microphones, SoundMonitor.current, SoundMonitor.headphones)
        sound?.routeChanged()
        if before != microphone { record?.recordsExternal(microphone.map { !$0.builtIn } ?? false) }
        // Unplugged in a take: iOS goes to the phone's own by itself.
        if state == .recording, fellBackFrom == nil, let before, !before.builtIn, let now = microphone, now.builtIn {
            fellBackFrom = before
            record?.note(microphone: before.name, to: now.name, why: "disconnected")
            microphoneTrouble = "\(before.name) disconnected: recording this iPhone"
        } else if state == .standby, before != microphone {
            microphoneTrouble = nil
        }
    }

    /// The external microphone gives nothing but zeros, or is heard again. In a take the phone's own takes over, and
    /// stays to its end (the owner, 2026-12-24: "a fallback method in case the signal from the external mic drops").
    private func externalSilent(_ silent: Bool) {
        guard let m = microphone, !m.builtIn else { return }
        externalIsSilent = silent
        guard silent else { return microphoneTrouble = nil }
        guard state == .recording else { return microphoneTrouble = "No sound from \(m.name)" }
        takeOver(from: m)
    }

    private var externalIsSilent = false

    private func takeOver(from m: Microphone) {
        guard fellBackFrom == nil, sound?.fallBack() == true else { return }
        fellBackFrom = m
        record?.note(microphone: m.name, to: "the phone's own", why: "silent")
        microphoneTrouble = "\(m.name) silent: recording this iPhone"
    }

    /// A take began, or ended: one that begins with a silent microphone begins on the phone's; after it, the chosen again.
    private func takeChanged(_ recording: Bool) {
        if recording {
            if externalIsSilent, let m = microphone, !m.builtIn { takeOver(from: m) }
        } else if fellBackFrom != nil {
            fellBackFrom = nil
            externalIsSilent = false
            microphoneTrouble = nil
            sound?.choose(chosenMicrophone)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.routeChanged() }
        }
    }

    /// Hears the sound recorded, in headphones, or not.
    public func toggleListening() {
        listening.toggle()
        UserDefaults.standard.set(listening, forKey: SoundMonitor.listenKey)
        sound?.listen(listening)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.routeChanged() }
    }

    /// Records this microphone; nil, the one iOS chooses. Between takes.
    public func chooseMicrophone(_ m: Microphone?) {
        guard state == .standby, let sound else { return }
        let id = m?.id
        guard sound.choose(id) else { return }
        chosenMicrophone = id
        UserDefaults.standard.set(id, forKey: SoundMonitor.microphoneKey)
        routeChanged()
    }

    private func refresh() {
        guard let record else { return }
        status = record.status()
        thermal = Phone.thermal
        battery = UIDevice.current.batteryLevel
        if state == .recording, record.takeTimeIsUp { toggleRecording() }
    }

    public func toggleRecording() {
        guard let record, let dir, state == .standby || state == .recording else { return }
        let starting = state == .standby
        state = .busy
        work.async { [self] in
            do {
                if starting {
                    let take = dir.appendingPathComponent(String(format: "take-%02d", record.status().take + 1))
                    try FileManager.default.createDirectory(at: take, withIntermediateDirectories: true)
                    try record.beginTake(in: take, seconds: 3600)
                } else {
                    try record.endTake()
                    // The session's log so far, in case the app is stopped before the screen closes.
                    lab?.writeLog(to: dir, from: logMark)
                }
                DispatchQueue.main.async {
                    self.state = starting ? .recording : .standby
                    self.takeChanged(starting)
                }
            } catch {
                lab?.say("take FAILED: \(error)")
                DispatchQueue.main.async { self.state = .standby }
            }
        }
    }

    /// Ends any take, closes the recorder and writes the session's log; then `done`, on the main thread. Once only.
    public func close(_ done: @escaping () -> Void) {
        guard !closing else { return done() }
        closing = true
        timer?.invalidate()
        meterTimer?.invalidate()
        screen.detach()
        let (record, dir, lab, mark, heard) = (record, dir, lab, logMark, sound)
        self.record = nil
        sound = nil
        if let routeWatch { NotificationCenter.default.removeObserver(routeWatch) }
        routeWatch = nil
        state = .busy
        work.async {
            if let record {
                do { try record.endTake() } catch { lab?.say("take FAILED: \(error)") }
                record.close()
            }
            heard?.close()
            lab?.endSession(log: dir, from: mark)
            DispatchQueue.main.async {
                ScreenAwake.set("video camera", false)
                done()
            }
        }
    }

    /// The app is going to the background: end the take, and write the logs, before the system stops the app.
    public func backgrounded() {
        if state == .recording {
            let app = UIApplication.shared
            var task = UIBackgroundTaskIdentifier.invalid
            task = app.beginBackgroundTask { app.endBackgroundTask(task) }
            toggleRecording()
            work.async { DispatchQueue.main.async { app.endBackgroundTask(task) } }
        }
        record?.flushLog()
        // iOS puts the light out: shown as it is when the camera is back.
        setLight(0)
    }

    /// Runs `script` (the autopilot's): settles, records its takes, closes, then `finish`.
    public func run(_ script: CameraScript, then finish: @escaping () -> Void) {
        Task { @MainActor in
            func until(_ ok: () -> Bool, _ seconds: Double = 60) async {
                let limit = Date().addingTimeInterval(seconds)
                while !ok(), Date() < limit { try? await Task.sleep(for: .milliseconds(100)) }
            }
            if let w = script.waveform { setWaveform(w) }
            if let b = script.bias { setBias(b) }
            lab?.say("autopilot: standby \(Int(script.standbySeconds)) s, then \(script.takes) take(s) of \(Int(script.takeSeconds)) s")
            try? await Task.sleep(for: .seconds(script.standbySeconds))
            for k in 0..<script.takes {
                guard state == .standby else { break }
                toggleRecording()
                await until { self.state != .busy }
                guard state == .recording else { break }
                try? await Task.sleep(for: .seconds(script.takeSeconds))
                if state == .recording { toggleRecording() }
                await until { self.state != .busy }
                if k < script.takes - 1 { try? await Task.sleep(for: .seconds(script.gapSeconds)) }
            }
            try? await Task.sleep(for: .seconds(script.afterSeconds))
            let folder = dir
            close {
                finish()
                script.done(folder)
            }
        }
    }

    public func focus(at point: CGPoint, shownAt where_: CGPoint, hold: Bool) {
        // Lock is meant for the focus found before this tap: it holds that, not the next one.
        if lockingFocus { focus(lens: record?.lens?.position ?? status.lensPosition) }
        record?.focus(at: point, hold: hold)
        // A tap with the focus locked sets where it exposes alone: said, for the mark is the same (the owner, 2027-01-02).
        if controls.focus == .manual { lockedTaps += 1 } else { lockedTaps = 0 }
        (focusedAt, focusTaps, focusing) = (point, focusTaps + 1, true)
        mark = (where_, hold)
        let current = where_
        DispatchQueue.main.asyncAfter(deadline: .now() + (hold ? 3 : 1.5)) { [self] in
            if mark?.point == current { mark = nil }
        }
    }

    /// The focus slider beside the picture (FocusSlider.swift), since the last tap.
    @Published public var focusing = false
    public private(set) var focusTaps = 0
    /// How many taps in a row found the focus locked.
    @Published public private(set) var lockedTaps = 0
    /// Another control beside the picture was touched: what came with the tap stays its few seconds more.
    public func touchedFocus() { focusTaps += 1 }
    private var focusedAt = CGPoint(x: 0.5, y: 0.5)

    /// Lock was tapped, and the lens has not stopped yet.
    @Published public private(set) var lockingFocus = false
    private var lockTask: Task<Void, Never>?
    public var focusLocked: Bool { controls.focus == .manual || lockingFocus }

    /// The focus held where the camera finds it, the exposure left alone (FocusLock.swift).
    public func lockFocus() {
        guard !focusLocked else { return }
        lockingFocus = true
        lockTask = Task { @MainActor [weak self] in
            let at = await FocusLock.settled { self?.record?.lens }
            guard let self, !Task.isCancelled else { return }
            focus(lens: at ?? status.lensPosition)
        }
    }

    /// The lens by hand, or by itself again where it was last tapped.
    public func focus(lens: Float?) {
        lockTask?.cancel()
        lockingFocus = false
        var c = controls
        if let lens { (c.focus, c.lensPosition) = (.manual, lens) } else { c.focus = .auto }
        setControls(c)
        // The focus alone: an exposure held by a long press stays held.
        if lens == nil { record?.focus(at: focusedAt, exposing: false) }
    }

    /// The controls changed on the screen: the camera follows at once, and the next take is turned and plays as they
    /// say.
    public func setControls(_ c: CameraControls) {
        guard c != controls else { return }
        controls = c
        record?.setControls(c)
        onControls?(c)
    }

    /// The phone's light, from 0, out, to 1.
    public func setLight(_ level: Double) {
        var c = controls
        c.light = Float(level)
        setControls(c)
    }

    /// The white balance held by hand where the camera's own is now.
    public func holdWhiteBalance() {
        guard let now = record?.whiteBalanceNow() else { return }
        var c = controls
        (c.whiteBalance, c.kelvin, c.tint) = (.kelvin, now.kelvin, now.tint)
        setControls(c)
    }

    /// Opens the camera again with `settings` (a new frame rate, say), between takes.
    public func restart(lab: CameraHost, settings: RecordSettings) {
        guard canOpenAgain else { return }
        close { [self] in
            closing = false
            cameraLayer = nil
            state = .starting
            start(lab: lab, settings: settings)
        }
    }

    public func resetFocus() {
        focusedAt = CGPoint(x: 0.5, y: 0.5)
        record?.focus(at: focusedAt)
        mark = nil
    }

    public func setBias(_ v: Float) {
        bias = v
        record?.setBias(v)
    }

    public func setWaveform(_ m: LivePreview.WaveformMode) {
        waveform = m
        record?.setWaveform(m)
    }

    /// The waveforms on or off; kept in the settings unless a plan runs the screen.
    public func setWaveforms(_ on: Bool) {
        waveformsOn = on
        record?.setWaveforms(on || monitorView)
        onWaveforms?(on)
    }

    /// The monitoring view shows a waveform whatever the Tools say, and leaves what they say as it was.
    public var monitorView = false {
        didSet { if oldValue != monitorView { record?.setWaveforms(waveformsOn || monitorView) } }
    }

    /// The monitor's look and overlay, now and for the next session.
    public func setMonitor(look l: SensorMonitor.Look? = nil, overlay o: SensorMonitor.Overlay? = nil) {
        if let l { look = l }
        if let o { overlay = o }
        UserDefaults.standard.set(look.rawValue, forKey: "monitor.look")
        UserDefaults.standard.set(overlay.rawValue, forKey: "monitor.overlay")
        record?.setMonitor(look: look, overlay: overlay)
    }
}

/// The preview's layer, turned for how the interface is held, with the taps that focus and expose.
public final class PreviewSurface: UIView {
    public var layerToShow: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let l = layerToShow { layer.addSublayer(l) }
            setNeedsLayout()
        }
    }
    public var onTurn: ((Int) -> Void)?
    /// The front camera's picture: turned and mirrored as that side asks.
    public var front = false
    /// Its frames stand, already upright with the phone upright: turned a quarter less.
    public var framesStand = false
    /// A point of the frame (0 to 1, as the sensor reads it), where it was tapped in this view, and whether to hold.
    public var onFocus: ((CGPoint, CGPoint, Bool) -> Void)?
    public var onReset: (() -> Void)?
    /// Camera Control's press, or a volume button's, records; not while the sound is heard in headphones, whose volume they are.
    public var shutter: AVCaptureEventInteraction?
    private var turn = -1

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        single.require(toFail: double)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        [double, single, hold].forEach(addGestureRecognizer)
    }

    public required init?(coder: NSCoder) { fatalError() }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // The sensor's frames are landscape, top of the phone to the left; the interface may be held any way. The
        // front camera looks the other way: lying, its frames are the other way up.
        var t: Int
        switch window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait {
        case .landscapeRight: t = 0
        case .landscapeLeft: t = 180
        case .portraitUpsideDown: t = 270
        default: t = 90
        }
        if front, t % 180 == 0 { t = (t + 180) % 360 }
        if framesStand { t = (t + 270) % 360 }
        #if targetEnvironment(simulator)
        // How the picture is laid, for the tests: there is none there to look at.
        accessibilityValue = "turned \(t)\(front ? ", mirrored" : "")"
        #endif
        if t != turn {
            turn = t
            let report = onTurn
            DispatchQueue.main.async { report?(t) }
        }
        // The layer may have gone on to the view of the screen's other layout (the monitoring view's, or this one's
        // again): only the view it is in places it.
        guard let l = layerToShow, l.superlayer === layer else { return }
        let b = bounds, side = t % 180 != 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.bounds = CGRect(x: 0, y: 0, width: side ? b.height : b.width, height: side ? b.width : b.height)
        l.position = CGPoint(x: b.midX, y: b.midY)
        // The front camera's picture as a mirror shows it (the movie is not mirrored): flipped left to right on the
        // screen, after the turn.
        var turnIt = CGAffineTransform(rotationAngle: CGFloat(t) * .pi / 180)
        if front { turnIt = turnIt.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        l.setAffineTransform(turnIt)
        CATransaction.commit()
    }

    private func framePoint(_ p: CGPoint) -> CGPoint? {
        guard let l = layerToShow, l.bounds.width > 0, l.bounds.height > 0 else { return nil }
        let q = l.convert(p, from: layer)
        return CGPoint(x: min(max(q.x / l.bounds.width, 0), 1), y: min(max(q.y / l.bounds.height, 0), 1))
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if let f = framePoint(p) { onFocus?(f, p, false) }
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let p = g.location(in: self)
        if let f = framePoint(p) { onFocus?(f, p, true) }
    }

    @objc private func doubleTapped() { onReset?() }
}

public struct PreviewView: UIViewRepresentable {
    public let model: CameraModel
    /// The layer to show, passed in rather than read from the model: SwiftUI updates a view whose inputs change, and
    /// the camera's own preview layer arrives after the view is made (with only the model, it stayed black).
    public let shown: CALayer
    /// The front camera's, and whether its frames stand: passed in for the same reason. Read from the model, they were not
    /// looked at again when the lens was changed with the camera open, and the front picture lay on its side, small and not
    /// mirrored (the owner's phone, 2026-12-29).
    public let front: Bool
    public let framesStand: Bool
    /// How the screen is held: turned straight from one side to the other it keeps its size, so iOS lays nothing again by itself,
    /// and the picture stayed as it was, upside down (the owner's phone, 2026-12-29).
    public let held: UIInterfaceOrientation
    /// The volume buttons are the sound's, heard in headphones, and not the shutter's.
    public let volumeIsSound: Bool

    public func makeUIView(context: Context) -> PreviewSurface {
        let v = PreviewSurface()
        v.layerToShow = shown
        v.onTurn = { [weak model] t in model?.turn = t }
        v.onFocus = { [weak model] f, p, hold in model?.focus(at: f, shownAt: p, hold: hold) }
        v.onReset = { [weak model] in model?.resetFocus() }
        v.shutter = v.shutterButtons { [weak model] in model?.toggleRecording() }
        return v
    }

    public func updateUIView(_ v: PreviewSurface, context: Context) {
        if v.layerToShow !== shown { v.layerToShow = shown }
        (v.front, v.framesStand) = (front, framesStand)
        v.shutter?.isEnabled = !volumeIsSound
        v.setNeedsLayout()
    }
}

/// The waveforms' layer, filling its view.
public final class WaveSurface: UIView {
    public var layerToShow: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let l = layerToShow { layer.addSublayer(l) }
            setNeedsLayout()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard let l = layerToShow, l.superlayer === layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.frame = bounds
        CATransaction.commit()
    }
}

public struct WaveView: UIViewRepresentable {
    public let model: CameraModel

    public func makeUIView(context: Context) -> WaveSurface {
        let v = WaveSurface()
        v.backgroundColor = .black
        v.layerToShow = model.screen.wave
        return v
    }

    public func updateUIView(_ v: WaveSurface, context: Context) {}
}

/// A camera session the autopilot runs (Autopilot.swift): standby, its takes, standby again, then the screen closes.
public struct CameraScript: Identifiable {
    public let id = UUID()
    public var settings: RecordSettings
    public var standbySeconds = 10.0
    public var takes = 1
    public var takeSeconds = 60.0
    public var gapSeconds = 10.0
    public var afterSeconds = 2.0
    public var waveform: LivePreview.WaveformMode?
    public var bias: Float?
    /// Told the session's folder once the screen has closed.
    public var done: (URL?) -> Void = { _ in }
    /// Stops the whole plan (the screen's Stop button).
    public var stop: () -> Void = {}

    public init(settings: RecordSettings) { self.settings = settings }
}

public struct CameraView: View {
    /// The app's: where sessions go and what is said.
    public let lab: CameraHost
    /// The settings sheet's contents (the app's Settings, without what the screen itself sets).
    public let settingsSheet: () -> AnyView
    /// Photo mode in this one's place; nil where there is none (OpenGateLab, a plan).
    public let onPhoto: (() -> Void)?
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = CameraModel()
    /// Set by the autopilot: the screen runs itself.
    public var script: CameraScript?
    /// The script already started here: SwiftUI may keep a screen's state for the next one it shows.
    @State private var scripted: UUID?
    /// The monitoring view: the settings' grid gone, a waveform and what the camera reads in its very place, and nothing else
    /// moved (the owner, 2026-12-26: "the ui swaps sides in monitoring, and the view also becomes smaller. I would like the ui
    /// to stay put, but hide the menu options and replace them with a waveform, the audio meter stays where it was as well").
    @State private var monitorView = false
    /// The settings, as a sheet, and what they were when it opened: the camera opens again if they changed.
    @State private var settingsOpen = false
    @State private var settingsBefore: RecordSettings?
    /// The control whose choices are open over the picture, if one is.
    @State private var open: ControlPanel?
    /// The take just recorded, said for a few seconds in Standby's place, with the step that is left (the owner, 2026-12-26:
    /// "it's not obvious that the process takes two steps").
    @State private var recorded: String?
    @State private var recordedCount = 0
    /// What was by hand as the camera opened, to be said over the picture, and whether it was.
    @State private var held: [SettingNote] = []
    @State private var saidHeld = false
    /// The phone is being turned: the layout is out of sight until the screen has its new shape (Turning.swift).
    @State private var turning = false
    @State private var recording = false
    /// The recorder's own figures (the GPU, frames, the meter) under the controls, for tests; off for shooting.
    @AppStorage("camera.details") private var details = false
    /// The virtual horizon over the picture, the photo camera's too (HorizonView.swift).
    @AppStorage(HorizonView.key) private var horizon = false
    /// The exposure's slider came with the last tap on the picture, and has not left yet.
    @State private var compensating = false
    /// Held sideways, the controls against the left edge rather than the right (Settings → Hand, left-handed), as the
    /// editor's tools are.
    public var controlsOnLeft: Bool

    public init(lab: CameraHost, script: CameraScript? = nil, controlsOnLeft: Bool = false, onPhoto: (() -> Void)? = nil, settingsSheet: @escaping () -> AnyView) {
        (self.lab, self.script, self.controlsOnLeft, self.onPhoto, self.settingsSheet) = (lab, script, controlsOnLeft, onPhoto, settingsSheet)
    }

    public var body: some View {
        // To the screen's edges (the owner, 2026-12-25), the way back beside the island, in photo mode's place (CameraEdges).
        GeometryReader { g in
            let wide = g.size.width > g.size.height, safe = g.safeAreaInsets, edges = CameraEdges.used(safe)
            let full = CGSize(width: g.size.width + safe.leading + safe.trailing, height: g.size.height + safe.top + safe.bottom)
            ZStack(alignment: .topLeading) {
                // A mid-grey around the picture, as around the photo in the editors: black makes it look brighter
                // and more contrasty than it is.
                Color.ground.onTapGesture(perform: closePanel)
                Group {
                if wide {
                    // Sideways (the owner, 2026-12-23: "make the side controls of the video camera stick to the side of
                    // the screen using less space"): the controls in a narrow column against the hand's edge, and the
                    // picture as large as the rest allows, the whole height with no strip above it. It was a 340-point
                    // block with the meter over the top. The sound's level stands at the end of the screen opposite the
                    // controls (the owner, 2026-12-28), in ground nothing else uses.
                    HStack(spacing: 8) {
                        if controlsOnLeft { sideControls } else { levelMeterStanding }
                        preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if controlsOnLeft { levelMeterStanding } else { sideControls }
                    }
                } else {
                    // The sound's level in the middle of the grey between the island and the picture; the picture from wall
                    // to wall; the rest under it.
                    let foot = CameraEdges.islandFoot(edges)
                    VStack(spacing: 0) {
                        levelMeter.frame(maxWidth: .infinity, minHeight: 0).frame(height: CameraEdges.top(edges) + 20 - foot).padding(.top, foot)
                        preview
                        Spacer(minLength: 4)
                        VStack(spacing: 6) { controls }.padding(.horizontal, 16)
                    }
                    .padding(.bottom, CameraEdges.bottom)
                }
                }
                .padding(.leading, wide && !controlsOnLeft ? CameraEdges.level(safe, atLeft: true) : edges.leading)
                .padding(.trailing, wide && controlsOnLeft ? CameraEdges.level(safe, atLeft: false) : edges.trailing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(turning ? 0 : 1)
                if leavesEasily { BackArea { model.close { dismiss() } } }
                closeOrStop.padding(.leading, CameraEdges.backLeading).padding(.top, CameraEdges.backTop).opacity(turning ? 0 : 1)
            }
            .background(TurnWatcher { now in
                // Gone at once, back in a fifth of a second.
                withAnimation(now ? nil : .easeOut(duration: 0.2)) { turning = now }
            })
            .frame(width: full.width, height: full.height)
            .backSwipe(leavesEasily) { model.close { dismiss() } }
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            // What is changed on the screen is kept in the settings, unless a plan runs it.
            if script == nil {
                model.onControls = { [weak settings] c in settings?.record.controls = c }
                model.onWaveforms = { [weak settings] on in settings?.record.waveforms = on }
            }
            // The light is out when the camera opens, however it was left.
            if script == nil {
                settings.record.controls.light = 0
                // So is a lock of the focus, found for a shot of another day: a tap moved nothing and nothing said why (the owner,
                // 2027-01-02: "the focus was locked from a previous session. That was not obvious").
                settings.record.controls.focus = .auto
                (model.bias, model.waveform, monitorView) = (CameraMemory.bias, CameraMemory.waveform, CameraMemory.monitorView)
            }
            model.start(lab: lab, settings: script?.settings ?? settings.record)
        }
        .onChange(of: model.state) {
            if model.state == .recording { (recording, recorded) = (true, nil) }
            if script == nil, model.state == .standby, recording, recordSettings.capture == .mosaic {
                // Not the take's number: it counts from one each time the camera opens, and said "Take 1" at the
                // twentieth (the owner, 2026-12-27). How many wait in Videos instead, once they are counted.
                recordedCount += 1
                let (this, folder) = (recordedCount, model.takesFolder)
                (recording, recorded) = (false, "Recorded · develop it in Videos")
                Task {
                    let waiting = await Task.detached { folder.map { MosaicDevelop.undeveloped(in: $0).count } ?? 0 }.value
                    if recordedCount == this, recorded != nil, waiting > 1 { recorded = "Recorded · \(waiting) takes to develop in Videos" }
                    try? await Task.sleep(for: .seconds(7))
                    if recordedCount == this { recorded = nil }
                }
            }
            // What is by hand since the last time, said once as the camera opens: the shutter, the ISO, the white.
            if script == nil, model.state == .standby, !saidHeld {
                saidHeld = true
                held = CameraNotes.held(model.controls, fps: model.fps)
            }
            if let script, scripted != script.id, model.state == .standby {
                scripted = script.id
                model.run(script) { dismiss() }
            }
            // The camera opened again (its picture, a rate) begins with the Tools' waveforms.
            if model.state == .standby, monitorView { model.monitorView = false; model.monitorView = true }
        }
        .onChange(of: monitorView) { model.monitorView = monitorView }
        // However the screen goes (a timed-out script, the system), the camera and the session's log are closed.
        .onDisappear {
            if script == nil { (CameraMemory.bias, CameraMemory.waveform, CameraMemory.monitorView) = (model.bias, model.waveform, monitorView) }
            model.close {}
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background { model.backgrounded() }
        }
        .sheet(isPresented: $settingsOpen, onDismiss: settingsClosed) {
            NavigationStack {
                settingsSheet()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { settingsOpen = false } }
                    }
            }
            .environmentObject(settings)
            .preferredColorScheme(.dark)
        }
    }

    /// The picture, with what is drawn over it: the focus mark; in the full view, whether it records, what is held
    /// and what clips, and false colour's key.
    private var preview: some View {
        let side = model.turn % 180 != 0
        return PreviewView(model: model, shown: model.shownLayer, front: model.lens == .front, framesStand: model.framesStand,
                           held: CameraEdges.held, volumeIsSound: model.listening && model.headphones != nil)
            .identified("camera.picture")
            .aspectRatio(side ? 1 / model.aspect : model.aspect, contentMode: .fit)
            // A tap on the picture beside an open menu closes it, and focuses nothing (the owner, 2026-12-24: "I want the
            // menus to close once I click outside of them"). Under what stands on the picture, the menu included.
            .overlay {
                if open != nil { Color.clear.contentShape(Rectangle()).onTapGesture(perform: closePanel).accessibilityHidden(true) }
            }
            .overlay(alignment: .topLeading) {
                if let m = model.mark {
                    RoundedRectangle(cornerRadius: Metrics.badgeRadius).stroke(Color.pick, lineWidth: m.held ? 3 : 1.5)
                        .frame(width: 72, height: 72)
                        .position(m.point)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: controlsOnLeft ? .leading : .trailing) {
                if model.focusing, open == nil {
                    FocusSlider(lens: model.controls.focus == .manual ? model.controls.lensPosition : model.status.lensPosition, locked: model.focusLocked,
                                nearest: model.status.nearest > 0 ? model.status.nearest : nil, tap: model.focusTaps,
                                set: { model.focus(lens: $0) }, auto: { model.focus(lens: nil) }, lock: { model.lockFocus() },
                                gone: { model.focusing = false })
                        .padding(8)
                }
            }
            // Across from it, the exposure's compensation, where the camera chooses anything of the exposure (ExposureSlider.swift).
            .overlay(alignment: controlsOnLeft ? .trailing : .leading) {
                if compensating, open == nil, model.controls.shutter == .auto || model.controls.iso <= 0 {
                    ExposureSlider(bias: model.bias, range: model.biasRange, tap: model.focusTaps, ticks: model.state != .recording,
                                   set: { model.setBias($0); if model.focusing { model.touchedFocus() } }, gone: { compensating = false })
                        .padding(8)
                }
            }
            .onChange(of: model.focusTaps) { compensating = true }
            .onChange(of: model.lockedTaps) { _, n in
                held = n == 1 ? [SettingNote("focus.locked", "Focus locked", "the tap set the exposure. Auto focuses by itself again.")] : []
            }
            .overlay { if horizon, model.state != .starting { HorizonView(front: model.lens == .front) } }
            .overlay(alignment: .topTrailing) {
                // The waveform, small, over the picture's corner; in the grid's place in the monitoring view.
                if showsWaveform && !monitorView { waveOverlay.padding(8) }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    if showsKey && open == nil { falseColourKey.allowsHitTesting(false) }
                    if script == nil, open == nil, model.state != .recording, CaptureCamera.shown.count > 1 { lenses }
                    // One chip, in the middle (the owner, 2026-12-25): whether it records, and for how long; what is held;
                    // what clips. An open menu is under it.
                    standing.allowsHitTesting(false)
                    // A control's choices, over the bottom of the picture: the picture keeps its size.
                    if let open { panel(open).transition(.opacity) }
                }
                .padding(8)
            }
            // What the settings just chosen do, once their menu is closed: over the chip at the foot (and the lenses, between
            // takes), and gone by itself.
            .settingNotes(open: open != nil, now: { CameraNotes.now(model) }, say: held, inset: model.state == .recording ? 44 : 96)
            .overlay {
                switch model.state {
                case .starting: ProgressView("Starting the camera…").tint(Color.fg).foregroundStyle(Color.fg)
                case .failed(let why):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(why).font(.subheadline).foregroundStyle(Color.danger)
                        if let detail = model.failure {
                            Text(detail).font(.caption).foregroundStyle(Color.fg2).identified("camera.failure")
                        }
                    }
                    .padding().overPicture()
                default: EmptyView()
                }
            }
    }

    private var standing: some View {
        HStack(spacing: 6) {
            if model.state == .recording { Circle().fill(Color.danger).frame(width: 10, height: 10) }
            Text(recordLabel).font(.footnote.monospacedDigit().weight(.medium)).foregroundStyle(Color.fg)
            if let held = FocusLock.held(exposure: model.status.exposurePressed, focus: model.status.held) {
                Text(held).font(.footnote).foregroundStyle(Color.pick).identified("camera.held")
            }
            if model.monitoring, let e = model.status.exposure {
                // The sensor's own: the share of the frame clipped, in amber once it is more than a trace.
                Text(clipText(e.clipped)).font(.footnote.monospacedDigit())
                    .foregroundStyle(e.clipped >= 0.0001 ? Color.warning : Color.fg2)
            }
        }
        .overPicture()
    }

    /// The settings' grid, or, monitoring, the waveform and what the camera reads in the same frame: the grid keeps its place,
    /// unseen, so that nothing around it moves. A tap on the waveform opens Tools, which chooses its kind.
    private func grid(columns: Int) -> some View {
        let settings = CameraControlsGrid(model: model, open: $open, onSettings: script == nil ? { openSettings() } : nil, columns: columns)
        // `hidden`, not a clear one: VoiceOver would still read what isn't there.
        return Group { if monitorView { settings.hidden() } else { settings } }
            .overlay {
                if monitorView {
                    VStack(alignment: .leading, spacing: 4) {
                        if model.previewMode == .developed {
                            Button { withAnimation(.easeOut(duration: 0.15)) { open = open == .tools ? nil : .tools } } label: {
                                waveform.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(waveformName)
                            .accessibilityHint("Opens the tools: the waveform’s kind, zebras, false colour and the look")
                            .identified("camera.monitor.waveform")
                        } else {
                            // The camera's own picture is not read: it has no waveform.
                            Spacer(minLength: 0)
                        }
                        readings.accessibilityElement(children: .combine).identified("camera.monitor.readings")
                    }
                }
            }
    }

    /// The sound's level, discreet, at the top of the screen: a thin bar a channel, its mean filled, its peak held as a
    /// tick; green, amber from 12 dB under full scale, red from 3 dB under it. Nothing without a microphone.
    @ViewBuilder private var levelMeter: some View {
        let channels = model.levels.count == 1 ? [model.levels[0], model.levels[0]] : Array(model.levels.prefix(2))
        HStack(spacing: 6) {
            Text(model.levels.count == 1 ? "mono" : "L R").font(.caption2).foregroundStyle(Color.muted)
            VStack(spacing: 2) {
                ForEach(channels.indices, id: \.self) { i in
                    GeometryReader { g in
                        let at = { (db: Float) in g.size.width * CGFloat(min(max((db + 60) / 60, 0), 1)) }
                        let mean = channels[i].average, peak = channels[i].peak
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.raised)
                            Rectangle().fill(mean > -3 ? Color.danger : mean > -12 ? Color.warning : Color(red: 0.3, green: 0.8, blue: 0.4))
                                .frame(width: at(mean))
                            Rectangle().fill(peak > -3 ? Color.danger : Color.fg).frame(width: 2).offset(x: max(0, at(peak) - 2))
                        }
                    }
                    .frame(height: 3)
                }
            }
            .frame(width: 160)
        }
        .frame(height: 10)
        .opacity(model.levels.isEmpty ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel("Sound level")
        .accessibilityValue(channels.map { String(format: "%.0f dB", $0.peak) }.joined(separator: ", "))
    }

    /// The sound's level standing up at the screen's end, held sideways: the same bars as `levelMeter`, from the
    /// bottom; its name over them. Nothing without a microphone.
    @ViewBuilder private var levelMeterStanding: some View {
        let channels = model.levels.count == 1 ? [model.levels[0], model.levels[0]] : Array(model.levels.prefix(2))
        VStack(spacing: 4) {
            Text(model.levels.count == 1 ? "M" : "LR").font(.caption2).foregroundStyle(Color.muted).fixedSize()
            HStack(spacing: 2) {
                ForEach(channels.indices, id: \.self) { i in
                    GeometryReader { g in
                        let at = { (db: Float) in g.size.height * CGFloat(min(max((db + 60) / 60, 0), 1)) }
                        let mean = channels[i].average, peak = channels[i].peak
                        ZStack(alignment: .bottom) {
                            Rectangle().fill(Color.raised)
                            Rectangle().fill(mean > -3 ? Color.danger : mean > -12 ? Color.warning : Color(red: 0.3, green: 0.8, blue: 0.4))
                                .frame(height: at(mean))
                            Rectangle().fill(peak > -3 ? Color.danger : Color.fg).frame(height: 2).offset(y: -max(0, at(peak) - 2))
                        }
                    }
                    .frame(width: 3)
                }
            }
            .frame(height: 160)
        }
        .frame(width: 16)
        .opacity(model.levels.isEmpty ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel("Sound level")
        .accessibilityValue(channels.map { String(format: "%.0f dB", $0.peak) }.joined(separator: ", "))
        .identified("camera.level")
    }

    /// The full view's controls held sideways: a narrow column against the screen's edge (the hand's), the controls
    /// two by two as small chips, the line between takes, then the way back and Monitor beside the record button,
    /// which is on the edge.
    private var sideControls: some View {
        VStack(spacing: 8) {
            grid(columns: 2)
            Text(details ? hud : summary).font(.caption2.monospacedDigit()).foregroundStyle(Color.muted)
                .lineLimit(details ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: controlsOnLeft ? .trailing : .leading)
                .multilineTextAlignment(controlsOnLeft ? .trailing : .leading)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if controlsOnLeft { recordButton }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { lightButton; monitorButton }.frame(maxWidth: .infinity, alignment: controlsOnLeft ? .trailing : .leading)
                    photoButton.frame(maxWidth: .infinity, alignment: controlsOnLeft ? .trailing : .leading)
                }
                if !controlsOnLeft { recordButton }
            }
        }
        .padding(.top, 12).padding(.bottom, CameraEdges.bottom)
        .frame(width: Self.sideWidth)
    }

    /// The column's width held sideways: two small chips side by side.
    static let sideWidth: CGFloat = 164

    /// A swipe from the edge, or a tap beside the way back, closes the camera: not while it records, whose take that would
    /// end, nor for a plan.
    private var leavesEasily: Bool { script == nil && model.state != .recording && model.state != .busy }

    /// Back to Home, or a plan's Stop.
    @ViewBuilder private var closeOrStop: some View {
        if let script {
            Button("Stop plan") { script.stop() }.chip()
        } else {
            Button { model.close { dismiss() } } label: {
                Label("Close the camera", systemImage: "chevron.backward").labelStyle(.iconOnly)
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(Color.fg).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.state == .busy)
            .identified("camera.close")
        }
    }

    private var monitorButton: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { open = nil; monitorView.toggle() } } label: {
            Image(systemName: "display").font(.system(size: 17))
        }
        .controlButton(pressed: monitorView)
        .accessibilityLabel("Monitor")
        .accessibilityAddTraits(monitorView ? .isSelected : [])
        .accessibilityHint("A waveform and what the camera reads in the place of the settings")
        .identified("camera.monitor")
    }

    /// The phone's light: tapped, lit as it last was, with how bright over the picture; tapped again, out.
    private var lightButton: some View {
        let lit = model.controls.light > 0
        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                if open == .light {
                    open = nil
                    model.setLight(0)
                } else {
                    open = .light
                    if !lit { model.setLight(UserDefaults.standard.object(forKey: "camera.light") as? Double ?? 0.5) }
                }
            }
        } label: {
            Image(systemName: lit ? "flashlight.on.fill" : "flashlight.off.fill").font(.system(size: 17))
                .foregroundStyle(lit ? Color.pick : Color.fg)
        }
        .controlButton(pressed: open == .light)
        .accessibilityLabel("Light")
        .accessibilityValue(model.controls.lightLabel)
        .identified("camera.light")
        .disabled(script != nil)
    }

    /// Photo mode in this one's place, where photo mode has video's: between takes.
    @ViewBuilder private var photoButton: some View {
        if let onPhoto, script == nil {
            Button { model.close(onPhoto) } label: {
                Label("Photo", systemImage: "camera").labelStyle(.iconOnly).font(.system(size: 20, weight: .medium)).foregroundStyle(Color.fg)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Photo mode")
            .disabled(model.state == .recording || model.state == .busy)
            .opacity(model.state == .recording || model.state == .busy ? 0.4 : 1)
            .identified("camera.mode.photo")
        }
    }

    /// Under the picture, one line through the middle of the record button: the light and the monitoring view at its left,
    /// photo mode at its right.
    private var recordRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) { lightButton; monitorButton }.frame(maxWidth: .infinity, alignment: .leading)
            recordButton
            photoButton.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 76)
    }

    /// One reading of the monitoring view: its text, in a colour, and "A" after it in grey when the camera sets it.
    private struct Reading { var text: String; var colour = Color.fg2; var auto = false }

    /// What the camera reads now, small, under the monitoring view's waveform: the rate, the shutter as a speed and an angle,
    /// the ISO, the white balance (an A after what the camera sets itself), and what needs looking at. What clips is on the
    /// picture, with whether it records.
    private var readings: some View {
        let s = model.status, c = model.controls
        var all = [Reading(text: "\(model.fps) fps")]
        if s.exposureMs > 0 {
            all.append(Reading(text: String(format: "1/%.0f s", 1000 / s.exposureMs), auto: c.shutter == .auto))
            all.append(Reading(text: String(format: "%.0f°", s.exposureMs / 1000 * Double(model.fps) * 360)))
        }
        if s.iso > 0 { all.append(Reading(text: String(format: "ISO %.0f", s.iso), auto: c.iso == 0)) }
        if s.kelvin > 0 { all.append(Reading(text: String(format: "%.0f K", (s.kelvin / 50).rounded() * 50), auto: c.whiteBalance == .auto)) }
        if model.thermal == "serious" || model.thermal == "critical" { all.append(Reading(text: "phone \(model.thermal)", colour: Color.warning)) }
        if s.stopped != nil { all.append(Reading(text: "take stopped", colour: Color.warning)) }
        if let trouble = model.microphoneTrouble { all.append(Reading(text: trouble, colour: Color.warning)) }
        // One text, so that it breaks where it must: the column held sideways is narrow.
        return all.enumerated().reduce(Text("")) { line, r in
            let (i, reading) = r
            let own = Text(reading.text).foregroundStyle(reading.colour)
            let said = reading.auto ? Text("\(own)\(Text(" A").foregroundStyle(Color.muted))") : own
            return i == 0 ? said : Text("\(line)\(Text("  ·  ").foregroundStyle(Color.muted))\(said)")
        }
        .font(.caption2.monospacedDigit())
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Whether the waveforms show: our picture, with them on.
    private var showsWaveform: Bool { model.previewMode == .developed && model.waveformsOn }
    private var showsKey: Bool { model.monitoring && model.overlay == .falseColour }

    private func clipText(_ share: Double) -> String {
        let p = share * 100
        return p < 0.005 ? "clip 0 %" : p < 10 ? String(format: "clip %.2f %%", p) : String(format: "clip %.0f %%", p)
    }

    /// False colour's key, as monitor.wgsl colours (in HLG there, near enough here): from the clip down to the noise.
    /// Over the picture, on one line if it is wide enough, else on two.
    private var falseColourKey: some View {
        let keys: [(String, Color)] = [("clip", Color(red: 0.95, green: 0.2, blue: 0.2)), ("½ stop", Color(red: 0.95, green: 0.85, blue: 0.2)),
                                       ("+1", Color(red: 0.95, green: 0.55, blue: 0.75)), ("grey", Color(red: 0.3, green: 0.85, blue: 0.35)),
                                       ("−3 to −5", Color(red: 0.25, green: 0.45, blue: 0.95)), ("noise", Color(red: 0.55, green: 0.25, blue: 0.75))]
        let entry = { (k: (String, Color)) in
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(k.1).frame(width: 10, height: 10)
                Text(k.0).font(.caption2.monospacedDigit()).foregroundStyle(Color.fg).fixedSize()
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { ForEach(keys, id: \.0) { entry($0) } }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) { ForEach(keys.prefix(3), id: \.0) { entry($0) } }
                HStack(spacing: 8) { ForEach(keys.suffix(3), id: \.0) { entry($0) } }
            }
        }
        .overPicture()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("False colour: red clipped, yellow within half a stop of the clip, pink a stop over middle grey, green middle grey, blue three to five stops under it, purple in the noise")
    }

    /// The lens, on the foot of the picture as in photo mode and as Apple's camera has it (the owner, 2026-12-27: "the
    /// same control to switch between lenses as the photo mode"): each by its factor, the lit one with its whole name
    /// under it. The camera opens again with the lens chosen; between takes, and when a lens did not start.
    private var lenses: some View {
        HStack(spacing: 4) {
            ForEach(CaptureCamera.shown) { lens in
                let on = model.lens == lens
                Button {
                    guard !on else { return }
                    settings.record.camera = lens
                    model.restart(lab: lab, settings: settings.record)
                } label: {
                    VStack(spacing: 1) {
                        // The front camera has no factor: Apple's glyph for the camera turned round.
                        if let factor = CaptureCamera.factors[lens] {
                            Text(factor).font(.system(size: 15, weight: .semibold))
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath.camera").font(.system(size: 15, weight: .semibold))
                        }
                        if on { Text(lens.name).font(.caption2) }
                    }
                    .padding(.horizontal, 6)
                    .fixedSize()
                }
                .buttonStyle(ControlButtonStyle(tone: .overPicture, pressed: on))
                .fixedSize()
                .accessibilityLabel("The \(lens.label) lens")
                .accessibilityAddTraits(on ? .isSelected : [])
                .identified("camera.lens.\(lens.rawValue)")
            }
        }
        .disabled(!model.canOpenAgain)
    }

    private var recordLabel: String {
        let s = model.status
        switch model.state {
        case .recording: return "\(takeTime) · take \(s.take)"
        case .busy: return "…"
        default: return recorded ?? "Standby"
        }
    }

    /// The take's time while it records.
    private var takeTime: String {
        let s = model.status
        return model.state == .recording ? String(format: "%02d:%02d", Int(s.elapsed) / 60, Int(s.elapsed) % 60) : " "
    }

    /// The settings this screen records with.
    private var recordSettings: RecordSettings { script?.settings ?? settings.record }

    /// The full view's controls, under the picture or beside it: the grid of the camera's controls, a line of what
    /// matters between takes, then close, record and the monitoring view.
    @ViewBuilder private var controls: some View {
        grid(columns: 4)
        Text(details ? hud : summary).font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
        recordRow
    }

    /// The open control's choices: the camera's (CameraControlsView.swift), or the screen's tools.
    @ViewBuilder private func panel(_ p: ControlPanel) -> some View {
        if p == .tools {
            toolsPanel
        } else {
            CameraControlPanel(model: model, panel: p, canChangeRate: script == nil, onRate: { fps in
                settings.record.fps = fps
                model.restart(lab: lab, settings: settings.record)
            }, close: closePanel)
        }
    }

    private func closePanel() { withAnimation(.easeOut(duration: 0.15)) { open = nil } }

    /// What the screen shows to judge the exposure: the waveform and its kind, zebras or false colour over the picture,
    /// the look; which picture; the recorder's details. A choice tapped is set, the panel
    /// staying open; the chosen one tapped again is turned off (the owner's, 2026-12-12).
    private var toolsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.previewMode == .developed {
                toolRow("Waveform") {
                    ForEach([LivePreview.WaveformMode.luma, .rgb, .parade], id: \.self) { m in
                        let chosen = model.waveformsOn && model.waveform == m
                        choice(m == .luma ? "Luma" : m == .rgb ? "RGB" : "Parade", chosen) {
                            if chosen {
                                model.setWaveforms(false)
                            } else {
                                model.setWaveforms(true)
                                model.setWaveform(m)
                            }
                        }
                    }
                }
            }
            if model.monitoring {
                toolRow("Over it") {
                    choice("Zebras", model.overlay == .zebras) {
                        model.setMonitor(overlay: model.overlay == .zebras ? SensorMonitor.Overlay.none : .zebras)
                    }
                    choice("False colour", model.overlay == .falseColour) {
                        model.setMonitor(overlay: model.overlay == .falseColour ? SensorMonitor.Overlay.none : .falseColour)
                    }
                }
                toolRow("Look") {
                    choice("HLG", model.look == .hlg) { model.setMonitor(look: .hlg) }
                    choice("SDR", model.look == .standard) { model.setMonitor(look: .standard) }
                    choice("Final", model.look == .rendered) { model.setMonitor(look: .rendered) }
                }
            }
            toolRow("Level") {
                choice("Virtual horizon", horizon) { horizon.toggle() }
                    .accessibilityAddTraits(horizon ? .isSelected : [])
                    .identified("camera.horizon")
            }
            if !model.levels.isEmpty {
                toolRow("Listen") {
                    choice("Headphones", model.listening) { model.toggleListening() }
                        .identified("camera.listen")
                    Text(model.headphones ?? "none connected").font(.caption).foregroundStyle(Color.muted)
                }
                toolRow("Sound") {
                    // Automatic says which it is: the one plugged in, else the phone's.
                    let automatic = model.chosenMicrophone == nil
                    choice("Automatic" + (automatic ? model.microphone.map { ": " + $0.name } ?? "" : ""), automatic) { model.chooseMicrophone(nil) }
                        .identified("camera.microphone.automatic")
                    ForEach(model.microphones) { m in
                        choice(m.name, model.chosenMicrophone == m.id) { model.chooseMicrophone(m) }
                            .identified("camera.microphone.\(m.builtIn ? "phone" : "external")")
                    }
                }
                .disabled(model.state != .standby)
            }
            if script == nil {
                toolRow("Picture") {
                    choice("Ours", model.previewMode == .developed) { usePicture(.developed) }
                    choice("The camera's", model.previewMode == .camera) { usePicture(.camera) }
                }
                .disabled(model.state != .standby)
            }
            toolRow("Details") {
                choice("The recorder's", details) { details.toggle() }
            }
        }
        .padding(12)
        .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .contentShape(Rectangle())
    }

    private func toolRow<C: View>(_ title: String, @ViewBuilder _ choices: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(Color.fg2).frame(width: 72, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { choices() } }
        }
    }

    private func choice(_ title: String, _ chosen: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(title) { pick() }.chip(pressed: chosen)
    }

    /// Our picture or the camera's: the camera opens again with it, between takes.
    private func usePicture(_ p: PreviewMode) {
        guard p != model.previewMode else { return }
        settings.record.preview = p
        model.restart(lab: lab, settings: settings.record)
    }

    /// The one strong action: a rounded square, as every control; the mark inside is round, then square while it
    /// records.
    private var recordButton: some View {
        Button { model.toggleRecording() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.raised)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.fg, lineWidth: 2))
                    .frame(width: 68, height: 68)
                if model.state == .recording {
                    RoundedRectangle(cornerRadius: 5).fill(Color.danger).frame(width: 26, height: 26)
                } else {
                    Circle().fill(Color.danger).frame(width: 44, height: 44)
                }
            }
        }
        .accessibilityLabel(model.state == .recording ? "Stop the take" : "Record")
        .disabled(model.state != .standby && model.state != .recording)
        .opacity(model.state != .standby && model.state != .recording ? 0.4 : 1)
    }

    private func openSettings() {
        settingsBefore = settings.record
        settingsOpen = true
    }

    /// The settings sheet closed: what the screen changes as it runs (the controls) follows at once; anything else
    /// opens the camera again with them, between takes.
    private func settingsClosed() {
        guard let before = settingsBefore else { return }
        settingsBefore = nil
        let after = settings.record
        var same = before
        same.controls = after.controls
        if same != after {
            model.restart(lab: lab, settings: after)
        } else if before.controls != after.controls {
            model.setControls(after.controls)
        }
    }

    /// What a camera operator needs between takes, on one line: the room left, the battery, the heat.
    private var summary: String {
        let s = model.status
        var parts: [String] = []
        if s.freeBytes >= 0 {
            let mosaic = recordSettings.capture == .mosaic
            let rate = Double(mosaic ? recordSettings.mosaicBitsPerSecond : recordSettings.movie.bitsPerSecond) / 8
            let minutes = max(0, Double(s.freeBytes - Recorder.reserveBytes)) / rate / 60
            parts.append(minutes < 120 ? String(format: "%.0f min left", minutes) : String(format: "%.1f h left", minutes / 60))
        }
        parts.append("battery \(model.battery < 0 ? "?" : "\(Int(model.battery * 100)) %")")
        parts.append("phone \(model.thermal)")
        if let why = s.stopped { parts.append(why == "storage" ? "the last take stopped: storage nearly full" : "the last take stopped: battery nearly empty") }
        return parts.joined(separator: " · ")
    }

    /// The waveform over the picture's corner: a third of its height at most.
    private var waveOverlay: some View {
        waveform.frame(width: 180, height: 84).opacity(0.9).allowsHitTesting(false).accessibilityLabel(waveformName)
    }

    private var waveformName: String { model.monitoring ? "Waveform, in stops under the sensor's clip" : "Waveform" }

    /// The waveform, as large as it is given, its scale at the left.
    private var waveform: some View {
        WaveView(model: model)
            .allowsHitTesting(false)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    let stops = CGFloat(SensorMonitor.stops)
                    if model.monitoring {
                        ForEach([0, 4, 8], id: \.self) { k in
                            Text(k == 0 ? "clip" : "−\(k)").font(.caption2.monospacedDigit()).foregroundStyle(Color.muted)
                                .position(x: 14, y: max(7, g.size.height * CGFloat(k) / stops))
                        }
                    } else {
                        // HLG signal levels: 75 % is reference white (ITU-R BT.2408).
                        ForEach([100, 75, 50, 25], id: \.self) { level in
                            Text("\(level)").font(.caption2.monospacedDigit()).foregroundStyle(Color.muted)
                                .position(x: 12, y: max(7, g.size.height * (1 - CGFloat(level) / 100)))
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.photoRadius))
    }

    private var hud: String {
        let s = model.status
        let mosaic = recordSettings.capture == .mosaic
        var lines: [String] = []
        if mosaic {
            lines.append(String(format: "the mosaic%@, %d Mbit/s · packing %.1f ms%@ · GPU busy %.0f %%",
                                recordSettings.mosaicArrangement == .picture ? " (a picture)" : recordSettings.mosaicChroma == .differences ? " (differences)" : "", recordSettings.mosaicBitsPerSecond / 1_000_000,
                                s.gpuMs, model.monitoring ? String(format: " · monitor %.1f ms", s.previewMs) : "", s.busyPercent))
            if model.monitoring, let e = s.exposure {
                lines.append(String(format: "the sensor: clipped %.3f %% · within half a stop %.2f %% · in the noise %.1f %% · grey %.1f stops under the clip",
                                    e.clipped * 100, e.near * 100, e.dark * 100, s.greyStops ?? 0))
            }
        } else {
            lines.append(String(format: "GPU %.1f ms + preview %.1f ms · busy %.0f %% · preview %@", s.gpuMs, s.previewMs, s.busyPercent,
                                model.previewMode.rawValue))
        }
        if model.state == .recording {
            lines.append("received \(s.received) · \(mosaic ? "packed" : "developed") \(s.developed) · written \(s.written) · dropped \(s.dropped)")
        }
        if s.freeBytes >= 0 {
            let rate = Double(mosaic ? recordSettings.mosaicBitsPerSecond : recordSettings.movie.bitsPerSecond) / 8
            let minutes = max(0, Double(s.freeBytes - Recorder.reserveBytes)) / rate / 60
            lines.append(String(format: "%.0f GB free · about %@ of recording left", Double(s.freeBytes) / 1e9,
                                minutes < 120 ? String(format: "%.0f min", minutes) : String(format: "%.1f h", minutes / 60)))
        }
        if let why = s.stopped { lines.append(why == "storage" ? "the last take stopped: storage nearly full" : "the last take stopped: battery nearly empty") }
        let shutter = s.exposureMs > 0 ? String(format: "1/%.0f s, %.0f°", 1000 / s.exposureMs, s.exposureMs / 1000 * Double(model.fps) * 360) : "–"
        lines.append(String(format: "ISO %.0f · %@%@ · meter %+.1f · %.0f K %@ · lens %.2f%@", s.iso, shutter, s.exposureHeld ? " held" : "",
                            s.offset, s.kelvin, s.whiteBalanceLocked ? "held" : "auto", s.lensPosition, s.held ? " held" : ""))
        lines.append("thermal \(model.thermal) · battery \(model.battery < 0 ? "?" : "\(Int(model.battery * 100)) %")")
        return lines.joined(separator: "\n")
    }
}
#endif
#endif
