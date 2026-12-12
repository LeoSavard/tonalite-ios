// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The camera screen: the recorder (Record.swift) as a camera is used. It shows what is being recorded, in HDR on a
// Metal layer that shows HLG, with its waveforms (Y′, or R′G′B′ over one another or side by side): recording the
// mosaic, the sensor's frame through the monitor (NLECapture's SensorMonitor), in a look (HLG, or a standard-range
// picture), with zebras or false colour judged by the sensels, its waveforms in stops under the sensor's clip with
// middle grey marked, and the share of the frame clipped; recording developed, the output developed small. Tap to
// focus and expose there, hold to keep both where they settle, double-tap to go back to the
// centre; exposure compensation; record and stop. It measures what all this costs on top of the recorder: the
// preview's GPU time, how busy the GPU is, the frames shown and how evenly (logged each second with the rest). The
// settings may ask for the camera's own preview instead, or none, to measure what ours costs; and the autopilot
// (Autopilot.swift) may run the screen from a script, takes and all.

import AVFoundation
import Metal
import NLECapture
import NLEVideo
import QuartzCore
import SwiftUI
import TonalityMetal
import UIKit

/// What the screen shows: a preview's pictures and waveforms, one of each per slot (NLEVideo's LivePreview, of the
/// developed output; NLECapture's SensorMonitor, of the sensor's frame while the mosaic records).
protocol ScreenImages: AnyObject {
    var kernels: Kernels { get }
    var width: Int { get }
    var height: Int { get }
    var images: [MTLTexture] { get }
    var waves: [MTLTexture] { get }
}

extension LivePreview: ScreenImages {}
extension SensorMonitor: ScreenImages {}

/// Shows the recorder's preview images and waveforms on two Metal layers, as the frames come, and measures the screen.
final class ScreenDriver: NSObject {
    let image = CAMetalLayer()
    let wave = CAMetalLayer()
    private var preview: ScreenImages?
    private var queue: MTLCommandQueue?
    private var link: CADisplayLink?
    private let lock = NSLock()
    private var ready: Int?
    // Since the last `stats()`, under `lock`.
    private var shown = 0, ticks = 0, missed = 0
    private var maxGap = 0.0, lastTimestamp = 0.0
    private var brightness = 0.0

    override init() {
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

    /// Starts showing `preview`'s images as they come; without one, only measures the display's pace.
    func attach(_ preview: ScreenImages?) {
        self.preview = preview
        if let preview {
            queue = preview.kernels.device.makeCommandQueue()
            image.device = preview.kernels.device
            wave.device = preview.kernels.device
            image.drawableSize = CGSize(width: preview.width, height: preview.height)
            wave.drawableSize = CGSize(width: LivePreview.waveColumns, height: LivePreview.waveLevels)
        }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func detach() {
        link?.invalidate()
        link = nil
        lock.withLock { ready = nil }
        preview = nil
    }

    /// A slot the recorder has finished (any thread).
    func frameReady(_ slot: Int) {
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
    func stats() -> [String: Any] {
        lock.withLock {
            defer { (shown, ticks, missed, maxGap) = (0, 0, 0, 0) }
            return ["shown": shown, "ticks": ticks, "replaced": missed, "maxGapMs": (maxGap * 1000).rounded(),
                    "brightness": (brightness * 100).rounded() / 100]
        }
    }
}

/// The camera screen's state, and the recorder behind it.
final class CameraModel: ObservableObject {
    enum State: Equatable { case starting, standby, recording, busy, failed(String) }

    @Published var state = State.starting
    @Published var status = Record.Status()
    @Published var bias: Float = 0
    @Published var biasRange: ClosedRange<Float> = -2...2
    @Published var waveform = LivePreview.WaveformMode.rgb
    /// The monitor's look and overlay, kept between sessions; whether the monitor shows (recording the mosaic).
    @Published var look = SensorMonitor.Look(rawValue: UserDefaults.standard.integer(forKey: "monitor.look")) ?? .hlg
    @Published var overlay = SensorMonitor.Overlay(rawValue: UserDefaults.standard.integer(forKey: "monitor.overlay")) ?? .none
    @Published var monitoring = false
    /// The output's width over its height, as the sensor reads it.
    @Published var aspect: CGFloat = 4216.0 / 3016.0
    /// The preview's turn on screen, in degrees, for how the interface is held.
    @Published var turn = 90
    @Published var mark: (point: CGPoint, held: Bool)?
    /// The shutter, ISO, white balance, focus, orientation and playback rate, as the screen has set them.
    @Published var controls = CameraControls()
    /// The frame rate the camera records at.
    @Published var fps = 30
    /// Told when the screen changes the controls (to keep them in the settings), unless a plan runs the screen.
    var onControls: ((CameraControls) -> Void)?
    @Published var thermal = Phone.thermal
    @Published var battery: Float = 0

    let screen = ScreenDriver()
    /// The camera's own preview, when the settings ask for it.
    @Published var cameraLayer: AVCaptureVideoPreviewLayer?
    @Published var previewMode = PreviewMode.developed
    /// What the preview's view shows.
    var shownLayer: CALayer { cameraLayer ?? screen.image }
    private var record: Record?
    private let work = DispatchQueue(label: "camera.work")
    private var lab: Lab?
    private var dir: URL?
    private var logMark = 0
    private var timer: Timer?
    private var closing = false

    func start(lab: Lab, settings: RecordSettings) {
        guard record == nil, !closing else { return }
        self.lab = lab
        previewMode = settings.shownPreview
        (controls, fps) = (settings.controls, settings.fps)
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        logMark = lab.beginSession()
        work.async { [self] in
            do {
                let d = try lab.runFolder("camera-\(settings.tag)")
                lab.say("== camera → \(d.lastPathComponent)")
                let r = Record(dir: d, settings: settings, cameraScreen: true, say: lab.say)
                r.onPreview = { [weak self] slot in self?.screen.frameReady(slot) }
                r.screenStats = { [weak self] in self?.screen.stats() ?? [:] }
                try r.open()
                let range = r.biasRange
                DispatchQueue.main.async { [self] in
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
                        screen.attach(m)
                    } else {
                        screen.attach(r.preview)
                    }
                    monitoring = r.monitor != nil
                    state = .standby
                    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
                }
            } catch {
                lab.say("camera FAILED: \(error)")
                DispatchQueue.main.async { self.state = .failed("\(error)") }
            }
        }
    }

    private func refresh() {
        guard let record else { return }
        status = record.status()
        thermal = Phone.thermal
        battery = UIDevice.current.batteryLevel
        if state == .recording, record.takeTimeIsUp { toggleRecording() }
    }

    func toggleRecording() {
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
                DispatchQueue.main.async { self.state = starting ? .recording : .standby }
            } catch {
                lab?.say("take FAILED: \(error)")
                DispatchQueue.main.async { self.state = .standby }
            }
        }
    }

    /// Ends any take, closes the recorder and writes the session's log; then `done`, on the main thread. Once only.
    func close(_ done: @escaping () -> Void) {
        guard !closing else { return done() }
        closing = true
        timer?.invalidate()
        screen.detach()
        let (record, dir, lab, mark) = (record, dir, lab, logMark)
        self.record = nil
        state = .busy
        work.async {
            if let record {
                do { try record.endTake() } catch { lab?.say("take FAILED: \(error)") }
                record.close()
            }
            lab?.endSession(log: dir, from: mark)
            DispatchQueue.main.async {
                UIApplication.shared.isIdleTimerDisabled = false
                done()
            }
        }
    }

    /// The app is going to the background: end the take, and write the logs, before the system stops the app.
    func backgrounded() {
        if state == .recording {
            let app = UIApplication.shared
            var task = UIBackgroundTaskIdentifier.invalid
            task = app.beginBackgroundTask { app.endBackgroundTask(task) }
            toggleRecording()
            work.async { DispatchQueue.main.async { app.endBackgroundTask(task) } }
        }
        record?.flushLog()
    }

    /// Runs `script` (the autopilot's): settles, records its takes, closes, then `finish`.
    func run(_ script: CameraScript, then finish: @escaping () -> Void) {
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

    func focus(at point: CGPoint, shownAt where_: CGPoint, hold: Bool) {
        record?.focus(at: point, hold: hold)
        mark = (where_, hold)
        let current = where_
        DispatchQueue.main.asyncAfter(deadline: .now() + (hold ? 3 : 1.5)) { [self] in
            if mark?.point == current { mark = nil }
        }
    }

    /// The controls changed on the screen: the camera follows at once, and the next take is turned and plays as they
    /// say.
    func setControls(_ c: CameraControls) {
        guard c != controls else { return }
        controls = c
        record?.setControls(c)
        onControls?(c)
    }

    /// The white balance held by hand where the camera's own is now.
    func holdWhiteBalance() {
        guard let now = record?.whiteBalanceNow() else { return }
        var c = controls
        (c.whiteBalance, c.kelvin, c.tint) = (.kelvin, now.kelvin, now.tint)
        setControls(c)
    }

    /// Opens the camera again with `settings` (a new frame rate, say), between takes.
    func restart(lab: Lab, settings: RecordSettings) {
        guard state == .standby else { return }
        close { [self] in
            closing = false
            cameraLayer = nil
            state = .starting
            start(lab: lab, settings: settings)
        }
    }

    func resetFocus() {
        record?.focus(at: CGPoint(x: 0.5, y: 0.5))
        mark = nil
    }

    func setBias(_ v: Float) {
        bias = v
        record?.setBias(v)
    }

    func setWaveform(_ m: LivePreview.WaveformMode) {
        waveform = m
        record?.setWaveform(m)
    }

    /// The monitor's look and overlay, now and for the next session.
    func setMonitor(look l: SensorMonitor.Look? = nil, overlay o: SensorMonitor.Overlay? = nil) {
        if let l { look = l }
        if let o { overlay = o }
        UserDefaults.standard.set(look.rawValue, forKey: "monitor.look")
        UserDefaults.standard.set(overlay.rawValue, forKey: "monitor.overlay")
        record?.setMonitor(look: look, overlay: overlay)
    }
}

/// The preview's layer, turned for how the interface is held, with the taps that focus and expose.
final class PreviewSurface: UIView {
    var layerToShow: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let l = layerToShow { layer.addSublayer(l) }
            setNeedsLayout()
        }
    }
    var onTurn: ((Int) -> Void)?
    /// A point of the frame (0 to 1, as the sensor reads it), where it was tapped in this view, and whether to hold.
    var onFocus: ((CGPoint, CGPoint, Bool) -> Void)?
    var onReset: (() -> Void)?
    private var turn = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        single.require(toFail: double)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        [double, single, hold].forEach(addGestureRecognizer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The sensor's frames are landscape, top of the phone to the left; the interface may be held any way.
        let t: Int
        switch window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait {
        case .landscapeRight: t = 0
        case .landscapeLeft: t = 180
        case .portraitUpsideDown: t = 270
        default: t = 90
        }
        if t != turn {
            turn = t
            let report = onTurn
            DispatchQueue.main.async { report?(t) }
        }
        guard let l = layerToShow else { return }
        let b = bounds, side = t % 180 != 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.bounds = CGRect(x: 0, y: 0, width: side ? b.height : b.width, height: side ? b.width : b.height)
        l.position = CGPoint(x: b.midX, y: b.midY)
        l.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(t) * .pi / 180))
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

struct PreviewView: UIViewRepresentable {
    let model: CameraModel
    /// The layer to show, passed in rather than read from the model: SwiftUI updates a view whose inputs change, and
    /// the camera's own preview layer arrives after the view is made (with only the model, it stayed black).
    let shown: CALayer

    func makeUIView(context: Context) -> PreviewSurface {
        let v = PreviewSurface()
        v.layerToShow = shown
        v.onTurn = { [weak model] t in model?.turn = t }
        v.onFocus = { [weak model] f, p, hold in model?.focus(at: f, shownAt: p, hold: hold) }
        v.onReset = { [weak model] in model?.resetFocus() }
        return v
    }

    func updateUIView(_ v: PreviewSurface, context: Context) {
        if v.layerToShow !== shown { v.layerToShow = shown }
        v.setNeedsLayout()
    }
}

/// The waveforms' layer, filling its view.
final class WaveSurface: UIView {
    var layerToShow: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let l = layerToShow { layer.addSublayer(l) }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layerToShow?.frame = bounds
        CATransaction.commit()
    }
}

struct WaveView: UIViewRepresentable {
    let model: CameraModel

    func makeUIView(context: Context) -> WaveSurface {
        let v = WaveSurface()
        v.backgroundColor = .black
        v.layerToShow = model.screen.wave
        return v
    }

    func updateUIView(_ v: WaveSurface, context: Context) {}
}

/// A camera session the autopilot runs (Autopilot.swift): standby, its takes, standby again, then the screen closes.
struct CameraScript: Identifiable {
    let id = UUID()
    var settings: RecordSettings
    var standbySeconds = 10.0
    var takes = 1
    var takeSeconds = 60.0
    var gapSeconds = 10.0
    var afterSeconds = 2.0
    var waveform: LivePreview.WaveformMode?
    var bias: Float?
    /// Told the session's folder once the screen has closed.
    var done: (URL?) -> Void = { _ in }
    /// Stops the whole plan (the screen's Stop button).
    var stop: () -> Void = {}
}

struct CameraView: View {
    @EnvironmentObject var lab: Lab
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = CameraModel()
    /// Set by the autopilot: the screen runs itself.
    var script: CameraScript?
    /// The script already started here: SwiftUI may keep a screen's state for the next one it shows.
    @State private var scripted: UUID?
    /// The picture alone: everything but the picture and the record button put away, in one tap (the style guide's
    /// "hide everything").
    @State private var bare = false
    /// The recorder's own figures (the GPU, frames, the meter) under the controls, for tests; off for shooting.
    @AppStorage("camera.details") private var details = false

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            ZStack {
                // A mid-grey around the picture, as around the photo in the editors: black makes it look brighter
                // and more contrasty than it is.
                Color.ground.ignoresSafeArea()
                if wide {
                    HStack(spacing: 12) {
                        preview
                        VStack(spacing: 8) { controls }.frame(width: min(360, g.size.width * 0.38))
                    }
                } else {
                    VStack(spacing: 8) {
                        preview
                        Spacer(minLength: 0)
                        controls
                    }
                }
            }
            .padding(8)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            // What is changed on the screen is kept in the settings, unless a plan runs it.
            if script == nil { model.onControls = { [weak settings] c in settings?.record.controls = c } }
            model.start(lab: lab, settings: script?.settings ?? settings.record)
        }
        .onChange(of: model.state) {
            if let script, scripted != script.id, model.state == .standby {
                scripted = script.id
                model.run(script) { dismiss() }
            }
        }
        // However the screen goes (a timed-out script, the system), the camera and the session's log are closed.
        .onDisappear { model.close {} }
        .onChange(of: scenePhase) {
            if scenePhase == .background { model.backgrounded() }
        }
    }

    private var preview: some View {
        let side = model.turn % 180 != 0
        return PreviewView(model: model, shown: model.shownLayer)
            .aspectRatio(side ? 1 / model.aspect : model.aspect, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                if let m = model.mark, !bare {
                    RoundedRectangle(cornerRadius: 4).stroke(Color.pick, lineWidth: m.held ? 3 : 1.5)
                        .frame(width: 72, height: 72)
                        .position(m.point)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                // One chip on the picture: whether it records, and for how long; what is held.
                if !bare || model.state == .recording {
                    HStack(spacing: 6) {
                        if model.state == .recording { Circle().fill(Color.danger).frame(width: 10, height: 10) }
                        Text(recordLabel).font(.footnote.monospacedDigit().weight(.medium)).foregroundStyle(Color.fg)
                        if model.status.held && !bare { Text("AE/AF held").font(.footnote).foregroundStyle(Color.pick) }
                        if model.monitoring, let e = model.status.exposure {
                            // The sensor's own: the share of the frame clipped, in amber once it is more than a trace.
                            Text(clipText(e.clipped)).font(.footnote.monospacedDigit())
                                .foregroundStyle(e.clipped >= 0.0001 ? Color.warning : Color.fg2)
                        }
                    }
                    .overPicture()
                    .padding(8)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if model.monitoring && model.overlay == .falseColour && !bare { falseColourKey.padding(8).allowsHitTesting(false) }
            }
            .overlay(alignment: .topTrailing) {
                // The picture alone, and back: one button, faint while everything is away.
                Button { withAnimation(.easeOut(duration: 0.15)) { bare.toggle() } } label: {
                    Label(bare ? "Show the controls" : "The picture alone", systemImage: bare ? "eye" : "eye.slash")
                        .labelStyle(.iconOnly).font(.system(size: Metrics.icon))
                }
                .controlButton(.overPicture)
                .opacity(bare ? 0.5 : 1)
                .padding(8)
            }
            .overlay {
                switch model.state {
                case .starting: ProgressView("Starting the camera…").tint(Color.fg).foregroundStyle(Color.fg)
                case .failed(let why): Text(why).font(.subheadline).foregroundStyle(Color.danger).padding().overPicture()
                default: EmptyView()
                }
            }
    }

    private func clipText(_ share: Double) -> String {
        let p = share * 100
        return p < 0.005 ? "clip 0 %" : p < 10 ? String(format: "clip %.2f %%", p) : String(format: "clip %.0f %%", p)
    }

    /// False colour's key, as monitor.wgsl colours (in HLG there, near enough here): from the clip down to the noise.
    private var falseColourKey: some View {
        let keys: [(String, Color)] = [("clip", Color(red: 0.95, green: 0.2, blue: 0.2)), ("½ stop", Color(red: 0.95, green: 0.85, blue: 0.2)),
                                       ("+1", Color(red: 0.95, green: 0.55, blue: 0.75)), ("grey", Color(red: 0.3, green: 0.85, blue: 0.35)),
                                       ("−3 to −5", Color(red: 0.25, green: 0.45, blue: 0.95)), ("noise", Color(red: 0.55, green: 0.25, blue: 0.75))]
        return HStack(spacing: 8) {
            ForEach(keys, id: \.0) { k in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2).fill(k.1).frame(width: 10, height: 10)
                    Text(k.0).font(.caption2.monospacedDigit()).foregroundStyle(Color.fg)
                }
            }
        }
        .overPicture()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("False colour: red clipped, yellow within half a stop of the clip, pink a stop over middle grey, green middle grey, blue three to five stops under it, purple in the noise")
    }

    private var recordLabel: String {
        let s = model.status
        switch model.state {
        case .recording: return String(format: "%02d:%02d", Int(s.elapsed) / 60, Int(s.elapsed) % 60)
        case .busy: return "…"
        default: return "Standby"
        }
    }

    /// The settings this screen records with.
    private var recordSettings: RecordSettings { script?.settings ?? settings.record }

    @ViewBuilder private var controls: some View {
        if !bare {
            if model.previewMode == .developed && recordSettings.waveforms { waveforms }
            if model.monitoring { monitorTools }
            // The exposure compensation, as a slider row of the guide: its name and value on one line, the track under.
            VStack(spacing: 2) {
                HStack {
                    Text("Exposure").font(.subheadline).foregroundStyle(Color.fg)
                    Spacer()
                    Text(String(format: "%+.1f EV", model.bias)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.fg2)
                }
                Slider(value: Binding(get: { model.bias }, set: { model.setBias(($0 * 3).rounded() / 3) }), in: model.biasRange)
                    .tint(Color.pick)
            }
            .frame(minHeight: Metrics.slider)
            CameraControlsBar(model: model, canChangeRate: script == nil) { fps in
                settings.record.fps = fps
                model.restart(lab: lab, settings: settings.record)
            }
            HStack(alignment: .top) {
                Text(details ? hud : summary).font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { details.toggle() } label: {
                    Label(details ? "Fewer details" : "The recorder's details", systemImage: "info.circle")
                        .labelStyle(.iconOnly).font(.system(size: Metrics.icon))
                }
                .controlButton(.quiet, pressed: details)
            }
        }
        HStack {
            if let script {
                Button("Stop plan") { script.stop() }.chip()
            } else {
                Button("Close") { model.close { dismiss() } }.chip()
                    .disabled(model.state == .busy)
            }
            Spacer()
            // The one strong action: a rounded square, as every control; the mark inside is round, then square while
            // it records.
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
            Spacer()
            Text(model.state == .recording ? "take \(model.status.take)" : " ").font(.footnote.monospacedDigit())
                .foregroundStyle(Color.fg2).frame(width: 72)
        }
    }

    /// What a camera operator needs between takes, on one line: the room left, the battery, the heat.
    private var summary: String {
        let s = model.status
        var parts: [String] = []
        if s.freeBytes >= 0 {
            let mosaic = recordSettings.capture == .mosaic
            let rate = Double(mosaic ? recordSettings.mosaicBitsPerSecond : recordSettings.movie.bitsPerSecond) / 8
            let minutes = max(0, Double(s.freeBytes - Record.reserveBytes)) / rate / 60
            parts.append(minutes < 120 ? String(format: "%.0f min left", minutes) : String(format: "%.1f h left", minutes / 60))
        }
        parts.append("battery \(model.battery < 0 ? "?" : "\(Int(model.battery * 100)) %")")
        parts.append("phone \(model.thermal)")
        if let why = s.stopped { parts.append(why == "storage" ? "the last take stopped: storage nearly full" : "the last take stopped: battery nearly empty") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var waveforms: some View {
        WaveView(model: model)
            .frame(minHeight: 90, maxHeight: 150)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    if model.monitoring {
                        // Stops under the sensor's clip, and middle grey as the develop will show it.
                        let stops = CGFloat(SensorMonitor.stops)
                        ForEach([0, 2, 4, 6, 8, 10], id: \.self) { k in
                            Text(k == 0 ? "clip" : "−\(k)").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                                .position(x: 16, y: max(8, g.size.height * CGFloat(k) / stops))
                        }
                        if let grey = model.status.greyStops, grey > 0, grey < Float(SensorMonitor.stops) {
                            Text("grey").font(.caption).foregroundStyle(Color(red: 0.3, green: 0.85, blue: 0.35))
                                .position(x: g.size.width - 18, y: g.size.height * CGFloat(grey) / stops)
                        }
                    } else {
                        // HLG signal levels: 75 % is reference white (ITU-R BT.2408).
                        ForEach([100, 75, 50, 25, 0], id: \.self) { level in
                            Text("\(level)").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                                .position(x: 12, y: g.size.height * (1 - CGFloat(level) / 100))
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        Picker("Waveform", selection: Binding(get: { model.waveform }, set: { model.setWaveform($0) })) {
            Text("Luma").tag(LivePreview.WaveformMode.luma)
            Text("RGB").tag(LivePreview.WaveformMode.rgb)
            Text("Parade").tag(LivePreview.WaveformMode.parade)
        }
        .pickerStyle(.segmented)
    }

    /// The monitor's tools: zebras or false colour over the picture, and its look.
    private var monitorTools: some View {
        HStack(spacing: 8) {
            Button("Zebras") { model.setMonitor(overlay: model.overlay == .zebras ? .none : .zebras) }
                .chip(pressed: model.overlay == .zebras)
                .accessibilityHint("Stripes where the sensor clips, thin ones within half a stop of it")
            Button("False colour") { model.setMonitor(overlay: model.overlay == .falseColour ? .none : .falseColour) }
                .chip(pressed: model.overlay == .falseColour)
                .accessibilityHint("Colours for the clip, middle grey and the noise; the key is on the picture")
            Spacer(minLength: 0)
            Button { model.setMonitor(look: model.look == .hlg ? .standard : .hlg) } label: {
                HStack(spacing: 6) {
                    Text("Look").foregroundStyle(Color.muted)
                    Text(model.look == .hlg ? "HLG" : "SDR").foregroundStyle(Color.fg)
                }
                .font(.subheadline)
            }
            .chip()
            .accessibilityLabel("Look, \(model.look == .hlg ? "HLG, as the develop records it" : "SDR, a standard-range picture")")
        }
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
            let minutes = max(0, Double(s.freeBytes - Record.reserveBytes)) / rate / 60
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
