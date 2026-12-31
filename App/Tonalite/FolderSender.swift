// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A camera's card, or any folder, on its way to your server (SendPage.swift; the engine's Server/SendFolder.swift): the folder
// lent by Files, the server's plan of it, and the send, which goes on when the page is left and when the app leaves the screen
// (a continued processing task, as a panorama's sending is: PanoramaSender.swift). What stops it leaves on the server what has
// arrived; going on plans the folder again, so what is there is not sent twice.
//
// iOS tells no app of a card plugged in: it is chosen in Files once. The folder is then remembered, and offered by its name
// whenever it is there (`known`).

import BackgroundTasks
import Foundation
import Library
import Server
import UIKit

@MainActor
@Observable
final class FolderSender {
    static let shared = FolderSender()

    enum Phase: Equatable {
        case idle, reading, planning, planned, sending
        /// Stopped, by the person or by what the sentence says.
        case paused(String?)
        case done
    }

    /// Where a file stands while the folder goes.
    enum Standing: Equatable { case waiting, reading, going(Int64), sent, failed(String) }

    /// A folder chosen before that is there now.
    struct Known: Identifiable, Equatable {
        let url: URL
        let name: String
        var id: String { url.path }
    }

    private(set) var phase = Phase.idle
    /// The folder's name as Files has it, its drive first ("NIKON D850").
    private(set) var name = ""
    var plan: FolderPlan?
    /// A panorama of a phone's library drive is merged by the server as soon as all of it is there.
    var mergeOnArrival = true
    private(set) var standings: [String: Standing] = [:]
    /// Why the folder could not be read or planned.
    private(set) var problem: String?
    private(set) var known: [Known] = []

    private var folder: URL?
    private var files: [FolderFile] = []
    private var work: Task<Void, any Error>?
    /// Stopped by the system, not by the person: goes on when the app is in front again.
    private var interrupted = false
    /// Counted up as each run begins: one the system starts late, after a pause and another, does nothing.
    private var runs = 0
    private let client = ServerClient()

    /// The bytes on the server of what goes, and all of them.
    var sentBytes: Int64 {
        (plan?.toSend ?? []).reduce(0) { sum, f in
            switch standings[f.path] {
            case .sent: sum + f.size
            case .going(let n): sum + min(n, f.size)
            default: sum
            }
        }
    }
    var share: Double {
        guard let all = plan?.bytes, all > 0 else { return 0 }
        return min(1, Double(sentBytes) / Double(all))
    }
    var failures: [(path: String, why: String)] {
        standings.compactMap { if case .failed(let why) = $0.value { ($0.key, why) } else { nil } }.sorted { $0.0 < $1.0 }
    }
    var sentCount: Int { standings.values.count { $0 == .sent } }

    // MARK: The folder

    private static let keptKey = "send.folders"

    /// The folders chosen before, the last first: a bookmark and a name each. Read off the main thread: a drive is asked.
    func lookForKnown() async {
        #if DEBUG
        // The crawl's stand-in for a card: `-TonaliteCard <folder>`, a folder of the Mac's, no bookmark.
        if let path = UserDefaults.standard.string(forKey: "TonaliteCard") {
            known = [Known(url: URL(fileURLWithPath: path, isDirectory: true), name: (path as NSString).lastPathComponent)]
            return
        }
        #endif
        let kept = (UserDefaults.standard.array(forKey: Self.keptKey) as? [[String: Any]] ?? []).compactMap { entry -> (name: String, bookmark: Data)? in
            guard let name = entry["name"] as? String, let data = entry["bookmark"] as? Data else { return nil }
            return (name, data)
        }
        let there = try? await SlowRead.run { _ in
            kept.compactMap { name, data -> Known? in
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
                let lent = url.startAccessingSecurityScopedResource()
                defer { if lent { url.stopAccessingSecurityScopedResource() } }
                return (try? url.checkResourceIsReachable()) == true ? Known(url: url, name: name) : nil
            }
        }
        if known != there { known = there ?? [] }
    }

    private func keep(_ data: Data, named name: String) {
        var kept = (UserDefaults.standard.array(forKey: Self.keptKey) as? [[String: Any]] ?? []).filter { $0["name"] as? String != name }
        kept.insert(["name": name, "bookmark": data], at: 0)
        UserDefaults.standard.set(Array(kept.prefix(4)), forKey: Self.keptKey)
    }

    /// Lists `url`, a folder Files lent or one kept from before, and asks the server what it would do with it.
    func choose(_ url: URL) {
        guard phase != .sending else { return }
        clear()
        guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else {
            problem = "Tonalité can’t read that folder."
            return
        }
        folder = url
        name = url.lastPathComponent
        phase = .reading
        work = Task { try await read() }
    }

    /// The folder listed, then planned. `phase` ends at `.planned`, or at `.idle` with why not.
    private func read() async throws {
        guard let folder else { return }
        do {
            // The drive is asked for its name off the main thread: one just plugged in may take a while to answer.
            let (called, bookmark) = try await SlowRead.run { _ in
                (FolderName.shown(path: folder.path, volume: (try? folder.resourceValues(forKeys: [.volumeNameKey]))?.volumeName), try? folder.bookmarkData())
            }
            guard self.folder == folder else { return }
            name = called
            if let bookmark { keep(bookmark, named: called) }
            files = try await SlowRead.run { stopped in try SendFolder.files(in: folder, named: called, stopped: stopped) }
            guard self.folder == folder else { return }
            guard !files.isEmpty else { return fail("That folder has no files.") }
            phase = .planning
            let fresh = try await ask()
            guard self.folder == folder else { return }
            plan = fresh
            phase = .planned
            Diagnostics.note("send: a folder of \(files.count) files, \(fresh.toSend.count) to send, \(fresh.here) there already")
        } catch {
            guard self.folder == folder else { return }
            Diagnostics.note("send: a folder: \(Diagnostics.why(error))")
            fail(error is ServerError ? "\(error)" : "Tonalité can’t read that folder. Is it still plugged in?")
        }
    }

    private func ask() async throws -> FolderPlan {
        guard let (server, token) = YourServer.shared.credentials else { throw ServerError.unreachable("no server is paired.") }
        return FolderPlan(try await client.planPush(server: server, token: token, files: files.map(\.listed)), exports: plan?.exports ?? false)
    }

    private func fail(_ why: String) {
        clear()
        problem = why
    }

    /// Back to choosing: the folder given back to Files. What has arrived stays on the server.
    func clear() {
        work?.cancel()
        work = nil
        folder?.stopAccessingSecurityScopedResource()
        (folder, files, plan, standings, problem, name) = (nil, [], nil, [:], nil, "")
        (phase, interrupted) = (.idle, false)
    }

    // MARK: Sending

    func send() {
        guard phase == .planned, plan?.toSend.isEmpty == false else { return }
        standings = [:]
        begin(again: false)
    }

    /// Goes on: the folder planned again first, for what arrived meanwhile and for a server started anew.
    /// From a finished one, what could not be sent is tried again.
    func resume() {
        switch phase {
        case .paused: begin(again: true)
        case .done where !failures.isEmpty: begin(again: true)
        default: break
        }
    }

    /// The app is in front again: what the system stopped goes on.
    func resumeIfInterrupted() { if interrupted { resume() } }

    func pause() {
        guard phase == .sending else { return }
        phase = .paused(nil)
        work?.cancel()
    }

    private func interrupt() {
        guard phase == .sending else { return }
        interrupted = true
        phase = .paused("iOS stopped it. It goes on when Tonalité is open.")
        work?.cancel()
    }

    private func begin(again: Bool) {
        phase = .sending
        interrupted = false
        runs += 1
        let mine = runs
        ContinuedWork.run(title: "Sending to your server", kind: "send", stop: { [weak self] in self?.interrupt() }) { [weak self] told in
            guard let self, mine == self.runs else { return true }
            return await self.run(mine, again: again, told)
        }
    }

    private func run(_ mine: Int, again: Bool, _ told: @escaping (Double, String) -> Void) async -> Bool {
        // Paused before the system began its task.
        guard phase == .sending, let folder, let (server, token) = YourServer.shared.credentials else {
            if phase == .sending { phase = .paused("Pair your server first, in Settings.") }
            return false
        }
        let began = Date(), files = files, merge: PanoramaMergeWhen = mergeOnArrival ? .arrival : .later, client = client
        // What the engine says, in its order, read to the last word before the end is told.
        let (events, say) = AsyncStream.makeStream(of: FolderSendEvent.self)
        let heard = Task { for await e in events { hear(e, mine, told) } }
        let task = Task { [self] in
            defer { say.finish() }
            if again {
                // What it was chosen to do, kept; what is there now, the server's to say.
                let fresh = try await ask()
                let going = Set(fresh.toSend.map(\.path))
                for f in plan?.toSend ?? [] where !going.contains(f.path) && fresh.plan.files.contains(where: { $0.path == f.path && $0.state == .here }) {
                    standings[f.path] = .sent
                }
                for (path, s) in standings where s != .sent && going.contains(path) { standings[path] = .waiting }
                guard let plan else { return }
                try await client.sendFolder(FolderPlan(fresh.plan, exports: plan.exports), files: files, merge: merge, folder: folder, server: server, token: token) { say.yield($0) }
            } else if let plan {
                try await client.sendFolder(plan, files: files, merge: merge, folder: folder, server: server, token: token) { say.yield($0) }
            }
        }
        work = task
        let result = await task.result
        await heard.value
        // Paused, or another folder since.
        guard phase == .sending, self.folder == folder, mine == runs else {
            Diagnostics.note(String(format: "send: a folder stopped after %.0f s, %d sent", Date().timeIntervalSince(began), sentCount))
            return true
        }
        work = nil
        switch result {
        case .success:
            phase = .done
            Diagnostics.note(String(format: "send: a folder is on the server, %d sent, %d not, %.1f GB in %.0f s", sentCount, failures.count, Double(sentBytes) / 1e9, Date().timeIntervalSince(began)))
            return failures.isEmpty
        case .failure(let error):
            phase = .paused("\(error)")
            Diagnostics.note("send: a folder: \(Diagnostics.why(error))")
            return false
        }
    }

    /// The engine's word on a file into the standings, and the whole's share to the system's own screen.
    private func hear(_ e: FolderSendEvent, _ mine: Int, _ told: (Double, String) -> Void) {
        guard phase == .sending, mine == runs else { return }
        switch e {
        case .reading(let path): standings[path] = .reading
        case .at(let path, let bytes): standings[path] = .going(bytes)
        case .sent(let path, _): standings[path] = .sent
        case .failed(let path, let why): standings[path] = .failed(why)
        }
        told(share, "\(sentCount) of \(FolderPlan.count(plan?.toSend.count ?? 0, "file"))")
    }
}

/// Work a person asked for that goes on when the app leaves the screen: iOS's continued processing task where it gives one,
/// with its share and a line on the system's own screen; else while the app is open, and a little longer.
@MainActor
enum ContinuedWork {
    /// `kind`: the identifier's word, one of those the app's Info.plist lists. `stop`: iOS wants the app to stop. `work` is told
    /// how to say its share and a line of where it is, and answers whether it went well.
    static func run(title: String, kind: String, stop: @escaping @MainActor () -> Void,
                    _ work: @escaping @MainActor (_ told: @escaping (Double, String) -> Void) async -> Bool) {
        let id = "\(Bundle.main.bundleIdentifier ?? "com.leosavard.tonalite").\(kind).\(UUID().uuidString.prefix(8))"
        let turn = Turn()
        func here() {
            Task {
                let grace = UIApplication.shared.beginBackgroundTask(withName: title) { Task { @MainActor in stop() } }
                _ = await work { _, _ in }
                UIApplication.shared.endBackgroundTask(grace)
            }
        }
        // On the main queue: this closure is the main actor's (ShotMerge.swift says what `nil` did).
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
            guard turn.take() else { return task.setTaskCompleted(success: true) }
            let box = Box(task)
            task.progress.totalUnitCount = 1000
            task.expirationHandler = { Task { @MainActor in stop() } }
            Task { @MainActor in
                let well = await work { share, line in
                    box.task.progress.completedUnitCount = Int64(share * 1000)
                    box.task.updateTitle(title, subtitle: line)
                }
                box.task.setTaskCompleted(success: well)
            }
        }
        guard registered else { return here() }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "Starting")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            // One that never begins (ShotMerge.swift): done while the app is open.
            Task {
                try? await Task.sleep(for: .seconds(4))
                if turn.take() { here() }
            }
        } catch {
            if turn.take() { here() }
        }
    }

    private final class Box: @unchecked Sendable {
        let task: BGContinuedProcessingTask
        init(_ task: BGContinuedProcessingTask) { self.task = task }
    }
}
