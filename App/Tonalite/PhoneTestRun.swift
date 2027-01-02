// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The camera tried by the app itself, on the phone (PhoneTest.swift; docs/PHONE-TEST.md): the real photo and video cameras, opened
// and left, their lenses and modes changed, photos taken, as fast as a person could and for as long; each thing timed, and what
// went wrong said. It presses what a person presses: the camera's own choices (the app's defaults, which the screen follows) and the
// shutter's own function. What is being tried is written down first, so that a run the app stopped in says where.
//
// Its photos are deleted once they are merged, by the names it wrote down; the camera's choices are put back. It stops by itself
// for a hot phone, an empty battery, a full phone, or the app left. The simulator walks it with its made-up camera (PhoneTestCrawl).

import AVFoundation
import Capture
import Foundation
import Library
import Observation
import QuartzCore
import Still
import UIKit

@MainActor
@Observable
final class PhoneTestRun {
    static let shared = PhoneTestRun()

    private(set) var active = false
    /// What is being tried, and how far it is.
    private(set) var doing = ""
    private(set) var done = 0
    private(set) var of = 0
    /// What went wrong so far.
    private(set) var wrong = 0
    /// The drive is tried, not the camera (PhoneTestDrive.swift); and what the person is to do with it now.
    private(set) var ofTheDrive = false
    var prompt: String?
    private(set) var stopping: String?
    @ObservationIgnored var run = PhoneTestAnswers.Run(at: .now, build: "")

    /// One thing tried: its time, if it is timed, and what it found; or it throws what went wrong.
    struct Job {
        let name: String
        let what: String
        let body: @MainActor () async throws -> (seconds: Double?, said: String)
    }

    struct Wrong: LocalizedError {
        let why: String
        init(_ why: String) { self.why = why }
        var errorDescription: String? { why }
    }

    func stop(_ why: String = "stopped by hand") { if active, stopping == nil { stopping = why } }

    /// Why it cannot go on: the phone's heat, its battery, its room.
    private static var tooMuch: String? {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return "the phone got too hot"
        default: break
        }
        let phone = UIDevice.current
        phone.isBatteryMonitoringEnabled = true
        if phone.batteryState == .unplugged, phone.batteryLevel >= 0, phone.batteryLevel < 0.1 { return "the battery is under 10 %" }
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage, free < 3_000_000_000 {
            return "less than 3 GB are free"
        }
        return nil
    }

    // MARK: The run

    /// `rounds`: how many times the lenses, the modes and the two cameras are gone through.
    func begin(rounds: Int) {
        guard !active else { return }
        Self.setAside()
        begin(nil, said: "the camera by itself begins, \(rounds) round(s)") { [self] in
            await close()
            try? await Task.sleep(for: .seconds(1))
            return jobs(rounds: rounds) + [merges, memory(from: Telemetry.footprint())]
        } after: { [self] in
            await close()
            Self.putBack()
        }
    }

    /// Tries `jobs` one after another, writing each down before it. `after`: to leave everything as it was.
    func begin(_ subject: String?, said: String, jobs: @escaping @MainActor () async -> [Job], after: @escaping @MainActor () async -> Void) {
        (active, stopping, doing, done, of, wrong, prompt, ofTheDrive) = (true, nil, "Getting ready", 0, 0, 0, nil, subject == "drive")
        run = .init(at: Date(), build: SettingsView.build, subject: subject)
        let what = subject == "drive" ? "the drive" : "the camera by itself"
        let watch = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneTestRun.shared.stop("the app was left") }
        }
        let new = run
        PhoneTest.shared.keep { $0.began(new) }
        Diagnostics.note("test: \(said); \(Diagnostics.state)")
        Task {
            let jobs = await jobs()
            of = jobs.count
            for job in jobs {
                if let why = stopping ?? Self.tooMuch {
                    run.ended = why
                    break
                }
                doing = job.name + ", " + job.what
                run.doing = doing
                write()
                var check = PhoneTestAnswers.Check(name: job.name, what: job.what, passed: true)
                do { (check.seconds, check.said) = try await job.body() } catch {
                    // Stopped in the middle of it: that is not its failure.
                    if stopping != nil { break }
                    (check.passed, check.said) = (false, (error as NSError).localizedDescription)
                    wrong += 1
                }
                run.checks.append(check)
                done += 1
                Diagnostics.note("test: \(job.name), \(job.what): " + (check.passed ? "ok" : "FAILED") + (check.seconds.map { String(format: ", %.3f s", $0) } ?? "")
                                 + (check.said.isEmpty ? "" : ": " + check.said))
            }
            (doing, prompt) = ("Tidying up", nil)
            await after()
            NotificationCenter.default.removeObserver(watch)
            (run.ended, run.doing) = (run.ended ?? stopping ?? "done", nil)
            write()
            Diagnostics.note("test: \(what) ended: \(run.ended ?? ""); \(run.checks.count) tried, \(wrong) wrong; \(Diagnostics.state)")
            active = false
            cleanUp()
        }
    }

    func write() {
        let run = run
        PhoneTest.shared.keep { said in if said.runs.isEmpty { said.runs = [run] } else { said.runs[said.runs.count - 1] = run } }
    }

    private func jobs(rounds: Int) -> [Job] {
        /// Shorter, for the walk in the simulator.
        let short = UserDefaults.standard.bool(forKey: "phoneTest.short")
        let lenses = CaptureCamera.shown.filter { $0 != .main } + [.main]
        var all: [Job] = []
        func add(_ name: String, _ what: String, _ body: @escaping @MainActor () async throws -> (Double?, String)) { all.append(Job(name: name, what: what, body: body)) }

        // Left as it opens, sooner and later: the phone's green light is out, no camera kept.
        for pause in short ? [0.3] : [0.05, 0.3, 0.6, 1, 1.6] {
            add("Leaving the camera", String(format: "left %.2f s after it opens", pause)) { [self] in
                set(lens: .main, mode: "")
                try await open(wait: false)
                try? await Task.sleep(for: .seconds(pause))
                let began = CACurrentMediaTime()
                await close()
                try await until(5, "a camera is still on, five seconds after it was left") { CameraHandover.open == 0 }
                return (CACurrentMediaTime() - began, "")
            }
        }
        // Low light asked for at once: what was refused after the app's start (the owner, 2026-12-31).
        for k in 0..<(short ? 1 : 3) {
            add("Low light at once", ["the camera just opened", "opened again", "from the video camera"][k]) { [self] in
                if k == 2 { try await video() } else { await close() }
                set(lens: .main, mode: Shot.Series.lowLight.rawValue)
                try await open(wait: false)
                try await until(8, "the camera did not open") { self.model?.state == .ready }
                return (try await shoot(.lowLight), "")
            }
        }
        for round in 0..<rounds {
            let n = rounds > 1 ? ", round \(round + 1)" : ""
            for lens in lenses {
                add("Changing lens", "to \(lens.label)\(n)") { [self] in
                    try await ready(mode: "")
                    return (try await change(to: lens), "")
                }
            }
            add("Two lenses at once", "the front, 4×, then 1×\(n)") { [self] in
                try await ready(mode: "")
                set(lens: .front)
                try? await Task.sleep(for: .milliseconds(150))
                set(lens: .telephoto)
                try? await Task.sleep(for: .milliseconds(150))
                return (try await change(to: .main), "")
            }
            for mode in [Shot.Series.bracket, .burst, .lowLight, nil] as [Shot.Series?] {
                add("Changing mode", "to \(mode.map(Self.name) ?? "Single")\(n)") { [self] in
                    try await ready(lens: .main)
                    let m = try camera(), openings = m.openings
                    set(mode: mode?.rawValue ?? "")
                    try? await Task.sleep(for: .milliseconds(400))
                    #if !targetEnvironment(simulator)
                    guard m.openings == openings else { throw Wrong("the camera was opened again") }
                    #endif
                    try await moves()
                    return (nil, "")
                }
            }
            add("Photo to video", "and back\(n)") { [self] in
                try await ready(mode: "")
                let there = try await video(), back = try await photo()
                return (back, String(format: "video after %.2f s, photo after %.2f s", there, back))
            }
        }
        if !short {
            for k in 1...3 { add("Single photo", "\(k) of 3") { [self] in try await ready(lens: .main, mode: ""); return (try await shoot(nil), "") } }
            for lens in lenses where lens != .main { add("Single photo", lens.label) { [self] in try await ready(lens: lens, mode: ""); return (try await shoot(nil), "") } }
            if AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) != nil {
                for k in 1...3 { add("Photo with depth", "\(k) of 3") { [self] in try await ready(lens: .main, mode: "", depth: true); return (try await shoot(nil), "") } }
            }
            add("HDR", "1×") { [self] in try await ready(lens: .main, mode: Shot.Series.bracket.rawValue); return (try await shoot(.bracket), "") }
        }
        // The lenses while it merges: what hung the app on 2026-12-30.
        add("Burst", "1×") { [self] in try await ready(lens: .main, mode: Shot.Series.burst.rawValue); return (try await shoot(.burst), "") }
        for lens in short ? [.front] : lenses {
            add("Changing lens while it merges", "to \(lens.label)") { [self] in
                try await ready(mode: "")
                return (try await change(to: lens), MergeQueue.shared.current == nil ? "no merge was under way" : "")
            }
        }
        add("The print’s camera", "the whole, then one close-up") { [self] in (try await print(), "") }
        if !short { add("Low light", "4×") { [self] in try await ready(lens: .telephoto, mode: Shot.Series.lowLight.rawValue); return (try await shoot(.lowLight), "") } }
        return all
    }

    /// The camera for a printed photo (PrintCamera.swift), without its screen: opened, its two kinds of photo taken with what follows the
    /// print at work on every frame, and left, which deletes them. The seconds until it is open.
    private func print() async throws -> Double {
        await close()
        let m = PrintCameraModel(), began = CACurrentMediaTime()
        m.open()
        defer { m.close() }
        func ready(_ seconds: Double, _ otherwise: String, _ ok: @MainActor () -> Bool) async throws {
            try await until(seconds, otherwise) { ok() || m.stage == .failed || m.problem != nil }
            if let why = m.problem { throw Wrong(why) }
        }
        try await ready(10, "the camera did not open") { m.stage == .whole }
        let took = CACurrentMediaTime() - began
        for close in 0...1 {
            try? await Task.sleep(for: .seconds(1.5))
            m.take()
            if let name = m.folder?.lastPathComponent, !run.shots.contains(name) { run.shots.append(name) }
            try await ready(30, "the photo did not end in 30 seconds") { !m.taking && m.stage == .closeUps && m.count == close }
        }
        try? await Task.sleep(for: .seconds(1.5))
        return took
    }

    private static func name(_ s: Shot.Series) -> String {
        switch s {
        case .bracket: "HDR"
        case .burst: "Burst"
        case .lowLight: "Low light"
        }
    }

    /// What was taken is merged behind the camera: all of it, in five minutes.
    private var merges: Job {
        Job(name: "Merging", what: "what was taken") { [self] in
            await close()
            let began = CACurrentMediaTime()
            try await until(300, "the merges did not end in five minutes", each: .milliseconds(200)) { MergeQueue.shared.current == nil && MergeQueue.shared.waiting.isEmpty }
            let failed = run.shots.compactMap { MergeQueue.shared.failures[$0] }
            if let why = failed.first { throw Wrong("\(failed.count) failed: \(why)") }
            return (CACurrentMediaTime() - began, "")
        }
    }

    /// What the app holds once the cameras are closed, beside what it held before.
    private func memory(from before: Int) -> Job {
        Job(name: "Memory", what: "after the cameras are closed") { [self] in
            await close()
            try? await Task.sleep(for: .seconds(3))
            let now = Telemetry.footprint(), said = "\(before / 1_000_000) MB before, \(now / 1_000_000) after"
            guard now - before < 300_000_000 else { throw Wrong(said) }
            return (nil, said)
        }
    }

    // MARK: What a person does

    private var model: PhotoModel? { PhoneTest.shared.cameraIsOpen ? PhotoSession.shared.onScreen : nil }

    private func camera() throws -> PhotoModel {
        guard let model else { throw Wrong("no photo camera is on the screen") }
        return model
    }

    /// Waits until `ok`, looking a hundred times a second; after `seconds`, or where the camera says it failed, it throws.
    func until(_ seconds: Double, _ otherwise: String, each pause: Duration = .milliseconds(10), _ ok: @MainActor () -> Bool) async throws {
        let end = CACurrentMediaTime() + seconds
        while !ok() {
            if stopping != nil { throw Wrong("stopped") }
            if case .failed(let why)? = model?.state { throw Wrong(why) }
            guard CACurrentMediaTime() < end else { throw Wrong(otherwise + (model?.lost.map { ": " + $0 } ?? "")) }
            try? await Task.sleep(for: pause)
        }
    }

    private func set(lens: CaptureCamera? = nil, mode: String? = nil, depth: Bool? = nil) {
        let d = UserDefaults.standard
        if let lens, d.string(forKey: PhotoOptions.lensKey) != lens.rawValue { d.set(lens.rawValue, forKey: PhotoOptions.lensKey) }
        if let mode, d.string(forKey: PhotoOptions.seriesKey) != mode { d.set(mode, forKey: PhotoOptions.seriesKey) }
        if let depth, d.bool(forKey: PhotoOptions.depthKey) != depth { d.set(depth, forKey: PhotoOptions.depthKey) }
    }

    /// Opens the photo camera; `wait`, until its picture is there. The seconds it took.
    @discardableResult private func open(wait: Bool = true) async throws -> Double {
        let began = CACurrentMediaTime(), before = PhotoSession.shared.onScreen
        if PhoneTest.shared.cameraIsOpen, UserDefaults.standard.string(forKey: CameraMode.key) == CameraMode.photo.rawValue, before != nil {
            if wait { try await until(8, "the camera did not open") { before?.state == .ready } }
            return 0
        }
        UserDefaults.standard.set(CameraMode.photo.rawValue, forKey: CameraMode.key)
        HomeNavigation.shared.camera = true
        try await until(5, "the camera's screen did not come") { self.model != nil && self.model !== before }
        guard wait else { return CACurrentMediaTime() - began }
        try await until(8, "no picture in eight seconds") { (self.model?.pictures ?? 0) > 0 && self.model?.state == .ready }
        return (model?.pictureAt ?? began) - began
    }

    private func close() async {
        HomeNavigation.shared.camera = false
        let end = CACurrentMediaTime() + 5
        while PhoneTest.shared.cameraIsOpen, CACurrentMediaTime() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// The photo camera open and still, with this lens and mode; what is nil as it is.
    private func ready(lens: CaptureCamera? = nil, mode: String? = nil, depth: Bool = false) async throws {
        if case .failed? = model?.state { await close() }
        set(lens: lens, mode: mode, depth: depth)
        try await open()
        // Where a choice has it opened again, it is a moment before it says so.
        try? await Task.sleep(for: .milliseconds(120))
        let wanted = CaptureCamera(rawValue: UserDefaults.standard.string(forKey: PhotoOptions.lensKey) ?? "") ?? .main
        try await until(8, "the camera is not ready") { self.model?.state == .ready && self.model?.openLens == wanted && (self.model?.pictures ?? 0) > 0 && self.model?.before == nil }
    }

    /// Another lens, from the tap to its picture: the seconds.
    private func change(to lens: CaptureCamera) async throws -> Double {
        let m = try camera(), openings = m.openings, began = CACurrentMediaTime()
        set(lens: lens)
        try await until(6, "no picture in six seconds") { m.openings > openings && m.openLens == lens && m.state == .ready && m.pictureAt > began }
        let took = m.pictureAt - began
        try await moves()
        return took
    }

    /// The picture is not standing still.
    private func moves() async throws {
        let m = try camera()
        guard let from = m.framesDrawn else { return }
        try await until(4, "the picture stands still") { (m.framesDrawn ?? 0) >= from + 5 }
    }

    /// The video camera in the photo one's place, or opened: the seconds until it is ready.
    @discardableResult private func video() async throws -> Double {
        let began = CACurrentMediaTime()
        UserDefaults.standard.set(CameraMode.video.rawValue, forKey: CameraMode.key)
        HomeNavigation.shared.camera = true
        #if targetEnvironment(simulator)
        try? await Task.sleep(for: .seconds(1))
        #else
        try? await Task.sleep(for: .milliseconds(50))
        let end = began + 10
        while CameraModel.onScreen?.state != .standby {
            if case .failed(let why)? = CameraModel.onScreen?.state { throw Wrong("video: " + why) }
            guard CACurrentMediaTime() < end else { throw Wrong("the video camera was not ready in ten seconds") }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #endif
        return CACurrentMediaTime() - began
    }

    /// Back to photo from video: the seconds until its picture.
    private func photo() async throws -> Double {
        let began = CACurrentMediaTime(), before = PhotoSession.shared.onScreen
        UserDefaults.standard.set(CameraMode.photo.rawValue, forKey: CameraMode.key)
        try await until(10, "no picture in ten seconds") { self.model != nil && self.model !== before && (self.model?.pictures ?? 0) > 0 }
        return (model?.pictureAt ?? began) - began
    }

    /// The shutter: the seconds until the camera is ready again. The photo is written down, to be deleted.
    @discardableResult private func shoot(_ series: Shot.Series?) async throws -> Double {
        let m = try camera(), before = m.last?.folder, began = CACurrentMediaTime()
        m.shutter(threeCameras: false, depth: UserDefaults.standard.bool(forKey: PhotoOptions.depthKey) && series != .lowLight, lens: m.openLens, series: series)
        guard m.state == .taking else { throw Wrong("the shutter did nothing") }
        defer { if let made = m.last?.folder, made != before { run.shots.append(made.lastPathComponent) } }
        try await until(60, "the photo did not end in a minute") { m.state != .taking }
        let took = CACurrentMediaTime() - began
        if let why = m.problem ?? m.lost { throw Wrong(why) }
        guard m.last?.folder != before else { throw Wrong("no photo was written") }
        try await moves()
        return took
    }

    // MARK: Photos the person holds the phone for

    /// Low light photos with each way iOS may steady the frames, which are kept: they are what is measured.
    func take(_ takes: PhoneTestPlan.Takes) {
        guard !active else { return }
        (active, stopping, done, wrong, of, prompt, ofTheDrive) = (true, nil, 0, 0, takes.each * takes.steady.count, nil, false)
        run = .init(at: Date(), build: SettingsView.build)
        Self.setAside()
        Task {
            for way in takes.steady {
                guard stopping == nil, Self.tooMuch == nil else { break }
                doing = "Hold still"
                await close()
                if way == "off" { UserDefaults.standard.removeObject(forKey: Self.steadyKey) } else { UserDefaults.standard.set(way, forKey: Self.steadyKey) }
                set(lens: .main, mode: Shot.Series.lowLight.rawValue)
                do {
                    try await open()
                    try? await Task.sleep(for: .seconds(2))
                    for _ in 0..<takes.each {
                        guard stopping == nil else { break }
                        try await shoot(.lowLight)
                        done += 1
                        PhoneTest.shared.seen.append("steadying \(way): \(run.shots.last ?? "")")
                        try? await Task.sleep(for: .seconds(1))
                    }
                } catch {
                    wrong += 1
                    PhoneTest.shared.seen.append("steadying \(way): \((error as NSError).localizedDescription)")
                }
            }
            if let why = stopping ?? Self.tooMuch { PhoneTest.shared.seen.append("stopped: " + why) }
            await close()
            Self.putBack()
            active = false
            PhoneTest.shared.ask()
        }
    }

    // MARK: As the person had it

    nonisolated private static let steadyKey = "photo.steady"
    private static let keptKey = "phoneTest.kept"
    /// The camera's choices the test changes.
    private static let choices = [CameraMode.key, PhotoOptions.threeCamerasKey, PhotoOptions.lensKey, PhotoOptions.depthKey, PhotoOptions.seriesKey, PhotoOptions.flashKey,
                                  PhotoOptions.fastFlashKey, PhotoLook.key, PanoramaOptions.onKey, HorizonView.key, MergeQueue.withCameraKey, steadyKey]
    @ObservationIgnored private static var sessionBack: (@MainActor () -> Void)?

    /// Writes down the camera's choices, once until they are put back: in the defaults, for the app may be stopped meanwhile. Then the
    /// plain ones: one lens, no flash, no panorama, no preset, nothing set by hand.
    private static func setAside() {
        let d = UserDefaults.standard
        if d.dictionary(forKey: keptKey) == nil {
            // Those never chosen are not in it, and are taken away again.
            d.set(Dictionary(uniqueKeysWithValues: choices.compactMap { k in d.object(forKey: k).map { (k, $0) } }), forKey: keptKey)
            sessionBack = PhotoSession.shared.setAside()
        }
        d.set(false, forKey: PhotoOptions.threeCamerasKey)
        d.set(false, forKey: PhotoOptions.depthKey)
        d.set(false, forKey: PhotoOptions.fastFlashKey)
        d.set(FlashChoice.off.rawValue, forKey: PhotoOptions.flashKey)
        d.set(false, forKey: PanoramaOptions.onKey)
        d.set("", forKey: PhotoOptions.seriesKey)
        d.set("", forKey: PhotoLook.key)
        // The lenses are tried while a burst merges.
        d.set(true, forKey: MergeQueue.withCameraKey)
        (PhotoSession.shared.seconds, PhotoSession.shared.iso, PhotoSession.shared.bias) = (nil, nil, 0)
    }

    static func putBack() {
        let d = UserDefaults.standard
        guard let kept = d.dictionary(forKey: keptKey) else { return }
        for k in choices { if let v = kept[k] { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        d.removeObject(forKey: keptKey)
        sessionBack?()
        sessionBack = nil
    }

    /// The camera as a step needs it.
    static func set(_ open: PhoneTestPlan.Open) {
        setAside()
        let d = UserDefaults.standard
        d.set((open.screen == .video ? CameraMode.video : .photo).rawValue, forKey: CameraMode.key)
        if let lens = open.lens { d.set(lens, forKey: PhotoOptions.lensKey) }
        if let mode = open.mode {
            d.set(mode == "panorama", forKey: PanoramaOptions.onKey)
            d.set(mode == "single" || mode == "panorama" ? "" : mode, forKey: PhotoOptions.seriesKey)
        }
        if let depth = open.depth { d.set(depth, forKey: PhotoOptions.depthKey) }
        if let horizon = open.horizon { d.set(horizon, forKey: HorizonView.key) }
    }

    // MARK: Its own photos

    /// Deletes what the runs took, by the names they wrote down, once nothing merges them: those of a run the app stopped in too.
    func cleanUp() {
        guard !active else { return }
        let names = PhoneTest.shared.said.runs.flatMap(\.shots)
        guard !names.isEmpty else { return }
        Task {
            while MergeQueue.shared.current != nil || !MergeQueue.shared.waiting.isEmpty { try? await Task.sleep(for: .seconds(1)) }
            guard !active else { return }
            // Some may be on a drive that is not plugged in: kept in mind until it is.
            let folders = Storage.shared.folders("Shots"), away = Storage.shared.hasDrive && Storage.shared.driveFolder == nil
            let onDrive = Set(ShotLibrary.shared.items.filter { $0.standing == .away }.map(\.id))
            let left = await Task.detached(priority: .utility) { () -> [String] in
                names.filter { name in
                    // A folder's name and nothing else, in the library's own folders.
                    guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return false }
                    if away, onDrive.contains(name) { return true }
                    for folder in folders.map({ $0.appendingPathComponent(name, isDirectory: true) }) where FileManager.default.fileExists(atPath: folder.path) {
                        guard (try? FileManager.default.removeItem(at: folder)) != nil else { return true }
                        ShotPreviews.shared.forget(folder)
                    }
                    return false
                }
            }.value
            ShotLibrary.shared.forget(names.filter { !left.contains($0) })
            PhoneTest.shared.keep { said in for k in said.runs.indices { said.runs[k].shots = said.runs[k].shots.filter(left.contains) } }
            Diagnostics.note("test: \(names.count - left.count) of its photos deleted" + (left.isEmpty ? "" : ", \(left.count) could not be"))
        }
    }
}
