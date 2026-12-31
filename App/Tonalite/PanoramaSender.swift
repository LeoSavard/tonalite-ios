// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What is taken with the app's photo camera on its way to your server: panoramas, and what it has made of them, for the
// panoramas' page (ServerPanoramas.swift) and the library's tiles (ShotLibrary.swift); and every other shot, as a photo
// among the server's own (the owner, 2026-12-30: "add the "send to server" feature"). One goes at a time; it goes on when its page is closed, and when the app
// leaves the screen ("Sending the app to the background doesn't keep transfers running", the owner, 2026-12-24): a
// continued processing task, as a take's sending is (TakesView.swift). What the system stops waits, and goes on when
// the app is in front again; the server keeps what has arrived.

import BackgroundTasks
import Foundation
import Server
import Still
import Stitch
import UIKit

@MainActor
@Observable
final class PanoramaSender {
    static let shared = PanoramaSender()

    struct Job: Identifiable {
        let folder: URL
        let names: [String]
        /// A photo's words for the screen ("Low light"); nil, a panorama.
        var photo: String?
        var id: String { folder.lastPathComponent }
        var what: String { photo ?? "Panorama" }
    }

    /// The photos sent, by their shots' folders: the file and its size, as it was sent. One merged since is another.
    private(set) var sent = UserDefaults.standard.dictionary(forKey: sentKey) as? [String: String] ?? [:]
    private static let sentKey = "shots.sent"
    nonisolated private static func mark(_ url: URL) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return "\(url.lastPathComponent) \(size?.int64Value ?? 0)"
    }

    /// The picture of a shot is on the server, as this phone sent it.
    func has(_ picture: URL) -> Bool {
        guard let was = sent[picture.deletingLastPathComponent().lastPathComponent] else { return false }
        return was == Self.mark(picture)
    }

    /// Sends a shot's picture: its merge, or its one frame.
    func send(photo picture: URL, title: String) {
        let folder = picture.deletingLastPathComponent(), id = folder.lastPathComponent
        guard going[id] == nil, YourServer.shared.credentials != nil else { return }
        failures[id] = nil
        going[id] = PanoramaSendProgress(file: "", sent: 0, total: 0)
        waiting.append(Job(folder: folder, names: [picture.lastPathComponent], photo: title))
        begin()
    }

    /// What goes or waits, by package: how far.
    private(set) var going: [String: PanoramaSendProgress] = [:]
    private(set) var failures: [String: String] = [:]
    /// Counted up as each ends, or is stopped: the server is read again.
    private(set) var ended = 0
    /// The packages on the server, by name, as last read (`look`).
    private(set) var there: [String: PanoramaPackage] = [:]

    /// The folder the files go from. A panorama merged again as another projection goes as its newest picture (Merge.made),
    /// under the names the server knows a panorama's first by: the files linked under those names in a folder of the same
    /// name, no copy made. Nil where they cannot be.
    nonisolated static func source(_ folder: URL, names: [String]) -> URL? {
        let picture = Shot.mergedName(in: folder)
        guard names.contains(picture), let newest = Merge.made(in: folder).first, !newest.first else { return folder }
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("send", isDirectory: true)
            .appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        try? FileManager.default.removeItem(at: to)
        do {
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            for name in names {
                let from = name == picture ? newest.picture
                    : folder.appendingPathComponent(name == Panorama.decidedName ? Panorama.decidedName(as: newest.projection?.rawValue) : name)
                do { try FileManager.default.linkItem(at: from, to: to.appendingPathComponent(name)) }
                // Another volume (the drive): copied.
                catch { try FileManager.default.copyItem(at: from, to: to.appendingPathComponent(name)) }
            }
            return to
        } catch {
            return nil
        }
    }

    private var waiting: [Job] = []
    private var current: Job?
    private var work: Task<Void, any Error>?
    private var running = false
    private var done = 0
    private let client = ServerClient()

    func send(_ folder: URL, names: [String]) {
        let id = folder.lastPathComponent
        guard going[id] == nil, YourServer.shared.credentials != nil, !names.isEmpty else { return }
        failures[id] = nil
        going[id] = PanoramaSendProgress(file: "", sent: 0, total: 0)
        waiting.append(Job(folder: folder, names: names))
        begin()
    }

    /// Stopped by the person: what has arrived stays on the server, and sending again carries on from there.
    func pause(_ id: String) {
        waiting.removeAll { $0.id == id }
        if current?.id == id {
            current = nil
            work?.cancel()
        }
        going[id] = nil
        ended += 1
    }

    /// The app is in front again: what the system stopped goes on.
    func resume() { if !waiting.isEmpty { begin() } }

    private func begin() {
        guard !running else { return }
        running = true
        done = 0
        if continued() { return }
        // While the app is open; a little longer if it leaves the screen.
        Task {
            let grace = UIApplication.shared.beginBackgroundTask(withName: "Sending to your server") { [weak self] in self?.interrupt() }
            await run(nil)
            UIApplication.shared.endBackgroundTask(grace)
        }
    }

    /// The system wants the app to stop: the one going waits again, first.
    private func interrupt() {
        if let job = current { waiting.insert(job, at: 0) }
        current = nil
        work?.cancel()
    }

    private func continued() -> Bool {
        let id = "\(Bundle.main.bundleIdentifier ?? "com.leosavard.tonalite").send.\(UUID().uuidString.prefix(8))"
        // On the main queue: this closure is the main actor's (ShotMerge.swift says what `nil` did).
        let turn = Turn()
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
            guard turn.take() else { return task.setTaskCompleted(success: true) }
            let box = SendTask(task)
            task.progress.totalUnitCount = 1000
            task.expirationHandler = { Task { @MainActor in self?.interrupt() } }
            Task { @MainActor in
                await self?.run(box)
                box.task.setTaskCompleted(success: self?.failures.isEmpty ?? true)
            }
        }
        guard registered else { return false }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Sending to your server", subtitle: "Starting")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            // One that never begins (ShotMerge.swift): sent while the app is open.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard turn.take() else { return }
                Takes.shared.say("sending: the system did not begin its task in 4 s; sending while the app is open")
                await self?.run(nil)
            }
            return true
        } catch {
            Takes.shared.say("sending: no continued processing task (\(error)); sending while the app is open")
            return false
        }
    }

    private func run(_ box: SendTask?) async {
        defer { running = false }
        while !waiting.isEmpty {
            guard let (server, token) = YourServer.shared.credentials else {
                for job in waiting { (going[job.id], failures[job.id]) = (nil, "Pair your server first, in Settings.") }
                waiting = []
                break
            }
            let job = waiting.removeFirst()
            current = job
            let began = Date()
            let kind = job.photo == nil ? "the panorama" : "the photo"
            Diagnostics.note("send: \(kind), \(job.names.count) files, \(waiting.count) more waiting")
            let told: (PanoramaSendProgress) -> Void = { [weak self] p in
                guard let self, current?.id == job.id else { return }
                going[job.id] = p
                let all = Double(done + waiting.count + 1)
                box?.task.progress.completedUnitCount = Int64((Double(done) + p.share) / all * 1000)
                box?.task.updateTitle("Sending to your server", subtitle: "\(job.what), \(Int((p.share * 100).rounded(.down))) %")
            }
            let task = Task {
                if job.photo != nil { return try await client.sendShot(folder: job.folder, names: job.names, server: server, token: token, told) }
                guard let from = await Task.detached(operation: { Self.source(job.folder, names: job.names) }).value else {
                    throw PanoramaSendError.missing(Shot.mergedName(in: job.folder))
                }
                defer { if from != job.folder { try? FileManager.default.removeItem(at: from) } }
                _ = try await client.sendPanorama(folder: from, names: job.names, server: server, token: token, told)
            }
            work = task
            let result = await task.result
            work = nil
            // Not the one going any more: stopped, by the person (`pause`) or the system (`interrupt`).
            guard current?.id == job.id else {
                Diagnostics.note(String(format: "send: \(kind) stopped after %.0f s", Date().timeIntervalSince(began)))
                if waiting.first?.id == job.id { return }
                continue
            }
            current = nil
            going[job.id] = nil
            done += 1
            if case .failure(let error) = result {
                failures[job.id] = "\(error)"
                Diagnostics.note("send: \(kind): \(Diagnostics.why(error))")
            } else {
                if job.photo != nil, let name = job.names.first {
                    sent[job.id] = Self.mark(job.folder.appendingPathComponent(name))
                    UserDefaults.standard.set(sent, forKey: Self.sentKey)
                }
                Diagnostics.note(String(format: "send: \(kind) is on the server, %.0f s", Date().timeIntervalSince(began)))
            }
            ended += 1
        }
    }

    // MARK: What the server has

    /// Reads the server's packages, for the library's marks.
    func look() async {
        guard YourServer.shared.mergesPanoramas || YourServer.shared.takesFinishedPanoramas, let (server, token) = YourServer.shared.credentials,
              let all = try? await client.panoramas(server: server, token: token) else { return }
        there = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// A picture the server holds of a panorama.
    struct Picture: Identifiable, Equatable {
        let id: String
        let name: String
        let key: String
        let fileName: String
        /// The server made it: news, until it is opened.
        let made: Bool
    }

    func pictures(_ package: String) -> [Picture] {
        guard let p = there[package] else { return [] }
        var out = p.ways.compactMap { w -> Picture? in
            guard w.state == .merged, let filed = w.result, let key = filed.key else { return nil }
            let name = switch w.way {
            case .phone: p.finished ? "As this phone merged it" : "As this phone would"
            case .larger: "Larger"
            case .server: "Your server’s own merge"
            case .cylinder: "On a cylinder"
            }
            return Picture(id: "\(package)/\(w.way.rawValue)", name: name, key: key, fileName: (filed.path as NSString).lastPathComponent,
                           made: !(w.way == .phone && p.finished))
        }
        if out.isEmpty, let filed = p.result, let key = filed.key {
            out = [Picture(id: "\(package)/first", name: "Your server’s", key: key, fileName: (filed.path as NSString).lastPathComponent, made: !p.finished)]
        }
        return out
    }

    private static let seenKey = "panoramas.seen"
    private var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])

    /// The server has made a picture of it that has not been opened from here yet.
    func news(_ package: String) -> Bool { pictures(package).contains { $0.made && !seen.contains($0.id) } }

    func opened(_ picture: Picture) {
        seen.insert(picture.id)
        UserDefaults.standard.set(Array(seen), forKey: Self.seenKey)
    }
}

/// The system's continued processing task, handed from its handler to the sending.
private final class SendTask: @unchecked Sendable {
    let task: BGContinuedProcessingTask
    init(_ task: BGContinuedProcessingTask) { self.task = task }
}
