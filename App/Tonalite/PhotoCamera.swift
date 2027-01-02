// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode (docs/PHOTO-MODE.md). It has no web counterpart. The shutter keeps the sensor's whole mosaic as a DNG
// (Capture's StillCamera, Still's ShotWriter): with Depth, the LiDAR's map inside it; with Three cameras, the ultra
// wide's and telephoto's frames of the same moment beside it. A shot is a folder under Documents/Shots, which the
// Files app shows; the thumbnail opens the main camera's DNG in the editor. With HDR or Burst lit, the shutter takes
// a bracket or a burst of the main camera's frames, merged at once into one DNG beside them, which the thumbnail then
// opens ("Brackets and bursts"); with Low light, a few seconds of frames as long as the hand allows, merged the same
// way by the merge for little light ("Low light"). The simulator, which has no camera, takes a made-up chart instead (Still's
// TestChart), so that dev/crawl walks photo mode to the editor.

import AVFoundation
import Capture
import ImageIO
import Metal
import MetalKernels
import PhotoMerge
import RawDecode
import RawIngest
import Server
import Stitch
import Still
import SwiftUI

/// Photo mode's choices, kept in the app's defaults.
enum PhotoOptions {
    static let threeCamerasKey = "photo.threeCameras"
    /// The one lens a photo is taken with (`CaptureCamera`'s name).
    static let lensKey = "photo.lens"
    static let depthKey = "photo.depth"
    /// The series the shutter takes: `bracket` (HDR), `burst`, or none.
    static let seriesKey = "photo.series"
    /// The flash (`FlashChoice`).
    static let flashKey = "photo.flash"
    /// Fast flash (Settings, Camera): the camera kept in iOS's photo format while the flash is On. Off unless set.
    static let fastFlashKey = "photo.fastFlash"
}

/// What was set on photo mode's screen, and its last shot, while the app runs: the camera left (for the editor, for video,
/// for Home) and opened again is as it was (the owner, 2026-12-25: "they should be remembered at least for that capture
/// session"). The rest of the choices are kept in the app's defaults (`PhotoOptions`).
@MainActor
@Observable
final class PhotoSession {
    static let shared = PhotoSession()
    var seconds: Double?
    var iso: Float?
    var scope: ScopeTool?
    /// A slow shutter's picture as the shutter takes it, a frame at a time; else its frames are quick, and as bright (Still's
    /// ExposureByHand; the owner, 2027-01-02).
    var slowPreview = false
    /// The exposure's compensation, in stops, which Camera Control sets.
    var bias: Float = 0
    @ObservationIgnored fileprivate var last: PhotoModel.LastShot?
    @ObservationIgnored fileprivate var thumbnail: UIImage?
    /// The camera on the screen.
    @ObservationIgnored fileprivate weak var model: PhotoModel?
    /// The camera last on the screen, for the app's own test of it (PhoneTestRun.swift).
    var onScreen: PhotoModel? { model }

    /// All of it as it is now, put back by what is returned: the app's own test sets the camera as it needs it, and takes shots
    /// that are deleted.
    func setAside() -> @MainActor () -> Void {
        let (seconds, iso, scope, bias, last, thumbnail) = (seconds, iso, scope, bias, last, thumbnail)
        return { [self] in
            (self.seconds, self.iso, self.scope, self.bias) = (seconds, iso, scope, bias)
            (self.last, self.thumbnail) = (last, thumbnail)
        }
    }

    /// A shot's merge is written: the last shot opens it, in the camera on the screen now, which may not be the one that took
    /// it. One camera's shot was offered to the next as not merged, and merged twice (2026-12-30).
    fileprivate func merged(_ folder: URL, _ made: URL) async {
        let picture = await Task.detached(priority: .utility) { PhotoModel.thumbnail(made) }.value
        if var kept = last, kept.folder == folder {
            (kept.edit, kept.merged) = (made, true)
            last = kept
            thumbnail = picture
        }
        guard let model, model.last?.folder == folder else { return }
        model.last?.edit = made
        model.last?.merged = true
        model.thumbnail = picture
    }
}

@MainActor
@Observable
final class PhotoModel {
    enum State: Equatable { case starting, ready, taking, exposing, failed(String) }

    struct LastShot {
        /// `print`: close-ups of a paper print, whose camera is another screen's (PrintCamera.swift); here for its merge.
        enum Kind { case single, cameras, panorama, bracket, burst, lowLight, print }
        let folder: URL
        /// What the thumbnail opens in the editor: the main camera's DNG, a panorama's first frame, a bracket's
        /// frame at the shot's own exposure, a burst's first, or the merge.
        var edit: URL
        let kind: Kind
        var merged = false
        /// What each projection would make of a panorama.
        var choices: [Merge.Choice] = []
        /// Frames of several cameras, a panorama's, a bracket's or a burst's, not merged yet.
        var mergeable: Bool { kind != .single && !merged }

        init(folder: URL, shot: Shot) {
            self.folder = folder
            edit = folder.appendingPathComponent(shot.cameras.first { $0.name == "main" }?.file ?? shot.cameras[0].file)
            switch shot.series {
            case .bracket: kind = .bracket
            case .burst: kind = .burst
            case .lowLight: kind = .lowLight
            case nil: kind = shot.cameras.count > 1 ? .cameras : .single
            }
        }

        init(panorama folder: URL, first: URL, _ pano: Panorama) {
            (self.folder, edit, kind) = (folder, first, pano.frames.count > 1 ? .panorama : .single)
            choices = Merge.choices(pano)
        }
    }

    var state = State.starting
    var layer: AVCaptureVideoPreviewLayer?
    /// What runs: the cameras and how the depth is taken.
    var summary = ""
    /// What the camera could not do, and why.
    var notes: [String] = []
    var last: LastShot? { didSet { PhotoSession.shared.last = last } }
    var thumbnail: UIImage? { didSet { PhotoSession.shared.thumbnail = thumbnail } }
    /// How the three cameras are taken, and whether the photo has a depth map: what the screen says of them.
    private(set) var lenses = StillCamera.Lenses.inTurn
    private(set) var measuresDepth = true

    /// The last shot of the time before, if it is still there.
    func remember() {
        PhotoSession.shared.model = self
        guard last == nil, let kept = PhotoSession.shared.last, FileManager.default.fileExists(atPath: kept.edit.path) else { return }
        let picture = PhotoSession.shared.thumbnail
        last = kept
        thumbnail = picture
    }
    var problem: String?
    /// The camera stopped and could not be brought back (after the depth, an error): why, in plain words, with a
    /// way back beside it (Start the camera again).
    var lost: String?
    /// The longest one frame may be, and the ISOs: what the exposure controls offer.
    var longestFrame = 1.0 / 15
    var isoRange: ClosedRange<Float> = 25...12800
    /// A long exposure under way: the share done, the frames added, the sum as it grows.
    var exposingShare = 0.0
    var exposingFrames = 0
    var exposingSeconds = 0.0
    var stackPicture: CGImage?
    /// A bracket or a burst under way: its frames taken and written so far, of how many (0: none under way).
    var seriesTaken = 0
    var seriesWritten = 0
    var seriesOf = 0
    /// Low light under way: the screen says to hold still, and the shutter button ends it with what there is.
    var holdingStill = false
    /// The guided panorama, when a lens is open for one.
    let panorama = PanoramaModel()
    /// The last shot's frames merged (ShotMerge.swift); what it does now, and its share done.
    private let shotMerge = ShotMerge()
    var merging: String? { shotMerge.step }
    var mergeShare: Double { shotMerge.share }
    private let stopFlag = StopFlag()
    /// A single photo's shutter is set up on quick frames (`PhotoSession.slowPreview`): not a series', whose first frames are the
    /// picture's own, nor a panorama's.
    @ObservationIgnored private var setsUpSmoothly = false
    /// The new camera's picture was on the screen before it had said it was open.
    @ObservationIgnored private var seenEarly = false
    /// The shutter takes low light: the picture is shown as bright as its photo will be.
    var lowLight = false {
        didSet {
            #if !targetEnvironment(simulator)
            camera?.showsLowLight(lowLight)
            #endif
        }
    }
    /// The exposure by hand, applied again when the camera opens.
    private var hand: (seconds: Double?, iso: Float?) = (nil, nil)
    private var camera: StillCamera?
    /// The one being opened, until it is `camera`: given up when the screen goes meanwhile.
    @ObservationIgnored private var opening: StillCamera?
    #if !targetEnvironment(simulator)
    /// The picture in colour, over the camera's own preview (Capture's StillMonitor).
    private var monitor: StillMonitor?
    #endif
    /// What the histogram and the waveform show, while one does.
    private(set) var scope: SensorScope?
    #if !targetEnvironment(simulator)
    private let stillScope = StillScope()
    #endif

    /// Reads the frames for the histogram and the waveform, or stops.
    func watch(_ on: Bool) {
        scope = nil
        #if !targetEnvironment(simulator)
        stillScope.watch(on ? Self.scoped(self) : nil)
        #endif
    }

    /// A reading into the model, from the frames' queue (made here for the reason `say` is).
    nonisolated private static func scoped(_ model: PhotoModel) -> @Sendable (SensorScope) -> Void {
        { [weak model] s in Task { @MainActor in model?.scope = s } }
    }

    /// The picture as the look chosen develops it (PhotoLook.swift), from now on.
    func showLook() {
        #if !targetEnvironment(simulator)
        lookTask?.cancel()
        guard let monitor else { return }
        let preset = PhotoLook.chosen
        lookTask = Task {
            let look = await PhotoLook.drawn(preset, on: monitor.gpu)
            guard !Task.isCancelled else { return }
            Takes.shared.say("photo: the look: " + PhotoLook.words(preset, look) + (monitor.cost.map { "; before it, \($0)" } ?? ""))
            monitor.show(look: look)
        }
        #endif
    }

    /// What drawing it has taken so far, for the shot's notes.
    private var lookCost: String? {
        #if targetEnvironment(simulator)
        nil
        #else
        monitor?.cost
        #endif
    }

    #if !targetEnvironment(simulator)
    @ObservationIgnored private var lookTask: Task<Void, Never>?
    @ObservationIgnored private var screenTask: Task<Void, Never>?

    /// How bright the screen can go now, twice a second: the editor asks it at each picture it draws.
    private func followScreen(_ m: StillMonitor) {
        screenTask?.cancel()
        screenTask = Task {
            while !Task.isCancelled {
                let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
                m.screen(headroom: Double(screen?.currentEDRHeadroom ?? 1))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    #endif

    /// Its layer, once it is there, and how the preview turns the sensor's frames, in degrees.
    private(set) var colour: CALayer?
    /// The last camera's picture as it stood, softened, until the next one's is there: a change of lens went through half a second
    /// of black (the owner, 2026-12-31: "Can the transition between camera lenses be even faster"), most of it iOS's.
    private(set) var before: PictureBefore?
    /// The picture is as a mirror shows it: the front camera's.
    private(set) var mirrored = false
    private(set) var turned: CGFloat = 90 {
        didSet {
            #if !targetEnvironment(simulator)
            stillScope.turned(Int(turned.rounded()))
            #endif
        }
    }
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?
    /// For the app's own test (PhoneTestRun.swift): how many times a camera was opened, how many times a new one's picture was seen
    /// and when that was last (`CACurrentMediaTime`), and the lens that is open.
    @ObservationIgnored private(set) var openings = 0
    @ObservationIgnored private(set) var pictures = 0
    @ObservationIgnored private(set) var pictureAt = 0.0
    @ObservationIgnored private(set) var openLens = CaptureCamera.main
    /// The frames drawn so far, going up while the picture moves; nil where none are drawn in colour (the simulator).
    var framesDrawn: Int? {
        #if targetEnvironment(simulator)
        nil
        #else
        monitor?.drawn
        #endif
    }

    private func seen() {
        pictures += 1
        pictureAt = CACurrentMediaTime()
    }

    /// Opened for a panorama, whose camera is no other mode's.
    @ObservationIgnored private var forPanorama = false

    /// Another mode with the lens that is open (a single photo, HDR, a burst, low light): the camera goes on as it is, if it can
    /// (StillCamera's `adopt`). It was closed and opened again for each, half a second of nothing (the owner's report, 2026-12-31).
    func goesOn(threeCameras: Bool, depth: Bool, lens: CaptureCamera, series: Bool) -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard state == .ready, !forPanorama, opening == nil, lost == nil, let camera,
              camera.adopt(.init(threeCameras: threeCameras, depth: depth, lens: lens, series: series)) else { return false }
        setsUpSmoothly = !series && !threeCameras
        // A series begins with the hand's own exposure: the picture has it again, or a single photo's its quicker frames.
        if hand.seconds != nil || hand.iso != nil { expose(seconds: hand.seconds, iso: hand.iso) }
        return true
        #endif
    }

    /// Shots, a folder a shot: on the drive while it is there, else on the phone (Storage.swift).
    static var root: URL { Storage.shared.folder("Shots") }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// A new shot's folder (a panorama's: `pano-…`), named by when it is taken.
    static func newFolder(_ date: Date, kind: String = "shot") -> URL {
        let base = kind + "-" + stamp.string(from: date)
        var url = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        return url
    }

    /// Opens the camera: with `panoramaLens`, that lens alone for a panorama; with `series`, for brackets and bursts; else a
    /// photo's, with `lens`.
    func start(threeCameras: Bool, depth: Bool, lens: CaptureCamera = .main, series: Bool = false, panoramaLens: CaptureCamera? = nil) {
        state = .starting
        forPanorama = panoramaLens != nil
        // What merges behind it leaves it two cores.
        Parallel.limit = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        setsUpSmoothly = !series && !threeCameras && panoramaLens == nil
        openings += 1
        openLens = panoramaLens ?? lens
        notes = []
        lost = nil
        lockTask?.cancel()
        (handLens, lockingFocus) = (nil, false)
        #if targetEnvironment(simulator)
        if let lens = panoramaLens {
            summary = "Stand-in camera: a made-up world all around, the \(lens.label) lens"
            panorama.open(lens: lens, fieldOfView: 65, size: (640, 480))
        } else {
            summary = "Stand-in camera: a made-up chart" + (threeCameras ? ", three cameras" : "") + (depth ? ", with depth" : "")
                + (lens == .main ? "" : ", the \(lens.label) lens")
        }
        state = .ready
        seen()
        #else
        // Not a closure made here: it would be the main actor's, and the camera calls it from its own queue.
        let options = panoramaLens.map { StillCamera.Options(threeCameras: false, depth: false, lens: $0) }
            ?? .init(threeCameras: threeCameras, depth: depth, lens: lens, series: series)
        let cam = StillCamera(options: options, refineDepth: PhotoMerge.refinedDepth, say: PhotoModel.log)
        cam.onLost = Self.lostHandler(self, cam)
        cam.onBias = Self.biasHandler(self, cam)
        cam.onLens = Self.lensHandler(self, cam)
        cam.onFastFlash = Self.fastFlashHandler(self, cam)
        (inPhotoFormat, lightDeclined, lightByItself) = (false, false, false)
        opening?.giveUp()
        opening = cam
        seenEarly = false
        // The picture in colour, once its kernels are ready; until then the camera's own shows (`-photo.colour NO`:
        // it alone). Seen on the owner's phone, 2026-12-24: through every change of mode and two depth photos,
        // 44 to 49 of the frames drawn in two seconds shown.
        let inColour = UserDefaults.standard.object(forKey: "photo.colour") == nil || UserDefaults.standard.bool(forKey: "photo.colour")
        Task {
            do {
                // Opened while the picture in colour is made, which then has the camera's first frame: made after it, it was a tenth of a
                // second of each change of lens (the phone's own test, 2027-01-01).
                async let opened: Void = CameraCalls.run { try cam.open() }
                let m = inColour ? await Self.monitor(on: StillMonitor.makeLayer(), shown: Self.shownHandler(self, cam)) : nil
                if let m {
                    if opening === cam {
                        monitor = m
                        showLook()
                        followScreen(m)
                        // Under the last camera's picture at once; with none, once the camera says how its picture lies.
                        if before != nil { colour = m.layer }
                        Self.draw(cam, on: m, stillScope)
                    } else { m.end() }
                }
                try await opened
                // Its screen went, or asked for another, while it opened: nobody else would close it, and it ran on with the
                // phone's green light lit (the owner, 2026-12-30: "it stays on anytime I've used the camera").
                guard opening === cam else {
                    PhotoModel.log("photo: its screen had gone: closed")
                    CameraCalls.start { cam.close() }
                    return
                }
                opening = nil
                camera = cam
                cam.setFastFlash(UserDefaults.standard.bool(forKey: PhotoOptions.fastFlashKey))
                cam.setFlash(flash)
                cam.showsLowLight(lowLight)
                previewLight = false
                if PhotoSession.shared.bias != 0 { cam.setBias(PhotoSession.shared.bias) }
                let layer = cam.previewLayer()
                // The whole frame, a panorama's too: as wide as the screen, nothing of it cut off.
                layer.videoGravity = .resizeAspect
                if let device = cam.shownDevice {
                    let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
                    rotation = r
                    turned = r.videoRotationAngleForHorizonLevelPreview
                    // Asked first: the camera's framework stops the app on an angle a connection does not take.
                    let takes = layer.connection?.isVideoRotationAngleSupported(turned)
                    PhotoModel.log("photo: the picture's layer, turned \(turned)°: " + (takes == true ? "taken" : takes == false ? "REFUSED by the connection" : "no connection"))
                    if takes == true { layer.connection?.videoRotationAngle = turned }
                    rotationWatch = r.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] r, _ in
                        let angle = r.videoRotationAngleForHorizonLevelPreview
                        Task { @MainActor in
                            if let c = self?.layer?.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
                            self?.turned = angle
                        }
                    }
                }
                self.layer = layer
                mirrored = lens == .front && panoramaLens == nil
                let names = cam.cameras.map(\.label).joined(separator: ", ")
                summary = names + (cam.depthWay == .none ? "" : ", depth " + Self.depthLabel(cam.depthWay))
                notes = cam.notes
                cam.notes.forEach { PhotoModel.log("photo: " + $0) }
                (lenses, measuresDepth) = (cam.lenses, cam.depthWay != .none)
                longestFrame = cam.longestFrame
                isoRange = cam.isoRange
                if let lens = panoramaLens {
                    summary = "Panorama, the \(lens.label) lens"
                    panorama.open(lens: lens, fieldOfView: cam.fieldOfView, size: cam.frameSize, camera: cam)
                }
                state = .ready
                PhotoModel.log("photo: ready; the colour picture: " + (m == nil ? "none" : seenEarly ? "on the screen" : "on its way"))
                if let m { colour = m.layer }
                if m == nil || seenEarly {
                    before = nil
                    seen()
                }
                // The last picture goes when this one's is seen; at the latest in a second, whatever keeps it.
                if before != nil {
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        if camera === cam { before = nil }
                    }
                }
                if hand.seconds != nil || hand.iso != nil { expose(seconds: hand.seconds, iso: hand.iso) }
                if m == nil { Self.draw(cam, on: nil, stillScope) }
            } catch {
                // Why, in the log: what iOS refuses means nothing to a person holding a camera.
                let why = (error as NSError).localizedDescription
                PhotoModel.log("photo: the camera did not start: " + why)
                guard opening === cam else { return }
                opening = nil
                before = nil
                monitor?.end()
                (monitor, colour) = (nil, nil)
                state = .failed(why.contains("access") ? "Tonalité isn't allowed to use the camera. Allow it in Settings, under Privacy."
                                : "The camera didn't start. Leave it and open it again.")
            }
        }
        #endif
    }

    /// The camera lost or back, from its queue, into the model (made here for the reason `say` is).
    nonisolated private static func lostHandler(_ model: PhotoModel, _ cam: StillCamera) -> @Sendable (String?) -> Void {
        { [weak model, weak cam] why in
            Task { @MainActor in
                guard let model, let cam, model.camera === cam else { return }
                model.lost = why
            }
        }
    }

    /// What Camera Control moved, from its queue, into the model (made here for the reason `say` is).
    /// Fast flash has the camera in iOS's photo format: no frame of ours comes, and the picture is iOS's own preview.
    private(set) var inPhotoFormat = false

    func setFastFlash(_ on: Bool) { camera?.setFastFlash(on) }

    nonisolated private static func fastFlashHandler(_ model: PhotoModel, _ cam: StillCamera) -> @Sendable (Bool) -> Void {
        // Holding neither (Capture's Handler.swift): made of `cam` and kept by it, it kept every camera from being freed.
        Handler.weakly(model, cam) { model, cam, on in if model.camera === cam { model.readied(on) } }
    }

    nonisolated private static func biasHandler(_ model: PhotoModel, _ cam: StillCamera) -> @Sendable (Float) -> Void {
        { [weak model, weak cam] v in Task { @MainActor in if let model, let cam, model.camera === cam { PhotoSession.shared.bias = v } } }
    }

    nonisolated private static func lensHandler(_ model: PhotoModel, _ cam: StillCamera) -> @Sendable (Float) -> Void {
        { [weak model, weak cam] v in
            Task { @MainActor in
                guard let model, let cam, model.camera === cam else { return }
                model.lockTask?.cancel()
                (model.handLens, model.lockingFocus) = (v, false)
                model.lensMoves += 1
            }
        }
    }

    /// How many times Camera Control has moved the lens: the slider beside the picture shows itself.
    private(set) var lensMoves = 0

    func setBias(_ stops: Float) {
        PhotoSession.shared.bias = stops
        guard let cam = camera else { return }
        CameraCalls.set { cam.setBias(stops) }
    }

    #if !targetEnvironment(simulator)
    /// The monitor for a layer made on the main thread, its kernels compiled off it.
    nonisolated private static func monitor(on layer: StillMonitor.Layer, shown: @escaping @Sendable () -> Void) async -> StillMonitor? {
        await Task.detached(priority: .userInitiated) { StillMonitor(on: layer, say: PhotoModel.log, shown: shown) }.value
    }

    /// The colour picture is on the screen: the last camera's is done with (made here for the reason `say` is).
    nonisolated private static func shownHandler(_ model: PhotoModel, _ cam: StillCamera) -> @Sendable () -> Void {
        { [weak model, weak cam] in
            Task { @MainActor in
                guard let model, let cam else { return }
                // Before the camera has said it is open: taken note of, and done as it does.
                if model.opening === cam { model.seenEarly = true }
                guard model.camera === cam else { return }
                model.before = nil
                model.seen()
            }
        }
    }

    /// The camera's frames to the monitor, on the frames' queue (made here for the reason `say` is).
    nonisolated private static func draw(_ cam: StillCamera, on m: StillMonitor?, _ scope: StillScope) {
        // Holding no camera (Handler.swift): it keeps this.
        cam.show { [weak cam] in
            m?.draw($0, lift: cam?.lift() ?? 0)
            scope.read($0)
        }
    }
    #endif

    /// What the camera says, into the app's log; from any queue.
    nonisolated static func log(_ line: String) { Takes.shared.say(line) }

    private static func depthLabel(_ way: StillCamera.DepthWay) -> String {
        switch way {
        case .throughLidarCamera: "through the LiDAR camera"
        case .beside: "beside"
        case .after: "just after"
        case .none: "none"
        }
    }

    /// `changing`: for another camera at once, whose picture this one's waits for (`before`).
    func stop(changing: Bool = false) {
        if !panorama.isEmpty { finishPanorama() }
        if !changing {
            before = nil
            Parallel.limit = nil
        }
        panorama.close()
        rotationWatch = nil
        rotation = nil
        layer = nil
        colour = nil
        #if !targetEnvironment(simulator)
        lookTask?.cancel()
        screenTask?.cancel()
        if camera != nil || monitor != nil {
            PhotoModel.log("photo: closing" + ((monitor?.cost).map { "; " + $0 } ?? "; no colour picture"))
        }
        if changing, let monitor, monitor.isShown {
            before = PictureBefore(layer: monitor.layer, turned: turned, mirrored: mirrored)
            monitor.end(leaving: true)
        } else {
            monitor?.end()
        }
        monitor = nil
        opening?.giveUp()
        opening = nil
        #endif
        guard let cam = camera else { return }
        camera = nil
        cam.show(nil)
        // On the camera's own threads (Capture's CameraCalls.swift): whatever else the app is doing, a camera left is closed.
        CameraCalls.start { cam.close() }
    }

    func setFlash(_ f: FlashChoice) {
        flash = f
        camera?.setFlash(f)
        if f == .off {
            setPreviewLight(false, byHand: false)
            (lightDeclined, lightByItself) = (false, false)
        }
    }

    /// The preview light (StillCamera.setLight): the phone's light held on, low, to see where the flash will fall and
    /// to tap what it should focus on. Out each time the camera opens, and with the flash.
    private(set) var previewLight = false

    /// `byHand`: a tap on the bulb. With fast flash the light comes on by itself while the camera is ready for the
    /// flash (`readied`); a tap that puts it out then keeps it out, until a tap lights it or the camera opens again.
    func setPreviewLight(_ on: Bool, byHand: Bool = true) {
        if byHand {
            lightDeclined = !on && inPhotoFormat
            lightByItself = false
        }
        guard on != previewLight else { return }
        previewLight = on
        #if !targetEnvironment(simulator)
        guard let cam = camera else { return }
        Task {
            let did = await CameraCalls.ask { cam.setLight(on) }
            if on, !did, camera === cam {
                previewLight = false
                // By itself and refused (the phone too warm): nothing to say, the photo is only slower.
                if byHand { problem = "The phone keeps its light off for now: it may be too warm." }
            }
        }
        #endif
    }

    @ObservationIgnored private var lightDeclined = false
    @ObservationIgnored private var lightByItself = false

    /// Fast flash has the camera ready (or no longer): the light with it, unless a hand put it out or had it on already.
    private func readied(_ on: Bool) {
        inPhotoFormat = on
        if on {
            // iOS's own preview is the picture then, and no frame of ours comes to say it is there.
            before = nil
            if !previewLight, !lightDeclined {
                setPreviewLight(true, byHand: false)
                lightByItself = true
            }
        } else if lightByItself {
            setPreviewLight(false, byHand: false)
            lightByItself = false
        }
    }

    /// The flash as last chosen: it may change while the camera opens.
    private var flash = FlashChoice.off

    /// The exposure by hand (nil and nil: the camera's own), shown in the picture as it is set.
    func expose(seconds: Double?, iso: Float?) {
        hand = (seconds, iso)
        guard let cam = camera else { return }
        let smooth = setsUpSmoothly && !PhotoSession.shared.slowPreview
        CameraCalls.set { cam.expose(seconds: seconds, iso: iso, smooth: smooth) }
    }

    /// The shutter. With `series`, a bracket or a burst of the main camera's frames, merged at once.
    func shutter(threeCameras: Bool, depth: Bool, lens: CaptureCamera = .main, series: Shot.Series? = nil) {
        if let s = hand.seconds, s > longestFrame * 1.01 {
            longExposure(seconds: s, iso: hand.iso)
            return
        }
        if let series {
            takeSeries(series, depth: depth, lens: lens)
            return
        }
        guard state == .ready else { return }
        state = .taking
        problem = nil
        let date = Date()
        let folder = Self.newFolder(date), look = PhotoLook.chosen
        #if targetEnvironment(simulator)
        let work: @Sendable () throws -> Shot = {
            try TestChart.shot(into: folder, date: date, threeCameras: threeCameras, depth: depth, lens: lens.rawValue)
        }
        #else
        guard let cam = camera else { return }
        let work: @Sendable () throws -> Shot = { try cam.take(into: folder, date: date) }
        #endif
        Task {
            do {
                let shot = try await CameraCalls.run(work)
                PhotoLook.keep(look, in: folder, cost: lookCost)
                let taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("shot: \(folder.lastPathComponent), " + shot.cameras.map(\.name).joined(separator: ", ")
                                 + (shot.depth == nil ? "" : ", depth") + (shot.notes.isEmpty ? "" : "; " + shot.notes.joined(separator: "; ")))
                thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
            } catch {
                problem = (error as NSError).localizedDescription
                // In the diary too: on the screen alone, nobody could say afterwards why a photo was not taken.
                Takes.shared.say("single photo: not taken: \(problem ?? "")")
                try? FileManager.default.removeItem(at: folder)
            }
            #if !targetEnvironment(simulator)
            if let why = cam.lost { lost = why }
            // The flash's photo format leaves the camera to expose by itself: a hand's is set again.
            // And the depth's or the flash's format, its focus.
            if handLens != nil || PhotoSession.shared.bias != 0 { CameraCalls.set { cam.refocus() } }
            if flash != .off, hand.seconds != nil || hand.iso != nil { expose(seconds: hand.seconds, iso: hand.iso) }
            #endif
            state = .ready
        }
    }

    // MARK: Brackets and bursts

    /// A bracket or a burst (Still's Bracketing): the main camera's frames into one folder, then their merge beside
    /// them, which the thumbnail opens. Should the merge fail, the frames stay, to be merged again. `depth`: the
    /// simulator's stand-in gives it too (the camera was opened with it, or without).
    private func takeSeries(_ kind: Shot.Series, depth: Bool, lens: CaptureCamera) {
        guard state == .ready, merging == nil else { return }
        state = .taking
        problem = nil
        (seriesTaken, seriesWritten, seriesOf) = (0, 0, kind == .bracket ? Bracketing.ownFrames + Bracketing.brighterFrames
                                                  : kind == .lowLight ? LowLightPlan.frames : Bracketing.burstFrames)
        // Low light says "Hold still" at once; how many frames it will be, its plan says with the first of them.
        holdingStill = kind == .lowLight
        stopFlag.value = false
        let date = Date()
        let folder = Self.newFolder(date, kind: kind.rawValue), look = PhotoLook.chosen
        let progress = Self.seriesProgress(self)
        let stopped = Self.stopped(stopFlag)
        #if targetEnvironment(simulator)
        let work: @Sendable () throws -> Shot = {
            try TestChart.series(kind, into: folder, date: date, depth: depth && kind != .lowLight, lens: lens.rawValue, pause: kind == .lowLight ? 0.5 : 0,
                                 progress: progress, stopped: stopped)
        }
        #else
        guard let cam = camera else {
            (state, seriesOf, holdingStill) = (.ready, 0, false)
            return
        }
        let work: @Sendable () throws -> Shot = { try cam.series(kind, into: folder, date: date, progress: progress, stopped: stopped) }
        #endif
        Task {
            var taken: LastShot?
            do {
                let shot = try await CameraCalls.run(work)
                PhotoLook.keep(look, in: folder, cost: lookCost)
                taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("\(kind.rawValue): \(folder.lastPathComponent), \(shot.frames?.count ?? 0) frames" + (shot.depth == nil ? "" : ", depth")
                                 + (shot.notes.isEmpty ? "" : "; " + shot.notes.joined(separator: "; ")))
                // A camera that stopped giving frames: the photo has those there are, and the screen says so.
                if kind == .lowLight { problem = ExposureByHand.words(ofNotes: shot.notes) }
            } catch {
                problem = (error as NSError).localizedDescription
                // In the diary too: on the screen alone, nobody could say afterwards why a photo was not taken.
                Takes.shared.say("\(kind.rawValue): not taken: \(problem ?? "")")
                try? FileManager.default.removeItem(at: folder)
            }
            #if !targetEnvironment(simulator)
            if let why = cam.lost { lost = why }
            #endif
            (seriesOf, holdingStill) = (0, false)
            state = .ready
            guard let taken else { return }
            // Merged behind the camera, which can take the next at once (MergeQueue.swift). Before the thumbnail, which the merge
            // has no need of: four shots of 2026-12-30 waited for theirs, and were never merged.
            Self.mergeBehind(taken)
            thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
        }
    }

    /// A series' progress into the model, from the camera's queue (made here for the reason `progress` is).
    nonisolated private static func seriesProgress(_ model: PhotoModel) -> @Sendable (Int, Int, Int) -> Void {
        { [weak model] taken, written, of in
            Task { @MainActor in
                // Only forward: what the camera says from two queues may come out of order.
                guard let model, model.seriesOf == of || (model.holdingStill && model.seriesOf > 0),
                      taken + written >= model.seriesTaken + model.seriesWritten else { return }
                (model.seriesTaken, model.seriesWritten, model.seriesOf) = (taken, written, of)
            }
        }
    }

    // MARK: Panoramas and merges

    /// A panorama's direction where the camera looks now (with no survey, the first holds the exposure, if `hold`;
    /// with `vary`, each has its own); `keep`: the sensor's frames kept beside the merge of them.
    func panoramaShutter(hold: Bool, vary: Bool, keep: Bool) {
        guard state == .ready else { return }
        panorama.take(camera: camera, hold: hold, vary: vary, keep: keep, byHand: hand.seconds != nil || hand.iso != nil) {
            Self.newFolder($0, kind: "pano")
        }
    }

    /// Starts the panorama's survey, or ends it: the camera then holds what it planned (not with `vary`).
    func panoramaSurvey(vary: Bool) {
        guard state == .ready else { return }
        if panorama.surveying {
            panorama.endSurvey(camera: camera, vary: vary, byHand: hand.seconds != nil || hand.iso != nil)
        } else {
            panorama.startSurvey(camera: camera)
        }
    }

    /// Ends the panorama: once its last directions are written it becomes the last shot, to merge or edit.
    func finishPanorama() {
        let cam = camera, look = PhotoLook.chosen
        Task {
            guard let folder = await panorama.finish(camera: cam), let pano = try? Panorama.read(folder), let first = pano.frames.first else { return }
            PhotoLook.keep(look, in: folder)
            let taken = LastShot(panorama: folder, first: folder.appendingPathComponent(first.file), pano)
            last = taken
            Takes.shared.say("panorama: \(folder.lastPathComponent), \(pano.frames.count) frames, \(pano.lens)"
                             + (pano.exposureHeld ? ", exposure held" : ""))
            thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
        }
    }

    /// The last shot's frames merged behind the camera, which goes on meanwhile (MergeQueue.swift).
    func mergeBehind() {
        guard let taken = last, taken.mergeable else { return }
        Self.mergeBehind(taken)
    }

    private static func mergeBehind(_ taken: LastShot) {
        let folder = taken.folder
        MergeQueue.shared.add(folder, kind: taken.kind) { made in await PhotoSession.shared.merged(folder, made) }
    }

    /// Merges the last shot's frames (three cameras', a panorama's, a bracket's or a burst's) into one linear DNG
    /// beside them (ShotMerge.swift), which the thumbnail then opens. `projection`: a panorama's, where one is asked for.
    func merge(as projection: Projection? = nil) {
        guard let taken = last, taken.mergeable, merging == nil else { return }
        problem = nil
        shotMerge.start(folder: taken.folder, kind: taken.kind, projection: projection) { [weak self] made in
            guard let self else { return }
            if last?.folder == taken.folder {
                last?.edit = made
                last?.merged = true
            }
            thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(made) }.value
        } failed: { [weak self] in
            self?.problem = $0
        }
    }

    /// Stops a long exposure, or low light: what was added, or taken, is kept.
    func stopExposure() { stopFlag.value = true }

    private func longExposure(seconds: Double, iso: Float?) {
        guard state == .ready else { return }
        state = .exposing
        problem = nil
        stopFlag.value = false
        (exposingShare, exposingFrames, exposingSeconds, stackPicture) = (0, 0, seconds, nil)
        let date = Date()
        let folder = Self.newFolder(date), look = PhotoLook.chosen
        let progress = Self.progress(self)
        let stopped = Self.stopped(stopFlag)
        #if targetEnvironment(simulator)
        let work: @Sendable () throws -> Shot = { try Self.standInLongExposure(seconds: seconds, into: folder, date: date,
                                                                              progress: progress, stopped: stopped) }
        #else
        guard let cam = camera else { return }
        let work: @Sendable () throws -> Shot = {
            try cam.longExposure(seconds: seconds, iso: iso, into: folder, date: date, progress: progress, stopped: stopped)
        }
        #endif
        Task {
            do {
                let shot = try await CameraCalls.run(work)
                PhotoLook.keep(look, in: folder, cost: lookCost)
                let taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("long exposure: \(folder.lastPathComponent); " + shot.notes.joined(separator: "; "))
                problem = ExposureByHand.words(ofNotes: shot.notes)
                thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
            } catch {
                problem = (error as NSError).localizedDescription
                // In the diary too: on the screen alone, nobody could say afterwards why a photo was not taken.
                Takes.shared.say("long exposure: not taken: \(problem ?? "")")
                try? FileManager.default.removeItem(at: folder)
            }
            stackPicture = nil
            state = .ready
        }
    }

    /// The camera's progress into the model, from the camera's queue. Made here, not in a main-actor method: a closure
    /// made there would be the main actor's, and checked as such when the camera calls it.
    nonisolated private static func progress(_ model: PhotoModel) -> @Sendable (Double, Int, Int, Int, Data) -> Void {
        { [weak model] share, frames, w, h, rgb in
            let shown = picture(width: w, height: h, rgb: rgb)
            Task { @MainActor in
                guard let model, model.state == .exposing else { return }
                (model.exposingShare, model.exposingFrames) = (share, frames)
                if let shown { model.stackPicture = shown }
            }
        }
    }

    nonisolated private static func stopped(_ flag: StopFlag) -> @Sendable () -> Bool { { flag.value } }

    /// The long exposure so far, turned and mirrored as the live picture under it is (`turned`), and not to the horizon: with
    /// iOS's rotation locked and the phone held sideways the two differ, and the sum lay across the picture (the owner's
    /// recording, 2026-12-30).
    func stackShown(mirrored: Bool) -> UIImage? {
        stackPicture.map { UIImage(cgImage: $0, scale: 1, orientation: Self.turn(turned, mirrored: mirrored)) }
    }

    /// How a picture as the sensor reads it lies on the screen, turned clockwise by what the camera's coordinator gives, then
    /// for the front camera left for right.
    nonisolated static func turn(_ degrees: CGFloat, mirrored: Bool = false) -> UIImage.Orientation {
        switch ((Int(degrees.rounded()) % 360) + 360) % 360 {
        case 90: mirrored ? .leftMirrored : .right
        case 180: mirrored ? .downMirrored : .down
        case 270: mirrored ? .rightMirrored : .left
        default: mirrored ? .upMirrored : .up
        }
    }

    /// RGB rows as an image.
    nonisolated static func picture(width: Int, height: Int, rgb: Data) -> CGImage? {
        guard width > 0, height > 0, rgb.count >= width * height * 3,
              let provider = CGDataProvider(data: rgb as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    #if targetEnvironment(simulator)
    /// The simulator's long exposure: the made-up chart, a tenth of a second a frame, at most twelve.
    nonisolated private static func standInLongExposure(seconds: Double, into folder: URL, date: Date,
                                                        progress: @Sendable (Double, Int, Int, Int, Data) -> Void,
                                                        stopped: @Sendable () -> Bool) throws -> Shot {
        let one = TestChart.frame(camera: "main", width: 1024, height: 768, zoom: 1, time: 0)
        var like = one
        like.camera.exposureSeconds = seconds / 12
        var stack = Stack(width: 1024, height: 768)
        for _ in 0..<12 where !stopped() {
            Thread.sleep(forTimeInterval: 0.1)
            one.packed.withUnsafeBytes { stack.add(packed: $0, bytesPerRow: one.bytesPerRow, exposure: seconds / 12) }
            // As one frame of twelve: the sum grows to the chart's own brightness.
            let p = stack.preview(edge: 480, pattern: one.pattern, black: one.black, white: one.white,
                                  cameraToXYZ: one.cameraToXYZ, gain: one.gain / 12)
            progress(Double(stack.count) / 12, stack.count, p.width, p.height, p.rgb)
        }
        like.gain = one.gain / 12
        return try ShotWriter.write(stack: stack, like: like, into: folder, date: date, orientation: 1,
                                    notes: ["stand-in long exposure: \(stack.count) frames of the made-up chart"])
    }
    #endif

    /// The shot's small picture, made as it is taken and kept for the library too (ShotPreviews.swift): the DNG's own preview,
    /// turned as the phone was held.
    /// (Made from the RAW itself until 2026-12-30: two seconds and more of its develop for 240 points, after every shot.)
    nonisolated static func thumbnail(_ url: URL) -> UIImage? { ShotPreviews.shared.image(for: url) }

    /// True when the camera was asked to focus there.
    func focus(atLayerPoint p: CGPoint) -> Bool {
        guard let layer, let cam = camera else { return false }
        // A panorama under way: its first photo's focus is every frame's. Its survey done: the focus alone, for the
        // subject; the exposure is the survey's.
        guard panorama.frames.isEmpty else { return false }
        let point = layer.captureDevicePointConverted(fromLayerPoint: p)
        // On the black above or below the picture: no place of the frame.
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return false }
        let exposing = panorama.plan == nil
        // Lock is meant for the focus found before this tap: it holds that, not the next one.
        if lockingFocus { focus(lens: cam.lens?.position ?? lensNow.position) }
        // Locked, the focus stays, and the tap is for the exposure.
        let focusing = handLens == nil
        focusedAt = point
        CameraCalls.set { cam.focus(at: point, exposing: exposing, focusing: focusing) }
        return true
    }

    /// The lens where a hand put it, or Lock held it; nil, the camera's own focus. The slider beside the picture (Capture's
    /// FocusSlider).
    private(set) var handLens: Float?
    /// Lock was tapped, and the lens has not stopped yet.
    private(set) var lockingFocus = false
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    var focusLocked: Bool { handLens != nil || lockingFocus }
    private(set) var lensNow: (position: Float, nearest: Int?) = (0.5, nil)
    @ObservationIgnored private var focusedAt = CGPoint(x: 0.5, y: 0.5)

    /// The focus held where the camera finds it, the exposure left alone (Capture's FocusLock).
    func lockFocus() {
        guard !focusLocked else { return }
        lockingFocus = true
        lockTask = Task { [weak self] in
            let at = await FocusLock.settled { self?.camera?.lens }
            guard let self, !Task.isCancelled else { return }
            focus(lens: at ?? lensNow.position)
        }
    }

    func focus(lens: Float?) {
        lockTask?.cancel()
        lockingFocus = false
        handLens = lens
        guard let cam = camera else { return }
        let point = focusedAt
        CameraCalls.set { if let lens { cam.focus(lens: lens) } else { cam.focus(at: point, exposing: false) } }
    }

    /// Where the camera's own focus has the lens, while the slider shows it.
    func readLens() { if let now = camera?.lensNow { lensNow = now } }
}

/// The merge's develop of each frame on the GPU, as the editor's (RawIngest's MosaicIngest); the same on the processor
/// (RawDecode's Ingest) when the GPU refuses: the app away from the screen on a phone that gives it no GPU there.
enum PanoramaIngest {
    private final class Box: @unchecked Sendable {
        let ingest: MosaicIngest
        let lock = NSLock()
        init(_ ingest: MosaicIngest) { self.ingest = ingest }
    }

    /// Nil where there is no GPU at all: the merge then uses the processor's ingest by itself.
    static func make() -> Picture.Ingester? {
        guard let device = MTLCreateSystemDefaultDevice(), let kernels = try? Kernels(device: device) else { return nil }
        let box = Box(MosaicIngest(kernels: kernels))
        return { mosaic, wb, clip in
            if let picture = try? box.lock.withLock({ try box.ingest.demosaic(mosaic, wb: wb, clip: clip).picture() }) { return picture }
            return try Ingest.demosaic(mosaic, wb: wb, clip: clip)
        }
    }
}

/// Photo mode, full screen.
struct PhotoModeView: View {
    @Binding var mode: CameraMode
    /// Opens a DNG in the editor (the camera closes).
    let edit: (URL) -> Void
    /// The merge is under way, or has just ended, on its own screen with the camera off.
    @State private var merging = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PhotoOptions.threeCamerasKey) private var threeCameras = false
    @AppStorage(PhotoOptions.depthKey) private var depth = true
    @AppStorage(PhotoOptions.seriesKey) private var seriesChoice = ""
    @AppStorage(PhotoOptions.flashKey) private var flashChoice = FlashChoice.off.rawValue
    @AppStorage(PhotoOptions.fastFlashKey) private var fastFlash = false
    @AppStorage(PhotoLook.key) private var look = ""
    @AppStorage(PanoramaOptions.onKey) private var panoramaOn = false
    @AppStorage(PanoramaOptions.lensKey) private var panoramaLens = CaptureCamera.main.rawValue
    @AppStorage(PanoramaOptions.holdKey) private var hold = true
    @AppStorage(PanoramaOptions.varyKey) private var vary = false
    @AppStorage(PanoramaOptions.autoKey) private var auto = true
    @AppStorage(PanoramaOptions.keepKey) private var keepFrames = false
    /// A panorama's options are open under the top row (Options, tapped).
    @State private var panoramaOptions = false
    /// The exposure row's menu, if one is open.
    @State private var exposureMenu: ExposureControls.Menu?
    /// What was set here, kept while the app runs.
    @State private var session = PhotoSession.shared
    private var scope: ScopeTool? { session.scope }
    /// What the camera runs, open over the picture.
    @State private var notesOpen = false
    @State private var settingsOpen = false
    /// Where a tap focused, on the picture, until its mark goes.
    @State private var focused: FocusMark.Place?
    /// The virtual horizon over the picture, the video camera's too (Capture's HorizonView.swift).
    @AppStorage(HorizonView.key) private var horizon = false
    /// The exposure's compensation beside the picture, across from the focus: since a tap on the picture, or on its own glyph.
    @State private var compensating = false
    @State private var exposureTaps = 0
    /// The focus slider beside the picture since the last tap, and how many there have been.
    @State private var focusing = false
    @State private var focusTaps = 0
    /// The phone's turns: read where the island's side counts (`CameraEdges.used`).
    @State private var turns = 0
    @State private var model = PhotoModel()
    private var seconds: Double? { session.seconds }
    private var iso: Float? { session.iso }

    /// A shutter longer than one frame may be: a long exposure, which is neither a bracket nor a burst.
    private var long: Bool { seconds.map { $0 > model.longestFrame * 1.01 } == true }
    /// Only a single photo with one lens may be one; a bracket, a burst, a panorama and Three cameras are not offered the
    /// shutters (the owner, 2026-12-26: one chosen in Burst put the camera back to a single photo).
    private var takesLong: Bool { !panoramaOn && series == nil && !threeCameras }
    /// Known once the camera is open: until then `longestFrame` is a guess, and a shutter kept from before may look long.
    private var longRefused: Bool { model.state != .starting && long && !takesLong }

    /// What the shutter takes in a photo's place: a bracket (HDR lit) or a burst. Not with a panorama: the choice is
    /// kept meanwhile, and is as it was after.
    private var series: Shot.Series? { panoramaOn ? nil : Shot.Series(rawValue: seriesChoice) }

    /// The choice as the exposure row sets it. Lit over a long shutter, the series puts it back to the camera's own, as any
    /// mode that takes none does (`body`'s `onChange(of: longRefused)`).
    private var seriesChosen: Binding<Shot.Series?> {
        Binding(get: { Shot.Series(rawValue: seriesChoice) }, set: { new in
            if new != nil, long { session.seconds = nil }
            seriesChoice = new?.rawValue ?? ""
        })
    }

    /// What the camera is opened with: it is opened again when this changes. A panorama's lens alone; for a bracket
    /// or a burst the main camera alone (its frames at their full size and rate, whichever way this phone gives depth),
    /// and the depth after them if Depth is lit; else as Three cameras and Depth say.
    private var opened: String {
        panoramaOn ? "panorama " + panoramaLens : series != nil ? "series \(takesDepth) \(lens.rawValue)" : "\(threeCameras) \(depth) \(lens.rawValue)"
    }

    /// The flash, for a single photo of one lens; it is kept, and out, meanwhile.
    private var flash: FlashChoice { flashOffered ? FlashChoice(rawValue: flashChoice) ?? .off : .off }
    private var flashOffered: Bool { !panoramaOn && series == nil && !threeCameras && !long && lens != .front }

    @AppStorage(PhotoOptions.lensKey) private var photoLens = CaptureCamera.main.rawValue
    /// The LiDAR sees all of the main lens's picture and of the telephoto's; of the ultra wide's, the middle quarter.
    private var lidarSees: Bool { lens != .ultraWide && lens != .front }
    /// A photo has its depth: not by low light, whose frames are the hand's few still seconds and nothing else.
    private var takesDepth: Bool { depth && lidarSees && series != .lowLight }
    /// The lens a photo, a bracket or a burst is taken with: the one chosen, but the main one with Three cameras (which a
    /// series puts out).
    private var lens: CaptureCamera { series != nil || !threeCameras ? CaptureCamera(rawValue: photoLens) ?? .main : .main }

    var body: some View { follows(screen) }

    private var screen: some View {
        // To the screen's edges (the owner, 2026-12-25: "being mindful of the Dynamic Island and the screen's curved
        // corners"): the way back beside the island, the same place as in video (Capture's CameraEdges), the rest under it.
        GeometryReader { g in
            let _ = turns
            let wide = g.size.width > g.size.height
            let edges = CameraEdges.used(g.safeAreaInsets)
            let full = CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing,
                              height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            ZStack(alignment: .topLeading) {
                Color.ground.onTapGesture { closeMenus() }  // a tap outside an open menu closes it (the owner, 2026-12-24)
                Group {
                    if panoramaOn { panoramaScreen(edges, wide: wide) } else { photoScreen(edges, wide: wide) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if leavesEasily { BackArea { dismiss() } }
                closeButton.padding(.leading, CameraEdges.backLeading).padding(.top, CameraEdges.backTop)
            }
            .frame(width: full.width, height: full.height)
            .backSwipe(leavesEasily) { dismiss() }
            .ignoresSafeArea()
            .onChange(of: wide, initial: true) { sideways = wide }
        }
        .statusBarHidden()
        .foregroundStyle(Color.fg)
        .onAppear {
            model.remember()
            model.setFlash(flash)
            model.expose(seconds: seconds, iso: iso)
            model.watch(scope != nil)
            start()
        }
        .onDisappear {
            model.stop()
            MergeGate.shared.capturing(false)
        }
        // A camera mode keeps the screen on (the owner, 2026-12-19).
        .keepsScreenOn("photo camera", while: !merging)
        // The merge with the camera off, on the low-energy screen (WorkingScreen.swift).
        .fullScreenCover(isPresented: $merging) {
            WorkingScreen(title: ShotMerge.title(model.last?.kind), step: model.merging, fraction: model.mergeShare,
                          failed: model.merging == nil ? model.problem : nil) {
                if let last = model.last, last.merged {
                    WorkingButton("Open the merged photo") {
                        merging = false
                        edit(last.edit)
                    }
                    .identified("working.edit")
                }
                WorkingButton("Back to the camera") {
                    merging = false
                    start()
                }
                .identified("working.camera")
            }
        }
        .onChange(of: opened) {
            // The same lens for another mode: nothing to open again.
            if !panoramaOn, model.goesOn(threeCameras: series == nil && threeCameras, depth: takesDepth, lens: lens, series: series != nil) { return }
            model.stop(changing: true)
            start()
        }
        .onChange(of: panoramaOn) {
            exposureMenu = nil
            if !panoramaOn { panoramaOptions = false }
        }
        // A merge behind the camera waits while it takes something (MergeQueue.swift), and for the whole of a panorama: its frames are
        // merged as it goes, and beside another merge each took five times as long, the phone held still for it (the owner,
        // 2027-01-02: "now it asks to hold still for a very long time because it's saving files").
        .onChange(of: model.state == .taking || model.state == .exposing || !model.panorama.isEmpty) { _, on in
            MergeGate.shared.capturing(on, whole: !model.panorama.isEmpty)
        }
        .onChange(of: scope) { model.watch(scope != nil) }
        .onChange(of: flash) { model.setFlash(flash) }
        .onChange(of: fastFlash) { model.setFastFlash(fastFlash) }
        .sheet(isPresented: $settingsOpen) {
            NavigationStack {
                PhotoSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { settingsOpen = false }.identified("photo.settings.done") }
                    }
            }
            .preferredColorScheme(.dark)
        }
        .onChange(of: model.lensMoves) { (focusing, focusTaps) = (true, focusTaps + 1) }
        // Turned end for end the screen's size is the same, and only the island has changed sides.
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { turns += 1 }
        }
    }

    /// What the camera follows of the choices made on its screen (apart from it: one expression of both was too long to compile).
    private func follows(_ screen: some View) -> some View {
        screen
        // A long shutter kept from a single photo, or longer than this lens's frames may be: the mode stays, and the shutter is
        // the camera's own again.
        .onChange(of: longRefused, initial: true) { _, on in if on { session.seconds = nil } }
        // Auto: the model says when a direction is due (`due` goes up); the screen does not follow the phone's motion.
        .onChange(of: model.panorama.due) {
            if panoramaOn, auto, model.state == .ready, model.panorama.shouldTakeByItself {
                model.panoramaShutter(hold: hold, vary: vary, keep: keepFrames)
            }
        }
        .onChange(of: series, initial: true) { model.lowLight = series == .lowLight }
        .onChange(of: session.slowPreview) { model.expose(seconds: seconds, iso: iso) }
        .onChange(of: seconds) { model.expose(seconds: seconds, iso: iso) }
        .onChange(of: iso) { model.expose(seconds: seconds, iso: iso) }
        .onChange(of: scenePhase) {
            if scenePhase == .background { model.stop() }
            if scenePhase == .active, model.layer == nil, model.state != .starting, !merging { restart() }
        }
    }

    /// The top row, one line in every state (the owner, 2026-12-23: "aim for one row only", for a larger picture):
    /// close, then the mode chips as a symbol over its word; where that does not fit, the lit ones keep their word and
    /// the others show their symbol alone ("focus on the selected mode and show its whole name", the owner,
    /// 2026-12-23); then (the largest type) the symbols alone. VoiceOver reads the words either way. Four word chips
    /// needed 445 points of the 370 here.
    private var top: some View {
        ViewThatFits(in: .horizontal) {
            topRow(words: .all)
            topRow(words: .lit)
            topRow(words: .none)
        }
    }

    /// A photo's screen: the picture from wall to wall, whole, at one size whatever is open or under way (the owner,
    /// 2026-12-24: "The preview […] is very small and getting smaller as features get added. There is too much text that
    /// could be a glyph in the corner or an optional overlay"). Nothing stands under it but the shutter's row: an open menu,
    /// what the camera runs (behind its glyph), the lenses and what went wrong are over it, a merge on the last shot's picture.
    ///
    /// Held sideways (the owner, 2026-12-25: a picture no larger than a stamp), the picture lies as the sensor does and takes the
    /// height, and the controls are in a column at the hand's edge, as the video camera's are. One layout that turns, so that the
    /// picture's view is the same one through a turn.
    private func photoScreen(_ edges: EdgeInsets, wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 8))
        return layout {
            if wide {
                if handLeft { column }
            } else {
                top
                exposure(.row)
            }
            picture
                .aspectRatio(wide ? 4224 / 3024 : 3024 / 4224, contentMode: .fit)
                .overlay(alignment: .top) { overTop }
                .overlay(alignment: .bottom) { overFoot }
                .settingNotes(open: exposureMenu != nil, now: { menuNotes }, inset: sideways ? 12 : 56)
                .clipped()
                .accessibilityElement(children: .contain)
                .identified("photo.picture")
                .padding(.horizontal, wide ? 0 : -16)
                .frame(maxWidth: wide ? .infinity : nil, maxHeight: wide ? .infinity : nil)
            if wide {
                if !handLeft { column }
            } else {
                Spacer(minLength: 0)
                bottomRow
            }
        }
        .padding(.leading, edges.leading + (wide ? 0 : 16)).padding(.trailing, edges.trailing + (wide ? 0 : 16))
        .padding(.top, wide ? 0 : CameraEdges.top(edges)).padding(.bottom, wide ? 0 : CameraEdges.bottom)
    }

    private func exposure(_ part: ExposureControls.Part) -> some View {
        ExposureControls(seconds: $session.seconds, iso: $session.iso, series: threeCameras ? nil : seriesChosen, longestFrame: model.longestFrame, takesLong: takesLong,
                         isoRange: model.isoRange, open: $exposureMenu, scope: $session.scope, look: $look, presets: PresetStore.shared.presets, part: part)
            .disabled(model.state == .exposing || model.state == .taking)
    }

    private var handLeft: Bool { AppSettings.shared.hand == .left }
    /// Held sideways, the column of controls: three of the exposure's chips side by side.
    private static let columnWidth: CGFloat = 226
    /// Whether the phone is held sideways: what the last layout found.
    @State private var sideways = false

    private var column: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                modeChipsAlone
                Spacer(minLength: 0)
                exposure(.scope)
            }
            exposure(.column)
            Spacer(minLength: 0)
            shutterColumn(lenses: series != nil || !threeCameras ? AnyView(photoLenses) : nil)
        }
        .padding(.top, 12).padding(.bottom, CameraEdges.bottom)
        .frame(width: Self.columnWidth)
    }

    /// The shutter's row, stood up: the shutter, then the last shot and the way to video under it.
    /// `lenses` stand at the shutter's inner side, one over the other, where the thumb that presses it reaches them (the owner,
    /// 2026-12-25: "can you move the lens choices in reach of a thumb on the short side").
    private func shutterColumn(lenses: AnyView?) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 20) {
                if !handLeft, let lenses { lenses }
                shutter.frame(width: 84, height: 76)
                if handLeft, let lenses { lenses }
            }
            HStack {
                lastShot
                Spacer()
                videoOrDone
            }
            .frame(height: 60)
        }
    }

    @ViewBuilder private var overTop: some View {
        VStack(alignment: .leading, spacing: 8) {
            if exposureMenu != nil {
                ExposureControls(seconds: $session.seconds, iso: $session.iso, series: threeCameras ? nil : seriesChosen, longestFrame: model.longestFrame, takesLong: takesLong,
                                 isoRange: model.isoRange, open: $exposureMenu, scope: $session.scope, look: $look, presets: PresetStore.shared.presets, part: .menu)
                    .padding(10)
                    .background(Color.ground.opacity(0.85), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            }
            // The glyphs beside the histogram, or over it where both do not fit.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) {
                    if let scope { ScopePanel(tool: scope, scope: model.scope) }
                    Spacer(minLength: 0)
                    glyphs
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Spacer(minLength: 0); glyphs }
                    if let scope { ScopePanel(tool: scope, scope: model.scope) }
                }
            }
            if notesOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(explained, id: \.name) { e in
                        (Text(e.name + ": ").fontWeight(.semibold).foregroundStyle(Color.fg) + Text(e.words).foregroundStyle(Color.fg2)).font(.footnote)
                    }
                }
                .accessibilityElement(children: .combine)
                .identified("photo.explained")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.ground.opacity(0.85), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .padding(10)
    }

    /// The compensation can be set: the camera chooses the exposure, and no panorama holds it.
    private var compensates: Bool { session.seconds == nil && session.iso == nil && !panoramaOn && !model.inPhotoFormat }

    /// The shutter by hand is longer than the picture's frames are while a photo is set up.
    private var slowShutter: Bool { takesLong && (seconds ?? 0) > ExposureByHand.smooth * 1.01 }

    /// The picture as the slow shutter takes it, or moving with the phone.
    private var slowPreviewButton: some View {
        Button { session.slowPreview.toggle() } label: {
            Image(systemName: "timer").font(.system(size: 18))
                .foregroundStyle(session.slowPreview ? Color.pick : Color.fg).shadow(color: .black.opacity(0.7), radius: 2)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show the picture at the shutter's speed")
        .accessibilityAddTraits(session.slowPreview ? .isSelected : [])
        .identified("photo.slowPreview")
    }

    /// The switches over the picture's top.
    @ViewBuilder private var glyphs: some View {
        HStack(alignment: .top) {
            horizonButton
            if slowShutter { slowPreviewButton }
            if compensates { compensationButton }
            // The bulb comes on the flash's far side: the flash's glyph stays where it is (the owner, 2026-12-27).
            if flashOffered, flash != .off { previewLightButton }
            if flashOffered { flashButton }
            Button { notesOpen.toggle() } label: {
                Image(systemName: notesOpen ? "info.circle.fill" : "info.circle").font(.system(size: 18))
                    .foregroundStyle(Color.fg).shadow(color: .black.opacity(0.7), radius: 2)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("What the camera runs")
            .accessibilityValue(model.summary)
            .identified("photo.info")
            Button { settingsOpen = true } label: {
                Image(systemName: "gearshape").font(.system(size: 18))
                    .foregroundStyle(Color.fg).shadow(color: .black.opacity(0.7), radius: 2)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.state == .taking || model.state == .exposing)
            .accessibilityLabel("Photo camera settings")
            .identified("photo.settings")
        }
    }

    /// The exposure's compensation: a glyph, its stops once there are any; it opens the slider, and closes it.
    private var compensationButton: some View {
        Button {
            (compensating, exposureTaps) = (!compensating, exposureTaps + 1)
        } label: {
            Group {
                if session.bias == 0 {
                    Image(systemName: "plusminus.circle").font(.system(size: 18))
                } else {
                    Text(ExposureSlider.words(session.bias)).font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
            .foregroundStyle(session.bias != 0 || compensating ? Color.pick : Color.fg).shadow(color: .black.opacity(0.7), radius: 2)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.state == .taking || model.state == .exposing)
        .accessibilityLabel("Exposure compensation")
        .accessibilityValue(ExposureSlider.words(session.bias) + " stops")
        .identified("photo.bias")
    }

    /// The virtual horizon: a switch, the second tap puts it out.
    private var horizonButton: some View {
        Button { horizon.toggle() } label: {
            Image(systemName: horizon ? "level.fill" : "level").font(.system(size: 18))
                .foregroundStyle(horizon ? Color.pick : Color.fg).shadow(color: .black.opacity(0.7), radius: 2)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Virtual horizon")
        .accessibilityValue(horizon ? "On" : "Off")
        .accessibilityAddTraits(horizon ? .isSelected : [])
        .identified("photo.horizon")
    }

    /// The flash, a glyph on the picture: off, on when it is dark, on. Depth goes out for it.
    private var flashButton: some View {
        Button {
            let next: FlashChoice = switch flash {
            case .off: .auto
            case .auto: .on
            case .on: .off
            }
            model.problem = nil
            flashChoice = next.rawValue
            if next != .off { depth = false }
        } label: {
            Image(systemName: flash == .off ? "bolt.slash" : flash == .auto ? "bolt.badge.automatic.fill" : "bolt.fill").font(.system(size: 18))
                .foregroundStyle(flash == .off ? Color.fg : Color.pick).shadow(color: .black.opacity(0.7), radius: 2)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.state == .taking || model.state == .exposing)
        .accessibilityLabel("Flash")
        .accessibilityValue(flash == .off ? "Off" : flash == .auto ? "Auto" : "On")
        .identified("photo.flash")
    }

    /// The preview light, with the flash: a switch, the second tap puts it out.
    private var previewLightButton: some View {
        Button {
            model.problem = nil
            model.setPreviewLight(!model.previewLight)
        } label: {
            Image(systemName: model.previewLight ? "lightbulb.fill" : "lightbulb").font(.system(size: 18))
                .foregroundStyle(model.previewLight ? Color.pick : Color.fg).shadow(color: .black.opacity(0.7), radius: 2)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.state == .taking || model.state == .exposing)
        .accessibilityLabel("Preview light")
        .accessibilityValue(model.previewLight ? "On" : "Off")
        .accessibilityHint("Shows where the flash will fall")
        .identified("photo.flash.light")
    }

    /// Low light in a line, for the note when it is chosen and the list of what is on.
    private static let lowLightWords = "A few seconds of photos merged into one. Hold the phone still."

    /// What is on, in a line each, its name and then what it does (the owner, 2026-12-25): the mode, then the options lit.
    /// What iOS said as the camera opened is in the app's log.
    private var explained: [(name: String, words: String)] {
        var all: [(String, String)] = []
        if long, let seconds {
            all.append(("Long exposure", "Frames added up for \(HandExposure.label(seconds: seconds)). Hold the phone still. The shutter button stops it early."))
        } else if series == .bracket {
            all.append(("HDR", "A few photos, some brighter and some darker, merged into one."))
        } else if series == .burst {
            all.append(("Burst", "\(Bracketing.burstFrames) photos merged into one, for less grain."))
        } else if series == .lowLight {
            all.append(("Low light", Self.lowLightWords + " The shutter button ends it early."))
        } else if threeCameras {
            all.append(("Three cameras", model.lenses == .mainAlone ? "This iPhone can't run all three now, so the main lens takes the photo alone."
                        : "One photo with each lens, \(model.lenses == .together ? "at the same moment" : "one right after another"). Merged, they are one photo with more detail in the middle."))
        } else {
            all.append(("Single", "One photo with the \(lens.label) lens."))
        }
        if let preset = PhotoLook.chosen {
            all.append(("Look", "The picture with your preset “\(preset.name)”. The photo opens with it, one Undo away from the photo without. "
                        + "Its crop, masks, retouching, depth and sharpening show once it is open."))
        } else {
            all.append(("Look", "The picture as the editor opens a new photo. Choose one of your presets to see it on the picture."))
        }
        if takesDepth {
            all.append(("Depth", model.measuresDepth ? "The LiDAR scanner measures how far things are, for blur and haze in the editor."
                            + (threeCameras && series == nil ? " Merged, the photo keeps it; around what the main lens sees, it is estimated." : "")
                        : "This iPhone can't measure depth now, so the photo has none."))
        }
        if session.bias != 0 { all.append(("Exposure", String(format: "%+.1f stops from what the camera would choose. Tap it on the picture to change it.", session.bias))) }
        if flash != .off {
            all.append(("Flash", (flash == .auto ? "Fires when it is dark." : "Fires with every photo.")
                        + (model.handLens == nil ? " It focuses where you tapped, or by itself." : "")))
            if model.inPhotoFormat {
                all.append(("Fast flash", "The camera is ready for the flash" + (model.previewLight ? ", its light on: the photo comes about a second after the shutter." : ". With the light out, the photo takes longer.")
                            + " The picture here is the iPhone's own meanwhile, without your look."))
            }
        }
        if model.previewLight, !model.inPhotoFormat { all.append(("Preview light", "Shows where the flash will fall, and lets you tap what to focus on. The flash itself is brighter.")) }
        if let seconds, !long { all.append(("Shutter", "Held at \(HandExposure.label(seconds: seconds))." + (iso == nil ? " The ISO follows, to keep the brightness." : ""))) }
        if model.handLens != nil { all.append(("Focus", "Locked where the slider is. A tap sets the exposure alone; Auto unlocks it.")) }
        if let iso { all.append(("ISO", "Held at \(HandExposure.label(iso: iso))." + (seconds == nil ? " The shutter follows, to keep the brightness." : ""))) }
        return all
    }

    /// What the row's menus set, as it is set, with what it does: said over the picture once chosen (Capture's SettingNotes).
    private var menuNotes: [SettingNote] {
        var all: [SettingNote] = []
        if let seconds, long {
            all.append(.init("photo.long.\(seconds)", topic: "photo.long", "Long exposure",
                             "frames of \(HandExposure.label(seconds: model.longestFrame)) added up to \(HandExposure.label(seconds: seconds)); hold the phone still."))
        }
        if slowShutter {
            all.append(.init("photo.slow.\(seconds ?? 0)", topic: "photo.slow", "Slow shutter", "the picture moves as usual meanwhile; the timer shows it as it is taken."))
        }
        switch threeCameras ? nil : series {
        case .bracket: all.append(.init("photo.hdr", "HDR", "a few photos, some brighter and some darker, merged into one."))
        case .burst: all.append(.init("photo.burst", "Burst", "\(Bracketing.burstFrames) photos merged into one, for less grain."))
        case .lowLight: all.append(.init("photo.lowLight", "Low light", Self.lowLightWords))
        case nil: break
        }
        if let preset = PresetStore.shared.presets.first(where: { $0.id == look }) {
            all.append(.init("photo.look.\(preset.id)", topic: "photo.look", "Look", "“\(preset.name)”. The photo opens with it."))
        }
        return all
    }

    @ViewBuilder private var overFoot: some View {
        VStack(spacing: 8) {
            trouble.multilineTextAlignment(.center)
            ZStack {
                // Sideways they are by the shutter, where the thumb is. Gone while a shot is taken: how far it is stands there.
                if !sideways, series != nil || !threeCameras { photoLenses.opacity(tellsHowFar ? 0 : 1).accessibilityHidden(tellsHowFar) }
                HStack {
                    if let last = model.last, last.mergeable, !MergeQueue.shared.has(last.folder), model.panorama.isEmpty {
                        Button { mergeBehind(last) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.2.layers.3d").accessibilityHidden(true)
                                Text("Merge")
                            }
                            .font(.subheadline.weight(.medium)).padding(.horizontal, 8)
                        }
                        .buttonStyle(ControlButtonStyle(tone: .overPhoto, pressed: false, chip: true))
                        .accessibilityLabel(Self.mergeTitle(last.kind))
                        .identified("photo.merge")
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
    }

    /// Whether the picture's foot says how far a shot is: a long exposure's seconds, a series' frames.
    private var tellsHowFar: Bool { model.state == .exposing || (model.state == .taking && model.seriesOf > 0) }

    /// The last shot merged behind the camera; a panorama on its own screen, as from its own.
    private func mergeBehind(_ last: PhotoModel.LastShot) {
        if last.kind == .panorama { merge() } else { model.mergeBehind() }
    }

    /// A panorama's screen: the camera's picture from wall to wall and all of it ("the preview should be shown
    /// entirely", the owner, 2026-12-24), on black; the frames taken floating where they were taken, over the picture
    /// and past its top and bottom (PhotoPanorama.swift); the controls above and below it, a word or two each.
    private func panoramaScreen(_ edges: EdgeInsets, wide: Bool) -> some View {
        let column = (handLeft ? edges.leading : edges.trailing) + Self.columnWidth + 8
        return ZStack {
            // A little above the middle: what is under the picture is taller than what is over it. Sideways, beside the controls.
            picture.padding(.bottom, wide ? 0 : 24).padding(handLeft ? .leading : .trailing, wide ? column : 0).background(Color.black)
            if wide {
                HStack(alignment: .top, spacing: 12) {
                    if handLeft { panoramaColumn }
                    VStack(spacing: 12) {
                        if panoramaOptions { optionsPanel }
                        if let scope { ScopePanel(tool: scope, scope: model.scope).frame(maxWidth: .infinity, alignment: .leading) }
                        Spacer(minLength: 0)
                        VStack(spacing: 6) { trouble }.multilineTextAlignment(.center)
                        mergeRow
                    }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    if !handLeft { panoramaColumn }
                }
                .padding(.leading, edges.leading).padding(.trailing, edges.trailing)
            } else {
                VStack(spacing: 12) {
                    top
                    if panoramaOptions { optionsPanel }
                    if let scope { ScopePanel(tool: scope, scope: model.scope).frame(maxWidth: .infinity, alignment: .leading) }
                    Spacer(minLength: 0)
                    VStack(spacing: 12) {
                        VStack(spacing: 6) { trouble }
                            .multilineTextAlignment(.center)
                        panoramaRow(wide: false)
                        mergeRow
                        bottomRow
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.leading, edges.leading + 16).padding(.trailing, edges.trailing + 16)
                .padding(.top, CameraEdges.top(edges)).padding(.bottom, CameraEdges.bottom)
            }
        }
        // A direction taken is felt: the eyes are on the next point.
        .sensoryFeedback(trigger: model.panorama.frames.count) { before, now in now > before ? SensoryFeedback.impact : nil }
    }

    /// What went wrong, and the way back from a camera that stopped.
    @ViewBuilder private var trouble: some View {
        if let lost = model.lost {
            overPicture(Text(lost).font(.caption).foregroundStyle(Color.danger)).identified("photo.lost")
            Button("Start the camera again") { restart() }
                .buttonStyle(ControlButtonStyle(tone: tone, pressed: false, chip: true))
                .identified("photo.restart")
        } else if let problem = (panoramaOn ? model.panorama.problem : nil) ?? model.problem
                    ?? model.last.flatMap({ MergeQueue.shared.failures[$0.folder.lastPathComponent] }) {
            overPicture(Text(problem).font(.caption).foregroundStyle(Color.danger))
        }
    }

    /// Words on a dark ground of their own where they stand over the picture.
    private func overPicture(_ words: some View) -> some View {
        words.padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.ground.opacity(0.8), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
    }

    /// The controls' look: on the panorama's picture, or beside a photo's.
    private var tone: ControlButtonStyle.Tone { panoramaOn ? .overPhoto : .panel }

    /// The last shot, the shutter, and Video, or Done while a panorama is under way.
    private var bottomRow: some View {
        HStack {
            lastShot
            Spacer()
            shutter
            Spacer()
            videoOrDone
        }
        .frame(height: 76)
    }

    /// Video, or Done while a panorama is under way.
    @ViewBuilder private var videoOrDone: some View {
        if panoramaOn, !model.panorama.isEmpty, !model.panorama.surveying {
            Button("Done") { model.finishPanorama() }
                .buttonStyle(ControlButtonStyle(tone: .overPhoto, pressed: false, chip: true))
                .frame(minWidth: 60, minHeight: 60)
                .accessibilityLabel("End the panorama")
                .identified("panorama.done")
                .disabled(model.panorama.taking)
        } else {
            Button { mode = .video } label: {
                Label("Video", systemImage: "video").labelStyle(.iconOnly)
                    .font(.system(size: 20, weight: .medium)).frame(width: 60, height: 60)
            }
            .accessibilityLabel("Video mode")
            .identified("camera.mode.video")
        }
    }

    /// Closes the menus open; true if one was.
    @discardableResult private func closeMenus() -> Bool {
        guard exposureMenu != nil || panoramaOptions || notesOpen else { return false }
        (exposureMenu, panoramaOptions, notesOpen) = (nil, false, false)
        return true
    }

    private func start() {
        (focused, focusing) = (nil, false)
        model.start(threeCameras: series == nil && threeCameras, depth: takesDepth, lens: lens, series: series != nil,
                    panoramaLens: panoramaOn ? CaptureCamera(rawValue: panoramaLens) ?? .main : nil)
    }

    private func restart() {
        model.stop()
        start()
    }

    /// A swipe from the edge, or a tap beside the way back, closes the camera: not while a photo is taken, nor with a
    /// panorama begun, which the phone is being turned for.
    private var leavesEasily: Bool { model.state != .taking && model.state != .exposing && model.panorama.isEmpty }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Label("Close the camera", systemImage: "chevron.backward").labelStyle(.iconOnly)
                .font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
                .shadow(color: .black.opacity(panoramaOn ? 0.6 : 0), radius: 3)
        }
        .identified("camera.close")
    }

    /// Which chips of the top row show their word under the symbol: all, the lit ones, or none.
    enum Words { case all, lit, none }

    /// The top row, under the way back: a panorama's lenses, Panorama, and the chips that go with it.
    private func topRow(words: Words) -> some View {
        HStack(spacing: 8) {
            if panoramaOn { lenses }
            panoramaChip(words: words)
            modeChips(words: words)
        }
    }

    /// Sideways: the three by their signs, the lit one named where there is room.
    private var modeChipsAlone: some View {
        HStack(spacing: 6) { panoramaChip(words: .none); modeChips(words: .none) }
    }

    /// A chip lit is on; a tap again turns it off.
    private func panoramaChip(words: Words) -> some View {
        modeChip("Panorama", symbol: "pano", on: panoramaOn, words: words) { panoramaOn.toggle() }
            .identified("photo.panorama")
    }

    /// The chips beside Panorama. With it lit, one: Options, which opens the panorama's own and the exposure by hand
    /// under the row, two taps deep (Final Cut Camera's menus). Else Three cameras and Depth.
    @ViewBuilder private func modeChips(words: Words) -> some View {
        if panoramaOn {
            modeChip("Options", symbol: "slider.horizontal.3", name: "Panorama options", on: panoramaOptions, words: words) {
                panoramaOptions.toggle()
            }
            .accessibilityValue(optionsLit)
            .identified("photo.panorama.options")
        } else {
            // A bracket or a burst is the main camera's alone: Three cameras is unlit while one is, and tapped is a
            // single photo again with it. It was away then, and the owner could not find it (2026-12-24). Depth goes
            // with either (the owner, 2026-12-24).
            modeChip("Three cameras", symbol: "square.3.layers.3d", on: threeCameras && series == nil, words: words) {
                threeCameras = series != nil || !threeCameras
                seriesChoice = ""
            }
                .identified("photo.threeCameras")
            // Low light takes none, and an option that is unavailable is not shown (the owner, 2026-12-26).
            if series != .lowLight {
                modeChip("Depth", symbol: "cube.transparent", on: depth && lidarSees, words: words) {
                    // With the ultra wide it is out, and lit again brings the main lens back.
                    if !lidarSees { (depth, photoLens) = (true, CaptureCamera.main.rawValue) } else { depth.toggle() }
                    if depth { flashChoice = FlashChoice.off.rawValue }
                }
                    .identified("photo.depth")
            }
        }
    }

    /// A chip of the top row: its symbol over its word, small, in a chip of the others' height (Final Cut Camera's
    /// compact controls); or the symbol alone. Its name is the word, whichever shows.
    private func modeChip(_ title: String, symbol: String, name: String? = nil, on: Bool, words: Words,
                          action: @escaping () -> Void) -> some View {
        let word = words == .all || words == .lit && on
        return Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: symbol).font(.system(size: word ? 15 : Metrics.icon)).accessibilityHidden(true)
                if word { Text(title).font(.caption2) }
            }
            .padding(.horizontal, word ? 0 : 2)
        }
        .buttonStyle(ControlButtonStyle(tone: tone, pressed: on, chip: true))
        // At its own width: the row's HStack would otherwise squeeze one chip to give another its share.
        .fixedSize()
        .accessibilityLabel(name ?? title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Which of the panorama's options are lit, as VoiceOver says them of the closed Options chip.
    private var optionsLit: String {
        let all: [String?] = [hold && !varies ? "Hold" : nil, varies ? "Vary" : nil, auto ? "Auto" : nil, keepFrames ? "Keep frames" : nil,
                              seconds.map { "Shutter " + HandExposure.label(seconds: $0) }, iso.map { "ISO " + HandExposure.label(iso: $0) }]
        let lit = all.compactMap { $0 }
        return lit.isEmpty ? "None lit" : lit.joined(separator: ", ")
    }

    /// Each direction is exposed on its own: asked for, with Hold, and no exposure set by hand.
    private var varies: Bool { hold && vary && seconds == nil && iso == nil }

    /// What Options opens over the picture: the panorama's chips, the exposure by hand, and what a survey planned.
    private var optionsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            optionsRow
            if varies {
                Text("Each direction is exposed for what it sees; the merge evens them out. Focus and white stay the first photo's.")
                    .font(.caption).foregroundStyle(Color.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                    .identified("panorama.varies")
            }
            ExposureControls(seconds: $session.seconds, iso: $session.iso, series: nil, longestFrame: model.longestFrame, takesLong: takesLong, isoRange: model.isoRange,
                             open: $exposureMenu, scope: $session.scope, look: $look, presets: PresetStore.shared.presets)
                .disabled(model.state == .exposing || model.state == .taking)
            if let plan = panoramaPlan {
                Text(plan).font(.caption).foregroundStyle(Color.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                    .identified("panorama.plan")
            }
        }
        .padding(12)
        .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }

    /// A panorama's options, each lit when on: at the row's far end under Options where they fit, else a row to
    /// slide (larger type).
    private var optionsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                optionChips
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { optionChips }
            }
        }
    }

    @ViewBuilder private var optionChips: some View {
        // One or the other (the owner, 2026-12-24): one exposure held for all, or each direction's own; neither, the
        // camera's as it goes. Vary holds the focus and the white itself, and tapped again goes back to Hold.
        chip("Hold", on: hold && !varies) { (hold, vary) = varies ? (true, false) : (!hold, false) }
            .accessibilityLabel("Hold one exposure for all")
            .identified("photo.panorama.hold")
            .disabled(!model.panorama.isEmpty)
        chip("Vary", on: varies) { (hold, vary) = (true, !varies) }
            .accessibilityLabel("Expose each direction on its own")
            .identified("photo.panorama.vary")
            .disabled(!model.panorama.isEmpty || seconds != nil || iso != nil)
        chip("Auto", on: auto) { auto.toggle() }
            .accessibilityLabel("Take frames by themselves")
            .identified("photo.panorama.auto")
        chip("Keep frames", on: keepFrames) { keepFrames.toggle() }
            .accessibilityLabel("Keep the sensor's frames of each direction, for a server")
            .identified("photo.panorama.keepFrames")
            .disabled(!model.panorama.frames.isEmpty)
    }

    /// The panorama's lens, in the top row: each by its factor as Apple's camera writes it (0.5×, 1×, 4×), the lit one
    /// with its whole name under its factor (the owner, 2026-12-23: "if icons or short labels are confusing, focus on
    /// the selected mode and show its whole name"), at every text size. One is always lit. VoiceOver reads the whole name always.
    private var lenses: some View {
        lensRow(panoramaLens, tone: tone, id: "panorama.lens") { panoramaLens = $0.rawValue }
            .disabled(!model.panorama.isEmpty || model.state == .starting)
    }

    /// A photo's lens, on the foot of the picture as Apple's camera has it (the owner, 2026-12-24: "I don't see a way to
    /// change which camera takes the capture in the standard capture mode"), a bracket's and a burst's too. Not with Three
    /// cameras, which are all of them.
    private var photoLenses: some View {
        lensRow(lens.rawValue, tone: sideways ? .panel : .overPhoto, id: "photo.lens", front: true) { chosen in
            photoLens = chosen.rawValue
        }
        .disabled(model.state != .ready)
    }

    /// In a row; sideways, one over the other.
    private func lensRow(_ chosen: String, tone: ControlButtonStyle.Tone, id: String, front: Bool = false, pick: @escaping (CaptureCamera) -> Void) -> some View {
        (sideways ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 4))) {
            ForEach([CaptureCamera.ultraWide, .main, .telephoto] + (front && CaptureCamera.shown.contains(.front) ? [.front] : [])) { lens in
                let on = chosen == lens.rawValue
                Button {
                    pick(lens)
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
                    // Narrower than the other chips, as Apple's camera's lens buttons are: 6 points a side.
                    .padding(.horizontal, 6)
                    .fixedSize()
                    // One over the other, all of one width: the shutter beside them stays where it is.
                    .frame(minWidth: sideways ? 58 : nil)
                }
                .buttonStyle(ControlButtonStyle(tone: tone, pressed: on))
                // At its own width: the row's HStack would otherwise squeeze the lit chip's name.
                .fixedSize()
                .accessibilityLabel("The \(lens.label) lens")
                .accessibilityAddTraits(on ? .isSelected : [])
                .identified("\(id).\(lens.rawValue)")
            }
        }
    }

    /// What the panorama asks for now, in a word or two.
    private var panoramaStatus: String {
        let p = model.panorama
        if p.surveying { return "Sweep over the scene" }
        // The last one's directions still being merged and written after Done.
        if p.frames.isEmpty { return p.writing > 0 ? "Saving \(p.writing)" : "Take your subject first" }
        if let points = p.points, points.taken.count > 1, points.open.isEmpty { return "All \(points.taken.count) taken" }
        // Of how many, where a survey said what the panorama holds; without one the points go all the way round.
        if p.plan?.extent != nil, let points = p.points { return "\(points.taken.count) of \(points.taken.count + points.open.count)" }
        return framesTaken
    }

    private var framesTaken: String {
        let n = model.panorama.frames.count
        return "\(n) frame\(n == 1 ? "" : "s")"
    }

    /// The same as VoiceOver says it, in full.
    private var panoramaSpoken: String {
        let p = model.panorama
        if p.surveying { return "Sweep the phone over everything the panorama should hold, then end the survey" }
        if p.frames.isEmpty {
            return (p.writing > 0 ? "Saving the last panorama, \(p.writing) to go. " : "")
                + "Take a photo of your subject first: the others keep its focus" + (hold && !varies && p.plan == nil ? " and its exposure" : "")
        }
        var line = framesTaken
        if let points = p.points, points.taken.count + points.open.count > 1 {
            line += ", \(points.taken.count) of \(points.taken.count + points.open.count) points"
            if !points.holes.isEmpty { line += ", \(points.holes.count) left out between them: the dot leads back" }
        }
        if auto { line += "; bring the dot into the ring" }
        if p.writing > 0 { line += "; saving \(p.writing)" }
        return line
    }

    /// What the survey planned, in a line.
    private var panoramaPlan: String? {
        guard let plan = model.panorama.plan else { return nil }
        // Its exposure is not used where each direction has its own, nor is what it says of it.
        if varies { return String(format: "%.1f stops of scene", plan.sceneStops) }
        return HandExposure.label(seconds: plan.exposureSeconds)
            + String(format: " at ISO %.0f, %d frame%@ a direction, %.1f stops of scene", plan.iso, plan.burst, plan.burst == 1 ? "" : "s", plan.sceneStops)
            + (plan.notes.isEmpty ? "" : "; " + plan.notes.joined(separator: "; "))
    }

    /// A panorama's controls held sideways: the lenses over Panorama and Options, what it asks for, the shutter.
    private var panoramaColumn: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) { panoramaChip(words: .all); modeChips(words: .all) }
            Spacer(minLength: 0)
            panoramaRow(wide: true)
            // The lens is one for all of it: gone once there is a frame.
            shutterColumn(lenses: model.panorama.isEmpty ? AnyView(lenses) : nil)
        }
        .padding(.top, 12).padding(.bottom, CameraEdges.bottom)
        .frame(width: Self.columnWidth)
    }

    /// Over the shutter: what the panorama asks for, under the frames taken once there are some ("a small dark squircle
    /// just above the camera button with the scaled-down set of images", the owner, 2026-12-24), and the survey before
    /// its first photo.
    private func panoramaRow(wide: Bool) -> some View {
        let taken = !model.panorama.frames.isEmpty
        return (wide ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))) {
            VStack(spacing: 5) {
                if taken { PanoramaMap(model: model.panorama) }
                Text(panoramaStatus)
                    .font((taken ? Font.caption : .subheadline).weight(.medium).monospacedDigit())
                    .accessibilityLabel(panoramaSpoken)
                    .identified("panorama.status")
            }
            .padding(.horizontal, taken ? PanoramaMap.margin : 14).padding(.vertical, PanoramaMap.margin)
            .frame(minWidth: taken ? 72 : nil)
            .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            if model.panorama.frames.isEmpty, model.panorama.plan == nil || model.panorama.surveying {
                Button(model.panorama.surveying ? "End survey" : "Survey") { model.panoramaSurvey(vary: varies) }
                    .buttonStyle(ControlButtonStyle(tone: .overPhoto, pressed: model.panorama.surveying, chip: true))
                    .accessibilityLabel(model.panorama.surveying ? "End the survey and hold what it found" : "Survey the scene before the first photo")
                    .identified("panorama.survey")
                    .disabled(model.state != .ready)
            }
        }
    }

    /// Merging the last shot's frames, when it has several.
    @ViewBuilder private var mergeRow: some View {
        if let what = model.merging {
            HStack(spacing: 8) {
                ProgressView(value: model.mergeShare).tint(Color.fg).frame(width: 120)
                Text(what + "…").font(.footnote).foregroundStyle(Color.fg2)
            }
            .accessibilityElement(children: .combine)
            .identified("photo.merging")
        } else if let last = model.last, MergeQueue.shared.has(last.folder) {
            HStack(spacing: 8) {
                ProgressView(value: MergeQueue.shared.share(last.folder) ?? 0).tint(Color.fg).frame(width: 80)
                Text(MergeQueue.shared.holds ? "Merges once you close the camera" : "Merging, you can go on").font(.footnote).foregroundStyle(Color.fg2)
            }
            .accessibilityElement(children: .combine)
            .identified("photo.merging.behind")
        } else if let last = model.last, model.panorama.isEmpty, last.mergeable {
            HStack(spacing: 8) {
                Button(Self.mergeTitle(last.kind)) { merge() }
                    .buttonStyle(ControlButtonStyle(tone: tone, pressed: false, chip: true))
                    .identified("photo.merge")
                if last.kind == .panorama, !last.choices.isEmpty {
                    Menu("Merge as…") { ProjectionItems(choices: last.choices, automatic: true) { merge(as: $0) } }
                        .menuStyle(.button)
                        .buttonStyle(ControlButtonStyle(tone: tone, pressed: false, chip: true))
                        .accessibilityLabel("Merge the panorama as a flat picture, a cylinder or a sphere")
                        .identified("photo.merge.as")
                }
            }
        }
    }

    private func merge(as projection: Projection? = nil) {
        // The camera off while the phone merges: the screen stays on, the camera doesn't (the owner, 2026-12-19).
        model.stop()
        merging = true
        model.merge(as: projection)
    }

    private static func mergeTitle(_ kind: PhotoModel.LastShot.Kind) -> String {
        switch kind {
        case .panorama: "Merge the panorama"
        case .bracket: "Merge the bracket"
        case .burst: "Merge the burst"
        case .lowLight: "Merge the low light photo"
        case .print: "Merge the printed photo"
        case .cameras, .single: "Merge the three cameras"
        }
    }

    /// In the picture: the frames taken and the sphere's points where they are in the world, a ring in the middle, the
    /// next point's dot to bring into it (PhotoPanorama.swift), and under the ring why a direction is not taken yet.
    @ViewBuilder private var aim: some View {
        if panoramaOn {
            PanoramaPoints(model: model.panorama) { point, size in
                #if targetEnvironment(simulator)
                // The stand-in's frames stand upright turned a quarter clockwise: the sensor's rows run down the picture,
                // a 3:4 one, all of it in view.
                let wide = min(size.width, size.height * 3 / 4), high = wide * 4 / 3
                return CGPoint(x: size.width / 2 + (0.5 - point.y) * wide, y: size.height / 2 + (point.x - 0.5) * high)
                #else
                return model.layer?.layerPointConverted(fromCaptureDevicePoint: point)
                #endif
            }
            // Close by, how the phone is turned matters more than anything the merge can do.
            if let words = model.panorama.waiting?.words ?? (model.panorama.isClose && model.panorama.frames.count == 1 ? "Close: turn the phone, don’t move it" : nil) {
                Text(words)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                    .offset(y: 52)
                    .allowsHitTesting(false)
                    .identified("panorama.waiting")
            }
        }
    }

    private var picture: some View {
        ZStack {
            Color.black
            if model.layer != nil || model.before != nil {
                PhotoPreview(layer: model.layer, colour: model.inPhotoFormat ? nil : model.colour, turned: model.turned, mirrored: model.mirrored,
                             before: model.before, press: press) { p in
                    // With a menu open the tap closes it, and focuses nothing.
                    if closeMenus() { return }
                    if model.focus(atLayerPoint: p) {
                        focused = .init(point: p)
                        (focusing, focusTaps) = (true, focusTaps + 1)
                        if compensates { (compensating, exposureTaps) = (true, exposureTaps + 1) }
                    }
                }
                .onChange(of: look) { model.showLook() }
                if let focused { FocusMark(place: focused) { self.focused = nil }.id(focused.id) }
            }
            #if targetEnvironment(simulator)
            // No lens to move: the slider all the same.
            Color.clear.contentShape(Rectangle()).onTapGesture {
                guard !closeMenus() else { return }
                (focusing, focusTaps) = (true, focusTaps + 1)
                if compensates { (compensating, exposureTaps) = (true, exposureTaps + 1) }
            }
            if let thumb = model.thumbnail {
                Image(uiImage: thumb).resizable().scaledToFit().opacity(0.6).allowsHitTesting(false)
                    .accessibilityLabel("The last shot")
            } else {
                Text(panoramaOn ? "This simulator has no camera: the shutter takes a made-up world, turning a step each frame."
                     : "This simulator has no camera: the shutter takes a made-up chart.")
                    .font(.subheadline).foregroundStyle(Color.fg2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6).padding(16).allowsHitTesting(false)
            }
            #endif
            if focusing, exposureMenu == nil, !panoramaOptions, model.panorama.frames.isEmpty {
                focusSlider.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: AppSettings.shared.hand == .left ? .leading : .trailing)
            }
            if compensating, compensates, exposureMenu == nil {
                ExposureSlider(bias: session.bias, tap: exposureTaps, set: { v in
                    model.setBias(v)
                    // The focus came with the same tap: it stays as long.
                    if focusing { focusTaps += 1 }
                }, gone: { compensating = false })
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: AppSettings.shared.hand == .left ? .trailing : .leading)
            }
            if horizon, !panoramaOn, model.state == .ready || model.state == .taking || model.before != nil { HorizonView(front: lens == .front) }
            switch model.state {
            case .starting: StartingCamera()
            case .failed(let why): Text(why).font(.subheadline).foregroundStyle(Color.danger).multilineTextAlignment(.center).padding(16)
            case .taking:
                if model.seriesOf > 0 {
                    // A bracket or a burst: the frames so far, then those written. Low light: to hold still, at once.
                    VStack {
                        Spacer()
                        Text(model.holdingStill ? "Hold still · \(model.seriesWritten) of \(model.seriesOf)"
                             : "\(model.seriesTaken) of \(model.seriesOf) frames"
                             + (model.seriesTaken >= model.seriesOf ? ", \(model.seriesWritten) saved" : ""))
                            .font(.footnote.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                            .identified("photo.frames")
                    }
                    .padding(10)
                }
            case .exposing:
                if let sum = model.stackShown(mirrored: lens == .front) {
                    Image(uiImage: sum).resizable().scaledToFit().accessibilityLabel("The long exposure so far")
                }
                VStack {
                    Spacer()
                    Text(String(format: "%.1f s of %@ · %d frame%@", model.exposingShare * model.exposingSeconds,
                                HandExposure.label(seconds: model.exposingSeconds), model.exposingFrames, model.exposingFrames == 1 ? "" : "s"))
                        .font(.footnote.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                        .identified("photo.exposing")
                }
                .padding(10)
            case .ready: EmptyView()
            }
            aim
        }
    }

    /// At the thumb's edge of the picture, after a tap that focused.
    private var focusSlider: some View {
        FocusSlider(lens: model.handLens ?? model.lensNow.position, locked: model.focusLocked, nearest: model.lensNow.nearest, tap: focusTaps,
                    set: { model.focus(lens: $0) }, auto: { model.focus(lens: nil) }, lock: { model.lockFocus() }, gone: { focusing = false })
            .padding(8)
            .task {
                while !Task.isCancelled {
                    model.readLens()
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
    }

    /// The shutter, by its button on the screen or on the phone: as the one on the screen stands, so does the other.
    private func press() {
        if model.state == .exposing || model.holdingStill { return model.stopExposure() }
        guard model.state == .ready, !model.panorama.taking, model.merging == nil else { return }
        closeMenus()
        if panoramaOn {
            model.panoramaShutter(hold: hold, vary: vary, keep: keepFrames)
        } else {
            model.shutter(threeCameras: threeCameras, depth: takesDepth, lens: lens, series: series)
        }
    }

    @ViewBuilder private var shutter: some View {
        if model.state == .exposing {
            // A long exposure: the shutter stops it short, keeping what was added.
            Button { model.stopExposure() } label: {
                ZStack {
                    Circle().trim(from: 0, to: model.exposingShare).stroke(Color.fg, lineWidth: 3).rotationEffect(.degrees(-90))
                        .frame(width: 76, height: 76)
                    RoundedRectangle(cornerRadius: Metrics.photoRadius).fill(Color.danger).frame(width: 28, height: 28)
                }
            }
            .accessibilityLabel("Stop the long exposure")
            .identified("camera.shutter")
        } else if model.holdingStill {
            // Low light: the shutter ends it early, with the frames there are.
            Button { model.stopExposure() } label: {
                ZStack {
                    Circle().trim(from: 0, to: Double(model.seriesWritten) / Double(max(model.seriesOf, 1))).stroke(Color.fg, lineWidth: 3).rotationEffect(.degrees(-90))
                        .frame(width: 76, height: 76)
                    RoundedRectangle(cornerRadius: Metrics.photoRadius).fill(Color.danger).frame(width: 28, height: 28)
                }
            }
            .accessibilityLabel("Stop, and keep the photos so far")
            .identified("camera.shutter")
        } else {
            Button { press() } label: {
                Circle().fill(Color.fg).frame(width: 64, height: 64)
                    .overlay(Circle().stroke(Color.fg, lineWidth: 3).padding(-6))
                    .shadow(color: .black.opacity(panoramaOn ? 0.35 : 0), radius: 4)
                    .opacity(model.state == .ready && !model.panorama.taking ? 1 : 0.4)
                    // At work, on the button itself and not over the picture (the owner, 2027-01-02: "The wait would feel less long if the
                    // shutter button was animated instead of the spinning in the centre of the screen").
                    .overlay { if model.state == .taking { ShutterAtWork() } }
            }
            .disabled(model.state != .ready || model.panorama.taking || model.merging != nil)
            .accessibilityLabel(panoramaOn ? "Take a panorama's frame" : long ? "Take a long exposure"
                                : series == .bracket ? "Take an HDR bracket" : series == .burst ? "Take a burst"
                                : series == .lowLight ? "Take a low light photo" : "Take a photo")
            .identified("camera.shutter")
        }
    }

    @ViewBuilder private var lastShot: some View {
        if let last = model.last {
            Button { edit(last.edit) } label: {
                Group {
                    if let thumb = model.thumbnail {
                        Image(uiImage: thumb).resizable().scaledToFill()
                    } else {
                        Color.raised
                    }
                }
                .frame(width: 60, height: 60)
                .overlay {
                    // Its merge under way, the camera free meanwhile.
                    if MergeQueue.shared.has(last.folder) {
                        ZStack {
                            Color.black.opacity(0.45)
                            Circle().stroke(Color.white.opacity(0.3), lineWidth: 3).frame(width: 30, height: 30)
                            Circle().trim(from: 0, to: max(0.03, MergeQueue.shared.share(last.folder) ?? 0))
                                .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                                .frame(width: 30, height: 30)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).stroke(Color.line))
            }
            .accessibilityLabel(last.merged ? "Open the merged photo" : "Open the last photo")
            .accessibilityValue(MergeQueue.shared.has(last.folder) ? "Merging" : "")
            .identified("photo.last")
        } else {
            Color.clear.frame(width: 60, height: 60)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.horizontal, 10) }
            .buttonStyle(ControlButtonStyle(tone: .panel, pressed: on, chip: true)) // the app's (Capture has one too)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Where a tap focused: a square closing on the place, then gone (the owner, 2026-12-24: "visual confirmation that
/// pressing the display has selected this point").
private struct FocusMark: View {
    struct Place: Equatable {
        let id = UUID()
        let point: CGPoint
    }

    let place: Place
    let gone: () -> Void
    @State private var settled = false

    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
            .stroke(Color.pick, lineWidth: 2)
            .frame(width: 76, height: 76)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .scaleEffect(settled ? 1 : 1.4)
            .opacity(settled ? 1 : 0.4)
            .position(place.point)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sensoryFeedback(.selection, trigger: settled)
            .task {
                withAnimation(.easeOut(duration: 0.2)) { settled = true }
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                gone()
            }
    }
}

/// The shutter while its photo is taken, with its depth: the button presses in and a light goes round it.
private struct ShutterAtWork: View {
    @State private var round = false
    @State private var pressed = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Circle().fill(Color.fg).frame(width: 64, height: 64).scaleEffect(pressed ? 0.8 : 1)
            Circle().trim(from: 0, to: 0.28).stroke(Color.fg, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .frame(width: 76, height: 76).rotationEffect(.degrees(round ? 270 : -90))
        }
        .onAppear {
            withAnimation(.spring(duration: 0.2)) { pressed = true }
            if !still { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { round = true } }
        }
        .accessibilityHidden(true)
    }
}

/// "Starting the camera…", once that has taken a moment: a lens is changed in half a second, where the words only flashed.
private struct StartingCamera: View {
    @State private var late = false

    var body: some View {
        ProgressView("Starting the camera…").tint(Color.fg).foregroundStyle(Color.fg)
            .opacity(late ? 1 : 0)
            .accessibilityHidden(!late)
            .task {
                try? await Task.sleep(for: .seconds(0.8))
                if !Task.isCancelled { late = true }
            }
    }
}

/// A closed camera's picture: its colour layer with the last frame on it, and how that lay.
struct PictureBefore {
    let layer: CALayer
    let turned: CGFloat
    let mirrored: Bool
}

/// The camera's picture: its preview layer, a tap focusing and exposing there.
private struct PhotoPreview: UIViewRepresentable {
    /// None while a camera opens and the last one's picture stands in.
    let layer: AVCaptureVideoPreviewLayer?
    /// The same frames in colour, drawn over it where it shows them, turned as it turns them.
    let colour: CALayer?
    let turned: CGFloat
    /// The front camera's: the colour picture as a mirror shows it, as the preview under it is.
    var mirrored = false
    /// The last camera's picture, over both and softened until it is gone.
    var before: PictureBefore?
    /// Camera Control or a volume button pressed: the shutter.
    let press: () -> Void
    let tap: (CGPoint) -> Void

    final class Host: UIView {
        var shown: AVCaptureVideoPreviewLayer?
        var colour: CALayer?
        var turned: CGFloat = 90
        var mirrored = false
        private(set) var before: PictureBefore?
        private var veil: UIVisualEffectView?
        var tap: ((CGPoint) -> Void)?
        var press: (() -> Void)?

        /// The last camera's picture, or none: then it fades from what is under it.
        func cover(with new: PictureBefore?) {
            guard new?.layer !== before?.layer else { return }
            let (old, over) = (before?.layer, veil)
            (before, veil) = (new, nil)
            if let new {
                old?.removeFromSuperlayer()
                over?.removeFromSuperview()
                // Where it was, if it is this view's still: a layer moved may lose what is on it.
                if new.layer.superlayer !== layer { layer.addSublayer(new.layer) }
                let v = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
                v.isUserInteractionEnabled = false
                v.frame = bounds
                addSubview(v)
                veil = v
                return
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            CATransaction.setCompletionBlock { old?.removeFromSuperlayer() }
            old?.opacity = 0
            CATransaction.commit()
            UIView.animate(withDuration: 0.15) { over?.alpha = 0 } completion: { _ in over?.removeFromSuperview() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            shown?.frame = bounds
            veil?.frame = bounds
            if let before { lay(before.layer, turned: before.turned, mirrored: before.mirrored) }
            if let colour { lay(colour, turned: turned, mirrored: mirrored) }
        }

        private func lay(_ colour: CALayer, turned: CGFloat, mirrored: Bool) {
            guard colour.superlayer === layer else { return }
            // The whole frame in the view, as the preview under it fits it: 4224 × 3024, a little longer than 4:3; the
            // front camera's frames stand, 3024 × 4224, and are not turned (the colour layer says its frames' shape once
            // it has one, and asks for this layout then: StillMonitor).
            let side = Int(turned.rounded()) % 180 != 0
            var frame = CGSize(width: 4224, height: 3024)
            if let drawn = (colour as? CAMetalLayer)?.drawableSize, drawn.width > 0, drawn.height > 0 { frame = drawn }
            let shape = side ? CGSize(width: frame.height, height: frame.width) : frame
            let r = AVMakeRect(aspectRatio: shape, insideRect: bounds)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            colour.bounds = CGRect(x: 0, y: 0, width: side ? r.height : r.width, height: side ? r.width : r.height)
            colour.position = CGPoint(x: r.midX, y: r.midY)
            // Mirrored on the screen: left for right after the turn.
            let turn = CGAffineTransform(rotationAngle: turned * .pi / 180)
            colour.setAffineTransform(mirrored ? turn.concatenating(CGAffineTransform(scaleX: -1, y: 1)) : turn)
            CATransaction.commit()
        }

        @objc func tapped(_ g: UITapGestureRecognizer) { tap?(g.location(in: self)) }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(Host.tapped(_:))))
        v.shutterButtons { [weak v] in v?.press?() }
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        (v.tap, v.press) = (tap, press)
        if v.shown !== layer {
            v.shown?.removeFromSuperlayer()
            v.shown = layer
            if let layer {
                v.layer.insertSublayer(layer, at: 0)
                layer.frame = v.bounds
            }
        }
        if v.colour !== colour {
            // The picture that stands in for the next camera's stays.
            if v.colour !== before?.layer { v.colour?.removeFromSuperlayer() }
            if let colour {
                if let layer { v.layer.insertSublayer(colour, above: layer) } else { v.layer.insertSublayer(colour, at: 0) }
            }
            v.colour = colour
        }
        v.cover(with: before)
        (v.turned, v.mirrored) = (turned, mirrored)
        v.setNeedsLayout()
    }
}
