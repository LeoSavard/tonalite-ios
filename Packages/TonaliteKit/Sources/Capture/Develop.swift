// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// The develop stage, on the phone (docs/research/OPEN-GATE.md, "The mosaic, recorded"): the takes whose mosaic is not
// developed yet, developed one after another when the user chooses (NLECapture's MosaicDevelop), each into its
// `developed.mov` and `develop.json`. It asks iOS 26 for a continued processing task, with the GPU where the phone
// and the app's entitlements allow it, so that the develop goes on when the user leaves the app: the system shows its
// progress and may stop it. Without the task, or without the GPU in the background, the develop runs while the app is
// in front. Each take is developed in segments of ten seconds, kept as they are finished (MosaicDevelop.Checkpoint);
// the queue keeps its job beside the takes (`develop-job.json`), so that a develop stopped by the system, by the app
// leaving the front or by the app being closed goes on from the last segment when the app comes back or is opened
// again (`resume`).
//
// The app's Info.plist must permit the tasks' identifiers, `<its bundle identifier>.develop.*`
// (BGTaskSchedulerPermittedIdentifiers), and pass on its scene's phases (`scene(active:)`).

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
#if os(iOS)
import BackgroundTasks
import Foundation
import Metal
import Video
import SwiftUI
import MetalKernels
import RawIngest
import UIKit

public final class DevelopQueue: ObservableObject {
    public static let shared = DevelopQueue()

    /// The takes under the folder last searched whose mosaic is not developed yet.
    @Published public private(set) var takes: [URL] = []
    /// The developed movies under the folder last searched, the newest first.
    @Published public private(set) var films: [URL] = []
    @Published public private(set) var running = false
    /// What it is doing, for the screen.
    @Published public private(set) var line = ""
    @Published public private(set) var fraction = 0.0
    /// The take being developed, and how much of it is done (`fraction` is over every take asked for).
    @Published public private(set) var current: URL?
    @Published public private(set) var currentFraction = 0.0
    /// The takes asked for and not done yet, the one being developed first.
    @Published public private(set) var asked: [URL] = []
    /// Takes the GPU refused while the app was in the background, developed again when it comes back.
    @Published public private(set) var paused: [URL] = []

    /// Told each line of what it does, for the app's log.
    public var log: (String) -> Void = { _ in }
    /// Told, on the main thread, when a develop starts and when it ends.
    public var onRunning: (Bool) -> Void = { _ in }
    /// Told, on the main thread, each take developed, or failed, while others may follow it.
    public var onTake: (URL) -> Void = { _ in }

    private let work = DispatchQueue(label: "develop.work")
    private let lock = NSLock()
    private var cancelled = false
    private var background = false
    /// Where the takes are, as last searched or developed.
    private var folder: URL?
    private var done: (() -> Void)?

    /// A take to develop, and into what.
    struct Ask {
        let take: URL
        let how: How
    }
    /// What a take is developed into: the movie's format, the size, and whether its mosaic goes after.
    struct How: Codable {
        var format: MovieFormat
        var choice: DevelopChoice
        var deleteMosaic: Bool
    }
    /// The develop under way: every take asked for, those added meanwhile (`add`) at the end. Under `lock`.
    private var asks: [Ask] = []
    /// The takes the GPU refused, with what each was to be developed into.
    private var refusedAsks: [Ask] = []
    /// The system stopped the background task (rather than the user).
    private var expired = false

    /// What the queue is doing, kept in the takes' folder, so that a develop the app was closed in the middle of goes
    /// on when it is opened again. Removed when the takes are developed or the user stops.
    struct Job: Codable {
        static let fileName = "develop-job.json"
        /// The takes still to develop, as paths under the folder.
        var takes: [String]
        var format: MovieFormat
        var choice: DevelopChoice
        var deleteMosaic: Bool
        /// How many times each take was started: one started too often (a develop that ends the app) is given up.
        var starts: [String: Int] = [:]
        /// What each take is developed into, where it is not the job's own (one added while another was developed).
        var each: [String: How]?
        static let mostStarts = 20

        static func read(_ folder: URL) -> Job? {
            guard let d = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
            return try? JSONDecoder().decode(Job.self, from: d)
        }
        func write(_ folder: URL) {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? e.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
        }
        static func remove(_ folder: URL) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(fileName)) }
    }

    /// A take's path under `folder`, as the job keeps it.
    private static func relative(_ take: URL, to folder: URL) -> String {
        let t = take.standardizedFileURL.path, f = folder.standardizedFileURL.path
        return t.hasPrefix(f + "/") ? String(t.dropFirst(f.count + 1)) : t
    }
    private func editJob(_ change: (inout Job) -> Void) {
        guard let folder, var job = Job.read(folder) else { return }
        change(&job)
        if job.takes.isEmpty { Job.remove(folder) } else { job.write(folder) }
    }

    private func say(_ s: String) { log("develop: " + s) }

    /// Other folders of takes looked in as well (the phone's, while the drive's is the one written to; the app's
    /// Storage.swift): their takes are developed where they are.
    private var also: [URL] = []

    /// Looks for takes to develop under `folder` (and `also`), off the main thread.
    public func refresh(in folder: URL, also: [URL] = []) {
        self.folder = folder
        self.also = also
        let also = also
        work.async {
            let found = ([folder] + also).flatMap { MosaicDevelop.undeveloped(in: $0) }
            let films = ([folder] + also).flatMap { MosaicDevelop.films(in: $0) }
            DispatchQueue.main.async { (self.takes, self.films) = (found, films) }
        }
    }

    /// The app has gone to the background or come back: a develop that stopped goes on from its checkpoint.
    public func scene(active: Bool) {
        lock.withLock { background = !active }
        guard active, !running else { return }
        if let folder, Job.read(folder) != nil {
            resume(in: folder)
        } else if !refusedAsks.isEmpty {
            let again = refusedAsks
            (paused, refusedAsks) = ([], [])
            say("the app is back: developing again \(again.count) take(s) the GPU refused")
            start(again, in: nil, done: done)
        }
    }

    /// The job kept in `folder`, if the app stopped or was closed in the middle of it: its takes go on from their
    /// checkpoints, with the settings they were started with. On the main thread, when nothing else needs the GPU.
    public func resume(in folder: URL) {
        guard !running, let job = Job.read(folder) else { return }
        self.folder = folder
        let fm = FileManager.default
        var takes: [URL] = [], dropped: [String] = []
        for path in job.takes {
            let take = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
            if (job.starts[path] ?? 0) >= Job.mostStarts {
                dropped.append(path)
                try? Json.write(["error": "started \(Job.mostStarts) times without finishing", "phone": Phone.state()],
                                to: take.appendingPathComponent("develop-failed.json"))
            } else if MosaicDevelop.needsDeveloping(take), !fm.fileExists(atPath: take.appendingPathComponent("develop-failed.json").path) {
                takes.append(take)
            } else {
                dropped.append(path)
            }
        }
        if !dropped.isEmpty { editJob { $0.takes.removeAll { dropped.contains($0) } } }
        guard !takes.isEmpty else { Job.remove(folder); return }
        let kept = takes.reduce(0) { $0 + (MosaicDevelop.checkpoint($1)?.frames ?? 0) }
        say("going on with \(takes.count) take(s) from where they stopped (\(kept) frame(s) already developed)")
        (paused, refusedAsks) = ([], [])
        let own = How(format: job.format, choice: job.choice, deleteMosaic: job.deleteMosaic)
        start(takes.map { Ask(take: $0, how: job.each?[Self.relative($0, to: folder)] ?? own) }, in: folder, done: done)
    }

    /// Stops the develop; the segments finished stay, and the takes go on from them when developed again.
    public func cancel() {
        lock.withLock { cancelled = true }
        (paused, refusedAsks) = ([], [])
        if let folder { Job.remove(folder) }
    }

    /// Develops `takes` (found under `folder`, or the folder last searched), one after another, into `format`
    /// (deleting each one's mosaic once developed, if asked); then `done`, on the main thread. On the main thread.
    /// `develop`: the size the takes are developed at (the settings' choice).
    public func start(_ takes: [URL], in folder: URL? = nil, format: MovieFormat, develop: DevelopChoice = DevelopChoice(),
                      deleteMosaic: Bool = false, done: (() -> Void)? = nil) {
        let how = How(format: format, choice: develop, deleteMosaic: deleteMosaic)
        start(takes.map { Ask(take: $0, how: how) }, in: folder, done: done)
    }

    /// Develops `takes` too, into `format`: after those under way, in the same background task, so that they are developed
    /// with the phone locked as the first is; at once where none is. On the main thread.
    public func add(_ takes: [URL], in folder: URL? = nil, format: MovieFormat, develop: DevelopChoice = DevelopChoice(),
                    deleteMosaic: Bool = false, done: (() -> Void)? = nil) {
        let how = How(format: format, choice: develop, deleteMosaic: deleteMosaic)
        let new = takes.filter { t in !asked.contains { $0.standardizedFileURL == t.standardizedFileURL } }.map { Ask(take: $0, how: how) }
        // The develop may be ending as this is asked: then it is `run`'s last look at the list that says (`next`).
        guard running, lock.withLock({ () -> Bool in
            guard !ended, !cancelled else { return false }
            asks += new
            return true
        }) else { return running ? again(new, in: folder, done: done) : start(new, in: folder, done: done) }
        asked += new.map(\.take)
        keep(new, first: false)
        say("\(new.count) more take(s) to develop after")
    }

    /// The develop under way has taken its last take, and ends: what is asked for now starts once it has.
    private var ended = false
    private func again(_ asks: [Ask], in folder: URL?, done: (() -> Void)?) {
        let before = self.done
        self.done = { [weak self] in before?(); self?.start(asks, in: folder, done: done) }
    }

    /// The job's file told of `asks`: first in it, or after what it has.
    private func keep(_ asks: [Ask], first: Bool) {
        guard let folder, let one = asks.first else { return }
        var job = Job.read(folder) ?? Job(takes: [], format: one.how.format, choice: one.how.choice, deleteMosaic: one.how.deleteMosaic)
        let paths = asks.map { Self.relative($0.take, to: folder) }
        let others = job.takes.filter { !paths.contains($0) }
        job.takes = first ? paths + others : others + paths
        var each = job.each ?? [:]
        for (path, ask) in zip(paths, asks) { each[path] = ask.how }
        job.each = each
        job.write(folder)
    }

    private func start(_ takes: [Ask], in folder: URL?, done: (() -> Void)?) {
        guard !running, !takes.isEmpty else { done?(); return }
        self.done = done
        if let folder { self.folder = folder }
        let searched = self.folder
        keep(takes, first: true)
        running = true
        onRunning(true)
        line = "starting"
        fraction = 0
        (asked, current, currentFraction) = (takes.map(\.take), takes.first?.take, 0)
        lock.withLock { (asks, ended, cancelled, expired) = (takes, false, false, false) }
        // A continued processing task: a fresh identifier each time, under the wildcard the Info.plist permits (its
        // handler may be registered after launch).
        let supported = BGTaskScheduler.supportedResources
        for gpu in supported.contains(.gpu) ? [true, false] : [false] {
            let id = "\(Bundle.main.bundleIdentifier ?? "nle").develop.\(UUID().uuidString.prefix(8))"
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: work) { [weak self] task in
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.run(in: searched, task: task, gpu: gpu)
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
        work.async { self.run(in: searched, task: nil, gpu: false) }
    }

    /// The next take to develop, the `i`th asked for; nil where there is none, and none is taken after.
    private func next(_ i: Int) -> (ask: Ask, of: Int)? {
        lock.withLock {
            guard !cancelled, asks.indices.contains(i) else { ended = true; return nil }
            return (asks[i], asks.count)
        }
    }

    /// The develop itself, on `work`; then the takes still to develop under `folder`.
    private func run(in folder: URL?, task: BGContinuedProcessingTask?, gpu: Bool) {
        task?.expirationHandler = { [weak self] in
            guard let self else { return }
            lock.withLock { (self.cancelled, self.expired) = (true, true) }
            say("the system stopped the background task: the develop goes on from its checkpoint when the app is back")
        }
        // Each take's frames, counted as it is asked for.
        var frames: [Int] = []
        var before = 0
        var ok = true
        var refused: [Ask] = []
        var kernels: Kernels?
        var i = -1
        while let (ask, count) = next(i + 1) {
            i += 1
            let take = ask.take
            for more in lock.withLock({ asks.dropFirst(frames.count).map(\.take) }) { frames.append((try? MosaicFrameLog.read(more).count) ?? 0) }
            let total = frames.reduce(0, +)
            task?.progress.totalUnitCount = Int64(max(total, 1))
            let name = take.deletingLastPathComponent().lastPathComponent + "/" + take.lastPathComponent
            let path = folder.map { Self.relative(take, to: $0) }
            DispatchQueue.main.async { (self.current, self.currentFraction) = (take, 0) }
            if let path { editJob { $0.starts[path, default: 0] += 1 } }
            if let c = MosaicDevelop.checkpoint(take) {
                say("\(i + 1)/\(count): \(name), going on from frame \(c.frames)")
            } else {
                say("\(i + 1)/\(count): \(name)")
            }
            var timeline: [[String: Any]] = []
            var thermal: [String: Int] = [:]
            var framesInBackground = 0
            var peakFootprint = Phone.footprintMB, leastLeft = Phone.memoryLeftMB
            let t0 = Date()
            var lastTitle = Date.distantPast, lastSample = Date.distantPast
            let phoneBefore = Phone.state()
            do {
                if kernels == nil {
                    guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError("no Metal device") }
                    kernels = try Kernels(device: device)
                }
                let k = kernels!
                let develop = try MosaicDevelop(kernels: k, take: take)
                // At full precision, as Tonalité develops: the time it takes no longer counts against the frame rate.
                let choice = ask.how.choice
                develop.framesInFlight = choice.framesInFlight
                var stats = try develop.run(format: ask.how.format, makeDeveloper: { try choice.developer(kernels: k, frame: $0) }) { p in
                    let state = Phone.thermal
                    thermal[state, default: 0] += 5
                    let inBackground = lock.withLock { background }
                    if inBackground { framesInBackground += 5 }
                    let now = Date()
                    // The memory, every fifth frame: what iOS counts against the app, and what it leaves before it ends it.
                    let footprint = Phone.footprintMB, left = Phone.memoryLeftMB
                    peakFootprint = max(peakFootprint, footprint)
                    leastLeft = min(leastLeft, left)
                    if now.timeIntervalSince(lastSample) >= 5 {
                        lastSample = now
                        timeline.append(["t": now.timeIntervalSince(t0).rounded3, "frame": p.frame, "fps": p.fps.rounded3,
                                         "gpuMs": p.gpuMs.rounded3, "inFlight": p.depth, "thermal": state, "background": inBackground,
                                         "footprintMB": footprint, "memoryLeftMB": left])
                    }
                    if now.timeIntervalSince(lastTitle) >= 1 || p.frame == p.frames {
                        lastTitle = now
                        let text = String(format: "%@: frame %d of %d, %.1f fps, GPU %.0f ms, %d at once, %@", name, p.frame, p.frames, p.fps, p.gpuMs, p.depth, state)
                        task?.progress.completedUnitCount = Int64(before + p.frame)
                        task?.updateTitle("Developing \(i + 1) of \(self.lock.withLock { self.asks.count })", subtitle: String(format: "%d of %d frames, %.1f fps", p.frame, p.frames, p.fps))
                        let f = Double(before + p.frame) / Double(max(total, 1))
                        let own = Double(p.frame) / Double(max(p.frames, 1))
                        DispatchQueue.main.async { (self.line, self.fraction, self.currentFraction) = (text, f, own) }
                    }
                    return !lock.withLock { cancelled }
                }
                stats["seconds"] = Date().timeIntervalSince(t0)
                stats["backgroundTask"] = task == nil ? "none" : (gpu ? "with the GPU" : "without the GPU")
                stats["framesInBackground"] = framesInBackground
                stats["thermalFrames"] = thermal
                stats["phone"] = ["before": phoneBefore, "after": Phone.state()]
                stats["timeline"] = timeline
                stats["memory"] = ["peakFootprintMB": peakFootprint, "leastLeftMB": leastLeft, "afterMB": Phone.footprintMB]
                if ask.how.deleteMosaic {
                    try? FileManager.default.removeItem(at: MosaicLayout.movieURL(take))
                    stats["mosaicDeleted"] = true
                }
                try? Json.write(stats, to: take.appendingPathComponent(MosaicDevelop.statsName))
                if let path { editJob { $0.takes.removeAll { $0 == path }; $0.starts[path] = nil; $0.each?[path] = nil } }
                DispatchQueue.main.async { self.asked.removeAll { $0 == take }; self.onTake(take) }
                say(String(format: "%@ developed: %d frames in %.0f s (%.1f fps), %d in the background; memory at most %d MB, %d MB left at least, %d MB after",
                           name, stats["frames"] as? Int ?? 0, Date().timeIntervalSince(t0), stats["framesPerSecond"] as? Double ?? 0, framesInBackground,
                           peakFootprint, leastLeft, Phone.footprintMB))
                let film = take.appendingPathComponent(MosaicDevelop.outputName)
                let bytes = (try? film.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                say(String(format: "the movie: %@, %.0f MB", folder.map { Self.relative(film, to: $0) } ?? film.path, Double(bytes) / 1e6))
                before += develop.frames.count
            } catch MosaicDevelop.Stop.cancelled where lock.withLock({ expired }) {
                // The system ended the background task: this take and the rest go on when the app is back.
                say("\(name): stopped by the system; going on from its checkpoint when the app is back")
                refused = lock.withLock { Array(asks[i...]) }
                ok = false
                break
            } catch MosaicDevelop.Stop.cancelled {
                say("\(name): stopped (the segments finished are kept)")
                ok = false
                break
            } catch MosaicDevelop.Stop.gpuRefused(let why) {
                // In the background without the GPU: this take and the rest wait for the app to come back.
                say("\(name): \(why); waiting for the app to come back")
                refused = lock.withLock { Array(asks[i...]) }
                ok = false
                break
            } catch where lock.withLock({ background }) {
                // Anything else refused in the background (the decoder, the encoder) waits for the app likewise.
                say("\(name): \(error), in the background; waiting for the app to come back")
                refused = lock.withLock { Array(asks[i...]) }
                ok = false
                break
            } catch {
                say("\(name) FAILED: \(error)")
                try? Json.write(["error": "\(error)", "seconds": Date().timeIntervalSince(t0), "phone": Phone.state()],
                                to: take.appendingPathComponent("develop-failed.json"))
                if let path { editJob { $0.takes.removeAll { $0 == path } } }
                DispatchQueue.main.async { self.asked.removeAll { $0 == take }; self.onTake(take) }
                ok = false
            }
        }
        // Stopped before its end, or done: nothing more is taken into it.
        lock.withLock { if cancelled { ok = false }; ended = true }
        task?.setTaskCompleted(success: ok)
        let searched = (folder.map { [$0] } ?? []) + also
        let found = searched.flatMap { MosaicDevelop.undeveloped(in: $0) }
        let films = searched.flatMap { MosaicDevelop.films(in: $0) }
        DispatchQueue.main.async { [self] in
            running = false
            (current, asked) = (nil, [])
            self.films = films
            (paused, refusedAsks) = (refused.map(\.take), refused)
            line = refused.isEmpty ? (ok ? "done" : "stopped") : "\(refused.count) take(s) wait for the app to come back"
            fraction = refused.isEmpty && ok ? 1 : fraction
            self.takes = found
            onRunning(false)
            if refused.isEmpty {
                let d = done
                done = nil
                d?()
            }
            // Came back while the GPU was refusing: start again now.
            if !refused.isEmpty, !lock.withLock({ background }) { scene(active: true) }
        }
    }
}

/// The takes to develop, and the develop's progress.
public struct DevelopView: View {
    @ObservedObject private var queue: DevelopQueue
    private let folder: URL
    private let format: MovieFormat
    private let develop: DevelopChoice
    private let deleteMosaic: Bool
    private let blocked: Bool

    /// The takes under `folder`, developed into `format` at the size `develop` says (deleting each one's mosaic, if
    /// asked); while `blocked`, the app does something a develop must wait for.
    public init(queue: DevelopQueue = .shared, folder: URL, format: MovieFormat, develop: DevelopChoice = DevelopChoice(),
                deleteMosaic: Bool, blocked: Bool = false) {
        (self.queue, self.folder, self.format, self.develop, self.deleteMosaic, self.blocked) = (queue, folder, format, develop, deleteMosaic, blocked)
    }

    /// What Develop makes, and how far a develop goes by itself: a line each. It is kept ten seconds at a time; out of
    /// the app it goes on while iOS allows (where the background has no GPU, it waits), and by itself once back.
    private var footer: [String] {
        let rate = format.codec.isHEVC ? " at \(format.bitsPerSecond / 1_000_000) Mbit/s" : ""
        return ["Made at \(develop.label), \(format.codec.label)\(rate) (Settings), beside the mosaic\(deleteMosaic ? ", which is then deleted" : "").",
                "It goes on outside the app while iOS allows, else when you come back.",
                "A stopped develop goes on from where it was, unless its settings changed."]
    }

    public var body: some View {
        List {
            Section {
                if !queue.line.isEmpty { Text(queue.line).font(.footnote.monospacedDigit()) }
                if queue.running {
                    ProgressView(value: queue.fraction)
                    Button("Stop", role: .destructive) { queue.cancel() }
                } else {
                    Button("Develop all (\(queue.takes.count))") {
                        queue.start(queue.takes, in: folder, format: format, develop: develop, deleteMosaic: deleteMosaic)
                    }
                    .disabled(queue.takes.isEmpty || blocked)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) { ForEach(footer, id: \.self) { Text($0) } }
            }
            Section {
                if queue.films.isEmpty { Text("None").foregroundStyle(.secondary) }
                folded(queue.films, run: { $0.deletingLastPathComponent().deletingLastPathComponent() }, kind: "developed") { film in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(film.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent + "/"
                                 + film.deletingLastPathComponent().lastPathComponent).font(.footnote)
                            Text(Self.describe(film)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: film) { Image(systemName: "square.and.arrow.up") }
                    }
                }
            } header: {
                Text("Developed")
            } footer: {
                Text("Each movie is in its take's folder, in the Files app (\(Self.place(folder))).")
            }
            Section("Not developed yet") {
                if queue.takes.isEmpty { Text("None").foregroundStyle(.secondary) }
                folded(queue.takes, run: { $0.deletingLastPathComponent() }, kind: "waiting") { take in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(take.deletingLastPathComponent().lastPathComponent + "/" + take.lastPathComponent).font(.footnote)
                            if let c = MosaicDevelop.checkpoint(take) {
                                Text("\(c.frames) frames developed, in \(c.segments.count) segment\(c.segments.count == 1 ? "" : "s")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Develop") { queue.start([take], in: folder, format: format, develop: develop, deleteMosaic: deleteMosaic) }
                            .disabled(queue.running || blocked)
                    }
                }
            }
        }
        .navigationTitle("Develop")
        .onAppear { queue.refresh(in: folder) }
        .refreshable { queue.refresh(in: folder) }
    }

    /// The days folded the other way from their default (the latest open, the others shut), by kind and day.
    @State private var toggled: Set<String> = []

    /// `items` folded by the day they were recorded, the latest first and open: a long list stays short. The day is
    /// read from the session's folder (`run-YYYYMMDD-…`), `run(item)`, or else its date.
    @ViewBuilder private func folded<Row: View>(_ items: [URL], run: @escaping (URL) -> URL, kind: String,
                                               @ViewBuilder row: @escaping (URL) -> Row) -> some View {
        let days = Dictionary(grouping: items) { Self.day(run($0)) }
        let order = days.keys.sorted(by: >)
        ForEach(order, id: \.self) { day in
            let key = kind + day
            let open = Binding(get: { (day == order.first) != toggled.contains(key) },
                               set: { _ in if toggled.contains(key) { toggled.remove(key) } else { toggled.insert(key) } })
            let list = days[day]!.sorted { $0.path > $1.path }
            DisclosureGroup(isExpanded: open) {
                ForEach(list, id: \.self) { row($0) }
            } label: {
                HStack {
                    Text(Self.dayLabel(day)).font(.subheadline)
                    Spacer()
                    Text("\(list.count) take\(list.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// A session's day, `yyyy-MM-dd`, from its folder's name or else its date.
    private static func day(_ run: URL) -> String {
        let name = run.lastPathComponent
        let parts = name.split(separator: "-")
        if parts.count > 1, parts[0] == "run", parts[1].count == 8, let _ = Int(parts[1]) {
            let d = parts[1]
            return "\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2))"
        }
        let date = (try? run.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// A day, as the list shows it: "Today", "Yesterday", or its date.
    private static func dayLabel(_ day: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let date = f.date(from: day) else { return day }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .complete, time: .omitted)
    }

    /// A movie's name, size and date, for the list.
    private static func describe(_ film: URL) -> String {
        let v = try? film.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let mb = Double(v?.fileSize ?? 0) / 1e6
        let when = v?.contentModificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        return film.lastPathComponent + " · " + (mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : String(format: "%.0f MB", mb)) + " · " + when
    }

    /// Where the takes are, as the Files app names it.
    private static func place(_ folder: URL) -> String {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return folder.standardizedFileURL == documents.standardizedFileURL
            ? "On My iPhone, OpenGateLab" : "the folder \(folder.lastPathComponent)"
    }
}
#endif
#endif
