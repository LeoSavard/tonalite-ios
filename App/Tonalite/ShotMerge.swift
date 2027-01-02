// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A shot's frames merged on this phone (three cameras', a panorama's, a bracket's or a burst's) into one linear DNG
// beside them: asked for on the camera's screen for the shot just taken (PhotoCamera.swift), and on the panoramas' page
// for any panorama of this phone's Shots not merged yet (ServerPanoramas.swift; the owner, 2026-12-24: "it should also
// show "merge locally" if it has not been done yet"). The merges themselves are Stitch's and PhotoMerge's.

import BackgroundTasks
import Foundation
import PhotoMerge
import Stitch
import Still

@MainActor
@Observable
final class ShotMerge {
    typealias Kind = PhotoModel.LastShot.Kind

    /// What it does now, while one is under way, and its share done.
    private(set) var step: String?
    private(set) var share = 0.0
    /// Why the last one failed, once it has.
    private(set) var problem: String?
    /// The DNG the last one made, once it has.
    private(set) var made: URL?
    /// The files it could not place, and made the picture without.
    private(set) var leftOut: [String] = []

    /// Merges the frames in `folder`; `done` is told of the DNG made, `failed` why there is none, before the merge is
    /// said to have ended. In a continued processing task where the system gives one, so that it goes on when the app leaves the screen: with
    /// the GPU in the background on the devices that have it there, else without (the develop then runs on the
    /// processor while the app is away). Taken back by iOS, or never lent, the merge waits for the app to be on the screen and
    /// goes on from there (Stitch's MergeLeave.swift).
    /// `behind`: it gives way to the camera (MergeQueue.swift). `watched`: somebody waits for it, and it is not to go slowly. `projection`: a panorama's, where one is asked for; one
    /// merged already is merged `again` as that, beside its first merge.
    func start(folder: URL, kind: Kind, projection: Projection? = nil, again: Bool = false, behind: Bool = false, watched: Bool = false, done: @escaping @MainActor (URL) async -> Void,
               failed: @escaping @MainActor (String) -> Void = { _ in }) {
        guard step == nil else { return }
        step = "Merging"
        share = 0
        problem = nil
        made = nil
        // The system's task and the wait for it: whichever comes first runs the merge, once.
        let turn = Turn()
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
                guard turn.take() else { return continued.setTaskCompleted(success: true) }
                let box = MergeTask(continued)
                Task { @MainActor in
                    let leave = MergeLeave(say: { Takes.shared.say($0) }) { box.task.setTaskCompleted(success: $0) }
                    let ok = await self?.run(folder: folder, kind: kind, projection: projection, again: again, behind: behind, watched: watched, task: box, leave: leave, done: done, failed: failed) ?? false
                    leave.end(well: ok)
                }
            }
            guard registered else {
                Takes.shared.say("merge: the Info.plist does not permit \(id): merging while the app is open")
                break
            }
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: Self.title(kind), subtitle: "Starting")
            request.strategy = .fail
            if gpu { request.requiredResources = .gpu }
            do {
                try BGTaskScheduler.shared.submit(request)
                Takes.shared.say("merge: in a continued processing task, \(gpu ? "with" : "without") the GPU in the background")
                // Accepted, a task may still never begin (the owner's phone, 2026-12-24: a burst's merge stood at nothing,
                // and every other behind it): then here, while the app is open.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(4))
                    guard turn.take() else { return }
                    Takes.shared.say("merge: the system did not begin its task in 4 s; merging while the app is open")
                    _ = await self?.run(folder: folder, kind: kind, projection: projection, again: again, behind: behind, watched: watched, task: nil, leave: Self.none(), done: done, failed: failed)
                }
                return
            } catch {
                Takes.shared.say("merge: no continued processing task\(gpu ? " with the GPU" : "") (\(error))")
            }
        }
        Task { _ = await run(folder: folder, kind: kind, projection: projection, again: again, behind: behind, watched: watched, task: nil, leave: Self.none(), done: done, failed: failed) }
    }

    /// The same behind the camera, for the queue (MergeQueue.swift), whose `leave` every one of its merges works by. `told`: as it goes
    /// forward, for the system's view of the queue.
    func behind(folder: URL, kind: Kind, projection: Projection?, again: Bool, watched: Bool, leave: MergeLeave, told: @escaping @MainActor () -> Void,
                done: @escaping @MainActor (URL) async -> Void, failed: @escaping @MainActor (String) -> Void) {
        guard step == nil else { return }
        (step, share, problem, made, self.told) = ("Merging", 0, nil, nil, told)
        Task { _ = await run(folder: folder, kind: kind, projection: projection, again: again, behind: true, watched: watched, task: nil, leave: leave, done: done, failed: failed) }
    }
    @ObservationIgnored private var told: (@MainActor () -> Void)?

    /// No task of the system's: the merge works while the app is on the screen.
    nonisolated private static func none() -> MergeLeave { MergeLeave(say: { Takes.shared.say($0) }, giveBack: nil) }

    /// The merge itself; true when it made its DNG. `leave`: to work while the app is away, until iOS takes its task back.
    private func run(folder: URL, kind: Kind, projection: Projection?, again: Bool, behind: Bool, watched: Bool, task: MergeTask?, leave: MergeLeave, done: @MainActor (URL) async -> Void,
                     failed: @MainActor (String) -> Void) async -> Bool {
        let shown = Self.showing(self)
        task?.task.progress.totalUnitCount = 1000
        task?.task.expirationHandler = { leave.withdrawn() }
        let progress: @Sendable (String, Double) -> Void = { what, share in
            // On the merge's own thread, which waits here while the camera takes something, and while the app is away with no
            // task of the system's.
            if behind { MergeGate.shared.wait() }
            leave.wait()
            shown(what, share)
            guard let task, leave.lent else { return }
            task.task.progress.completedUnitCount = Int64(share * 1000)
            task.task.updateTitle(task.task.title, subtitle: what)
        }
        defer { step = nil }
        do {
            let out = try await MergeLeave.thread(behind && !watched ? .utility : .userInitiated) {
                MergeGate.shared.merges(true)
                defer { MergeGate.shared.merges(false) }
                if behind { MergeGate.shared.wait() }
                leave.wait()
                let out: Merge.Outcome = switch kind {
                case .panorama:
                    if again, let projection {
                        try Merge.again(folder, as: projection, ingest: PanoramaIngest.make(), progress: progress)
                    } else {
                        try Merge.panorama(folder, projection: projection, ingest: PanoramaIngest.make(), progress: progress)
                    }
                case .bracket, .burst, .lowLight: try PhotoMerge.series(folder, progress: progress, ingest: PanoramaIngest.make())
                case .cameras, .single: try Merge.shot(folder, ingest: PanoramaIngest.make(), progress: progress)
                case .print:
                    try PrintCapture.merge(folder, to: folder.appendingPathComponent(Shot.mergedName(in: folder)), glare: try PrintCapture.Package.read(folder).glare ?? true,
                                           ingest: PanoramaIngest.make(), progress: progress)
                }
                // Its small picture, made with it.
                _ = ShotPreviews.shared.image(for: out.url)
                return out
            }
            made = out.url
            leftOut = out.leftOut
            Takes.shared.say("merge: \(folder.lastPathComponent)/\(out.url.lastPathComponent); " + out.notes.joined(separator: "; "))
            await done(out.url)
            return true
        } catch {
            // Its folder is nowhere: the drive was pulled out.
            let why = FileManager.default.fileExists(atPath: folder.path) ? "The merge failed: " + (error as NSError).localizedDescription : "The drive went away before it was merged."
            Takes.shared.say("merge: \(folder.lastPathComponent) failed: \(Diagnostics.why(error))")
            problem = why
            failed(why)
            return false
        }
    }

    /// What a merge is called, for the screen and the system's own view of the task.
    nonisolated static func title(_ kind: Kind?) -> String {
        switch kind {
        case .panorama?: "Merging the panorama"
        case .bracket?: "Merging the bracket"
        case .burst?: "Merging the burst"
        case .lowLight?: "Merging the low light photo"
        case .print?: "Merging the printed photo"
        case .cameras?, .single?, nil: "Merging the three cameras"
        }
    }

    nonisolated private static func showing(_ merge: ShotMerge) -> @Sendable (String, Double) -> Void {
        { [weak merge] what, share in
            Task { @MainActor in
                guard let merge, merge.step != nil else { return }
                (merge.step, merge.share) = (what, share)
                merge.told?()
            }
        }
    }
}

/// Taken once.
@MainActor
final class Turn {
    private var taken = false
    func take() -> Bool {
        defer { taken = true }
        return !taken
    }
}

/// The system's continued processing task for a merge, handed from its handler's queue to the merge.
final class MergeTask: @unchecked Sendable {
    let task: BGContinuedProcessingTask
    init(_ task: BGContinuedProcessingTask) { self.task = task }
}
