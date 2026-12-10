// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The autopilot: tests run one after another with no hand on the phone, from a plan given at launch. On the Mac,
// `ios/OpenGateLab/run-plan` copies a plan (JSON, as in ios/OpenGateLab/plans/) into the app's Documents and launches
// the app with `--plan plans/<name>.json --run <id>` (devicectl, by cable or over the network). Each step's run folder
// goes where the app's output goes (the SSD, if one was chosen and is plugged in), and a copy of its logs (everything
// but movies and frame dumps) into Documents/autopilot/<id>/, beside a `status.json` that run-plan polls and the
// session's `log.txt`.
//
// A plan is {"name": ..., "settings": {...}, "steps": [step, ...]}. Each step has "do", an optional "label", and:
//   camera    the camera screen: "standby" seconds, then "takes" takes of "seconds" seconds, "gap" seconds apart, then
//             "after" seconds; "waveform" (luma, rgb, parade) and "bias" (stops) if given.
//   record    test 4: one take of the settings' length.
//   cooldown  "seconds" at least, then until the phone is no warmer than "thermal" (nominal, fair, serious; else as
//             warm as when the plan began), "max" seconds at most (900).
//   wait      "seconds".
//   develop   the takes this plan has recorded so far whose mosaic is not developed yet ("scope": "all": every one in
//             the output folder), into the settings' movie format, as the Develop screen does it; "max" seconds at
//             most (6 hours).
//   survey, encoder   tests 1 and 3.
// "settings" (in the plan, then in a step) change RecordSettings from its defaults, not from the settings kept on the
// phone, field by field as in a run's settings.json; a field the settings do not have stops the plan before it starts.

import Foundation
import OpenGateKit
import UIKit

final class Autopilot: ObservableObject {
    /// The camera screen the current step runs; the main screen shows it while set.
    @Published var camera: CameraScript?
    @Published var running = false
    @Published var progress = ""

    private weak var lab: Lab?
    private let work = DispatchQueue(label: "autopilot")
    private var results: URL!
    private var status: [String: Any] = [:]
    private var runs: [[String: Any]] = []
    /// The run folders this plan has made, for its develop steps.
    private var folders: [URL] = []

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ s: String) { description = s }
    }

    /// The plan given at launch, if any: `--plan <path in Documents>`, and `--run <id>` to name its results.
    static func launchPlan() -> (plan: URL, id: String)? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--plan"), i + 1 < args.count else { return nil }
        let plan = documents.appendingPathComponent(args[i + 1])
        var id = plan.deletingPathExtension().lastPathComponent
        if let j = args.firstIndex(of: "--run"), j + 1 < args.count { id = args[j + 1] }
        return (plan, id)
    }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func start(plan: URL, id: String, lab: Lab) {
        guard !running else { return }
        (running, self.lab) = (true, lab)
        // What the app says goes to its standard output too, for `devicectl device process launch --console`.
        setvbuf(stdout, nil, _IOLBF, 0)
        lab.echo = true
        lab.busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        work.async { self.run(plan: plan, id: id) }
    }

    private func run(plan url: URL, id: String) {
        guard let lab else { return }
        let fm = FileManager.default
        results = Autopilot.documents.appendingPathComponent("autopilot").appendingPathComponent(id)
        try? fm.createDirectory(at: results, withIntermediateDirectories: true)
        let mark = lab.logMark()
        var steps: [[String: Any]] = [], base: [String: Any] = [:], name = id
        do {
            guard let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw Failure("not a JSON object") }
            steps = obj["steps"] as? [[String: Any]] ?? []
            base = obj["settings"] as? [String: Any] ?? [:]
            name = obj["name"] as? String ?? id
            try? fm.removeItem(at: results.appendingPathComponent("plan.json"))
            try? fm.copyItem(at: url, to: results.appendingPathComponent("plan.json"))
            // Every step's settings are checked before the first runs.
            for step in steps where ["camera", "record", "develop"].contains(step["do"] as? String ?? "") { _ = try settings(step, base) }
        } catch {
            lab.say("autopilot: the plan \(url.lastPathComponent) cannot be used: \(error)")
            status = ["run": id, "state": "failed", "error": "\(error)"]
            return finish(mark)
        }
        status = ["run": id, "plan": name, "steps": steps.count, "step": 0, "state": "running", "started": Date().description,
                  "output": lab.outputDescription]
        writeStatus()
        lab.say("autopilot: \(name), \(steps.count) steps → Documents/autopilot/\(id)")
        let startThermal = ProcessInfo.processInfo.thermalState
        for (i, step) in steps.enumerated() {
            let what = step["do"] as? String ?? "?"
            let label = step["label"] as? String ?? what
            status["step"] = i + 1
            status["current"] = label
            writeStatus()
            DispatchQueue.main.async { self.progress = "step \(i + 1) of \(steps.count): \(label)" }
            lab.say("autopilot \(i + 1)/\(steps.count): \(label)")
            var run: [String: Any] = ["step": i + 1, "do": what, "label": label, "start": Self.phone()]
            var folder: URL?
            do {
                switch what {
                case "camera": folder = try camera(step, base)
                case "record": folder = try record(step, base)
                case "cooldown": coolDown(step, start: startThermal)
                case "wait": Thread.sleep(forTimeInterval: Self.number(step["seconds"]) ?? 10)
                case "develop": try develop(step, base)
                case "survey": folder = try lab.runNow("survey") { try Survey.write(to: $0, say: lab.say) }
                case "encoder": folder = try lab.runNow("encoder") { try EncoderTest.run(to: $0, say: lab.say) }
                default: throw Failure("no such step: \(what)")
                }
                run["result"] = "done"
            } catch {
                lab.say("autopilot: \(label) FAILED: \(error)")
                run["result"] = "\(error)"
            }
            if let folder {
                run["folder"] = folder.lastPathComponent
                mirror(folder)
                folders.append(folder)
            }
            run["end"] = Self.phone()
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
        status["state"] = "done"
        lab.say("autopilot: done")
        finish(mark)
    }

    private func finish(_ mark: Int) {
        status["ended"] = Date().description
        writeStatus()
        lab?.writeLog(to: results, from: mark)
        DispatchQueue.main.async { [self] in
            UIApplication.shared.isIdleTimerDisabled = false
            (running, progress) = (false, "\(status["state"] ?? "?")")
            lab?.busy = false
        }
    }

    // MARK: Steps

    /// RecordSettings' defaults, changed by the plan's settings, then the step's.
    private func settings(_ step: [String: Any], _ base: [String: Any]) throws -> RecordSettings {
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

    private func camera(_ step: [String: Any], _ base: [String: Any]) throws -> URL? {
        var script = CameraScript(settings: try settings(step, base))
        script.standbySeconds = Self.number(step["standby"]) ?? 10
        script.takes = Int(Self.number(step["takes"]) ?? 1)
        script.takeSeconds = Self.number(step["seconds"]) ?? 60
        script.gapSeconds = Self.number(step["gap"]) ?? 10
        script.afterSeconds = Self.number(step["after"]) ?? 2
        script.waveform = (step["waveform"] as? String).flatMap { ["luma": .luma, "rgb": .rgb, "parade": .parade][$0] }
        script.bias = Self.number(step["bias"]).map(Float.init)
        let done = DispatchSemaphore(value: 0)
        var folder: URL?
        script.done = { f in
            folder = f
            done.signal()
        }
        DispatchQueue.main.async { self.camera = script }
        let limit = script.standbySeconds + Double(script.takes) * (script.takeSeconds + script.gapSeconds) + script.afterSeconds + 300
        let finished = done.wait(timeout: .now() + limit) == .success
        DispatchQueue.main.sync { self.camera = nil }
        // The screen closes with an animation: the next one is not shown before it has gone.
        Thread.sleep(forTimeInterval: 2)
        if !finished { throw Failure("the camera screen did not finish in \(Int(limit)) s") }
        return folder
    }

    private func record(_ step: [String: Any], _ base: [String: Any]) throws -> URL? {
        guard let lab else { return nil }
        let s = try settings(step, base)
        return try lab.runNow("record-\(s.tag)") { dir in try Record(dir: dir, settings: s, say: lab.say).run() }
    }

    private func develop(_ step: [String: Any], _ base: [String: Any]) throws {
        guard let lab else { return }
        let format = try settings(step, base).movie
        let takes = step["scope"] as? String == "all" ? MosaicDevelop.undeveloped(in: lab.outputFolder)
            : folders.flatMap { MosaicDevelop.undeveloped(in: $0) }
        lab.say("autopilot: developing \(takes.count) take(s)")
        guard !takes.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { DevelopQueue.shared.start(takes, format: format, lab: lab) { done.signal() } }
        let limit = Self.number(step["max"]) ?? 6 * 3600
        if done.wait(timeout: .now() + limit) != .success {
            DevelopQueue.shared.cancel()
            throw Failure("the develop did not finish in \(Int(limit)) s")
        }
        // Their develop.json beside the logs already copied.
        for f in folders { mirror(f) }
        let failed = takes.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("develop-failed.json").path) }
        if !failed.isEmpty { throw Failure("\(failed.count) take(s) failed to develop") }
    }

    private func coolDown(_ step: [String: Any], start: ProcessInfo.ThermalState) {
        let names: [String: ProcessInfo.ThermalState] = ["nominal": .nominal, "fair": .fair, "serious": .serious]
        let target = (step["thermal"] as? String).flatMap { names[$0] } ?? start
        lab?.coolDown(atLeast: Int(Self.number(step["seconds"]) ?? 60), to: target, max: Self.number(step["max"]) ?? 900)
    }

    // MARK: Results

    /// A copy of a run folder's logs, without its movies and frame dumps, in the results.
    private func mirror(_ folder: URL) {
        let fm = FileManager.default
        let dest = results.appendingPathComponent(folder.lastPathComponent)
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true, !["mov", "mp4", "bin", "dng"].contains(u.pathExtension.lowercased()),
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

    /// The phone's state, for each step's record.
    private static func phone() -> [String: Any] {
        let (battery, state) = onMain { (UIDevice.current.batteryLevel, UIDevice.current.batteryState) }
        return ["time": Date().description, "thermal": Telemetry.thermal(), "battery": battery,
                "charging": state == .charging || state == .full, "uptime": ProcessInfo.processInfo.systemUptime]
    }

    private static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
}
