// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Merges that wait their turn behind the camera: a bracket's or a burst's as soon as it is taken, and any the library
// asks for (ShotLibrary.swift), one at a time (ShotMerge.swift). A capture comes first ("it can do it but yield the
// processor to a new capture and resume work once it's free", the owner, 2026-12-24): while one is under way the merge
// stops at its next step (`MergeGate`) and goes on after it. Or nothing merges while a camera is open (Settings, Photo camera,
// Merge while the camera is open, off; the owner, 2027-01-02: "I'm noticing a few slowdowns due to background processing, so I
// would like to be able to turn off merges whilst the camera is running […] Merges would then only happen when the user leaves the
// camera or puts the app in the background"). One left when the app is closed stays unmerged, and the library says so, with a way to
// merge all of them.
//
// The queue has one task of the system's for all of its merges, to work while the app is away (Stitch's MergeLeave): each had its own
// until 2027-01-02, and the second could not be asked for once the app was gone, so one photo was merged and the rest waited for the
// app to come back.

import BackgroundTasks
import Foundation
import Stitch
import SwiftUI

/// Shut while the camera is taking something; a merge waits here between its steps, on its own thread.
final class MergeGate: @unchecked Sendable {
    static let shared = MergeGate()
    private let condition = NSCondition()
    private var shut = false
    /// Shut for a panorama, for as long as it takes: nothing merges beside it, and its end opens the gate.
    private var whole = false
    private var opens = Date.distantPast
    /// Shut while a camera is open, where merges are to wait for it to be left.
    private var held = false
    private var merging = 0

    /// A merge begins on its thread, or has ended (ShotMerge.swift); whether one is under way, for Pulse.swift.
    func merges(_ on: Bool) { condition.withLock { merging += on ? 1 : -1 } }
    var isMerging: Bool { condition.withLock { merging > 0 } }

    func hold(_ on: Bool) {
        condition.lock()
        held = on
        condition.broadcast()
        condition.unlock()
    }

    /// A capture begins, or has ended: open again a moment later, for the one that may follow at once.
    func capturing(_ on: Bool, whole: Bool = false) {
        condition.lock()
        (shut, self.whole) = (on, on && whole)
        if !on { opens = Date().addingTimeInterval(1) }
        condition.broadcast()
        condition.unlock()
    }

    /// Returns when nothing is being taken; after a minute in any case, but for a panorama, or while it is held.
    func wait() {
        var end = Date().addingTimeInterval(60)
        condition.lock()
        defer { condition.unlock() }
        while Date() < end {
            if whole || held { end = Date().addingTimeInterval(60) }
            if shut || held { _ = condition.wait(until: min(end, Date().addingTimeInterval(0.5))); continue }
            guard Date() < opens else { return }
            _ = condition.wait(until: opens)
        }
    }
}

@MainActor
@Observable
final class MergeQueue {
    static let shared = MergeQueue()

    struct Item: Identifiable {
        let folder: URL
        let kind: ShotMerge.Kind
        let projection: Projection?
        let again: Bool
        let watched: Bool
        let done: @MainActor (URL) async -> Void
        var id: String { folder.lastPathComponent }
    }

    private(set) var waiting: [Item] = []
    private(set) var current: Item?
    private var merge: ShotMerge?
    /// Counted up as each ends: the library reads its folders again.
    private(set) var ended = 0
    /// Why a merge failed, by its folder's name.
    private(set) var failures: [String: String] = [:]
    /// How many since the queue was last empty, and how many of them are done.
    private(set) var total = 0
    /// Since when, and how many of them failed; and how the last run ended, for the dark screen (MergingScreen.swift).
    private(set) var began = Date()
    private(set) var failed = 0
    private(set) var lastRun: (merged: Int, failed: Int)?
    private(set) var finished = 0
    /// Nothing is begun, and what was begun stands still: a camera is open, and merges are to wait for it to be left.
    private(set) var holds = false

    /// The share done of all of them.
    var progress: Double { total == 0 ? 0 : min((Double(finished) + (merge?.share ?? 0)) / Double(total), 1) }
    /// What it does, for the screen; nil with nothing to do.
    var standing: String? {
        guard current != nil || !waiting.isEmpty else { return nil }
        if holds { return "Waiting for the camera to be closed" }
        return "\(min(finished + 1, max(total, 1))) of \(max(total, 1)) · " + (merge?.step ?? "Merging")
    }
    /// Something is being merged, not only waiting for the camera.
    var isBusy: Bool { !holds && (current != nil || !waiting.isEmpty) }
    /// The folders it has in hand or waits with.
    var paths: Set<String> { Set((waiting + [current].compactMap { $0 }).map(\.folder.standardizedFileURL.path)) }

    func has(_ folder: URL) -> Bool { current?.id == folder.lastPathComponent || waiting.contains { $0.id == folder.lastPathComponent } }
    /// The share done of the one under way, if it is `folder`'s.
    func share(_ folder: URL) -> Double? { current?.id == folder.lastPathComponent ? merge?.share : nil }
    /// What the merge of `folder` does now ("Aligning"); nil where it waits its turn, or there is none.
    func step(_ folder: URL) -> String? { current?.id == folder.lastPathComponent ? merge?.step : nil }
    /// How many of its photos the last merge of `folder` could not place.
    private(set) var leftOut: [String: Int] = [:]

    /// `projection`, `again`: a panorama's; `watched`: somebody waits for it (`ShotMerge.start`).
    func add(_ folder: URL, kind: ShotMerge.Kind, projection: Projection? = nil, again: Bool = false, watched: Bool = false, done: @escaping @MainActor (URL) async -> Void = { _ in }) {
        guard kind != .single, !has(folder) else { return }
        failures[folder.lastPathComponent] = nil
        waiting.append(Item(folder: folder, kind: kind, projection: projection, again: again, watched: watched, done: done))
        if total == 0 { (began, failed, lastRun) = (Date(), 0, nil) }
        total += 1
        settle()
    }

    /// Those that wait are let go of, unmerged; the one in hand is ended.
    func clear() {
        total -= waiting.count
        waiting = []
    }

    private func next() {
        guard current == nil, !holds else { return }
        guard !waiting.isEmpty else {
            // All done: the system has its task back.
            leave.end(well: true)
            if finished > 0 { lastRun = (finished - failed, failed) }
            (total, finished) = (0, 0)
            return
        }
        let item = waiting.removeFirst()
        let m = ShotMerge()
        (current, merge) = (item, m)
        m.behind(folder: item.folder, kind: item.kind, projection: item.projection, again: item.again, watched: item.watched, leave: leave, told: { [weak self] in self?.tell() }) { [weak self, weak m] made in
            self?.leftOut[item.id] = m?.leftOut.count ?? 0
            await item.done(made)
            self?.end()
        } failed: { [weak self] why in
            self?.failures[item.id] = why
            self?.failed += 1
            self?.end()
        }
    }

    private func end() {
        (current, merge) = (nil, nil)
        ended += 1
        finished += 1
        next()
    }

    // MARK: The camera, and the app away

    /// Merges go on behind an open camera (Settings, Photo camera); on unless turned off.
    nonisolated static let withCameraKey = "camera.mergesWhileOpen"
    nonisolated static var withCamera: Bool { UserDefaults.standard.object(forKey: withCameraKey) == nil || UserDefaults.standard.bool(forKey: withCameraKey) }
    private var cameras = 0
    private var away = false

    /// A camera's screen has come, or gone.
    func camera(open: Bool) {
        cameras = max(0, cameras + (open ? 1 : -1))
        settle()
    }

    /// The scene's phase. Leaving, it asks for the system's task while it still may: once the app is gone it is refused.
    func app(_ phase: ScenePhase) {
        away = phase == .background
        switch phase {
        case .inactive: if current != nil || !waiting.isEmpty { ask() }
        case .background: if current != nil || !waiting.isEmpty, !leave.lent { aMoment() }
        default: break
        }
        settle()
    }

    /// The setting, or what it depends on, has changed.
    func settle() {
        holds = cameras > 0 && !away && !Self.withCamera
        MergeGate.shared.hold(holds)
        // Back at the camera with the system's task in hand and nothing to do with it.
        if holds { leave.end(well: true) } else if !away, current != nil || !waiting.isEmpty { ask() }
        next()
    }

    // MARK: The system's task, one for all

    /// Every merge works by it, one after another.
    @ObservationIgnored private let leave = MergeLeave(say: { Takes.shared.say($0) }, giveBack: nil)
    @ObservationIgnored private var task: BGContinuedProcessingTask?
    /// Asked for, and not begun yet.
    @ObservationIgnored private var asked = Date.distantPast

    /// Asks the system for a task of its own, unless there is one, or one is on its way. With the GPU in the background on the devices that
    /// have it there, else without.
    private func ask() {
        guard !leave.lent, Date().timeIntervalSince(asked) > 4 else { return }
        for gpu in BGTaskScheduler.supportedResources.contains(.gpu) ? [true, false] : [false] {
            let id = "\(Bundle.main.bundleIdentifier ?? "com.leosavard.tonalite").merge.\(UUID().uuidString.prefix(8))"
            // The handler is this main-actor type's closure: iOS must call it on the main queue (ShotMerge.swift says what it cost).
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                guard let continued = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
                self?.begun(continued)
            }
            guard registered else { return Takes.shared.say("merge: the Info.plist does not permit \(id): merging while the app is open") }
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: total == 1 ? "Merging a photo" : "Merging \(total) photos", subtitle: "Starting")
            request.strategy = .fail
            if gpu { request.requiredResources = .gpu }
            do {
                try BGTaskScheduler.shared.submit(request)
                asked = Date()
                return Takes.shared.say("merge: a continued processing task asked for, for \(total), \(gpu ? "with" : "without") the GPU in the background")
            } catch {
                Takes.shared.say("merge: no continued processing task\(gpu ? " with the GPU" : "") (\(error))")
            }
        }
    }

    private func begun(_ task: BGContinuedProcessingTask) {
        asked = .distantPast
        let box = MergeTask(task)
        // Nothing left to do, one in hand already, or the camera to be waited for.
        guard current != nil || !waiting.isEmpty, !holds || away, leave.lend({ box.task.setTaskCompleted(success: $0) }) else { return task.setTaskCompleted(success: true) }
        self.task = task
        let leave = leave
        task.expirationHandler = { leave.withdrawn() }
        task.progress.totalUnitCount = 10_000
        Takes.shared.say("merge: the system's task has begun")
        // A step of a merge may take a minute, and iOS ends first the tasks that seem to stand still: on the owner's phone it took back four
        // of four, 1 to 38 s after the app was left (2027-01-02).
        Task { [weak self] in
            while let self, self.task === task, self.leave.lent {
                tell()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
    /// The share last reached, and when.
    @ObservationIgnored private var reached = (share: 0.0, at: Date())

    /// How far it is, on the system's own view of it.
    private func tell() {
        guard let task, leave.lent else { return }
        if progress != reached.share { reached = (progress, Date()) }
        // Within a step, by the time it has taken: half of what is left of this merge at most.
        let left = Double(min(finished + 1, max(total, 1))) / Double(max(total, 1)) - progress
        let shown = progress + max(0, left) / 2 * (1 - exp(-Date().timeIntervalSince(reached.at) / 40))
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(shown * 10_000))
        task.updateTitle(total == 1 ? "Merging a photo" : "Merging \(total) photos", subtitle: standing ?? "")
    }

    /// Without the system's task, the half a minute iOS gives an app that leaves.
    private func aMoment() {
        let app = UIApplication.shared, leave = leave
        nonisolated(unsafe) var id = UIBackgroundTaskIdentifier.invalid
        id = app.beginBackgroundTask(withName: "merge") { leave.withdrawn() }
        guard id != .invalid else { return }
        let mine = id
        if leave.lend({ _ in DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(mine) } }) {
            Takes.shared.say("merge: the app left with no task of the system's: merging for the moment iOS gives")
        } else { app.endBackgroundTask(mine) }
    }
}
