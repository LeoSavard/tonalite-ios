// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's heavy work on your server (docs/SERVER-OFFLOAD.md, "In the app"; TonaliteKit's Server/Video.swift): a
// take developed there, a clip of a take rendered there through its edit. A job is asked for, polled every two
// seconds, and its film brought back by a background download, which goes on while the app is suspended; a
// notification says when it is back. No web counterpart: the web editor is the server's own client.

import Cut
import Foundation
import Server
import UserNotifications

@MainActor
@Observable
final class ServerJobs {
    static let shared = ServerJobs()
    /// The background session's name, which iOS hands back when its downloads end while the app is away.
    nonisolated static let sessionID = "com.leosavard.tonalite.server-jobs"

    enum Kind: Equatable {
        /// A take, by `TakesModel.Take.id`.
        case develop(take: String)
        /// A clip, by its key.
        case render(clip: String)
        /// A timeline, by its id (TimelineOnServer.swift).
        case timeline(project: String)

        /// For the diary, which names none of them.
        var word: String {
            switch self {
            case .develop: "a take developed"
            case .render: "a clip rendered"
            case .timeline: "a timeline exported"
            }
        }
    }

    enum State: Equatable { case queued, running, downloading, done, failed }

    struct Job: Identifiable, Equatable {
        /// The server's job id.
        let id: String
        let kind: Kind
        let label: String
        /// Where the film goes once back.
        let destination: URL
        var state: State
        /// 0…1, of the server's work, then of the download.
        var done: Double = 0
        var stage: String?
        var bytes: Int64?
        var error: String?

        var isActive: Bool { state != .done && state != .failed }

        /// One line, as the take's page and the clip's show it.
        var line: String {
            switch state {
            case .queued: "Waiting on your server…"
            case .running: "On your server" + (stage.map { ", \($0 == "develop" ? "developing the takes first" : $0)" } ?? "")
                + String(format: ", %.0f %%", done * 100)
            case .downloading: String(format: "Bringing it back, %.0f %%", done * 100)
                + (bytes.map { " of " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
            case .done: "Back from your server: \(destination.lastPathComponent)"
            case .failed: "Failed: \(error ?? "the server's job stopped")"
            }
        }
    }

    private(set) var jobs: [Job] = []
    private let client = ServerClient()
    private var polls: [String: Task<Void, Never>] = [:]
    private var session: URLSession?

    private init() {}

    /// The latest job of its kind.
    func job(for kind: Kind) -> Job? { jobs.last { $0.kind == kind } }

    private var paired: (server: URL, token: String)? { YourServer.shared.credentials }

    /// The codec to ask for: HEVC where the server offers it (`Capabilities.preferredCodec`), which every phone
    /// plays; else the server's own. Asked once per server.
    private var codecFor: (server: URL, codec: String?)?

    private func codec(_ server: URL, _ token: String) async -> String? {
        if let codecFor, codecFor.server == server { return codecFor.codec }
        let codec = (try? await client.capabilities(server: server, token: token))?.preferredCodec
        codecFor = (server, codec)
        return codec
    }

    /// A take the server has, developed there beside its mosaic; its film comes back into the take's folder under
    /// the server's name with `-server` before the extension (`developed-half-server.mov`;
    /// `TakesModel.localName(forServerFile:)`). Nil, or why it couldn't start.
    func develop(take: TakesModel.Take, size: DevelopSizeOnServer, force: Bool = false) async -> String? {
        guard let (server, token) = paired else { return "Pair a server first (Settings → Your server)." }
        do {
            let codec = await codec(server, token)
            let started = try await client.developTake(server: server, token: token, day: take.footage.day, take: take.footage.take, size: size, force: force, codec: codec)
            let name = TakesModel.localName(forServerFile: started.file ?? (size == .half ? "developed-half.mp4" : "developed.mp4"))
            add(Job(id: started.jobId, kind: .develop(take: take.id), label: "\(take.name), \(size.rawValue) size",
                    destination: take.folder.appendingPathComponent(name), state: .queued))
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// A clip of a take the server has, rendered there through `edit`, into `folder` (the timelines' Exports) under
    /// the clip's name and the time. Nil, or why it couldn't start.
    func render(clip key: String, name: String, day: String, take: String, file: String, edit: ClipEdit, into folder: URL) async -> String? {
        guard let (server, token) = paired else { return "Pair a server first (Settings → Your server)." }
        do {
            let codec = await codec(server, token)
            let started = try await client.renderClip(server: server, token: token, day: day, take: take, file: file, edit: ServerClipEdit(edit), codec: codec)
            let ext = (started.file as NSString?)?.pathExtension ?? ""
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = f.string(from: Date())
            let base = name.replacingOccurrences(of: "/", with: "-")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            add(Job(id: started.jobId, kind: .render(clip: key), label: name,
                    destination: folder.appendingPathComponent("\(base)-server-\(stamp).\(ext.isEmpty ? "mp4" : ext)"), state: .queued))
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// A timeline exported on the server (`body` as `ServerTimeline.project` makes it, `edits` by the server's keys),
    /// into `folder` (the timelines' Exports) under its name, `-server` and the time. Nil, or why it couldn't start.
    func exportTimeline(project: Project, body: JSONValue, edits: [String: ServerClipEdit], into folder: URL) async -> String? {
        guard let (server, token) = paired else { return "Pair a server first (Settings → Your server)." }
        do {
            let codec = await codec(server, token)
            let started = try await client.exportTimeline(server: server, token: token, project: body, edits: edits, codec: codec)
            follow(started, project: project, into: folder)
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// The timeline as saved on the server (`serverID`, TimelineSync's link) exported there by its id, each clip with
    /// the server's edit of it unless `edits` gives the phone's (by the saved timeline's keys); the takes it names that the server has but hasn't developed are developed first, in
    /// the same job (stage `develop`). Into `folder` as `exportTimeline`. Nil, or why it couldn't start.
    func exportSavedTimeline(project: Project, serverID: String, edits: [String: ServerClipEdit] = [:], into folder: URL) async -> String? {
        guard let (server, token) = paired else { return "Pair a server first (Settings → Your server)." }
        do {
            let codec = await codec(server, token)
            let started = try await client.exportSavedTimeline(server: server, token: token, id: serverID, codec: codec, edits: edits)
            follow(started, project: project, into: folder)
            return nil
        } catch {
            return ServerError.librarySentence(error)
        }
    }

    /// A timeline's export job followed, its film to come back into `folder` under its name, `-server` and the time.
    private func follow(_ started: JobStarted, project: Project, into folder: URL) {
        let ext = (started.file as NSString?)?.pathExtension ?? ""
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = FootagePathName.cleaned(project.name) + "-server-" + f.string(from: Date()) + "." + (ext.isEmpty ? "mp4" : ext)
        add(Job(id: started.jobId, kind: .timeline(project: project.id), label: project.name,
                destination: folder.appendingPathComponent(name), state: .queued))
    }

    private func add(_ job: Job) {
        jobs.removeAll { $0.kind == job.kind && !$0.isActive }
        jobs.append(job)
        Diagnostics.note("server job \(job.id): \(job.kind.word), asked")
        Downloads.askToNotify()
        poll(job.id)
    }

    private func update(_ id: String, _ body: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        body(&jobs[i])
    }

    /// `diary`: what kind of thing stopped it, for the diary: the server's own sentence may name a file.
    private func fail(_ id: String, _ why: String, diary: String) {
        Diagnostics.note("server job \(id): \(diary)")
        update(id) { $0.state = .failed; $0.error = why }
        polls[id] = nil
    }

    /// Every two seconds until the job is done, then its download. A server unreachable five times in a row fails it.
    private func poll(_ id: String) {
        polls[id]?.cancel()
        polls[id] = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                guard let self else { return }
                guard let (server, token) = self.paired else { self.fail(id, "The server was unpaired.", diary: "the server was unpaired"); return }
                do {
                    let j = try await self.client.job(server: server, token: token, id: id)
                    misses = 0
                    switch j.state {
                    case .queued: self.update(id) { $0.state = .queued }
                    case .running: self.update(id) { $0.state = .running; $0.done = j.done ?? 0; $0.stage = j.stage }
                    case .done:
                        self.update(id) { $0.state = .downloading; $0.done = 0; $0.bytes = j.bytes }
                        Diagnostics.note("server job \(id): made" + (j.bytes.map { ", \(DiaryWords.size($0)) to bring back" } ?? ""))
                        self.download(id)
                        return
                    case .failed:
                        self.fail(id, j.error ?? "the server's job stopped", diary: "it failed on the server" + (j.stage == "develop" ? ", developing its takes" : "") + "; the server's log says why")
                        return
                    }
                } catch let error as ServerError where error.unpaired {
                    self.fail(id, "\(error)", diary: Diagnostics.why(error))
                    return
                } catch {
                    misses += 1
                    if misses >= 5 { self.fail(id, "\(error)", diary: "asked five times, " + Diagnostics.why(error)); return }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Bringing the film back

    /// The background session, made once: with a delegate, so a download that ended while the app was away is
    /// handed over when the app wakes (`AppDelegate`).
    @discardableResult
    func wakeSession() -> URLSession {
        if let session { return session }
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        let s = URLSession(configuration: config, delegate: Downloads.shared, delegateQueue: nil)
        session = s
        return s
    }

    private func download(_ id: String) {
        guard let (server, token) = paired, let job = jobs.first(where: { $0.id == id }) else { return }
        Downloads.remember(id, destination: job.destination)
        let task = wakeSession().downloadTask(with: client.jobFileRequest(server: server, token: token, id: id))
        task.taskDescription = id
        task.resume()
    }

    fileprivate func progressed(_ id: String, _ fraction: Double) {
        update(id) { $0.done = fraction }
    }

    /// `error`: what the screen says, and what the diary does.
    fileprivate func ended(_ id: String, error: (shown: String, diary: String)?) {
        if let error {
            fail(id, error.shown, diary: error.diary)
        } else {
            Diagnostics.note("server job \(id): its film is on the phone")
            update(id) { $0.state = .done; $0.done = 1 }
        }
        polls[id] = nil
        Task { await TakesModel.shared.refresh() }
    }

    /// The background session's delegate: moves each film to where its job said, tells the model, and notifies.
    final class Downloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        static let shared = Downloads()
        /// iOS's handler for the session's events, kept until they are all delivered (`AppDelegate`).
        nonisolated(unsafe) static var backgroundCompletion: (() -> Void)?
        private static let key = "server.downloads"

        /// Where a job's film goes, kept in the defaults: the app may be relaunched for the download's end.
        static func remember(_ id: String, destination: URL) {
            var m = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            m[id] = destination.path
            UserDefaults.standard.set(m, forKey: key)
        }

        private static func forget(_ id: String) -> URL? {
            var m = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            let path = m.removeValue(forKey: id)
            UserDefaults.standard.set(m, forKey: key)
            return path.map { URL(fileURLWithPath: $0) }
        }

        static func askToNotify() {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let id = downloadTask.taskDescription, let destination = Self.forget(id) else { return }
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            var problem: (shown: String, diary: String)?
            if (200..<300).contains(status) {
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: location, to: destination)
                } catch {
                    problem = ("Couldn’t keep the film: \(error.localizedDescription)", "its film could not be kept: \(Diagnostics.why(error))")
                }
            } else {
                problem = ("Your server answered \(status) for the film.", "the server answered \(status) for its film")
            }
            let why = problem
            Task { @MainActor in ServerJobs.shared.ended(id, error: why) }
            let content = UNMutableNotificationContent()
            content.title = why == nil ? "Back from your server" : "Your server’s film didn’t come back"
            content.body = why?.shown ?? destination.lastPathComponent
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "server-job-\(id)", content: content, trigger: nil))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard let id = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
            let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            Task { @MainActor in ServerJobs.shared.progressed(id, fraction) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error, let id = task.taskDescription else { return }
            _ = Self.forget(id)
            let why = ("Couldn’t bring the film back: \(error.localizedDescription)", "its film did not come back: \(Diagnostics.why(error))")
            Task { @MainActor in ServerJobs.shared.ended(id, error: why) }
        }

        func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            DispatchQueue.main.async {
                Self.backgroundCompletion?()
                Self.backgroundCompletion = nil
            }
        }
    }
}
