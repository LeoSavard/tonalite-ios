// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode (docs/PHOTO-MODE.md). It has no web counterpart. The shutter keeps the sensor's whole mosaic as a DNG
// (Capture's StillCamera, Still's ShotWriter): with Depth, the LiDAR's map inside it; with Three cameras, the ultra
// wide's and telephoto's frames of the same moment beside it. A shot is a folder under Documents/Shots, which the
// Files app shows; the thumbnail opens the main camera's DNG in the editor. With HDR or Burst lit, the shutter takes
// a bracket or a burst of the main camera's frames, merged at once into one DNG beside them, which the thumbnail then
// opens ("Brackets and bursts"). The simulator, which has no camera, takes a made-up chart instead (Still's
// TestChart), so that dev/crawl walks photo mode to the editor.

import AVFoundation
import BackgroundTasks
import Capture
import ImageIO
import Metal
import MetalKernels
import PhotoMerge
import RawDecode
import RawIngest
import Stitch
import Still
import SwiftUI

/// Photo mode's choices, kept in the app's defaults.
enum PhotoOptions {
    static let threeCamerasKey = "photo.threeCameras"
    static let depthKey = "photo.depth"
    /// The series the shutter takes: `bracket` (HDR), `burst`, or none.
    static let seriesKey = "photo.series"
}

@MainActor
@Observable
final class PhotoModel {
    enum State: Equatable { case starting, ready, taking, exposing, failed(String) }

    struct LastShot {
        enum Kind { case single, cameras, panorama, bracket, burst }
        let folder: URL
        /// What the thumbnail opens in the editor: the main camera's DNG, a panorama's first frame, a bracket's
        /// frame at the shot's own exposure, a burst's first, or the merge.
        var edit: URL
        let kind: Kind
        var merged = false
        /// Frames of several cameras, a panorama's, a bracket's or a burst's, not merged yet.
        var mergeable: Bool { kind != .single && !merged }

        init(folder: URL, shot: Shot) {
            self.folder = folder
            edit = folder.appendingPathComponent(shot.cameras.first { $0.name == "main" }?.file ?? shot.cameras[0].file)
            switch shot.series {
            case .bracket: kind = .bracket
            case .burst: kind = .burst
            case nil: kind = shot.cameras.count > 1 ? .cameras : .single
            }
        }

        init(panorama folder: URL, first: URL, frames: Int) {
            (self.folder, edit, kind) = (folder, first, frames > 1 ? .panorama : .single)
        }
    }

    var state = State.starting
    var layer: AVCaptureVideoPreviewLayer?
    /// What runs: the cameras and how the depth is taken.
    var summary = ""
    /// What the camera could not do, and why.
    var notes: [String] = []
    var last: LastShot?
    var thumbnail: UIImage?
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
    var stackPicture: UIImage?
    /// A bracket or a burst under way: its frames taken and written so far, of how many (0: none under way).
    var seriesTaken = 0
    var seriesWritten = 0
    var seriesOf = 0
    /// The guided panorama, when a lens is open for one.
    let panorama = PanoramaModel()
    /// A merge under way: what it does, and its share done.
    var merging: String?
    var mergeShare = 0.0
    private let stopFlag = StopFlag()
    /// The exposure by hand, applied again when the camera opens.
    private var hand: (seconds: Double?, iso: Float?) = (nil, nil)
    private var camera: StillCamera?
    #if !targetEnvironment(simulator)
    /// The picture in colour, over the camera's own preview (Capture's StillMonitor).
    private var monitor: StillMonitor?
    #endif
    /// Its layer, once it is there, and how the preview turns the sensor's frames, in degrees.
    private(set) var colour: CALayer?
    private(set) var turned: CGFloat = 90
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?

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

    /// Opens the camera: with `panoramaLens`, that lens alone for a panorama.
    func start(threeCameras: Bool, depth: Bool, panoramaLens: CaptureCamera? = nil) {
        state = .starting
        notes = []
        lost = nil
        #if targetEnvironment(simulator)
        if let lens = panoramaLens {
            summary = "Stand-in camera: a made-up world all around, the \(lens.label) lens"
            panorama.open(lens: lens, fieldOfView: 65, size: (640, 480))
        } else {
            summary = "Stand-in camera: a made-up chart" + (threeCameras ? ", three cameras" : "") + (depth ? ", with depth" : "")
        }
        state = .ready
        #else
        // Not a closure made here: it would be the main actor's, and the camera calls it from its own queue.
        let options = panoramaLens.map { StillCamera.Options(threeCameras: false, depth: false, lens: $0) }
            ?? .init(threeCameras: threeCameras, depth: depth)
        let cam = StillCamera(options: options, say: PhotoModel.log)
        cam.onLost = Self.lostHandler(self, cam)
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try cam.open() }.value
                camera = cam
                let layer = cam.previewLayer()
                // The whole frame, a panorama's too: as wide as the screen, nothing of it cut off.
                layer.videoGravity = .resizeAspect
                if let device = cam.shownDevice {
                    let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
                    rotation = r
                    turned = r.videoRotationAngleForHorizonLevelPreview
                    layer.connection?.videoRotationAngle = turned
                    rotationWatch = r.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] r, _ in
                        let angle = r.videoRotationAngleForHorizonLevelPreview
                        Task { @MainActor in
                            self?.layer?.connection?.videoRotationAngle = angle
                            self?.turned = angle
                        }
                    }
                }
                self.layer = layer
                let names = cam.cameras.map(\.label).joined(separator: ", ")
                summary = names + (cam.depthWay == .none ? "" : ", depth " + Self.depthLabel(cam.depthWay))
                notes = cam.notes
                longestFrame = cam.longestFrame
                isoRange = cam.isoRange
                if let lens = panoramaLens {
                    summary = "Panorama, the \(lens.label) lens"
                    panorama.open(lens: lens, fieldOfView: cam.fieldOfView, size: cam.frameSize, camera: cam)
                }
                state = .ready
                if hand.seconds != nil || hand.iso != nil { expose(seconds: hand.seconds, iso: hand.iso) }
                // The picture in colour, once its kernels are ready; until then the camera's own shows. Off: on the
                // owner's phone it covered the camera with black (2026-12-24). `-photo.colour YES` turns it on to test.
                guard UserDefaults.standard.bool(forKey: "photo.colour") else { return }
                let m = await Task.detached(priority: .userInitiated) { StillMonitor() }.value
                if let m, camera === cam {
                    monitor = m
                    colour = m.layer
                    Self.draw(cam, on: m)
                }
            } catch {
                state = .failed((error as NSError).localizedDescription)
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

    #if !targetEnvironment(simulator)
    /// The camera's frames to the monitor, on the frames' queue (made here for the reason `say` is).
    nonisolated private static func draw(_ cam: StillCamera, on m: StillMonitor) { cam.show { m.draw($0) } }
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

    func stop() {
        if !panorama.isEmpty { finishPanorama() }
        panorama.close()
        rotationWatch = nil
        rotation = nil
        layer = nil
        colour = nil
        #if !targetEnvironment(simulator)
        monitor?.end()
        monitor = nil
        #endif
        guard let cam = camera else { return }
        camera = nil
        cam.show(nil)
        Task.detached { cam.close() }
    }

    /// The exposure by hand (nil and nil: the camera's own), shown in the picture as it is set.
    func expose(seconds: Double?, iso: Float?) {
        hand = (seconds, iso)
        guard let cam = camera else { return }
        Task.detached { cam.expose(seconds: seconds, iso: iso) }
    }

    /// The shutter. With `series`, a bracket or a burst of the main camera's frames, merged at once.
    func shutter(threeCameras: Bool, depth: Bool, series: Shot.Series? = nil) {
        if let s = hand.seconds, s > longestFrame * 1.01 {
            longExposure(seconds: s, iso: hand.iso)
            return
        }
        if let series {
            takeSeries(series)
            return
        }
        guard state == .ready else { return }
        state = .taking
        problem = nil
        let date = Date()
        let folder = Self.newFolder(date)
        #if targetEnvironment(simulator)
        let work: @Sendable () throws -> Shot = {
            try TestChart.shot(into: folder, date: date, threeCameras: threeCameras, depth: depth)
        }
        #else
        guard let cam = camera else { return }
        let work: @Sendable () throws -> Shot = { try cam.take(into: folder, date: date) }
        #endif
        Task {
            do {
                let shot = try await Task.detached(priority: .userInitiated, operation: work).value
                let taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("shot: \(folder.lastPathComponent), " + shot.cameras.map(\.name).joined(separator: ", ")
                                 + (shot.depth == nil ? "" : ", depth") + (shot.notes.isEmpty ? "" : "; " + shot.notes.joined(separator: "; ")))
                thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
            } catch {
                problem = (error as NSError).localizedDescription
                try? FileManager.default.removeItem(at: folder)
            }
            #if !targetEnvironment(simulator)
            if let why = cam.lost { lost = why }
            #endif
            state = .ready
        }
    }

    // MARK: Brackets and bursts

    /// A bracket or a burst (Still's Bracketing): the main camera's frames into one folder, then their merge beside
    /// them, which the thumbnail opens. Should the merge fail, the frames stay, to be merged again.
    private func takeSeries(_ kind: Shot.Series) {
        guard state == .ready, merging == nil else { return }
        state = .taking
        problem = nil
        (seriesTaken, seriesWritten, seriesOf) = (0, 0, kind == .bracket ? Bracketing.steps.count : Bracketing.burstFrames)
        let date = Date()
        let folder = Self.newFolder(date, kind: kind.rawValue)
        let progress = Self.seriesProgress(self)
        #if targetEnvironment(simulator)
        let work: @Sendable () throws -> Shot = { try TestChart.series(kind, into: folder, date: date, progress: progress) }
        #else
        guard let cam = camera else {
            (state, seriesOf) = (.ready, 0)
            return
        }
        let work: @Sendable () throws -> Shot = { try cam.series(kind, into: folder, date: date, progress: progress) }
        #endif
        Task {
            var taken: LastShot?
            do {
                let shot = try await Task.detached(priority: .userInitiated, operation: work).value
                taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("\(kind.rawValue): \(folder.lastPathComponent), \(shot.frames?.count ?? 0) frames"
                                 + (shot.notes.isEmpty ? "" : "; " + shot.notes.joined(separator: "; ")))
            } catch {
                problem = (error as NSError).localizedDescription
                try? FileManager.default.removeItem(at: folder)
            }
            seriesOf = 0
            state = .ready
            guard let taken else { return }
            thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
            if last?.folder == folder { merge() }
        }
    }

    /// A series' progress into the model, from the camera's queue (made here for the reason `progress` is).
    nonisolated private static func seriesProgress(_ model: PhotoModel) -> @Sendable (Int, Int, Int) -> Void {
        { [weak model] taken, written, of in
            Task { @MainActor in
                // Only forward: what the camera says from two queues may come out of order.
                guard let model, model.seriesOf == of, taken + written >= model.seriesTaken + model.seriesWritten else { return }
                (model.seriesTaken, model.seriesWritten) = (taken, written)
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
        let cam = camera
        Task {
            guard let folder = await panorama.finish(camera: cam), let pano = try? Panorama.read(folder), let first = pano.frames.first else { return }
            let taken = LastShot(panorama: folder, first: folder.appendingPathComponent(first.file), frames: pano.frames.count)
            last = taken
            Takes.shared.say("panorama: \(folder.lastPathComponent), \(pano.frames.count) frames, \(pano.lens)"
                             + (pano.exposureHeld ? ", exposure held" : ""))
            thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
        }
    }

    /// Merges the last shot's frames (three cameras', a panorama's, a bracket's or a burst's) into one linear DNG
    /// beside them (Stitch; PhotoMerge for a bracket or a burst). In a continued processing task where the system
    /// gives one, so that it goes on when the app leaves the screen: with the GPU in the background on the devices
    /// that have it there, else without (the develop then runs on the processor while the app is away).
    func merge() {
        guard let taken = last, taken.mergeable, merging == nil else { return }
        merging = "Merging"
        mergeShare = 0
        problem = nil
        let folder = taken.folder, kind = taken.kind
        for gpu in BGTaskScheduler.supportedResources.contains(.gpu) ? [true, false] : [false] {
            let id = "\(Bundle.main.bundleIdentifier ?? "com.leosavard.tonalite").merge.\(UUID().uuidString.prefix(8))"
            // The handler is this main-actor type's closure: iOS must call it on the main queue (`using: .main`). With
            // `nil` it ran on a background queue and Swift 6's isolation check stopped the app the moment a task began
            // (TestFlight 0.2.4, 2026-12-23: a crash on pressing Merge after a panorama; EXC_BREAKPOINT in
            // dispatch_assert_queue under BGTaskScheduler._runTask). The work itself still runs in its own Task.
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                guard let continued = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let box = MergeTask(continued)
                Task { @MainActor in
                    let ok = await self?.runMerge(folder: folder, kind: kind, task: box) ?? false
                    box.task.setTaskCompleted(success: ok)
                }
            }
            guard registered else {
                Takes.shared.say("merge: the Info.plist does not permit \(id): merging while the app is open")
                break
            }
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: Self.workingTitle(kind), subtitle: "Starting")
            request.strategy = .fail
            if gpu { request.requiredResources = .gpu }
            do {
                try BGTaskScheduler.shared.submit(request)
                Takes.shared.say("merge: in a continued processing task, \(gpu ? "with" : "without") the GPU in the background")
                return
            } catch {
                Takes.shared.say("merge: no continued processing task\(gpu ? " with the GPU" : "") (\(error))")
            }
        }
        Task { _ = await runMerge(folder: folder, kind: kind, task: nil) }
    }

    /// The merge itself; true when it made its DNG.
    private func runMerge(folder: URL, kind: LastShot.Kind, task: MergeTask?) async -> Bool {
        let shown = Self.mergeProgress(self)
        task?.task.progress.totalUnitCount = 1000
        task?.task.expirationHandler = { Takes.shared.say("merge: the system stopped the background task") }
        let progress: @Sendable (String, Double) -> Void = { what, share in
            shown(what, share)
            guard let task else { return }
            task.task.progress.completedUnitCount = Int64(share * 1000)
            task.task.updateTitle(task.task.title, subtitle: what)
        }
        defer { merging = nil }
        do {
            let out = try await Task.detached(priority: .userInitiated) {
                switch kind {
                case .panorama: try Merge.panorama(folder, ingest: PanoramaIngest.make(), progress: progress)
                case .bracket, .burst: try PhotoMerge.series(folder, progress: progress)
                case .cameras, .single: try Merge.shot(folder, ingest: PanoramaIngest.make(), progress: progress)
                }
            }.value
            if last?.folder == folder {
                last?.edit = out.url
                last?.merged = true
            }
            Takes.shared.say("merge: \(folder.lastPathComponent)/\(out.url.lastPathComponent); " + out.notes.joined(separator: "; "))
            thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(out.url) }.value
            return true
        } catch {
            problem = "The merge failed: " + (error as NSError).localizedDescription
            return false
        }
    }

    /// What a merge under way is called, for the screen and the system's own view of the task.
    nonisolated static func workingTitle(_ kind: LastShot.Kind?) -> String {
        switch kind {
        case .panorama?: "Merging the panorama"
        case .bracket?: "Merging the bracket"
        case .burst?: "Merging the burst"
        case .cameras?, .single?, nil: "Merging the three cameras"
        }
    }

    nonisolated private static func mergeProgress(_ model: PhotoModel) -> @Sendable (String, Double) -> Void {
        { [weak model] what, share in
            Task { @MainActor in
                guard let model, model.merging != nil else { return }
                (model.merging, model.mergeShare) = (what, share)
            }
        }
    }

    /// Stops a long exposure: what was added is kept.
    func stopExposure() { stopFlag.value = true }

    private func longExposure(seconds: Double, iso: Float?) {
        guard state == .ready else { return }
        state = .exposing
        problem = nil
        stopFlag.value = false
        (exposingShare, exposingFrames, exposingSeconds, stackPicture) = (0, 0, seconds, nil)
        let date = Date()
        let folder = Self.newFolder(date)
        let turn = Self.turn(rotation?.videoRotationAngleForHorizonLevelCapture ?? 90)
        let progress = Self.progress(self, turn: turn)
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
                let shot = try await Task.detached(priority: .userInitiated, operation: work).value
                let taken = LastShot(folder: folder, shot: shot)
                last = taken
                Takes.shared.say("long exposure: \(folder.lastPathComponent); " + shot.notes.joined(separator: "; "))
                thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(taken.edit) }.value
            } catch {
                problem = (error as NSError).localizedDescription
                try? FileManager.default.removeItem(at: folder)
            }
            stackPicture = nil
            state = .ready
        }
    }

    /// The camera's progress into the model, from the camera's queue. Made here, not in a main-actor method: a closure
    /// made there would be the main actor's, and checked as such when the camera calls it.
    nonisolated private static func progress(_ model: PhotoModel, turn: UIImage.Orientation)
        -> @Sendable (Double, Int, Int, Int, Data) -> Void {
        { [weak model] share, frames, w, h, rgb in
            let image = picture(width: w, height: h, rgb: rgb).map { UIImage(cgImage: $0, scale: 1, orientation: turn) }
            let shown = image
            Task { @MainActor in
                guard let model, model.state == .exposing else { return }
                (model.exposingShare, model.exposingFrames) = (share, frames)
                if let shown { model.stackPicture = shown }
            }
        }
    }

    nonisolated private static func stopped(_ flag: StopFlag) -> @Sendable () -> Bool { { flag.value } }

    /// How a picture as the sensor reads it turns upright, from the rotation the camera's coordinator gives.
    nonisolated static func turn(_ degrees: CGFloat) -> UIImage.Orientation {
        switch ((Int(degrees.rounded()) % 360) + 360) % 360 {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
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

    /// The DNG's own preview, turned as the phone was held.
    nonisolated static func thumbnail(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 240,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func focus(atLayerPoint p: CGPoint) {
        guard let layer, let cam = camera else { return }
        // A panorama under way: its first photo's focus is every frame's. Its survey done: the focus alone, for the
        // subject; the exposure is the survey's.
        guard panorama.frames.isEmpty else { return }
        let point = layer.captureDevicePointConverted(fromLayerPoint: p)
        // On the black above or below the picture: no place of the frame.
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return }
        let exposing = panorama.plan == nil
        Task.detached { cam.focus(at: point, exposing: exposing) }
    }
}

/// The system's continued processing task for a merge, handed from its handler's queue to the merge.
private final class MergeTask: @unchecked Sendable {
    let task: BGContinuedProcessingTask
    init(_ task: BGContinuedProcessingTask) { self.task = task }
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
    /// Opens a photo of your server in the editor (the camera closes): a panorama merged there.
    let openServer: (String, String) -> Void
    /// The merge is under way, or has just ended, on its own screen with the camera off.
    @State private var merging = false
    /// The last panorama on your server's page (ServerPanoramas.swift), the camera off; and a merge of it chosen
    /// there, which closes the camera instead of starting it again.
    @State private var onServer = false
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PhotoOptions.threeCamerasKey) private var threeCameras = false
    @AppStorage(PhotoOptions.depthKey) private var depth = true
    @AppStorage(PhotoOptions.seriesKey) private var seriesChoice = ""
    @AppStorage(PanoramaOptions.onKey) private var panoramaOn = false
    @AppStorage(PanoramaOptions.lensKey) private var panoramaLens = CaptureCamera.main.rawValue
    @AppStorage(PanoramaOptions.holdKey) private var hold = true
    @AppStorage(PanoramaOptions.varyKey) private var vary = false
    @AppStorage(PanoramaOptions.autoKey) private var auto = true
    @AppStorage(PanoramaOptions.keepKey) private var keepFrames = false
    /// A panorama's options are open under the top row (Options, tapped).
    @State private var panoramaOptions = false
    @State private var model = PhotoModel()
    @State private var seconds: Double?
    @State private var iso: Float?

    /// A shutter longer than one frame may be: a long exposure, which is neither a bracket nor a burst.
    private var long: Bool { seconds.map { $0 > model.longestFrame * 1.01 } == true }

    /// What the shutter takes in a photo's place: a bracket (HDR lit) or a burst. Not with a panorama: the choice is
    /// kept meanwhile, and is as it was after.
    private var series: Shot.Series? { panoramaOn ? nil : Shot.Series(rawValue: seriesChoice) }

    /// The choice as the exposure row sets it. A long exposure is neither: of the two, the one chosen last stands,
    /// so lighting a series puts a long shutter back to the camera's own (and a long shutter chosen puts the series
    /// out: `body`'s `onChange(of: long)`).
    private var seriesChosen: Binding<Shot.Series?> {
        Binding(get: { Shot.Series(rawValue: seriesChoice) }, set: { new in
            if new != nil, long { seconds = nil }
            seriesChoice = new?.rawValue ?? ""
        })
    }

    /// What the camera is opened with: it is opened again when this changes. A panorama's lens alone; for a bracket
    /// or a burst the main camera alone, without depth (its frames at their full size and rate, whichever way this
    /// phone gives depth); else as Three cameras and Depth say.
    private var opened: String {
        panoramaOn ? "panorama " + panoramaLens : series != nil ? "series" : "\(threeCameras) \(depth)"
    }

    var body: some View {
        ZStack {
            if panoramaOn { panoramaScreen } else { photoScreen }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ground)
        .foregroundStyle(Color.fg)
        .onAppear { start() }
        .onDisappear { model.stop() }
        // A camera mode keeps the screen on (the owner, 2026-12-19).
        .keepsScreenOn("photo camera", while: !merging)
        // The merge with the camera off, on the low-energy screen (WorkingScreen.swift).
        .fullScreenCover(isPresented: $merging) {
            WorkingScreen(title: Self.workingTitle(model.last?.kind), step: model.merging, fraction: model.mergeShare,
                          failed: model.merging == nil ? model.problem : nil) {
                if let last = model.last, last.merged {
                    WorkingButton("Open the merged photo") {
                        merging = false
                        edit(last.edit)
                    }
                    .accessibilityIdentifier("working.edit")
                }
                WorkingButton("Back to the camera") {
                    merging = false
                    start()
                }
                .accessibilityIdentifier("working.camera")
            }
        }
        // The last panorama sent to your server and merged there (the owner, 2026-12-23: "I don't see a way to ask
        // the server to merge and render the panorama"; the page was only under Photos, From your server).
        .sheet(isPresented: $onServer, onDismiss: { if !leaving { start() } }) {
            NavigationStack {
                ServerPanoramas(sendFirst: model.last?.folder.lastPathComponent) { key, name in
                    leaving = true
                    onServer = false
                    openServer(key, name)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { onServer = false }.accessibilityIdentifier("panoramas.done")
                    }
                }
            }
            .tint(Color.pick)
        }
        .onChange(of: opened) { restart() }
        .onChange(of: panoramaOn) { if !panoramaOn { panoramaOptions = false } }
        .onChange(of: long) { if long { seriesChoice = "" } }
        // Auto: the model says when a direction is due (`due` goes up); the screen does not follow the phone's motion.
        .onChange(of: model.panorama.due) {
            if panoramaOn, auto, model.state == .ready, model.panorama.shouldTakeByItself {
                model.panoramaShutter(hold: hold, vary: vary, keep: keepFrames)
            }
        }
        .onChange(of: seconds) { model.expose(seconds: seconds, iso: iso) }
        .onChange(of: iso) { model.expose(seconds: seconds, iso: iso) }
        .onChange(of: scenePhase) {
            if scenePhase == .background { model.stop() }
            if scenePhase == .active, model.layer == nil, model.state != .starting, !merging, !onServer { restart() }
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

    private var photoScreen: some View {
        VStack(spacing: 12) {
            top
            ExposureControls(seconds: $seconds, iso: $iso, series: seriesChosen, longestFrame: model.longestFrame, isoRange: model.isoRange)
                .disabled(model.state == .exposing || model.state == .taking)
            // The picture as wide as the screen: with the top row on one line it is as tall as the width allows, and
            // the screen's margins went to it rather than to space beside it.
            picture
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                .padding(.horizontal, -16)
            VStack(spacing: 4) {
                Text(model.summary).font(.footnote).foregroundStyle(Color.fg2)
                ForEach(model.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(Color.muted) }
                trouble
            }
            .multilineTextAlignment(.center)
            mergeRow
            Spacer(minLength: 0)
            bottomRow
        }
        .padding(16)
    }

    /// A panorama's screen: the camera's picture from wall to wall and all of it ("the preview should be shown
    /// entirely", the owner, 2026-12-24), on black; the frames taken floating where they were taken, over the picture
    /// and past its top and bottom (PhotoPanorama.swift); the controls above and below it, a word or two each.
    private var panoramaScreen: some View {
        ZStack {
            // A little above the middle: what is under the picture is taller than what is over it.
            picture.padding(.bottom, 24).background(Color.black).ignoresSafeArea()
            VStack(spacing: 12) {
                top
                if panoramaOptions { optionsPanel }
                Spacer(minLength: 0)
                VStack(spacing: 12) {
                    VStack(spacing: 6) { trouble }
                        .multilineTextAlignment(.center)
                    panoramaRow
                    mergeRow
                    bottomRow
                }
                .frame(maxWidth: .infinity)
            }
            .padding(16)
        }
        // A direction taken is felt: the eyes are on the next point.
        .sensoryFeedback(trigger: model.panorama.frames.count) { before, now in now > before ? SensoryFeedback.impact : nil }
    }

    /// What went wrong, and the way back from a camera that stopped.
    @ViewBuilder private var trouble: some View {
        if let lost = model.lost {
            overPicture(Text(lost).font(.caption).foregroundStyle(Color.danger)).accessibilityIdentifier("photo.lost")
            Button("Start the camera again") { restart() }
                .buttonStyle(ControlButtonStyle(tone: tone, pressed: false, chip: true))
                .accessibilityIdentifier("photo.restart")
        } else if let problem = (panoramaOn ? model.panorama.problem : nil) ?? model.problem {
            overPicture(Text(problem).font(.caption).foregroundStyle(Color.danger))
        }
    }

    /// Words on a dark ground of their own where they stand over the picture.
    @ViewBuilder private func overPicture(_ words: some View) -> some View {
        if panoramaOn {
            words.padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        } else {
            words
        }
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
            if panoramaOn, !model.panorama.isEmpty, !model.panorama.surveying {
                Button("Done") { model.finishPanorama() }
                    .buttonStyle(ControlButtonStyle(tone: .overPhoto, pressed: false, chip: true))
                    .frame(minWidth: 60, minHeight: 60)
                    .accessibilityLabel("End the panorama")
                    .accessibilityIdentifier("panorama.done")
                    .disabled(model.panorama.taking)
            } else {
                Button { mode = .video } label: {
                    Label("Video", systemImage: "video").labelStyle(.iconOnly)
                        .font(.system(size: 20, weight: .medium)).frame(width: 60, height: 60)
                }
                .accessibilityLabel("Video mode")
                .accessibilityIdentifier("camera.mode.video")
            }
        }
    }

    private func start() {
        model.start(threeCameras: series == nil && threeCameras, depth: series == nil && depth,
                    panoramaLens: panoramaOn ? CaptureCamera(rawValue: panoramaLens) ?? .main : nil)
    }

    private func restart() {
        model.stop()
        start()
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Label("Close the camera", systemImage: "chevron.backward").labelStyle(.iconOnly)
                .font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
                .shadow(color: .black.opacity(panoramaOn ? 0.6 : 0), radius: 3)
        }
        .accessibilityIdentifier("camera.close")
    }

    /// Which chips of the top row show their word under the symbol: all, the lit ones, or none.
    enum Words { case all, lit, none }

    /// The top row: close, a panorama's lenses, Panorama, and the chips that go with it.
    private func topRow(words: Words) -> some View {
        HStack(spacing: 8) {
            // Close at the left, the chips at the right: the room between them is close's own, not a spacer's, so
            // that no spacing goes to a spacer when the row is full.
            closeButton.frame(maxWidth: .infinity, alignment: .leading)
            if panoramaOn { lenses }
            panoramaChip(words: words)
            modeChips(words: words)
        }
    }

    /// A chip lit is on; a tap again turns it off.
    private func panoramaChip(words: Words) -> some View {
        modeChip("Panorama", symbol: "pano", on: panoramaOn, words: words) { panoramaOn.toggle() }
            .accessibilityIdentifier("photo.panorama")
    }

    /// The chips beside Panorama. With it lit, one: Options, which opens the panorama's own and the exposure by hand
    /// under the row, two taps deep (Final Cut Camera's menus). Else Three cameras and Depth.
    @ViewBuilder private func modeChips(words: Words) -> some View {
        if panoramaOn {
            modeChip("Options", symbol: "slider.horizontal.3", name: "Panorama options", on: panoramaOptions, words: words) {
                panoramaOptions.toggle()
            }
            .accessibilityValue(optionsLit)
            .accessibilityIdentifier("photo.panorama.options")
        } else if series == nil {
            // A bracket or a burst is the main camera's alone: these two are away while one is lit, as with a
            // panorama, and come back as they were.
            modeChip("Three cameras", symbol: "square.3.layers.3d", on: threeCameras, words: words) { threeCameras.toggle() }
                .accessibilityIdentifier("photo.threeCameras")
            modeChip("Depth", symbol: "cube.transparent", on: depth, words: words) { depth.toggle() }
                .accessibilityIdentifier("photo.depth")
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
        let all: [String?] = [hold ? "Hold" : nil, varies ? "Vary" : nil, auto ? "Auto" : nil, keepFrames ? "Keep frames" : nil,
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
                    .accessibilityIdentifier("panorama.varies")
            }
            ExposureControls(seconds: $seconds, iso: $iso, series: nil, longestFrame: model.longestFrame, isoRange: model.isoRange)
                .disabled(model.state == .exposing || model.state == .taking)
            if let plan = panoramaPlan {
                Text(plan).font(.caption).foregroundStyle(Color.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("panorama.plan")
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
        chip("Hold", on: hold) { hold.toggle() }
            .accessibilityLabel("Hold the exposure")
            .accessibilityIdentifier("photo.panorama.hold")
            .disabled(!model.panorama.isEmpty)
        chip("Vary", on: varies) { vary.toggle() }
            .accessibilityLabel("Expose each direction on its own")
            .accessibilityIdentifier("photo.panorama.vary")
            .disabled(!model.panorama.isEmpty || !hold || seconds != nil || iso != nil)
        chip("Auto", on: auto) { auto.toggle() }
            .accessibilityLabel("Take frames by themselves")
            .accessibilityIdentifier("photo.panorama.auto")
        chip("Keep frames", on: keepFrames) { keepFrames.toggle() }
            .accessibilityLabel("Keep the sensor's frames of each direction, for a server")
            .accessibilityIdentifier("photo.panorama.keepFrames")
            .disabled(!model.panorama.frames.isEmpty)
    }

    /// The panorama's lens, in the top row: each by its factor as Apple's camera writes it (0.5×, 1×, 4×), the lit one
    /// with its whole name under its factor (the owner, 2026-12-23: "if icons or short labels are confusing, focus on
    /// the selected mode and show its whole name"), at every text size. One is always lit: the main lens unless another
    /// is (a tap again on another goes back to it). VoiceOver reads the whole name always.
    private var lenses: some View {
        HStack(spacing: 4) {
            ForEach([CaptureCamera.ultraWide, .main, .telephoto]) { lens in
                let on = panoramaLens == lens.rawValue
                Button {
                    panoramaLens = on ? CaptureCamera.main.rawValue : lens.rawValue
                } label: {
                    VStack(spacing: 1) {
                        Text(Self.lensFactors[lens] ?? "").font(.system(size: 15, weight: .semibold))
                        if on { Text(Self.lensName(lens)).font(.caption2) }
                    }
                    // Narrower than the other chips, as Apple's camera's lens buttons are: 6 points a side.
                    .padding(.horizontal, 6)
                    .fixedSize()
                }
                .buttonStyle(ControlButtonStyle(tone: tone, pressed: on))
                // At its own width: the row's HStack would otherwise squeeze the lit chip's name.
                .fixedSize()
                .accessibilityLabel("The \(lens.label) lens")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("panorama.lens.\(lens.rawValue)")
            }
        }
        .disabled(!model.panorama.isEmpty || model.state == .starting)
    }

    private static func lensName(_ lens: CaptureCamera) -> String {
        switch lens {
        case .ultraWide: "Ultra wide"
        case .main: "Main"
        case .telephoto: "Telephoto"
        }
    }

    /// Each lens's factor against the main lens, as Apple's camera writes it: from this phone's triple camera (its
    /// switch-over zoom factors, which StillCamera zooms by, times the factor the system shows the ultra wide's as),
    /// else the iPhone 17 Pro's (13, 24 and 100 mm: 0.5×, 1×, 4×), as in the simulator.
    private static let lensFactors: [CaptureCamera: String] = {
        var factors: [CaptureCamera: Double] = [.ultraWide: 0.5, .main: 1, .telephoto: 4]
        if let triple = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) {
            let switches = triple.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            let shown = Double(triple.displayVideoZoomFactorMultiplier)
            if switches.count >= 2, shown > 0 {
                factors = [.ultraWide: shown, .main: switches[0] * shown, .telephoto: switches[switches.count - 1] * shown]
            }
        }
        return factors.mapValues { value in
            let tenths = (value * 10).rounded() / 10
            return (tenths == tenths.rounded() ? String(Int(tenths)) : String(format: "%.1f", tenths)) + "×"
        }
    }()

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

    /// Over the shutter: what the panorama asks for, under the frames taken once there are some ("a small dark squircle
    /// just above the camera button with the scaled-down set of images", the owner, 2026-12-24), and the survey before
    /// its first photo.
    private var panoramaRow: some View {
        let taken = !model.panorama.frames.isEmpty
        return HStack(spacing: 8) {
            VStack(spacing: 5) {
                if taken { PanoramaMap(model: model.panorama) }
                Text(panoramaStatus)
                    .font((taken ? Font.caption : .subheadline).weight(.medium).monospacedDigit())
                    .accessibilityLabel(panoramaSpoken)
                    .accessibilityIdentifier("panorama.status")
            }
            .padding(.horizontal, taken ? PanoramaMap.margin : 14).padding(.vertical, PanoramaMap.margin)
            .frame(minWidth: taken ? 72 : nil)
            .background(Color.ground.opacity(0.7), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            if model.panorama.frames.isEmpty, model.panorama.plan == nil || model.panorama.surveying {
                Button(model.panorama.surveying ? "End survey" : "Survey") { model.panoramaSurvey(vary: varies) }
                    .buttonStyle(ControlButtonStyle(tone: .overPhoto, pressed: model.panorama.surveying, chip: true))
                    .accessibilityLabel(model.panorama.surveying ? "End the survey and hold what it found" : "Survey the scene before the first photo")
                    .accessibilityIdentifier("panorama.survey")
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
            .accessibilityIdentifier("photo.merging")
        } else if let last = model.last, model.panorama.isEmpty, last.mergeable || serverMerges(last) {
            // Side by side where they fit, one under the other in large type.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { mergeButtons(last) }
                VStack(spacing: 6) { mergeButtons(last) }
            }
        }
    }

    /// Your server merges panoramas and the last shot is one, merged on this phone or not: it can be sent there and
    /// merged there, the server's own way and larger than this phone makes it.
    private func serverMerges(_ last: PhotoModel.LastShot) -> Bool {
        last.kind == .panorama && YourServer.shared.mergesPanoramas
    }

    @ViewBuilder private func mergeButtons(_ last: PhotoModel.LastShot) -> some View {
        if last.mergeable {
            Button(Self.mergeTitle(last.kind)) {
                // The camera off while the phone merges: the screen stays on, the camera doesn't (the owner, 2026-12-19).
                model.stop()
                merging = true
                model.merge()
            }
                .buttonStyle(ControlButtonStyle(tone: tone, pressed: false, chip: true))
                .accessibilityIdentifier("photo.merge")
        }
        if serverMerges(last) {
            Button("Merge on your server") {
                // The camera off while the page is up, as for a merge here.
                model.stop()
                leaving = false
                onServer = true
            }
                .buttonStyle(ControlButtonStyle(tone: tone, pressed: false, chip: true))
                .accessibilityLabel("Send this panorama to your server and merge it there")
                .accessibilityIdentifier("photo.merge.server")
        }
    }

    private static func workingTitle(_ kind: PhotoModel.LastShot.Kind?) -> String { PhotoModel.workingTitle(kind) }

    private static func mergeTitle(_ kind: PhotoModel.LastShot.Kind) -> String {
        switch kind {
        case .panorama: "Merge the panorama"
        case .bracket: "Merge the bracket"
        case .burst: "Merge the burst"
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
            if let waiting = model.panorama.waiting {
                Text(waiting.words)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.ground.opacity(0.7), in: Capsule())
                    .offset(y: 52)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("panorama.waiting")
            }
        }
    }

    private var picture: some View {
        ZStack {
            Color.black
            if let layer = model.layer {
                PhotoPreview(layer: layer, colour: model.colour, turned: model.turned) { model.focus(atLayerPoint: $0) }
            }
            #if targetEnvironment(simulator)
            if let thumb = model.thumbnail {
                Image(uiImage: thumb).resizable().scaledToFit().opacity(0.6)
                    .accessibilityLabel("The last shot")
            } else {
                Text(panoramaOn ? "This simulator has no camera: the shutter takes a made-up world, turning a step each frame."
                     : "This simulator has no camera: the shutter takes a made-up chart.")
                    .font(.subheadline).foregroundStyle(Color.fg2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6).padding(16)
            }
            #endif
            switch model.state {
            case .starting: ProgressView("Starting the camera…").tint(Color.fg).foregroundStyle(Color.fg)
            case .failed(let why): Text(why).font(.subheadline).foregroundStyle(Color.danger).multilineTextAlignment(.center).padding(16)
            case .taking:
                if model.seriesOf > 0 {
                    // A bracket or a burst: the frames so far, then those written.
                    VStack {
                        Spacer()
                        Text("\(model.seriesTaken) of \(model.seriesOf) frames"
                             + (model.seriesTaken >= model.seriesOf ? ", \(model.seriesWritten) saved" : ""))
                            .font(.footnote.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.ground.opacity(0.7), in: Capsule())
                            .accessibilityIdentifier("photo.frames")
                    }
                    .padding(10)
                } else {
                    ProgressView().tint(Color.fg)
                }
            case .exposing:
                if let sum = model.stackPicture {
                    Image(uiImage: sum).resizable().scaledToFit().accessibilityLabel("The long exposure so far")
                }
                VStack {
                    Spacer()
                    Text(String(format: "%.1f s of %@ · %d frames", model.exposingShare * model.exposingSeconds,
                                HandExposure.label(seconds: model.exposingSeconds), model.exposingFrames))
                        .font(.footnote.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.ground.opacity(0.7), in: Capsule())
                        .accessibilityIdentifier("photo.exposing")
                }
                .padding(10)
            case .ready: EmptyView()
            }
            aim
        }
    }

    @ViewBuilder private var shutter: some View {
        if model.state == .exposing {
            // A long exposure: the shutter stops it short, keeping what was added.
            Button { model.stopExposure() } label: {
                ZStack {
                    Circle().trim(from: 0, to: model.exposingShare).stroke(Color.fg, lineWidth: 3).rotationEffect(.degrees(-90))
                        .frame(width: 76, height: 76)
                    RoundedRectangle(cornerRadius: 6).fill(Color.danger).frame(width: 28, height: 28)
                }
            }
            .accessibilityLabel("Stop the long exposure")
            .accessibilityIdentifier("camera.shutter")
        } else {
            Button {
                if panoramaOn {
                    model.panoramaShutter(hold: hold, vary: vary, keep: keepFrames)
                } else {
                    model.shutter(threeCameras: threeCameras, depth: depth, series: series)
                }
            } label: {
                Circle().fill(Color.fg).frame(width: 64, height: 64)
                    .overlay(Circle().stroke(Color.fg, lineWidth: 3).padding(-6))
                    .shadow(color: .black.opacity(panoramaOn ? 0.35 : 0), radius: 4)
                    .opacity(model.state == .ready && !model.panorama.taking ? 1 : 0.4)
            }
            .disabled(model.state != .ready || model.panorama.taking || model.merging != nil)
            .accessibilityLabel(panoramaOn ? "Take a panorama's frame" : long ? "Take a long exposure"
                                : series == .bracket ? "Take an HDR bracket" : series == .burst ? "Take a burst" : "Take a photo")
            .accessibilityIdentifier("camera.shutter")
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
                .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).stroke(Color.line))
            }
            .accessibilityLabel(last.merged ? "Open the merged photo" : "Open the last photo")
            .accessibilityIdentifier("photo.last")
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

/// The camera's picture: its preview layer, a tap focusing and exposing there.
private struct PhotoPreview: UIViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    /// The same frames in colour, drawn over it where it shows them, turned as it turns them.
    let colour: CALayer?
    let turned: CGFloat
    let tap: (CGPoint) -> Void

    final class Host: UIView {
        var shown: AVCaptureVideoPreviewLayer?
        var colour: CALayer?
        var turned: CGFloat = 90
        var tap: ((CGPoint) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            shown?.frame = bounds
            guard let colour, colour.superlayer === layer else { return }
            // The whole 4:3 frame in the view, as the preview under it fits it.
            let side = Int(turned.rounded()) % 180 != 0
            let shape = side ? CGSize(width: 3, height: 4) : CGSize(width: 4, height: 3)
            let r = AVMakeRect(aspectRatio: shape, insideRect: bounds)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            colour.bounds = CGRect(x: 0, y: 0, width: side ? r.height : r.width, height: side ? r.width : r.height)
            colour.position = CGPoint(x: r.midX, y: r.midY)
            colour.setAffineTransform(CGAffineTransform(rotationAngle: turned * .pi / 180))
            CATransaction.commit()
        }

        @objc func tapped(_ g: UITapGestureRecognizer) { tap?(g.location(in: self)) }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.backgroundColor = .black
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(Host.tapped(_:))))
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        v.tap = tap
        if v.shown !== layer {
            v.shown?.removeFromSuperlayer()
            v.layer.insertSublayer(layer, at: 0)
            v.shown = layer
            layer.frame = v.bounds
        }
        if v.colour !== colour {
            v.colour?.removeFromSuperlayer()
            if let colour { v.layer.addSublayer(colour) }
            v.colour = colour
        }
        v.turned = turned
        v.setNeedsLayout()
    }
}
