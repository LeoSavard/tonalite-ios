// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's guided panorama (docs/PANORAMA.md, "Taking one"). It has no web counterpart. One lens (ultra wide,
// main or telephoto) alone. The phone's motion (Core Motion, a hundred times a second, Capture's MotionLog) says where
// it looks, and is written beside the frames (`motion.csv`). A survey first, if wanted: the phone is swept over what
// the panorama should hold, and the exposure, the focus, the frames a direction and the part of the sphere to take
// come from what it saw (Still's PanoramaSurvey); the camera then holds them for every frame. The sphere's points
// (Still's PanoramaGuide), spaced by the lens, are drawn over the camera's picture where they are in the world, and on
// a map with the frames taken; each direction is several of the sensor's frames in a row, merged into one mosaic
// while the phone moves on (Still's BurstMerge, PanoramaCapture) and written to the panorama's folder under
// Documents/Shots with `panorama.json` (Still's Panorama). With Auto, a direction is taken when the camera is on a
// point and steady enough for its exposure. The simulator, which has neither camera nor motion, takes a made-up
// world (Still's TestWorld), each frame turned a step to the left.

import Capture
import Still
import SwiftUI

/// The panorama's choices, kept in the app's defaults.
enum PanoramaOptions {
    static let onKey = "photo.panorama"
    static let lensKey = "photo.panorama.lens"
    static let holdKey = "photo.panorama.hold"
    static let autoKey = "photo.panorama.auto"
    /// The sensor's frames of each direction kept beside the merge of them, for a server to merge again.
    static let keepKey = "photo.panorama.keepFrames"
}

/// The phone's motion as it comes, kept for the frames' rotations: written on the motion's queue, read from any.
final class MotionBox: @unchecked Sendable {
    private let lock = NSLock()
    /// Half a minute at a hundred samples a second.
    private var track = MotionTrack(capacity: 3000)
    private var count = 0

    /// Adds a sample; how many have come.
    func add(time: Double, quaternion: (w: Double, x: Double, y: Double, z: Double), gravity: (Double, Double, Double),
             rate: (Double, Double, Double)) -> Int {
        lock.withLock {
            track.add(time: time, quaternion: quaternion, gravity: gravity, rate: rate)
            count += 1
            return count
        }
    }

    var last: MotionTrack.Sample? { lock.withLock { track.samples.last } }
    var copy: MotionTrack { lock.withLock { track } }
    func rotation(at time: Double) -> Rotation? { lock.withLock { track.rotation(at: time) } }
    func clear() { lock.withLock { track = MotionTrack(capacity: 3000); count = 0 } }
}

@MainActor
@Observable
final class PanoramaModel {
    struct Taken: Identifiable {
        let id: Int
        let rotation: Rotation
        var image: UIImage?
        /// How far the frame turns clockwise to stand upright (radians).
        let roll: Double
    }

    /// A panorama being taken: its folder and its record, which the directions' writes add to one after another.
    @MainActor
    final class Session {
        let folder: URL
        var pano: Panorama
        /// Directions asked for so far.
        var count = 0
        /// The last direction's write: the next waits for it.
        var last: Task<Void, Never>?

        init(folder: URL, pano: Panorama) { (self.folder, self.pano) = (folder, pano) }
    }

    var frames: [Taken] = []
    /// Where the camera looks now; nil before the motion's first reading.
    var looking: Rotation?
    /// How fast the phone turns now, radians a second.
    var speed = 0.0
    var guide: PanoramaGuide?
    var target: PanoramaGuide.Target?
    var taking = false
    var problem: String?
    /// The survey under way, where it has looked, and what it asked for once done.
    var surveying = false
    var surveyed: [PanoramaSurvey.Sample] = []
    var plan: PanoramaSurvey.Plan?
    /// Directions taken whose frames are still being merged and written.
    var writing = 0
    /// The lens's fields of view along the sensor's rows and columns (radians), and its frames' size.
    var rows = 65 * Double.pi / 180
    var columns = 50 * Double.pi / 180
    var size = (width: 4224, height: 3024)
    private var session: Session?
    private var lens = CaptureCamera.main
    private var survey = PanoramaSurvey()
    private var surveyTask: Task<Void, Never>?
    /// The camera holds what the survey planned (not the first frame's own exposure).
    private var heldByPlan = false
    private let box = MotionBox()
    #if !targetEnvironment(simulator)
    private let motion = MotionLog()
    /// What the motion's file held when the camera closed with a panorama not ended yet (`close` before `finish`).
    private var closedStats: [String: Any]?
    #endif
    private var steadySince: Date?
    private var aimedSince: Date?
    /// The simulator's stand-in phone: where it looks.
    private var standInYaw = 0.0

    /// Frames a direction when no survey said: enough to halve the sensor's noise.
    static let burstWithoutSurvey = 4
    /// Directions that may wait to be merged before the shutter waits for them: each holds its frames in memory.
    static let mostWriting = 2

    /// Nothing under way: no frame, no survey, no plan held.
    var isEmpty: Bool { frames.isEmpty && session == nil && plan == nil && !surveying }
    var folder: URL? { session?.folder }

    /// How much neighbouring frames share, by lens. The phone turns about itself, not about the lens, so what is near
    /// moves against what is far from one frame to the next (parallax); a narrow lens on a near subject moved most
    /// against what its frames shared, and the telephoto's frames were too far apart to stitch (the owner,
    /// 2026-12-19). Half of each frame shared for the telephoto, a little over a third for the main lens, as before
    /// (30 %) for the ultra wide.
    static func overlap(_ lens: CaptureCamera) -> Double {
        switch lens {
        case .telephoto: 0.5
        case .main: 0.35
        case .ultraWide: 0.3
        }
    }

    /// The lens's intrinsics, from its field of view.
    var intrinsics: Intrinsics { Intrinsics(fieldOfView: rows * 180 / .pi, width: size.width, height: size.height) }

    /// The lens's fields of view across and up as the phone is held now (upright or on its side).
    private func held(_ now: Rotation) -> (across: Double, up: Double) {
        abs(sin(PanoramaGuide.roll(now))) > 0.7 ? (columns, rows) : (rows, columns)
    }

    /// How fast the phone may turn for the shutter to go by itself: a pixel of blur at the exposure held.
    var steadyLimit: Double {
        plan.map { PanoramaCapture.steady(seconds: $0.exposureSeconds, focal: intrinsics.focal) } ?? 0.06
    }

    func open(lens: CaptureCamera, fieldOfView degrees: Double, size: (width: Int, height: Int)) {
        self.lens = lens
        self.size = size
        rows = degrees * .pi / 180
        columns = 2 * atan(tan(rows / 2) * Double(size.height) / Double(size.width))
        #if targetEnvironment(simulator)
        looking = Self.standIn(yaw: standInYaw)
        #else
        guard motion.available else { return }
        let box = box
        box.clear()
        // On the motion's own queue, a hundred times a second; the screen follows every third sample.
        motion.watch { [weak self] time, quaternion, gravity, rate in
            let n = box.add(time: time, quaternion: quaternion, gravity: gravity, rate: rate)
            if n % 3 == 0 { Task { @MainActor in self?.moved() } }
        }
        motion.start()
        #endif
    }

    func close() {
        surveying = false
        surveyTask?.cancel()
        #if !targetEnvironment(simulator)
        motion.watch(nil)
        if session != nil { closedStats = motion.end() }
        motion.stop()
        #endif
        looking = nil
    }

    private func moved() {
        guard let now = box.last else { return }
        looking = now.rotation
        speed = now.speed
        steadySince = now.speed < steadyLimit ? (steadySince ?? Date()) : nil
        updateTarget()
    }

    private func updateTarget() {
        guard let guide, let looking else { target = nil; return }
        target = guide.next(looking: looking, frames: frames.map(\.rotation))
        if let t = target, guide.aimed(looking, at: t, share: 0.05) {
            aimedSince = aimedSince ?? Date()
        } else {
            aimedSince = nil
        }
    }

    /// True when Auto should take a direction now: on a point, steady enough for the exposure, for a third of a
    /// second; and no more than two directions still being merged.
    var shouldTakeByItself: Bool {
        guard !taking, !surveying, writing < Self.mostWriting, plan != nil || !frames.isEmpty,
              let a = aimedSince, let s = steadySince else { return false }
        return Date().timeIntervalSince(a) > 0.3 && Date().timeIntervalSince(s) > 0.3
    }

    // MARK: The survey

    /// Starts the survey: the camera choosing its own exposure and focus, a frame looked at several times a second
    /// as the phone is swept over the scene.
    func startSurvey(camera: StillCamera?) {
        guard !surveying, frames.isEmpty, session == nil else { return }
        survey = PanoramaSurvey()
        surveyed = []
        plan = nil
        guide = nil
        problem = nil
        surveying = true
        #if targetEnvironment(simulator)
        // The stand-in's scene: a room with a window to the left, looked at in five places.
        for i in -2...2 {
            var s = PanoramaSurvey.Sample(time: Double(i), yaw: Double(i) * 0.5, pitch: 0, exposureSeconds: 1.0 / 60,
                                          iso: 100, highlight: i == 2 ? 0.9 : 0.4, clipped: 0, shadow: 0.02)
            s.lensPosition = 0.8
            survey.add(s)
            surveyed.append(s)
        }
        #else
        guard let camera else { surveying = false; return }
        let box = box
        surveyTask = Task { [weak self] in
            while !Task.isCancelled, self?.surveying == true {
                let sample = await Task.detached(priority: .userInitiated) { () -> PanoramaSurvey.Sample? in
                    guard let got = try? camera.grab(),
                          let looking = box.rotation(at: got.frame.camera.time + (got.frame.camera.exposureSeconds ?? 0) / 2) else { return nil }
                    return PanoramaCapture.sample(got.frame, looking: looking)
                }.value
                if let sample, let self, self.surveying {
                    self.survey.add(sample)
                    self.surveyed.append(sample)
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        #endif
    }

    /// Ends the survey: the camera holds what it asked for (`byHand`: the exposure set by hand stays, the focus and
    /// white alone are held), and the guide's points cover what was looked at.
    func endSurvey(camera: StillCamera?, byHand: Bool) {
        guard surveying else { return }
        surveying = false
        surveyTask?.cancel()
        surveyTask = nil
        guard let now = looking else { problem = "The phone's motion is not read yet."; return }
        let (across, up) = held(now)
        #if targetEnvironment(simulator)
        let limits = Bracketing.Limits(iso: 50...3200, shortest: 1.0 / 8000, longest: 1.0 / 30)
        #else
        let limits = camera?.limits ?? Bracketing.Limits(iso: 50...3200, shortest: 1.0 / 8000, longest: 1.0 / 30)
        #endif
        guard let plan = survey.plan(limits: limits, focal: intrinsics.focal, across: across, up: up, overlap: Self.overlap(lens)) else {
            problem = "The survey saw nothing: sweep the phone over the scene, or take the first frame."
            return
        }
        self.plan = plan
        heldByPlan = !byHand
        #if !targetEnvironment(simulator)
        if let camera {
            Task.detached {
                if byHand {
                    camera.hold(true)
                } else {
                    camera.hold(seconds: plan.exposureSeconds, iso: Float(plan.iso), lensPosition: plan.lensPosition.map { Float($0) })
                }
            }
        }
        #endif
        // The points from the middle of what was looked at; with nothing left out, from where the camera looks now.
        let yp = now.yawPitch
        let start = plan.extent.map { PanoramaGuide.Target(yaw: $0.yaw, pitch: ($0.low + $0.high) / 2) }
            ?? PanoramaGuide.Target(yaw: yp.yaw, pitch: yp.pitch)
        guide = PanoramaGuide(across: across, up: up, start: start, overlap: plan.overlap, extent: plan.extent)
        updateTarget()
        PhotoModel.log(String(format: "panorama survey: %d looks, %.1f stops of scene; held 1/%.0f s at ISO %.0f, %d frames a direction, %d points",
                              surveyed.count, plan.sceneStops, 1 / plan.exposureSeconds, plan.iso, plan.burst, guide?.targets().count ?? 0)
                       + (plan.notes.isEmpty ? "" : "; " + plan.notes.joined(separator: "; ")))
    }

    // MARK: The frames

    /// Takes a direction: its frames now, merged and written while the phone moves on. The first makes the
    /// panorama's folder and, held with no survey, holds the exposure it has. `keep`: the sensor's frames kept too.
    func take(camera: StillCamera?, hold: Bool, keep: Bool, byHand: Bool, newFolder: (Date) -> URL) {
        guard !taking else { return }
        if surveying { endSurvey(camera: camera, byHand: byHand) }
        guard writing < Self.mostWriting else { problem = "Merging the last frames: a moment."; return }
        guard let rotation = looking else { problem = "The phone's motion is not read yet."; return }
        taking = true
        problem = nil
        let date = Date()
        if session == nil {
            let url = newFolder(date)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var pano = Panorama(taken: ISO8601DateFormatter().string(from: date), lens: lens.rawValue, exposureHeld: hold || plan != nil)
            pano.survey = plan
            pano.notes = ["the frames' rotations from the phone's motion (Core Motion) at the middle of each exposure, refined by the merge"]
            #if !targetEnvironment(simulator)
            pano.device = StillCamera.model
            // The motion from a second before the first frame, beside the frames.
            motion.begin(in: url)
            pano.motion = Panorama.Motion()
            #endif
            session = Session(folder: url, pano: pano)
        }
        guard let session else { taking = false; return }
        session.count += 1
        let index = session.count
        let folder = session.folder, lensName = lens.rawValue
        let fieldOfView = rows * 180 / .pi
        let point = guide.flatMap { g in target.flatMap { g.targets().firstIndex(of: $0) } }
        let box = box
        #if targetEnvironment(simulator)
        let k = intrinsics
        let grab: @Sendable () throws -> (frames: [ShotWriter.Frame], orientation: UInt16) = {
            ([TestWorld.frame(name: "main", rotation: rotation, camera: k, width: Int(k.cx * 2), height: Int(k.cy * 2),
                              exposure: 0.8, vignette: 0.25, time: date.timeIntervalSince1970)], 6)
        }
        let model = "iPhone"
        #else
        guard let camera else { taking = false; return }
        let holdFirst = hold && index == 1 && plan == nil
        let count = plan?.burst ?? Self.burstWithoutSurvey
        let grab: @Sendable () throws -> (frames: [ShotWriter.Frame], orientation: UInt16) = {
            // With no survey, the first frame is held as it is taken: the exposure, white and focus it has, the others' too.
            if holdFirst { camera.hold(true) }
            return try camera.burst(count)
        }
        let model = StillCamera.model
        #endif
        Task {
            do {
                let got = try await Task.detached(priority: .userInitiated) { try grab() }.value
                // Where the first of them looked: the direction's place on the map until its merge says which frame the
                // others were brought to.
                let first = got.frames[0].camera
                let seen = box.rotation(at: first.time + (first.exposureSeconds ?? 0) / 2) ?? rotation
                if self.session === session {
                    frames.append(Taken(id: index, rotation: seen, image: nil, roll: PanoramaGuide.roll(seen)))
                    if guide == nil { guide = PanoramaGuide(first: seen, rows: rows, columns: columns, overlap: Self.overlap(lens)) }
                    #if targetEnvironment(simulator)
                    // The stand-in phone turns to the next target, as a hand would.
                    standInYaw += (guide?.across ?? 0.8) * 0.7
                    looking = Self.standIn(yaw: standInYaw)
                    #else
                    if index == 1, let h = camera.held {
                        var held = Panorama.Held(from: plan != nil ? "survey" : "first")
                        (held.exposureSeconds, held.iso, held.lensPosition, held.whiteBalanceGains) = (h.seconds, h.iso, h.lensPosition, h.whiteBalanceGains)
                        session.pano.held = held
                    }
                    #endif
                    aimedSince = nil
                    updateTarget()
                }
                // The frames merged and written after the direction before them, while the phone moves on.
                writing += 1
                let before = session.last
                let track = box.copy
                session.last = Task {
                    _ = await before?.value
                    do {
                        let out = try await Task.detached(priority: .userInitiated) {
                            try PanoramaCapture.write(got.frames, index: index, lens: lensName, orientation: got.orientation, looking: seen,
                                                      track: track.isEmpty ? nil : track, target: point, fieldOfView: fieldOfView,
                                                      keep: keep, folder: folder, date: date, model: model)
                        }.value
                        session.pano.frames.append(out.frame)
                        try? session.pano.write(folder)
                        if self.session === session, let i = frames.firstIndex(where: { $0.id == index }) {
                            frames[i].image = PhotoModel.picture(width: out.thumbnail.width, height: out.thumbnail.height, rgb: out.thumbnail.rgb)
                                .map { UIImage(cgImage: $0) }
                        }
                        PhotoModel.log(String(format: "panorama: %@, yaw %.1f°, pitch %.1f°", out.frame.file, out.frame.yaw, out.frame.pitch)
                                       + (out.frame.merged.map { String(format: ", %d frames merged (%.1f frames' light)", $0.frames, $0.effective) } ?? "")
                                       + (out.frame.blurPixels.map { String(format: ", %.1f px of blur", $0) } ?? ""))
                    } catch {
                        if self.session === session {
                            problem = (error as NSError).localizedDescription
                            frames.removeAll { $0.id == index }
                        }
                    }
                    writing -= 1
                }
            } catch {
                problem = (error as NSError).localizedDescription
            }
            taking = false
        }
    }

    /// Ends the panorama: what the camera held let go; once its last directions are written, its folder, if it has a
    /// frame (one frame is kept as it is); else nil. The screen is a new panorama's at once.
    func finish(camera: StillCamera?) async -> URL? {
        surveying = false
        surveyTask?.cancel()
        surveyTask = nil
        let ended = session
        let shown = guide
        #if !targetEnvironment(simulator)
        let stats: [String: Any] = ended == nil ? [:] : closedStats ?? motion.end()
        closedStats = nil
        if let camera {
            let (byPlan, held) = (heldByPlan, ended?.pano.exposureHeld == true)
            Task.detached {
                if byPlan { camera.letGo() } else if held { camera.hold(false) }
            }
        }
        #endif
        frames = []
        guide = nil
        target = nil
        plan = nil
        surveyed = []
        heldByPlan = false
        session = nil
        #if targetEnvironment(simulator)
        standInYaw = 0
        looking = Self.standIn(yaw: 0)
        #endif
        guard let ended else { return nil }
        _ = await ended.last?.value
        ended.pano.guide = shown.map { Panorama.Guide($0) }
        #if !targetEnvironment(simulator)
        ended.pano.motion?.samples = stats["samples"] as? Int
        ended.pano.motion?.rate = stats["rate"] as? Double
        #endif
        try? ended.pano.write(ended.folder)
        return ended.pano.frames.isEmpty ? nil : ended.folder
    }

    #if targetEnvironment(simulator)
    /// The stand-in phone, upright, turned `yaw` to the left.
    private static func standIn(yaw: Double) -> Rotation {
        let facingX = Rotation([0, -1, 0, 0, 0, 1, -1, 0, 0])
        let turn = Rotation([cos(yaw), -sin(yaw), 0, sin(yaw), cos(yaw), 0, 0, 0, 1])
        return PanoramaGuide.camera(worldToPhone: facingX * turn.transposed)
    }
    #endif
}

/// The sphere's points over the camera's picture, where they are in the world: a ring for each still to take (the
/// next one filled, to bring into the ring in the middle), a small dot for each taken. `place` turns a point of the
/// frame as the sensor reads it (0 to 1 across and down) into the picture's own, the picture of the size given.
struct PanoramaPoints: View {
    let model: PanoramaModel
    let place: (CGPoint, CGSize) -> CGPoint?

    var body: some View {
        if let now = model.looking {
            GeometryReader { geo in
                let middle = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                let size = model.size
                let steady = model.speed < model.steadyLimit
                // The ring in the middle: whole when the phone is steady enough for the exposure.
                Circle().stroke(Color.fg.opacity(steady ? 1 : 0.5), style: StrokeStyle(lineWidth: 2, dash: steady ? [] : [4, 4]))
                    .frame(width: 34, height: 34).position(middle)
                if let guide = model.guide {
                    let seen = guide.seen(from: now, camera: model.intrinsics, width: size.width, height: size.height,
                                          frames: model.frames.map(\.rotation))
                    ForEach(seen) { s in
                        if let p = place(CGPoint(x: s.x, y: s.y), geo.size), s.target != model.target,
                           p.x > -20, p.y > -20, p.x < geo.size.width + 20, p.y < geo.size.height + 20 {
                            if s.taken {
                                Circle().fill(Color.fg.opacity(0.45)).frame(width: 6, height: 6).position(p)
                            } else {
                                Circle().stroke(Color.fg.opacity(0.8), lineWidth: 1.5).frame(width: 16, height: 16).position(p)
                            }
                        }
                    }
                    // The next one: kept inside the picture's edge when it is outside, to say which way to turn.
                    if let target = model.target,
                       let p = PanoramaGuide.point(target, rotation: now, camera: model.intrinsics, width: size.width, height: size.height)
                        .flatMap({ place(CGPoint(x: $0.0, y: $0.1), geo.size) }) {
                        Circle().fill(Color.fg).frame(width: 14, height: 14)
                            .position(CGPoint(x: min(max(p.x, 12), geo.size.width - 12), y: min(max(p.y, 12), geo.size.height - 12)))
                    }
                } else if model.surveying {
                    // The survey: where it has looked, as the camera sees those places now.
                    ForEach(Array(model.surveyed.enumerated()), id: \.offset) { _, s in
                        if let q = PanoramaGuide.point(.init(yaw: s.yaw, pitch: s.pitch), rotation: now, camera: model.intrinsics,
                                                       width: size.width, height: size.height),
                           let p = place(CGPoint(x: q.0, y: q.1), geo.size), p.x > 0, p.y > 0, p.x < geo.size.width, p.y < geo.size.height {
                            Circle().fill(Color.fg.opacity(0.35)).frame(width: 5, height: 5).position(p)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The panorama's map: the frames taken where they looked (yaw across, growing to the left as the phone turns left;
/// pitch up), the camera's view now, and the targets beside them, the next one lit.
struct PanoramaMap: View {
    let model: PanoramaModel

    private struct Window {
        var minX: Double, maxX: Double, minY: Double, maxY: Double
        var start: Double
    }

    /// Degrees across the map from the first frame (to the left positive), and up.
    private func place(_ r: Rotation, start: Double) -> (Double, Double) {
        let yp = r.yawPitch
        return (remainder(yp.yaw - start, 2 * .pi) * 180 / .pi, yp.pitch * 180 / .pi)
    }

    private func window() -> Window {
        let start = model.guide?.start.yaw ?? model.looking?.yawPitch.yaw ?? 0
        let across = model.guide?.across ?? model.columns
        let up = model.guide?.up ?? model.rows
        let half = (max(model.rows, model.columns) * 180 / .pi) / 2
        var xs: [Double] = [], ys: [Double] = []
        for r in model.frames.map(\.rotation) + (model.looking.map { [$0] } ?? []) {
            let p = place(r, start: start)
            xs += [p.0 - half, p.0 + half]
            ys += [p.1 - half, p.1 + half]
        }
        for s in model.surveyed {
            let x = remainder(s.yaw - start, 2 * .pi) * 180 / .pi, y = s.pitch * 180 / .pi
            xs += [x - half, x + half]
            ys += [y - half, y + half]
        }
        if xs.isEmpty { xs = [-half, half]; ys = [-half, half] }
        var w = Window(minX: xs.min()!, maxX: xs.max()!, minY: ys.min()!, maxY: ys.max()!, start: start)
        // At least three frames across and two up, at most the whole way round.
        let wantX = 3 * across * 180 / .pi, wantY = 2 * up * 180 / .pi
        if w.maxX - w.minX < wantX { let c = (w.maxX + w.minX) / 2; (w.minX, w.maxX) = (c - wantX / 2, c + wantX / 2) }
        if w.maxY - w.minY < wantY { let c = (w.maxY + w.minY) / 2; (w.minY, w.maxY) = (c - wantY / 2, c + wantY / 2) }
        w.minX = max(w.minX, -190); w.maxX = min(w.maxX, 190)
        w.minY = max(w.minY, -95); w.maxY = min(w.maxY, 95)
        return w
    }

    var body: some View {
        GeometryReader { geo in
            let w = window()
            let scale = min(geo.size.width / (w.maxX - w.minX), geo.size.height / (w.maxY - w.minY))
            let middle = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let cx = (w.maxX + w.minX) / 2, cy = (w.maxY + w.minY) / 2
            // Left is positive yaw: the map's x grows the other way.
            let at: (Double, Double) -> CGPoint = { x, y in
                CGPoint(x: middle.x - (x - cx) * scale, y: middle.y - (y - cy) * scale)
            }
            let rowsDeg = model.rows * 180 / .pi, columnsDeg = model.columns * 180 / .pi
            ZStack {
                ForEach(model.frames) { f in
                    let p = place(f.rotation, start: w.start)
                    Group {
                        if let image = f.image {
                            Image(uiImage: image).resizable()
                        } else {
                            Color.raised
                        }
                    }
                    .frame(width: rowsDeg * scale, height: columnsDeg * scale)
                    .overlay(Rectangle().stroke(Color.line, lineWidth: 0.5))
                    .rotationEffect(.radians(f.roll))
                    .position(at(p.0, p.1))
                    .accessibilityHidden(true)
                }
                if let guide = model.guide {
                    let taken = model.frames.map(\.rotation)
                    ForEach(guide.targets(), id: \.self) { t in
                        let x = remainder(t.yaw - w.start, 2 * .pi) * 180 / .pi, y = t.pitch * 180 / .pi
                        if x > w.minX, x < w.maxX, y > w.minY, y < w.maxY, !guide.taken(t, by: taken) {
                            Circle().stroke(t == model.target ? Color.fg : Color.muted, lineWidth: t == model.target ? 2 : 1)
                                .frame(width: 10, height: 10)
                                .position(at(x, y))
                        }
                    }
                }
                if model.guide == nil {
                    ForEach(Array(model.surveyed.enumerated()), id: \.offset) { _, s in
                        let x = remainder(s.yaw - w.start, 2 * .pi) * 180 / .pi, y = s.pitch * 180 / .pi
                        if x > w.minX, x < w.maxX, y > w.minY, y < w.maxY {
                            Circle().fill(Color.muted).frame(width: 4, height: 4).position(at(x, y))
                        }
                    }
                }
                if let now = model.looking {
                    let p = place(now, start: w.start)
                    Rectangle().stroke(Color.fg, lineWidth: 1.5)
                        .frame(width: rowsDeg * scale, height: columnsDeg * scale)
                        .rotationEffect(.radians(PanoramaGuide.roll(now)))
                        .position(at(p.0, p.1))
                }
            }
        }
        .clipped()
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The panorama's map")
        .accessibilityValue(model.frames.isEmpty ? (model.surveying ? "Surveying" : "No frame yet") : "\(model.frames.count) frames")
        .accessibilityIdentifier("panorama.map")
    }
}
