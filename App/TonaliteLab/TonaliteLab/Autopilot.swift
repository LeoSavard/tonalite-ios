// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Tonalité Lab, the test app (docs/LAB.md), which began as Tonalité NLE's OpenGateLab.
//
// The autopilot: tests run one after another with no hand on the phone, from a plan. A plan is started from the app
// (Tests: the plans built in, from `App/TonaliteLab/TonaliteLab/Plans/`, and any imported into Documents/plans), so
// that it runs anywhere; or from the Mac, where `dev/run-plan` copies a plan into the app's Documents and launches the
// app with `--plan plans/<name>.json --run <id>` (devicectl, by cable or over the network). Each step's run
// folder goes where the app's output goes (the SSD if one was chosen and is plugged in, else the phone), and a copy of
// its logs (everything but movies and frame dumps) into Documents/autopilot/<id>/, beside a `status.json` (which
// run-plan polls), the session's `log.txt` and, at the end, `summary.txt` (Results shows and shares them).
//
// A plan is {"name", "comment", "where": "anywhere" | "desk", "settings": {...}, "steps": [step, ...]}. Each step has
// "do", an optional "label", and:
//   camera    the camera screen: "standby" seconds, then "takes" takes of "seconds" seconds, "gap" seconds apart, then
//             "after" seconds; "waveform" (luma, rgb, parade) and "bias" (stops) if given.
//   record    test 4: one take of the settings' length.
//   develop   the takes this plan has recorded so far whose mosaic is not developed yet ("scope": "all": every one in
//             the output folder), into the settings' movie format, as the Develop screen does it; "max" seconds at
//             most (6 hours); "prompt", a message shown while it runs (to ask the user to leave the app, say).
//   quality   the quality check of the plan's takes recorded with reference frames (Capture's MosaicQuality).
//   check     stops the plan unless "freeGB" is free where it records and the battery holds "battery" % (or charges).
//             Whatever the plan, it stops before any step with the battery under 10 %, even on the charger.
//   prompt    shows "text" until the user taps Continue, or "seconds" have passed.
//   cooldown  "seconds" at least, then until the phone is no warmer than "thermal" (nominal, fair, serious; else as
//             warm as when the plan began), "max" seconds at most (900).
//   wait      "seconds".
//   survey, encoder   tests 1 and 3.
//   depth     the LiDAR's depth on its own (Capture's DepthPass.swift), for "seconds" (5); "filtered": true has the system
//             smooth and fill the maps.
// "settings" (in the plan, then in a step) change RecordSettings from its defaults, not from the settings kept on the
// phone, field by field as in a run's settings.json; a field the settings do not have stops the plan before it starts.
// Before it starts, a plan is also refused if its estimated storage is not free.
//
// Plans can be queued (Tests: Add, then Start the queue; or Add while one runs): each starts when the one before
// ends. A plan that cannot start (its checks, or the space it needs) pauses the queue, which keeps its plans for
// Start the queue once the phone is ready; Stop, by the user, clears it. Run and Start the queue check the plan first
// and say why they cannot start it, rather than leaving the user at the main screen with a line in the log.
//
// The queue and the step running are kept in Documents/autopilot/state.json: when the app is closed in the middle of
// a plan (by iOS, which ends an app that takes too much memory, or by the user), the main screen offers to go on from
// the step it stopped at, with the plans that were queued behind it (2026-12-12).

import Foundation
import Metal
import Capture
import MetalKernels
import UIKit

/// A plan as Tests lists it.
struct PlanInfo: Identifiable {
    let url: URL
    let name: String
    let comment: String
    let anywhere: Bool
    let builtIn: Bool
    /// About how long it runs and what it stores, or why it cannot run.
    let estimate: Result<Autopilot.Estimate, Error>
    var id: URL { url }
}

/// A message the plan shows the user.
struct PlanPrompt: Equatable {
    let text: String
    /// The user can tap Continue (a prompt step); else it only informs (while a step runs).
    let waits: Bool
}

final class Autopilot: ObservableObject {
    /// The camera screen the current step runs; the main screen shows it while set.
    @Published var camera: CameraScript?
    @Published var running = false
    @Published var progress = ""
    @Published var prompt: PlanPrompt?
    /// The last plan's results folder.
    @Published private(set) var lastResults: URL?
    /// The plans to run after this one, in order.
    @Published private(set) var queue: [PlanInfo] = [] {
        didSet { keep(queue: queue.map { $0.url.lastPathComponent }) }
    }
    /// A plan the app was closed in the middle of, found when it was opened again.
    @Published private(set) var interrupted: Kept.Running?
    /// How the last plan ended, and why if it stopped itself, for the main screen.
    @Published var outcome: String?
    /// Why the plan running could not go on (a check, the space), which pauses the queue.
    private var blocked: String?

    private weak var lab: Lab?
    private let work = DispatchQueue(label: "autopilot")
    private var results: URL!
    private var status: [String: Any] = [:]
    private var runs: [[String: Any]] = []
    /// The run folders this plan has made, for its develop and quality steps.
    private var folders: [URL] = []
    private let lock = NSLock()
    private var stopRequested = false
    /// What the current step waits on, signalled early by `stop` or Continue.
    private var waiting: DispatchSemaphore?

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ s: String) { description = s }
    }

    struct Estimate {
        var seconds = 0.0
        var bytes = 0.0
        var text: String {
            let m = Int((seconds / 60).rounded(.up))
            return "about \(m < 60 ? "\(m) min" : String(format: "%.1f h", seconds / 3600)) · \(String(format: "%.0f", (bytes / 1e9).rounded(.up))) GB"
        }
    }

    // MARK: Plans

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var importedPlans: URL { documents.appendingPathComponent("plans") }

    private static var launchPlanTaken = false

    /// The plan given at launch, if any: `--plan <path in Documents>`, and `--run <id>` to name its results.
    static func launchPlan() -> (plan: URL, id: String)? {
        // Once a launch: the main screen asks each time it appears, and the arguments stay for the life of the app.
        // Asked again after the plan had ended, it ran the plan again from its first step, under the same name
        // (2026-12-12, at 04:01, the main screen shown again three hours after the plan).
        guard !launchPlanTaken else { return nil }
        launchPlanTaken = true
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--plan"), i + 1 < args.count else { return nil }
        let plan = documents.appendingPathComponent(args[i + 1])
        var id = plan.deletingPathExtension().lastPathComponent
        if let j = args.firstIndex(of: "--run"), j + 1 < args.count { id = args[j + 1] }
        return (plan, id)
    }

    /// The plans built in, then those imported, each read and estimated. A copy in Documents/plans with a built-in
    /// plan's file name is passed over: the Mac's run-plan leaves its plans there, and an old copy listed beside the
    /// plan built in, under the same name, was run in its place (2026-12-10).
    static func plans() -> [PlanInfo] {
        let builtIn = (Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []).map { ($0, true) }
        let builtInNames = Set(builtIn.map { $0.0.lastPathComponent })
        let imported = ((try? FileManager.default.contentsOfDirectory(at: importedPlans, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && !builtInNames.contains($0.lastPathComponent) }.map { ($0, false) }
        return (builtIn + imported).compactMap { url, isBuiltIn in
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any], obj["steps"] != nil else { return nil }
            return PlanInfo(url: url, name: obj["name"] as? String ?? url.deletingPathExtension().lastPathComponent,
                            comment: obj["comment"] as? String ?? "", anywhere: obj["where"] as? String == "anywhere", builtIn: isBuiltIn,
                            estimate: Result { try estimate(obj) })
        }
        .sorted { ($0.anywhere ? 0 : 1, $0.name) < ($1.anywhere ? 0 : 1, $1.name) }
    }

    /// Copies a plan from Files into Documents/plans, after checking that it reads as one; under a name of its own if
    /// a built-in plan has its file name, so that it is listed.
    static func importPlan(_ url: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], obj["steps"] is [[String: Any]] else {
            throw Failure("\(url.lastPathComponent) is not a plan (no steps)")
        }
        _ = try estimate(obj)
        try FileManager.default.createDirectory(at: importedPlans, withIntermediateDirectories: true)
        var file = url.lastPathComponent
        if Bundle.main.url(forResource: url.deletingPathExtension().lastPathComponent, withExtension: "json") != nil { file = "imported-" + file }
        try data.write(to: importedPlans.appendingPathComponent(file))
        return obj["name"] as? String ?? url.lastPathComponent
    }

    /// How long a plan runs and what it stores, roughly: its takes at their rates (and reference frames), the
    /// developed movies, the develop at 12 frames a second, the waits; a cool-down counts its least.
    static func estimate(_ plan: [String: Any]) throws -> Estimate {
        let base = plan["settings"] as? [String: Any] ?? [:]
        var e = Estimate()
        var pendingFrames = 0.0, pendingSeconds = 0.0, references = 0.0
        var developRate = 0.0
        for step in plan["steps"] as? [[String: Any]] ?? [] {
            let what = step["do"] as? String ?? ""
            func n(_ k: String, _ d: Double) -> Double { number(step[k]) ?? d }
            switch what {
            case "camera", "record":
                let s = try settings(step, base)
                let recorded = what == "camera" ? n("takes", 1) * n("seconds", 60) : Double(s.seconds)
                e.seconds += what == "camera" ? n("standby", 10) + n("takes", 1) * (n("seconds", 60) + n("gap", 10)) + n("after", 2) + 15
                    : recorded + 20
                let rate = s.capture == .mosaic ? s.mosaicBitsPerSecond : s.movie.bitsPerSecond
                e.bytes += recorded * Double(rate) / 8
                if s.capture == .mosaic {
                    pendingFrames += recorded * Double(s.fps)
                    pendingSeconds += recorded
                    developRate = Double(s.movie.bitsPerSecond)
                    if s.referenceEvery > 0 {
                        let refs = recorded * Double(s.fps) / Double(s.referenceEvery)
                        references += refs
                        e.bytes += refs * 19.2e6
                    }
                }
            case "develop":
                // About 12 frames a second at full size on a cool phone; the half size in one pass, several times that;
                // the grey in one pass too, with four times the pixels to encode.
                let s = try settings(step, base)
                let rate: Double = switch s.develop.size { case .full: 12; case .half: 40; case .grey, .combined: 25 }
                e.seconds += pendingFrames / rate
                e.bytes += pendingSeconds * developRate / 8
                (pendingFrames, pendingSeconds) = (0, 0)
            case "quality":
                e.seconds += references * 3 + 10
                references = 0
            case "cooldown": e.seconds += n("seconds", 60)
            case "wait", "prompt": e.seconds += n("seconds", 10)
            case "survey": e.seconds += 15
            case "depth":
                // 30 maps a second of 154 kB before packing, at most.
                e.seconds += n("seconds", 5) + 5
                e.bytes += n("seconds", 5) * 30 * 154e3
            case "encoder": e.seconds += 60
            case "check": break
            default: throw Failure("no such step: \(what)")
            }
        }
        return e
    }

    /// RecordSettings' defaults, changed by the plan's settings, then the step's.
    static func settings(_ step: [String: Any], _ base: [String: Any]) throws -> RecordSettings {
        guard var dict = Json.encodable(RecordSettings()) as? [String: Any] else { throw Failure("no default settings") }
        func merge(_ a: inout [String: Any], _ b: [String: Any], _ path: String) throws {
            for (k, v) in b {
                guard let old = a[k] else { throw Failure("no setting \(path)\(k)") }
                if let bv = v as? [String: Any], var av = old as? [String: Any] {
                    try merge(&av, bv, path + k + ".")
                    a[k] = av
                } else {
                    a[k] = v
                }
            }
        }
        try merge(&dict, base, "")
        try merge(&dict, step["settings"] as? [String: Any] ?? [:], "")
        return try JSONDecoder().decode(RecordSettings.self, from: JSONSerialization.data(withJSONObject: dict))
    }

    // MARK: Running

    /// Runs a plan from the app: its results under a name of its own.
    func start(plan: URL, lab: Lab) {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        start(plan: plan, id: "\(plan.deletingPathExtension().lastPathComponent)-\(f.string(from: Date()))", lab: lab)
    }

    func start(plan: URL, id: String, lab: Lab, from: Int = 0) {
        guard !running else { return }
        interrupted = nil
        (running, self.lab, prompt, outcome) = (true, lab, nil, nil)
        lock.withLock { stopRequested = false }
        blocked = nil
        // What the app says goes to its standard output too, for `devicectl device process launch --console`.
        setvbuf(stdout, nil, _IOLBF, 0)
        lab.echo = true
        lab.busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        work.async { self.run(plan: plan, id: id, from: from) }
    }

    /// Adds `plan` to the queue: it runs after the plans before it.
    func enqueue(_ plan: PlanInfo) { queue.append(plan) }

    func removeFromQueue(at offsets: IndexSet) { queue.remove(atOffsets: offsets) }

    /// Runs `plan` now if it can start: else why not, and nothing starts.
    func startChecked(_ plan: URL, lab: Lab) -> String? {
        guard !running else { return "a plan is running" }
        if let problem = Self.problem(plan, lab: lab) { return problem }
        start(plan: plan, lab: lab)
        return nil
    }

    /// Starts the first plan queued if it can start (the others follow): else why not, and the queue stays.
    func startQueue(lab: Lab) -> String? {
        guard !running, let first = queue.first else { return nil }
        if let problem = Self.problem(first.url, lab: lab) { return "\(first.name): \(problem)" }
        queue.removeFirst()
        start(plan: first.url, lab: lab)
        return nil
    }

    func clearQueue() { queue.removeAll() }

    /// Why a plan cannot start now, if it cannot: it does not read, the space it needs is not free, or one of the
    /// checks it begins with fails.
    static func problem(_ url: URL, lab: Lab) -> String? {
        do {
            guard let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { return "not a plan" }
            let e = try estimate(obj)
            if let p = spaceProblem(e, lab.outputFolder) { return p }
            for step in obj["steps"] as? [[String: Any]] ?? [] {
                guard step["do"] as? String == "check" else { break }
                if let p = checkProblem(step, lab.outputFolder) { return p }
            }
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// Whether the space a plan needs is free where it records: its estimate, a tenth more, and the takes' reserve.
    static func spaceProblem(_ e: Estimate, _ folder: URL) -> String? {
        let free = Telemetry.freeDisk(folder)
        guard free >= 0, Double(free) < e.bytes * 1.1 + Double(Recorder.reserveBytes) else { return nil }
        return String(format: "it needs about %.0f GB and %.0f GB is free where it records", e.bytes / 1e9, Double(free) / 1e9)
    }

    /// What a check step finds wrong now, if anything: the space, or the battery without the charger.
    static func checkProblem(_ step: [String: Any], _ folder: URL) -> String? {
        let free = Double(Telemetry.freeDisk(folder)) / 1e9
        let (battery, state) = onMain {
            UIDevice.current.isBatteryMonitoringEnabled = true
            return (UIDevice.current.batteryLevel, UIDevice.current.batteryState)
        }
        let charging = state == .charging || state == .full
        if let need = number(step["freeGB"]), free < need { return String(format: "%.0f GB free, %.0f needed", free, need) }
        if let need = number(step["battery"]), !charging, battery >= 0, Double(battery) * 100 < need {
            return String(format: "the battery is at %.0f %% and not charging: plug it in, or %.0f %% is needed", battery * 100, need)
        }
        return nil
    }

    /// The battery under 10 %, charging or not, in words; nil otherwise.
    static func batteryLow() -> String? {
        let (battery, state) = onMain {
            UIDevice.current.isBatteryMonitoringEnabled = true
            return (UIDevice.current.batteryLevel, UIDevice.current.batteryState)
        }
        guard battery >= 0, battery < 0.10 else { return nil }
        let charging = state == .charging || state == .full
        return String(format: "the battery is at %.0f %%%@", battery * 100, charging ? ", although charging: the charger does not keep up" : "")
    }

    /// Deletes an imported plan.
    static func delete(_ plan: PlanInfo) {
        guard !plan.builtIn else { return }
        try? FileManager.default.removeItem(at: plan.url)
    }

    /// The queue's plans, about how long and how much space in all.
    var queueEstimate: String {
        var e = Estimate()
        for p in queue { if case .success(let x) = p.estimate { e.seconds += x.seconds; e.bytes += x.bytes } }
        return e.text
    }

    /// Stops the plan: the step running ends (a take is closed whole), and no other starts; the queue is cleared.
    func stop() {
        if Thread.isMainThread { queue.removeAll() } else { DispatchQueue.main.async { self.queue.removeAll() } }
        lock.withLock {
            stopRequested = true
            waiting?.signal()
        }
        DevelopQueue.shared.cancel()
        DispatchQueue.main.async { self.progress = "stopping…" }
    }

    /// Continue, on a prompt.
    func continuePrompt() {
        _ = lock.withLock { waiting?.signal() }
    }

    private var stopping: Bool { lock.withLock { stopRequested } }

    /// Waits for `semaphore` (which `stop` and Continue signal), `seconds` at most: whether it was signalled.
    private func wait(_ semaphore: DispatchSemaphore, _ seconds: Double) -> Bool {
        lock.withLock { waiting = semaphore }
        defer { lock.withLock { waiting = nil } }
        if stopping { return false }
        return semaphore.wait(timeout: .now() + seconds) == .success
    }

    /// Sleeps `seconds`, or until the plan is stopped.
    private func pause(_ seconds: Double) {
        _ = wait(DispatchSemaphore(value: 0), seconds)
    }

    private func run(plan url: URL, id: String, from: Int = 0) {
        guard let lab else { return }
        let fm = FileManager.default
        results = Autopilot.documents.appendingPathComponent("autopilot").appendingPathComponent(id)
        try? fm.createDirectory(at: results, withIntermediateDirectories: true)
        DispatchQueue.main.async { self.lastResults = self.results }
        let mark = lab.logMark()
        var steps: [[String: Any]] = [], base: [String: Any] = [:], name = id
        (runs, folders) = ([], [])
        // Going on after the app was closed: the steps done so far, and the folders they made, from the last status.
        var before: [String: Any] = [:]
        if from > 0, let data = try? Data(contentsOf: results.appendingPathComponent("status.json")),
           let old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            before = old
            runs = (old["runs"] as? [[String: Any]] ?? []).filter { ($0["step"] as? Int ?? 0) <= from }
            folders = runs.compactMap { $0["folder"] as? String }.map { lab.outputFolder.appendingPathComponent($0) }
                .filter { fm.fileExists(atPath: $0.path) }
        }
        do {
            guard let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw Failure("not a JSON object") }
            steps = obj["steps"] as? [[String: Any]] ?? []
            base = obj["settings"] as? [String: Any] ?? [:]
            name = obj["name"] as? String ?? id
            try? fm.removeItem(at: results.appendingPathComponent("plan.json"))
            try? fm.copyItem(at: url, to: results.appendingPathComponent("plan.json"))
            // Every step's settings are checked, and the storage it needs, before the first step runs.
            let e = try Self.estimate(obj)
            if let p = Self.spaceProblem(e, lab.outputFolder) { throw Failure(p) }
            status = ["estimate": ["seconds": e.seconds, "bytes": e.bytes]]
            if from > 0 { status["estimate"] = before["estimate"] ?? status["estimate"] }
        } catch {
            lab.say("autopilot: the plan \(url.lastPathComponent) cannot be used: \(error)")
            status = ["run": id, "plan": name, "state": "failed", "error": "\(error)"]
            blocked = "\(error)"
            return finish(mark)
        }
        status = ["run": id, "plan": name, "steps": steps.count, "step": 0, "state": "running", "started": before["started"] ?? Date().description,
                  "output": lab.outputDescription, "estimate": status["estimate"] ?? [:]]
        if from > 0 {
            status["runs"] = runs
            status["resumed"] = (before["resumed"] as? [String] ?? []) + ["step \(from + 1) at \(Date().description)"]
        }
        writeStatus()
        lab.say("autopilot: \(name), \(steps.count) steps → Documents/autopilot/\(id)" + (from > 0 ? ", going on from step \(from + 1)" : ""))
        let startThermal = ProcessInfo.processInfo.thermalState
        for (i, step) in steps.enumerated() where i >= from {
            if stopping { break }
            // A charger that does not keep up: hot and developing, the phone on its charger drew more than it gave
            // (35 % to 30 % in six minutes, 2026-12-12). Below 10 % the plan stops before its next step, on the
            // charger or not, and the queue waits.
            if i > from, let low = Self.batteryLow() {
                lab.say("autopilot: stopped before step \(i + 1): \(low)")
                lock.withLock { stopRequested = true }
                blocked = low
                break
            }
            let what = step["do"] as? String ?? "?"
            let label = step["label"] as? String ?? what
            status["step"] = i + 1
            status["current"] = label
            writeStatus()
            keep(running: Kept.Running(plan: url.lastPathComponent, id: id, name: name, step: i + 1, steps: steps.count, label: label))
            DispatchQueue.main.async { self.progress = "\(name): step \(i + 1) of \(steps.count), \(label)" }
            lab.say("autopilot \(i + 1)/\(steps.count): \(label)")
            var run: [String: Any] = ["step": i + 1, "do": what, "label": label, "start": Phone.state()]
            var folder: URL?
            var fatal = false
            do {
                // Each step in an autorelease pool of its own: a plan runs in one long task, whose pool is never
                // drained, and what each step left in it added up until iOS ended the app (2026-12-11).
                try autoreleasepool {
                switch what {
                case "camera": folder = try camera(step, base)
                case "record": folder = try record(step, base)
                case "develop": try develop(step, base)
                case "quality": try quality(step)
                case "check":
                    fatal = true
                    try check(step)
                case "prompt": showPrompt(step)
                case "cooldown": coolDown(step, start: startThermal)
                case "wait": pause(Self.number(step["seconds"]) ?? 10)
                case "survey": folder = try lab.runNow("survey") { try Survey.write(to: $0, say: lab.say) }
                case "depth":
                    let seconds = Self.number(step["seconds"]) ?? 5
                    let filtered = step["filtered"] as? Bool ?? false
                    folder = try lab.runNow("depth") { _ = try DepthPass.run(to: $0, seconds: seconds, filtered: filtered, say: lab.say) }
                case "encoder": folder = try lab.runNow("encoder") { try EncoderTest.run(to: $0, say: lab.say) }
                default: throw Failure("no such step: \(what)")
                }
                }
                run["result"] = stopping ? "stopped" : "done"
            } catch {
                lab.say("autopilot: \(label) FAILED: \(error)")
                run["result"] = "\(error)"
                if fatal {
                    lock.withLock { stopRequested = true }
                    blocked = "\(error)"
                }
            }
            if let folder {
                run["folder"] = folder.lastPathComponent
                mirror(folder)
                folders.append(folder)
            }
            run["end"] = Phone.state()
            runs.append(run)
            status["runs"] = runs
            writeStatus()
            lab.writeLog(to: results, from: mark)
            // The camera screen lets the phone sleep again when it closes: not while the plan runs.
            DispatchQueue.main.async {
                lab.busy = true
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        status["state"] = stopping ? "stopped" : "done"
        lab.say("autopilot: \(status["state"] ?? "")")
        finish(mark)
    }

    private func finish(_ mark: Int) {
        keep(running: nil)
        status["ended"] = Date().description
        writeStatus()
        lab?.writeLog(to: results, from: mark)
        let text = Summary.text(of: results)
        try? text.write(to: results.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        DispatchQueue.main.async { [self] in
            UIApplication.shared.isIdleTimerDisabled = false
            let plan = "\(status["plan"] ?? "the plan")"
            (running, progress, prompt, camera) = (false, "\(plan) \(status["state"] ?? "?")", nil, nil)
            lab?.busy = false
            if let blocked {
                outcome = "\(plan) stopped: \(blocked)." + (queue.isEmpty ? "" : " The queue waits: Start the queue when the phone is ready.")
                return
            }
            outcome = "\(plan): \(status["state"] ?? "?"). Results has its summary."
            // The next plan queued, if the user has not stopped them (stop clears the queue first).
            if let lab, !queue.isEmpty {
                let next = queue.removeFirst()
                lab.say("autopilot: next in the queue, \(next.name)")
                start(plan: next.url, lab: lab)
            }
        }
    }

    // MARK: Kept across launches

    /// What the autopilot was doing, for the next launch if the app is closed in the middle of it.
    struct Kept: Codable {
        struct Running: Codable, Equatable {
            /// The plan's file name, built in or imported.
            var plan: String
            /// Its results folder (Documents/autopilot/<id>).
            var id: String
            var name: String
            /// The step running, from 1.
            var step: Int
            var steps: Int
            var label: String
        }
        var running: Running?
        /// The plans queued behind it, by file name.
        var queue: [String] = []
    }

    static var keptURL: URL { documents.appendingPathComponent("autopilot").appendingPathComponent("state.json") }
    private var kept = Kept()

    private func keep(running: Kept.Running?) {
        lock.withLock {
            kept.running = running
            write(kept)
        }
    }

    private func keep(queue: [String]) {
        lock.withLock {
            kept.queue = queue
            write(kept)
        }
    }

    private func write(_ k: Kept) {
        try? FileManager.default.createDirectory(at: Self.keptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(k) { try? data.write(to: Self.keptURL, options: .atomic) }
    }

    /// At launch: the queue as it was, and the plan the app was closed in the middle of, if any. On the main thread.
    func restore(lab: Lab) {
        guard !running, let data = try? Data(contentsOf: Self.keptURL), let k = try? JSONDecoder().decode(Kept.self, from: data) else { return }
        self.lab = lab
        let all = Self.plans()
        func info(_ file: String) -> PlanInfo? { all.first { $0.url.lastPathComponent == file } }
        let restored = k.queue.compactMap(info)
        lock.withLock { kept.running = k.running }
        queue = restored
        if let r = k.running, info(r.plan) != nil {
            interrupted = r
            lab.say("autopilot: \(r.name) was stopped at step \(r.step) of \(r.steps) (\(r.label)) when the app closed"
                    + (restored.isEmpty ? "" : "; \(restored.count) plan(s) queued behind it"))
        } else {
            keep(running: nil)
        }
    }

    /// Goes on with the plan the app was closed in the middle of, from the step it stopped at; then the queue.
    func goOn(lab: Lab) {
        guard !running, let r = interrupted, let plan = Self.plans().first(where: { $0.url.lastPathComponent == r.plan }) else { return }
        start(plan: plan.url, id: r.id, lab: lab, from: r.step - 1)
    }

    /// Forgets the plan the app was closed in the middle of; the queue stays.
    func discardInterrupted() {
        interrupted = nil
        keep(running: nil)
    }

    // MARK: Steps

    private func camera(_ step: [String: Any], _ base: [String: Any]) throws -> URL? {
        var script = CameraScript(settings: try Self.settings(step, base))
        script.standbySeconds = Self.number(step["standby"]) ?? 10
        script.takes = Int(Self.number(step["takes"]) ?? 1)
        script.takeSeconds = Self.number(step["seconds"]) ?? 60
        script.gapSeconds = Self.number(step["gap"]) ?? 10
        script.afterSeconds = Self.number(step["after"]) ?? 2
        script.waveform = (step["waveform"] as? String).flatMap { ["luma": .luma, "rgb": .rgb, "parade": .parade][$0] }
        script.bias = Self.number(step["bias"]).map(Float.init)
        let done = DispatchSemaphore(value: 0)
        let box = FolderBox()
        script.done = { f in
            box.folder = f
            done.signal()
        }
        script.stop = { [weak self] in self?.stop() }
        DispatchQueue.main.async { self.camera = script }
        let limit = script.standbySeconds + Double(script.takes) * (script.takeSeconds + script.gapSeconds) + script.afterSeconds + 300
        let finished = wait(done, limit)
        DispatchQueue.main.sync { self.camera = nil }
        // The screen closes with an animation (and, if stopped, the take): the next is not shown before it has gone.
        Thread.sleep(forTimeInterval: 3)
        if !finished, !stopping { throw Failure("the camera screen did not finish in \(Int(limit)) s") }
        return box.folder
    }

    private final class FolderBox: @unchecked Sendable { var folder: URL? }

    private func record(_ step: [String: Any], _ base: [String: Any]) throws -> URL? {
        guard let lab else { return nil }
        let s = try Self.settings(step, base)
        return try lab.runNow("record-\(s.tag)") { dir in try Recorder(dir: dir, settings: s, say: lab.say).run() }
    }

    private func develop(_ step: [String: Any], _ base: [String: Any]) throws {
        guard let lab else { return }
        let s = try Self.settings(step, base)
        let found = step["scope"] as? String == "all" ? MosaicDevelop.undeveloped(in: lab.outputFolder)
            : folders.flatMap { MosaicDevelop.undeveloped(in: $0) }
        // A develop already running (the queue goes on with its own job when the app is opened again) is waited for:
        // its takes are then developed, and the rest started.
        if onMain({ DevelopQueue.shared.running }) {
            lab.say("autopilot: waiting for the develop under way")
            while !stopping, onMain({ DevelopQueue.shared.running }) { pause(2) }
        }
        let takes = found.filter { MosaicDevelop.needsDeveloping($0) }
        lab.say("autopilot: developing \(takes.count) take(s)")
        guard !takes.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        let text = step["prompt"] as? String
        DispatchQueue.main.async {
            if let text { self.prompt = PlanPrompt(text: text, waits: false) }
            DevelopQueue.shared.start(takes, in: lab.outputFolder, format: s.movie, develop: s.develop,
                                      deleteMosaic: s.deleteMosaicAfterDevelop) { done.signal() }
        }
        let limit = Self.number(step["max"]) ?? 6 * 3600
        let finished = wait(done, limit)
        DispatchQueue.main.async { self.prompt = nil }
        if !finished {
            DevelopQueue.shared.cancel()
            if !stopping { throw Failure("the develop did not finish in \(Int(limit)) s") }
        }
        // Their develop.json beside the logs already copied.
        for f in folders { mirror(f) }
        let failed = takes.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("develop-failed.json").path) }
        if !failed.isEmpty { throw Failure("\(failed.count) take(s) failed to develop") }
    }

    private func quality(_ step: [String: Any]) throws {
        guard let lab else { return }
        let takes = folders.flatMap { Self.takes(in: $0) }.filter { MosaicQuality.canMeasure($0) }
        lab.say("autopilot: the quality of \(takes.count) take(s)")
        guard !takes.isEmpty else { return }
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure("no Metal device") }
        let kernels = try Kernels(device: device)
        for take in takes {
            if stopping { break }
            let r = try MosaicQuality.run(kernels: kernels, take: take) { _, _ in !self.stopping }
            for line in Summary.quality(r) { lab.say(take.lastPathComponent + ": " + line) }
        }
        for f in folders { mirror(f) }
    }

    private func check(_ step: [String: Any]) throws {
        guard let lab else { return }
        let free = Double(Telemetry.freeDisk(lab.outputFolder)) / 1e9
        let (battery, state) = onMain { (UIDevice.current.batteryLevel, UIDevice.current.batteryState) }
        let charging = state == .charging || state == .full
        lab.say(String(format: "check: recording to %@, %.0f GB free; battery %.0f %%%@; thermal %@", lab.outputName, free, battery * 100,
                       charging ? ", charging" : "", Phone.thermal))
        if let p = Self.checkProblem(step, lab.outputFolder) { throw Failure(p) }
    }

    private func showPrompt(_ step: [String: Any]) {
        let text = step["text"] as? String ?? "Continue when ready."
        lab?.say("prompt: \(text)")
        DispatchQueue.main.async { self.prompt = PlanPrompt(text: text, waits: true) }
        _ = wait(DispatchSemaphore(value: 0), Self.number(step["seconds"]) ?? 1800)
        DispatchQueue.main.async { self.prompt = nil }
    }

    private func coolDown(_ step: [String: Any], start: ProcessInfo.ThermalState) {
        let names: [String: ProcessInfo.ThermalState] = ["nominal": .nominal, "fair": .fair, "serious": .serious]
        let target = (step["thermal"] as? String).flatMap { names[$0] } ?? start
        let least = Self.number(step["seconds"]) ?? 60, most = Self.number(step["max"]) ?? 900
        lab?.say("cooling down: \(Int(least)) s at least; thermal \(Phone.thermal)")
        let t0 = Date()
        pause(least)
        while !stopping, ProcessInfo.processInfo.thermalState.rawValue > target.rawValue, Date().timeIntervalSince(t0) < most { pause(5) }
        lab?.say(String(format: "cooled for %.0f s: thermal %@", Date().timeIntervalSince(t0), Phone.thermal))
    }

    /// A run folder's takes: itself, or the folders in it (a camera session's take-NN).
    static func takes(in folder: URL) -> [URL] {
        let fm = FileManager.default
        let inside = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.path < $1.path }
        return [folder] + inside
    }

    // MARK: Results

    /// A copy of a run folder's logs, without its movies, frame dumps and stills, in the results.
    private func mirror(_ folder: URL) {
        let fm = FileManager.default
        let dest = results.appendingPathComponent(folder.lastPathComponent)
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true, !["mov", "mp4", "bin", "dng", "heic"].contains(u.pathExtension.lowercased()),
                  (v?.fileSize ?? 0) < 200_000_000 else { continue }
            let to = dest.appendingPathComponent(String(u.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)))
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: to)
            try? fm.copyItem(at: u, to: to)
        }
    }

    private func writeStatus() {
        try? Json.write(status, to: results.appendingPathComponent("status.json"))
    }

    static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
}
