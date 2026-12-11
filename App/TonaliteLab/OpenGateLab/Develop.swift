// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// The develop stage, on the phone (docs/research/OPEN-GATE.md, "The mosaic, recorded"): the takes whose mosaic is not
// developed yet, developed one after another when the user chooses (NLECapture's MosaicDevelop), each into its
// `developed.mov` and `develop.json`. It asks iOS 26 for a continued processing task, with the GPU where the phone
// and the app's entitlements allow it, so that the develop goes on when the user leaves the app: the system shows its
// progress and may stop it. Without the task, or without the GPU in the background, the develop runs while the app is
// in front; a take the GPU refused starts again from its first frame when the app comes back.

import BackgroundTasks
import Foundation
import Metal
import NLECapture
import NLEVideo
import SwiftUI
import TonalityMetal
import UIKit

final class DevelopQueue: ObservableObject {
    static let shared = DevelopQueue()

    /// The takes under the output folder whose mosaic is not developed yet.
    @Published private(set) var takes: [URL] = []
    @Published private(set) var running = false
    /// What it is doing, for the screen.
    @Published private(set) var line = ""
    @Published private(set) var fraction = 0.0
    /// Takes the GPU refused while the app was in the background, developed again when it comes back.
    @Published private(set) var paused: [URL] = []

    private let work = DispatchQueue(label: "develop.work")
    private let lock = NSLock()
    private var cancelled = false
    private var background = false
    private weak var lab: Lab?
    private var format = MovieFormat()
    private var deleteMosaic = false
    private var done: (() -> Void)?

    private func say(_ s: String) { lab?.say("develop: " + s) }

    /// Looks for takes to develop, off the main thread.
    func refresh(lab: Lab) {
        self.lab = lab
        let folder = lab.outputFolder
        work.async {
            let found = MosaicDevelop.undeveloped(in: folder)
            DispatchQueue.main.async { self.takes = found }
        }
    }

    /// The app has gone to the background or come back (OpenGateLabApp): a develop the GPU refused starts again.
    func scene(active: Bool) {
        lock.withLock { background = !active }
        guard active, !running, !paused.isEmpty, let lab else { return }
        let again = paused
        paused = []
        say("the app is back: developing again \(again.count) take(s) the GPU refused")
        start(again, format: format, deleteMosaic: deleteMosaic, lab: lab, done: done)
    }

    func cancel() {
        lock.withLock { cancelled = true }
        paused = []
    }

    /// Develops `takes`, one after another, into `format` (deleting each one's mosaic once developed, if asked); then
    /// `done`, on the main thread. On the main thread.
    func start(_ takes: [URL], format: MovieFormat, deleteMosaic: Bool = false, lab: Lab, done: (() -> Void)? = nil) {
        guard !running, !takes.isEmpty else { done?(); return }
        (self.lab, self.format, self.deleteMosaic, self.done) = (lab, format, deleteMosaic, done)
        running = true
        lab.busy = true
        line = "starting"
        fraction = 0
        lock.withLock { cancelled = false }
        // A continued processing task: a fresh identifier each time, under the wildcard the Info.plist permits (its
        // handler may be registered after launch).
        let supported = BGTaskScheduler.supportedResources
        for gpu in supported.contains(.gpu) ? [true, false] : [false] {
            let id = "\(Bundle.main.bundleIdentifier ?? "opengatelab").develop.\(UUID().uuidString.prefix(8))"
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: work) { [weak self] task in
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.run(takes, task: task, gpu: gpu)
            }
            guard registered else {
                say("the Info.plist does not permit \(id): developing in front only")
                break
            }
            let r = BGContinuedProcessingTaskRequest(identifier: id, title: "Developing \(takes.count) take\(takes.count == 1 ? "" : "s")",
                                                    subtitle: "Starting")
            r.strategy = .fail
            if gpu { r.requiredResources = .gpu }
            do {
                try BGTaskScheduler.shared.submit(r)
                say("in a continued processing task, \(gpu ? "with" : "without") the GPU in the background")
                return
            } catch {
                say("no continued processing task \(gpu ? "with the GPU" : "") (\(error))")
            }
        }
        work.async { self.run(takes, task: nil, gpu: false) }
    }

    /// The develop itself, on `work`.
    private func run(_ takes: [URL], task: BGContinuedProcessingTask?, gpu: Bool) {
        task?.expirationHandler = { [weak self] in
            self?.lock.withLock { self?.cancelled = true }
            self?.say("the system stopped the background task")
        }
        let total = takes.reduce(0) { $0 + ((try? MosaicFrameLog.read($1).count) ?? 0) }
        task?.progress.totalUnitCount = Int64(max(total, 1))
        var before = 0
        var ok = true
        var refused: [URL] = []
        var kernels: Kernels?
        for (i, take) in takes.enumerated() {
            if lock.withLock({ cancelled }) { ok = false; break }
            let name = take.deletingLastPathComponent().lastPathComponent + "/" + take.lastPathComponent
            say("\(i + 1)/\(takes.count): \(name)")
            var timeline: [[String: Any]] = []
            var thermal: [String: Int] = [:]
            var framesInBackground = 0
            let t0 = Date()
            var lastTitle = Date.distantPast, lastSample = Date.distantPast
            let phoneBefore = Self.phone()
            do {
                if kernels == nil {
                    guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError("no Metal device") }
                    kernels = try Kernels(device: device)
                }
                let k = kernels!
                let develop = try MosaicDevelop(kernels: k, take: take)
                var stats = try develop.run(format: format, makeDeveloper: { try RecordSettings.laterDeveloper(kernels: k, frame: $0) }) { p in
                    let state = Telemetry.thermal()
                    thermal[state, default: 0] += 5
                    let inBackground = lock.withLock { background }
                    if inBackground { framesInBackground += 5 }
                    let now = Date()
                    if now.timeIntervalSince(lastSample) >= 5 {
                        lastSample = now
                        timeline.append(["t": now.timeIntervalSince(t0).rounded3, "frame": p.frame, "fps": p.fps.rounded3,
                                         "gpuMs": p.gpuMs.rounded3, "thermal": state, "background": inBackground])
                    }
                    if now.timeIntervalSince(lastTitle) >= 1 || p.frame == p.frames {
                        lastTitle = now
                        let text = String(format: "%@: frame %d of %d, %.1f fps, GPU %.0f ms, %@", name, p.frame, p.frames, p.fps, p.gpuMs, state)
                        task?.progress.completedUnitCount = Int64(before + p.frame)
                        task?.updateTitle("Developing \(i + 1) of \(takes.count)", subtitle: String(format: "%d of %d frames, %.1f fps", p.frame, p.frames, p.fps))
                        let f = Double(before + p.frame) / Double(max(total, 1))
                        DispatchQueue.main.async { (self.line, self.fraction) = (text, f) }
                    }
                    return !lock.withLock { cancelled }
                }
                stats["seconds"] = Date().timeIntervalSince(t0)
                stats["backgroundTask"] = task == nil ? "none" : (gpu ? "with the GPU" : "without the GPU")
                stats["framesInBackground"] = framesInBackground
                stats["thermalFrames"] = thermal
                stats["phone"] = ["before": phoneBefore, "after": Self.phone()]
                stats["timeline"] = timeline
                if deleteMosaic {
                    try? FileManager.default.removeItem(at: take.appendingPathComponent(MosaicLayout.movieName))
                    stats["mosaicDeleted"] = true
                }
                try? Json.write(stats, to: take.appendingPathComponent(MosaicDevelop.statsName))
                say(String(format: "%@ developed: %d frames in %.0f s (%.1f fps), %d in the background",
                           name, stats["frames"] as? Int ?? 0, Date().timeIntervalSince(t0), stats["framesPerSecond"] as? Double ?? 0, framesInBackground))
                before += develop.frames.count
            } catch MosaicDevelop.Stop.cancelled {
                say("\(name): stopped")
                ok = false
                break
            } catch MosaicDevelop.Stop.gpuRefused(let why) {
                // In the background without the GPU: this take and the rest wait for the app to come back.
                say("\(name): \(why); waiting for the app to come back")
                refused = Array(takes[i...])
                ok = false
                break
            } catch where lock.withLock({ background }) {
                // Anything else refused in the background (the decoder, the encoder) waits for the app likewise.
                say("\(name): \(error), in the background; waiting for the app to come back")
                refused = Array(takes[i...])
                ok = false
                break
            } catch {
                say("\(name) FAILED: \(error)")
                try? Json.write(["error": "\(error)", "seconds": Date().timeIntervalSince(t0), "phone": Self.phone()],
                                to: take.appendingPathComponent("develop-failed.json"))
                ok = false
            }
        }
        task?.setTaskCompleted(success: ok)
        let folder = lab?.outputFolder
        let found = folder.map { MosaicDevelop.undeveloped(in: $0) } ?? []
        DispatchQueue.main.async { [self] in
            running = false
            paused = refused
            line = refused.isEmpty ? (ok ? "done" : "stopped") : "\(refused.count) take(s) wait for the app to come back"
            fraction = refused.isEmpty && ok ? 1 : fraction
            self.takes = found
            lab?.busy = false
            if refused.isEmpty {
                let d = done
                done = nil
                d?()
            }
            // Came back while the GPU was refusing: start again now.
            if !refused.isEmpty, !lock.withLock({ background }) { scene(active: true) }
        }
    }

    private static func phone() -> [String: Any] {
        let (battery, state) = onMain { (UIDevice.current.batteryLevel, UIDevice.current.batteryState) }
        return ["time": Date().description, "thermal": Telemetry.thermal(), "battery": battery,
                "charging": state == .charging || state == .full]
    }
}

/// The takes to develop, and the develop's progress.
struct DevelopView: View {
    @EnvironmentObject var lab: Lab
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var queue: DevelopQueue

    private var footer: String {
        let movie = settings.record.movie
        var s = "Each take's mosaic is developed at full precision into " + movie.codec.label
        if movie.codec.isHEVC { s += " at \(movie.bitsPerSecond / 1_000_000) Mbit/s" }
        s += " (Settings), beside it as developed.mov"
        if settings.record.deleteMosaicAfterDevelop { s += "; the mosaic is then deleted" }
        return s + ". It goes on when you leave the app while iOS allows it; with this build, the GPU's part waits for you "
            + "to come back, and the take starts again."
    }

    var body: some View {
        List {
            Section {
                if !queue.line.isEmpty { Text(queue.line).font(.footnote.monospacedDigit()) }
                if queue.running {
                    ProgressView(value: queue.fraction)
                    Button("Stop", role: .destructive) { queue.cancel() }
                } else {
                    Button("Develop all (\(queue.takes.count))") {
                        queue.start(queue.takes, format: settings.record.movie, deleteMosaic: settings.record.deleteMosaicAfterDevelop, lab: lab)
                    }
                    .disabled(queue.takes.isEmpty || lab.busy)
                }
            } footer: {
                Text(footer)
            }
            Section("Not developed yet") {
                if queue.takes.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(queue.takes, id: \.self) { take in
                    HStack {
                        Text(take.deletingLastPathComponent().lastPathComponent + "/" + take.lastPathComponent).font(.footnote)
                        Spacer()
                        Button("Develop") {
                            queue.start([take], format: settings.record.movie, deleteMosaic: settings.record.deleteMosaicAfterDevelop, lab: lab)
                        }
                            .disabled(queue.running || lab.busy)
                    }
                }
            }
        }
        .navigationTitle("Develop")
        .onAppear { queue.refresh(lab: lab) }
        .refreshable { queue.refresh(lab: lab) }
    }
}
