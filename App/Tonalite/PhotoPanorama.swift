// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's guided panorama (docs/PANORAMA.md, "Taking one"). It has no web counterpart. One lens (ultra wide,
// main or telephoto) alone. The phone's motion (Core Motion, a hundred times a second, Capture's MotionLog) says where
// it looks, and is written beside the frames (`motion.csv`). A survey first, if wanted: the phone is swept over what
// the panorama should hold, and the exposure, the frames a direction and the part of the sphere to take come from what
// it saw (Still's PanoramaSurvey). The first photo is the person's, of their subject: what it is focused on, every
// other frame is, and with no survey its exposure is theirs too; or, with Vary, each direction is exposed for what it
// sees (Still's PanoramaExposures). The sphere's points (Still's PanoramaGuide), spaced by
// the lens, are drawn over the camera's picture where they are in the world, and under them the frames taken, as the
// sensor gave them, where they were taken: once for each refresh of the screen, for the moment of the frame the picture
// shows (the motion at that frame's time), so that they move with the picture and nothing else on the screen is laid
// out again as the phone turns. Each direction is several of the sensor's frames in a row, merged into one mosaic while
// the phone moves on (Still's BurstMerge, PanoramaCapture), behind everything the screen needs, and written to the
// panorama's folder under Documents/Shots with `panorama.json` (Still's Panorama). With Auto, a direction is taken when
// the camera is on a point and steady enough for its exposure (Still's PanoramaAuto). The simulator, which has neither
// camera nor motion, takes a made-up world (Still's TestWorld), each frame turned a step to the left.

import Capture
import QuartzCore
import Still
import SwiftUI
import os

/// The panorama's choices, kept in the app's defaults.
enum PanoramaOptions {
    static let onKey = "photo.panorama"
    static let lensKey = "photo.panorama.lens"
    static let holdKey = "photo.panorama.hold"
    /// Each direction exposed for what it sees, the focus and the white held: off, one exposure for all of them.
    static let varyKey = "photo.panorama.vary"
    static let autoKey = "photo.panorama.auto"
    /// The sensor's frames of each direction kept beside the merge of them, for a server to merge again.
    static let keepKey = "photo.panorama.keepFrames"
    /// Seconds the points are drawn later (or, negative, sooner) than the frame the picture is taken to show: no
    /// control sets it; given when the app is launched (`-photo.panorama.pointsLater 0.02`) to settle, on a phone and
    /// by eye, whether the points lead or trail the picture as it turns.
    static let laterKey = "photo.panorama.pointsLater"

    /// Auto as the camera's screen has it (on until switched off), for the model, which says when a direction is due.
    static var auto: Bool { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }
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
        /// One of its frames as the sensor gave it, small, its edge drawn; nil for the moment it takes to make.
        var image: UIImage?
    }

    /// What a direction waits for while the camera is on its point, said in the picture.
    enum Waiting {
        /// The phone turns too fast for the exposure.
        case still
        /// The directions before it are still being merged and written, as many as may wait.
        case saving
        /// Auto is off.
        case shutter

        var words: String {
            switch self {
            case .still: "Hold still"
            case .saving: "Saving, a moment"
            case .shutter: "Take it"
            }
        }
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
        /// The light each direction was given, where each is exposed on its own; nil, one exposure for all.
        var exposures: PanoramaExposures?
        /// What one frame of the camera's may be exposed with.
        var limits: Bracketing.Limits?

        init(folder: URL, pano: Panorama) { (self.folder, self.pano) = (folder, pano) }
    }

    var frames: [Taken] = []
    /// Where the camera looks now, by the motion's newest reading; nil before the first. The screen does not watch
    /// it: it changes with every reading, and a screen laid out again for each (the whole camera's, every point a view
    /// of its own, 33 times a second, in no step with the screen's refresh or the picture's frames) did not move
    /// smoothly (the owner, 2026-12-23). What is drawn from where the camera looks asks `shown` at each refresh.
    @ObservationIgnored var looking: Rotation?
    /// Auto's reading of the motion: whether the camera is on the next point, and still enough. Not watched either.
    @ObservationIgnored private(set) var auto = PanoramaAuto()
    /// The subject is close enough to move against what is behind it: how to turn the phone is said under the ring until the next
    /// frame is taken.
    private(set) var isClose = false
    /// Why a direction the camera looks at is not taken yet; nil when there is nothing to say.
    private(set) var waiting: Waiting?
    /// Where the camera looks is being read (a phone's motion; the simulator's stand-in phone).
    private(set) var reading = false
    /// Goes up while Auto is on and a direction should be taken by itself: the camera's screen takes it.
    private(set) var due = 0
    private(set) var guide: PanoramaGuide?
    /// The guide's points, those taken and those still open, sorted when a frame or the guide changes (`sort`).
    private(set) var points: PanoramaGuide.Points?
    private(set) var target: PanoramaGuide.Target?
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
    /// The camera holds an exposure set for it: what the survey planned, or the first frame's own split again (not
    /// that exposure as the camera had it). Let go at the end, where a hold as it was is only unlocked.
    private var heldByPlan = false
    /// Frames a direction where the first frame's exposure was split again (`PanoramaSurvey.split`); nil, with no
    /// survey, `burstWithoutSurvey`.
    private var splitBurst: Int?
    private let box = MotionBox()
    #if !targetEnvironment(simulator)
    private let motion = MotionLog()
    /// What the motion's file held when the camera closed with a panorama not ended yet (`close` before `finish`).
    private var closedStats: [String: Any]?
    #endif
    /// The camera whose preview the points are drawn over: its newest frame's time says which moment the picture shows.
    @ObservationIgnored private weak var shownBy: StillCamera?
    /// `PanoramaOptions.laterKey`.
    static let pointsLater = UserDefaults.standard.double(forKey: PanoramaOptions.laterKey)
    /// The simulator's stand-in phone: where it looks.
    private var standInYaw = 0.0

    /// Frames a direction when no survey said: enough to halve the sensor's noise.
    static let burstWithoutSurvey = 4
    /// How bright the scene is shown in the first frame over the picture, and so in the others (`Glance.level`).
    @ObservationIgnored private var glanceLevel: Double?
    /// Directions that may wait to be merged before the shutter waits for them: each holds its frames in memory, 26 MB
    /// a frame. Two; up to four while the app may still take a gigabyte and a half.
    static var mostWriting: Int {
        #if targetEnvironment(simulator)
        return 2
        #else
        return os_proc_available_memory() > 1_500_000_000 ? 4 : 2
        #endif
    }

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
        case .ultraWide, .front: 0.3
        }
    }

    /// The lens's intrinsics, from its field of view.
    var intrinsics: Intrinsics { Intrinsics(fieldOfView: rows * 180 / .pi, width: size.width, height: size.height) }

    /// The lens's fields of view across and up as the phone is held now (upright or on its side).
    private func held(_ now: Rotation) -> (across: Double, up: Double) {
        abs(sin(PanoramaGuide.roll(now))) > 0.7 ? (columns, rows) : (rows, columns)
    }

    /// `camera`: the one whose preview the points are drawn over.
    func open(lens: CaptureCamera, fieldOfView degrees: Double, size: (width: Int, height: Int), camera: StillCamera? = nil) {
        self.lens = lens
        self.size = size
        rows = degrees * .pi / 180
        columns = 2 * atan(tan(rows / 2) * Double(size.height) / Double(size.width))
        shownBy = camera
        #if targetEnvironment(simulator)
        looking = Self.standIn(yaw: standInYaw)
        reading = true
        #else
        guard motion.available else { return }
        let box = box
        box.clear()
        reading = true
        // On the motion's own queue, a hundred times a second. Every third sample, the model says which point is next
        // and whether a direction is due; what is drawn reads the motion kept by itself (`shown`).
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
        reading = false
        shownBy = nil
        looking = nil
    }

    /// True while what is drawn has a motion to follow that comes by itself: a phone's. The simulator's stand-in phone
    /// turns only as frames are taken, and what is drawn follows it by what `shown` reads there.
    var moving: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return reading
        #endif
    }

    /// Where the camera looked for the picture on the screen now: the motion kept, at the middle of the exposure of
    /// the newest frame the camera handed over (`MotionTrack.shownMoment`; the motion and the frames are on one
    /// clock). The motion's newest reading is some hundredths of a second ahead of the picture: points drawn from it
    /// ran ahead of the picture as the phone turned and fell back as it stopped. Asked once for each refresh of the
    /// screen by what is drawn; nil before the motion's first reading.
    func shown() -> Rotation? {
        #if targetEnvironment(simulator)
        // The stand-in phone has no clock to draw by: read here, what is drawn follows it as it turns.
        return reading ? Self.standIn(yaw: standInYaw) : nil
        #else
        guard reading else { return nil }
        let moment = MotionTrack.shownMoment(now: CACurrentMediaTime(), frame: shownBy?.newest, later: Self.pointsLater)
        return box.rotation(at: moment) ?? looking
        #endif
    }

    private func moved() {
        // A sample that crossed to the main actor after the camera closed is not followed.
        guard reading, let now = box.last else { return }
        looking = now.rotation
        updateTarget()
        var aimed = false
        // Any point still to take, not only the one aimed for: that one may be a point left out, elsewhere.
        if let guide, !frames.isEmpty, let point = points?.nearest(looking: now.rotation) {
            aimed = guide.aimed(now.rotation, at: point, share: 0.05)
        }
        auto.sees(time: now.time, speed: now.speed, aimed: aimed, seconds: frameSeconds, focal: intrinsics.focal)
        say()
        if shouldTakeByItself, PanoramaOptions.auto { due += 1 }
    }

    /// How long a frame taken now would be: as the camera's frames are, whoever chose it; where each direction is
    /// exposed on its own, as the camera's exposure of this one would be split.
    private var frameSeconds: Double {
        if session?.exposures != nil, let limits = session?.limits, let now = shownBy?.newestExposure, now.light > 0 {
            return PanoramaExposures.split(light: now.light, own: now.seconds, limits: limits, focal: intrinsics.focal,
                                           frames: Self.burstWithoutSurvey).exposureSeconds
        }
        return shownBy?.newest?.exposureSeconds ?? 0
    }

    /// Sorts the guide's points again: a frame or the guide changed.
    private func sort() {
        points = guide.map { PanoramaGuide.Points($0, frames: frames.map(\.rotation)) }
        updateTarget()
    }

    /// The next point, once the first photo is taken: that one is where the person wants it.
    private func updateTarget() {
        var next: PanoramaGuide.Target?
        if let points, let looking, !frames.isEmpty { next = points.next(looking: looking) }
        // Set only when it changes: the screen watches it.
        if next != target { target = next }
    }

    /// Says why the direction the camera looks at is not taken; set only when it changes, as the target is.
    private func say() {
        var now: Waiting?
        if !frames.isEmpty, !taking, !surveying {
            switch auto.state {
            case .away, .settling: now = nil
            case .unsteady: now = .still
            case .due: now = writing >= Self.mostWriting ? .saving : PanoramaOptions.auto ? nil : .shutter
            }
        }
        if now != waiting { waiting = now }
    }

    /// True when Auto should take a direction now: the first photo taken, the camera on a point and steady enough for
    /// the exposure (PanoramaAuto), and room for its frames beside those still being merged.
    var shouldTakeByItself: Bool {
        !taking && !surveying && !frames.isEmpty && auto.state == .due && writing < Self.mostWriting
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
        sort()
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
                let sample = await CameraCalls.get { () -> PanoramaSurvey.Sample? in
                    guard let got = try? camera.grab(),
                          let looking = box.rotation(at: got.frame.camera.time + (got.frame.camera.exposureSeconds ?? 0) / 2) else { return nil }
                    return PanoramaCapture.sample(got.frame, looking: looking)
                }
                if let sample, let self, self.surveying {
                    self.survey.add(sample)
                    self.surveyed.append(sample)
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        #endif
    }

    /// Ends the survey: the camera holds the exposure it asked for (`byHand`: the one set by hand stays, the white
    /// alone is held; `vary`: nothing is held yet, each direction will be exposed on its own), and the guide's points
    /// cover what was looked at. The autofocus goes on until the first photo.
    func endSurvey(camera: StillCamera?, vary: Bool, byHand: Bool) {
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
        if let camera, byHand || !vary {
            CameraCalls.set {
                if byHand {
                    camera.hold(true, focusing: true)
                } else {
                    camera.hold(seconds: plan.exposureSeconds, iso: Float(plan.iso), lensPosition: nil, focusing: true)
                }
            }
        }
        #endif
        // The points from the middle of what was looked at; with nothing left out, from where the camera looks now.
        let yp = now.yawPitch
        let start = plan.extent.map { PanoramaGuide.Target(yaw: $0.yaw, pitch: ($0.low + $0.high) / 2) }
            ?? PanoramaGuide.Target(yaw: yp.yaw, pitch: yp.pitch)
        guide = PanoramaGuide(across: across, up: up, start: start, overlap: plan.overlap, extent: plan.extent)
        sort()
        PhotoModel.log(String(format: "panorama survey: %d looks, %.1f stops of scene; %@ 1/%.0f s at ISO %.0f, %d frames a direction, %d points",
                              surveyed.count, plan.sceneStops, vary && !byHand ? "each direction on its own, for all of them" : "held",
                              1 / plan.exposureSeconds, plan.iso, plan.burst, guide?.targets().count ?? 0)
                       + (plan.notes.isEmpty ? "" : "; " + plan.notes.joined(separator: "; ")))
    }

    // MARK: The frames

    /// Takes a direction: its frames now, merged and written while the phone moves on. The first, the person's photo of
    /// their subject, makes the panorama's folder and holds the focus it has for the others; with no survey, its
    /// exposure too. `vary`: held but for the exposure, which each direction has its own of (not one set by hand).
    /// `keep`: the sensor's frames kept too.
    func take(camera: StillCamera?, hold: Bool, vary: Bool, keep: Bool, byHand: Bool, newFolder: (Date) -> URL) {
        guard !taking else { return }
        if surveying { endSurvey(camera: camera, vary: hold && vary, byHand: byHand) }
        guard writing < Self.mostWriting else { problem = "Saving the last frames: a moment."; return }
        guard let rotation = looking else { problem = "The phone's motion is not read yet."; return }
        taking = true
        problem = nil
        let date = Date()
        if session == nil {
            let url = newFolder(date)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // For the whole of this panorama, whatever is chosen on the screen meanwhile.
            let each = hold && vary && !byHand
            var pano = Panorama(taken: ISO8601DateFormatter().string(from: date), lens: lens.rawValue, exposureHeld: !each && (hold || plan != nil))
            pano.survey = plan
            pano.notes = ["the frames' rotations from the phone's motion (Core Motion) at the middle of each exposure, refined by the merge"]
            if each {
                pano.notes.append(String(format: "each direction exposed for what it sees, at most %.0f stops from its neighbours; the focus and the white held",
                                         log2(PanoramaExposures.apart)) + (plan == nil ? "" : "; the survey's exposure not used"))
            }
            #if !targetEnvironment(simulator)
            pano.device = StillCamera.model
            // The motion from a second before the first frame, beside the frames.
            motion.begin(in: url)
            pano.motion = Panorama.Motion()
            #endif
            session = Session(folder: url, pano: pano)
            if each {
                session?.exposures = PanoramaExposures()
                session?.limits = camera?.limits
                // What it holds, the white and the focus, is let go at the end as a plan's is.
                heldByPlan = true
            }
        }
        guard let session else { taking = false; return }
        session.count += 1
        let index = session.count
        // The person's own: none taken yet, or none that came.
        let first = frames.isEmpty
        let folder = session.folder, lensName = lens.rawValue
        let fieldOfView = rows * 180 / .pi
        let aimedAt = guide.flatMap { g in target.flatMap { g.targets().firstIndex(of: $0) } }
        let box = box
        #if targetEnvironment(simulator)
        let k = intrinsics
        // Each its own: the first's light, then twice and half of it in turn.
        let more = session.exposures == nil ? 1 : [0.5, 1, 2][index % 3], white = session.exposures == nil ? 0.8 : 0.4
        let grab: @Sendable () throws -> (frames: [ShotWriter.Frame], orientation: UInt16) = {
            var f = TestWorld.frame(name: "main", rotation: rotation, camera: k, width: Int(k.cx * 2), height: Int(k.cy * 2),
                                    exposure: white * more, vignette: 0.25, time: date.timeIntervalSince1970)
            f.camera.iso = f.camera.iso.map { $0 * more }
            return ([f], 6)
        }
        let model = "iPhone"
        #else
        guard let camera else { taking = false; return }
        // Not once an exposure is set by hand, which is then every direction's.
        let exposures = byHand ? nil : session.exposures
        let holdFirst = hold && first && plan == nil && exposures == nil
        let holdFocus = first && (hold || plan != nil)
        let reach = max(rows, columns), focal = intrinsics.focal, usual = Self.burstWithoutSurvey
        // With no survey and no exposure set by hand, the exposure the camera has is split again for a hand held
        // still (`PanoramaSurvey.split`): a shorter frame at a higher ISO, and more frames a direction. The camera by
        // itself holds 1/15 s in a room, which a hand blurs by four pixels.
        let split: PanoramaSurvey.Split? = {
            guard holdFirst, !byHand, let has = camera.held, let limits = camera.limits else { return nil }
            let s = PanoramaSurvey.split(seconds: has.seconds, iso: has.iso, limits: limits, focal: intrinsics.focal,
                                         frames: Self.burstWithoutSurvey)
            return s.note == nil ? nil : s
        }()
        if let split, let note = split.note {
            splitBurst = split.burst
            heldByPlan = true
            session.pano.notes.append(note)
            PhotoModel.log("panorama: " + note)
        }
        let count = plan?.burst ?? splitBurst ?? Self.burstWithoutSurvey
        let grab: @Sendable () throws -> (frames: [ShotWriter.Frame], orientation: UInt16) = {
            // The first photo's focus, once the lens has stopped moving, is every other frame's.
            if holdFocus { camera.holdFocus() }
            // Each direction on its own: what the camera chose for it, no further from its neighbours than they may be,
            // split for a hand held still (and the first's white and focus, for all of them); then the camera chooses
            // again as the phone turns.
            if let exposures, let own = camera.metered(), let limits = camera.limits {
                let light = exposures.light(metered: own.light, looking: rotation, reach: reach)
                let s = PanoramaExposures.split(light: light, own: own.seconds, limits: limits, focal: focal, frames: usual)
                defer { camera.meter() }
                return try camera.burst(s.burst, seconds: s.exposureSeconds, iso: Float(s.iso))
            }
            // With no survey, the first frame is held as it is taken: the white and focus it has, the others' too, and
            // the exposure it has, or that exposure split again (the frames wait until the camera has it).
            if holdFirst {
                if let split {
                    camera.hold(seconds: split.exposureSeconds, iso: Float(split.iso), lensPosition: nil)
                    camera.settle(seconds: split.exposureSeconds)
                } else {
                    camera.hold(true)
                }
            }
            return try camera.burst(count)
        }
        let model = StillCamera.model
        #endif
        Task {
            do {
                let got = try await CameraCalls.run { try grab() }
                // Where the first of them looked: the direction's place on the screen, whichever frame its merge brings
                // the others to.
                let shot = got.frames[0]
                let seen = box.rotation(at: shot.camera.time + (shot.camera.exposureSeconds ?? 0) / 2) ?? rotation
                var point = aimedAt
                if self.session === session {
                    frames.append(Taken(id: index, rotation: seen, image: nil))
                    if let light = shot.light { session.exposures?.add(seen, light: light) }
                    if first {
                        // The points begin at the subject; after a survey, over the part it saw, and the subject.
                        let yp = seen.yawPitch
                        if var g = guide {
                            g.start = PanoramaGuide.Target(yaw: yp.yaw, pitch: yp.pitch)
                            g.extent = g.extent?.including(yaw: yp.yaw, pitch: yp.pitch, across: g.across, up: g.up)
                            guide = g
                            point = g.targets().firstIndex { PanoramaGuide.angle($0.direction, seen.forward) < 1e-6 }
                        } else {
                            var share = Self.overlap(lens)
                            #if !targetEnvironment(simulator)
                            // A subject close by moves against what is behind it: the frames share more of each other.
                            if let now = camera.lensNow, let nearest = now.nearest,
                               let near = PanoramaSurvey.focused(lensPosition: Double(now.position), nearest: Double(nearest) / 100) {
                                let close = PanoramaSurvey.overlap(share, near: near, focal: intrinsics.focal, across: columns)
                                if close.overlap > share {
                                    share = close.overlap
                                    session.pano.notes.append(String(format: "the subject is about %.1f m away: it moves %.0f pixels between frames, which share %.0f %% of each other",
                                                                     near, close.pixels, share * 100))
                                    isClose = true
                                }
                            }
                            #endif
                            guide = PanoramaGuide(first: seen, rows: rows, columns: columns, overlap: share)
                        }
                    }
                    #if targetEnvironment(simulator)
                    // The stand-in phone turns to the next target, as a hand would.
                    standInYaw += (guide?.across ?? 0.8) * 0.7
                    looking = Self.standIn(yaw: standInYaw)
                    #else
                    if first, let h = camera.held {
                        var held = Panorama.Held(from: plan != nil ? "survey" : "first")
                        (held.lensPosition, held.whiteBalanceGains) = (h.lensPosition, h.whiteBalanceGains)
                        if session.exposures == nil { (held.exposureSeconds, held.iso) = (h.seconds, h.iso) }
                        session.pano.held = held
                    }
                    #endif
                    auto.taken()
                    sort()
                    show(shot, for: index, of: session)
                }
                // The frames merged and written after the direction before them, while the phone moves on: on every core,
                // but behind the motion, the camera's frames and the screen. Beside them, as it was until 2026-12-24, it
                // held them up for as long as it ran, and the points trailed the picture after each direction.
                writing += 1
                let before = session.last
                let track = box.copy, target = point
                session.last = Task(priority: .utility) {
                    _ = await before?.value
                    do {
                        let frame = try await Task.detached(priority: .utility) {
                            try PanoramaCapture.write(got.frames, index: index, lens: lensName, orientation: got.orientation, looking: seen,
                                                      track: track.isEmpty ? nil : track, target: target, fieldOfView: fieldOfView,
                                                      keep: keep, folder: folder, date: date, model: model)
                        }.value
                        session.pano.frames.append(frame)
                        try? session.pano.write(folder)
                        PhotoModel.log(String(format: "panorama: %@, yaw %.1f°, pitch %.1f°", frame.file, frame.yaw, frame.pitch)
                                       + (frame.merged.map { String(format: ", %d frames merged (%.1f frames' light)", $0.frames, $0.effective) } ?? "")
                                       + (frame.blurPixels.map { String(format: ", %.1f px of blur", $0) } ?? ""))
                    } catch {
                        if self.session === session {
                            problem = (error as NSError).localizedDescription
                            frames.removeAll { $0.id == index }
                            sort()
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

    /// One of a direction's frames as the sensor gave it, small, for the picture: made aside, there a moment later.
    private func show(_ shot: ShotWriter.Frame, for index: Int, of session: Session) {
        let level = glanceLevel
        Task {
            let made = await Task.detached(priority: .userInitiated) { () -> (image: UIImage?, level: Double) in
                let glance = PanoramaCapture.glance(shot, level: level)
                return (Self.edged(glance), glance.level)
            }.value
            guard self.session === session, let i = frames.firstIndex(where: { $0.id == index }) else { return }
            if glanceLevel == nil { glanceLevel = made.level }
            frames[i].image = made.image
        }
    }

    /// The small picture of a frame with its edge drawn, to tell it from the camera's picture under it.
    nonisolated private static func edged(_ glance: PanoramaCapture.Glance) -> UIImage? {
        guard let picture = PhotoModel.picture(width: glance.width, height: glance.height, rgb: glance.rgb),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: glance.width, height: glance.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: glance.width, height: glance.height)
        context.draw(picture, in: whole)
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.stroke(whole.insetBy(dx: 1, dy: 1), width: 2)
        return context.makeImage().map { UIImage(cgImage: $0) }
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
            CameraCalls.set {
                if byPlan { camera.letGo() } else if held { camera.hold(false) }
            }
        }
        #endif
        frames = []
        guide = nil
        sort()
        auto = PanoramaAuto()
        waiting = nil
        isClose = false
        glanceLevel = nil
        plan = nil
        surveyed = []
        heldByPlan = false
        splitBurst = nil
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

/// The square about `middle`, `size` across: a circle's box.
private func around(_ middle: CGPoint, _ size: CGFloat) -> CGRect {
    CGRect(x: middle.x - size / 2, y: middle.y - size / 2, width: size, height: size)
}

/// Over the camera's picture, where they are in the world: the frames taken, as the sensor gave them, at three tenths
/// of their strength; over them the sphere's points, a ring for each still to take (the next one filled, to bring into
/// the ring in the middle; those left out between points taken in yellow) and a small dot for each taken. `place` turns a point of the frame as the sensor reads it (0
/// to 1 across and down) into the picture's own, the picture of the size given.
///
/// Drawn again at each refresh of the screen while the phone's motion is read, for where the camera looked in the frame
/// the picture shows (`PanoramaModel.shown`), the frames and the points for the same moment: they move with the
/// picture, as often as the screen is drawn, and no view is laid out for it.
struct PanoramaPoints: View {
    let model: PanoramaModel
    let place: (CGPoint, CGSize) -> CGPoint?

    /// What one refresh draws, in the picture's own points.
    private struct Marks {
        var taken: [CGPoint] = []
        var open: [CGPoint] = []
        /// Left out between points taken.
        var holes: [CGPoint] = []
        var next: CGPoint?
        var nextIsHole = false
        var surveyed: [CGPoint] = []
    }

    private func marks(for now: Rotation, in size: CGSize) -> Marks {
        var out = Marks()
        let frame = model.size, camera = model.intrinsics
        func at(_ t: PanoramaGuide.Target) -> CGPoint? {
            guard let q = PanoramaGuide.point(t, rotation: now, camera: camera, width: frame.width, height: frame.height) else { return nil }
            return place(CGPoint(x: q.0, y: q.1), size)
        }
        func inside(_ t: PanoramaGuide.Target) -> CGPoint? {
            guard let p = at(t), p.x > -20, p.y > -20, p.x < size.width + 20, p.y < size.height + 20 else { return nil }
            return p
        }
        if let points = model.points {
            let target = model.target
            out.taken = points.taken.compactMap(inside)
            out.holes = points.holes.compactMap { $0 == target ? nil : inside($0) }
            out.open = points.open.compactMap { $0 == target || points.holes.contains($0) ? nil : inside($0) }
            out.nextIsHole = target.map(points.holes.contains) ?? false
            // The next one: kept inside the picture's edge when it is outside, to say which way to turn.
            if let target, let p = at(target) {
                out.next = CGPoint(x: min(max(p.x, 16), size.width - 16), y: min(max(p.y, 16), size.height - 16))
            }
        } else if model.surveying {
            // The survey: where it has looked, as the camera sees those places now.
            out.surveyed = model.surveyed.compactMap { inside(PanoramaGuide.Target(yaw: $0.yaw, pitch: $0.pitch)) }
        }
        return out
    }

    /// A ring's line over a darker one, to be seen on a bright picture too.
    private func ring(_ context: GraphicsContext, _ box: CGRect, _ colour: Color, width: CGFloat, dash: [CGFloat] = []) {
        let path = Path(ellipseIn: box)
        context.stroke(path, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: width + 2, dash: dash))
        context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, dash: dash))
    }

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: !model.moving)) { _ in
                let now = model.shown()
                let drawn = now.map { marks(for: $0, in: geo.size) }
                // The middle's ring is there once there is a point to bring into it.
                let state = model.frames.isEmpty ? nil : model.auto.state
                ZStack {
                    if let now, let corner = place(.zero, geo.size), let along = place(CGPoint(x: 1, y: 0), geo.size),
                       let down = place(CGPoint(x: 0, y: 1), geo.size) {
                        FloatingFrames(frames: model.frames, now: now, camera: model.intrinsics, size: model.size,
                                       corner: corner, along: along, down: down)
                    }
                    Canvas { context, size in
                        guard let drawn else { return }
                        for p in drawn.taken { context.fill(Path(ellipseIn: around(p, 6)), with: .color(Color.fg.opacity(0.6))) }
                        for p in drawn.open { ring(context, around(p, 16), Color.fg.opacity(0.85), width: 1.5) }
                        for p in drawn.holes { ring(context, around(p, 16), Color.warning, width: 2.5) }
                        if let p = drawn.next {
                            context.fill(Path(ellipseIn: around(p, 20)), with: .color(.black.opacity(0.35)))
                            context.fill(Path(ellipseIn: around(p, 16)), with: .color(drawn.nextIsHole ? Color.warning : Color.pick))
                        }
                        for p in drawn.surveyed { context.fill(Path(ellipseIn: around(p, 5)), with: .color(Color.fg.opacity(0.5))) }
                        // The ring in the middle: dashed while the phone turns too fast, lit with the point in it.
                        if let state {
                            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
                            switch state {
                            case .away: ring(context, around(middle, 40), Color.fg.opacity(0.85), width: 2)
                            case .unsteady: ring(context, around(middle, 40), Color.pick, width: 2.5, dash: [5, 5])
                            case .settling, .due: ring(context, around(middle, 40), Color.pick, width: 3.5)
                            }
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The frames taken, small and whole, each where it was taken (Still's PanoramaOverview), not merged; over them a
/// yellow dot for each point left out between those taken, and the outline of what the camera sees now, held at the side when it looks past them. The pictures are drawn again when
/// one more is taken; the outline alone follows the phone.
struct PanoramaMap: View {
    let model: PanoramaModel

    /// As large as it gets: a panorama all the way round is this wide, one or two frames this high.
    private static let within = (width: 240.0, height: 72.0)
    /// The outline may be drawn this far past the frames: the panel's own edge.
    static let margin: CGFloat = 8
    /// A picture's own size: any will do, its place's transform takes it there.
    private static let picture = CGRect(x: 0, y: 0, width: 100, height: 75)

    private static func transform(_ p: PanoramaOverview.Place) -> CGAffineTransform {
        let (w, h) = (Double(picture.width), Double(picture.height))
        return CGAffineTransform(a: p.along.x / w, b: p.along.y / w, c: p.down.x / h, d: p.down.y / h, tx: p.corner.x, ty: p.corner.y)
    }

    var body: some View {
        let frames = model.frames
        let holes = model.points?.holes ?? []
        let map = PanoramaOverview(frames: frames.map(\.rotation), camera: model.intrinsics,
                                   width: model.size.width, height: model.size.height, within: Self.within)
        ZStack {
            Canvas { context, _ in
                for (frame, place) in zip(frames, map.places) {
                    let there = Self.transform(place)
                    var turned = context
                    turned.concatenate(there)
                    if let image = frame.image {
                        turned.draw(Image(uiImage: image).interpolation(.medium), in: Self.picture)
                    } else {
                        turned.fill(Path(Self.picture), with: .color(Color.raised))
                    }
                    context.stroke(Path(Self.picture).applying(there), with: .color(.black.opacity(0.6)), lineWidth: 0.5)
                }
                for t in holes {
                    let p = map.place(.camera(yaw: t.yaw, pitch: t.pitch)).middle
                    context.fill(Path(ellipseIn: around(CGPoint(x: p.x, y: p.y), 9)), with: .color(.black.opacity(0.6)))
                    context.fill(Path(ellipseIn: around(CGPoint(x: p.x, y: p.y), 6)), with: .color(Color.warning))
                }
            }
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.moving)) { _ in
                let now = model.shown()
                Canvas { context, _ in
                    guard let now else { return }
                    var place = map.place(now)
                    place.middle = (min(max(place.middle.x, 0), map.width), min(max(place.middle.y, 0), map.height))
                    let outline = Path(Self.picture)
                        .applying(Self.transform(place).concatenating(CGAffineTransform(translationX: Self.margin, y: Self.margin)))
                    context.stroke(outline, with: .color(.black.opacity(0.5)), lineWidth: 3)
                    context.stroke(outline, with: .color(Color.pick), lineWidth: 1.5)
                }
            }
            .padding(-Self.margin)
        }
        .frame(width: map.width, height: map.height)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Where the frames were taken")
        .accessibilityValue("\(frames.count) frame\(frames.count == 1 ? "" : "s")" + (holes.isEmpty ? "" : ", \(holes.count) left out between them"))
        .identified("panorama.map")
    }
}

/// The frames taken, floating in the camera's picture where they were taken: each a flat picture seen from where the
/// camera looks now, which the graphics processor turns (a layer's own transform), in tiles where the lens is wide
/// (`PanoramaGuide.floating`). All of them together at three tenths of their strength, so that where they lie over one
/// another the camera's picture shows through as much. `corner`, `along`, `down`: where the picture has the sensor's
/// first corner, the end of its first row and of its first column.
private struct FloatingFrames: UIViewRepresentable {
    let frames: [PanoramaModel.Taken]
    let now: Rotation
    let camera: Intrinsics
    let size: (width: Int, height: Int)
    let corner: CGPoint
    let along: CGPoint
    let down: CGPoint

    static let strength: Float = 0.3

    final class Host: UIView {
        /// Each frame's tiles, by the frame's number.
        var tiles: [Int: [CALayer]] = [:]
    }

    /// A tile's own size: any will do, its transform takes it to the screen.
    private static let tile = CGSize(width: 100, height: 75)

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.isUserInteractionEnabled = false
        v.clipsToBounds = true
        v.layer.opacity = Self.strength
        v.layer.allowsGroupOpacity = true
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let kept = Set(frames.map(\.id))
        for (id, layers) in v.tiles where !kept.contains(id) {
            layers.forEach { $0.removeFromSuperlayer() }
            v.tiles[id] = nil
        }
        for frame in frames {
            guard let image = frame.image?.cgImage else { continue }
            let layers = v.tiles[frame.id] ?? make(image, in: v)
            v.tiles[frame.id] = layers
            let places = PanoramaGuide.floating(frame: frame.rotation, now: now, camera: camera, width: size.width, height: size.height,
                                                corner: (Double(corner.x), Double(corner.y)), along: (Double(along.x), Double(along.y)),
                                                down: (Double(down.x), Double(down.y)))
            for (layer, m) in zip(layers, places) {
                guard let m else { layer.isHidden = true; continue }
                layer.isHidden = false
                layer.transform = Self.transform(m)
            }
        }
    }

    /// A frame's tiles, each with its part of the picture, in the view.
    private func make(_ image: CGImage, in v: Host) -> [CALayer] {
        let (across, down) = PanoramaGuide.tiles(camera: camera, width: size.width, height: size.height)
        var out: [CALayer] = []
        for j in 0..<down {
            for i in 0..<across {
                let layer = CALayer()
                layer.anchorPoint = .zero
                layer.bounds = CGRect(origin: .zero, size: Self.tile)
                layer.position = .zero
                layer.contents = image
                layer.contentsGravity = .resize
                layer.contentsRect = CGRect(x: CGFloat(i) / CGFloat(across), y: CGFloat(j) / CGFloat(down),
                                            width: 1 / CGFloat(across), height: 1 / CGFloat(down))
                layer.isHidden = true
                v.layer.addSublayer(layer)
                out.append(layer)
            }
        }
        return out
    }

    /// The 3 × 3 that takes a tile's place (0 to 1) to the screen as a layer's transform, of the tile's own points.
    private static func transform(_ m: [Double]) -> CATransform3D {
        let (w, h) = (Double(tile.width), Double(tile.height))
        var t = CATransform3DIdentity
        (t.m11, t.m12, t.m14) = (CGFloat(m[0] / w), CGFloat(m[3] / w), CGFloat(m[6] / w))
        (t.m21, t.m22, t.m24) = (CGFloat(m[1] / h), CGFloat(m[4] / h), CGFloat(m[7] / h))
        (t.m41, t.m42, t.m44) = (CGFloat(m[2]), CGFloat(m[5]), CGFloat(m[8]))
        return t
    }
}
