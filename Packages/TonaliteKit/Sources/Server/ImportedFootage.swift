// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Videos brought in from Photos or Files, sent to your server (docs/TIMELINES-ON-SERVER.md, step 3, and "Immich, and a
// server without it"; the server's side is tonality-editor's docs/DEVICES.md, "Footage" and "Footage in Immich"). Each
// goes by the same resumable uploads as a take's files (`ServerClient.sendFootage`), as take `imported`, under the day
// it was made, with its name made acceptable to the server:
// - where the server sends footage to Immich (`footage.inImmich`), its whole SHA-1 is asked about first: a video
//   Immich's own iPhone app backed up is found there and nothing is sent; else the server hands what arrives to the
//   person's Immich and says when it is there (`immich.state` `sent`);
// - without Immich, the server files it in its videos folder, `<day's folders>/imported/<name>`, and the phone checks
//   the day's listing.
// Either way its key on the server is its content's (`ClipKey`), the key a timeline names it by. Plain Foundation, so
// it builds and tests on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where a video brought in is, at a glance.
public enum ImportedWhere: Equatable, Sendable {
    /// On the phone only.
    case phone
    /// On its way; the part on the server counts for nothing until the file is checked.
    case sending(fraction: Double)
    /// Arrived whole, checked; the server is handing it to the person's Immich.
    case handingToImmich
    /// On both: filed and checked, or in Immich.
    case phoneAndServer
    /// On the server only: freed from the phone.
    case server
}

/// The videos brought in that wait to go to the server, and how far each has gone. Kept in a file, so a closed app
/// carries on where it stopped; the server says how much of each it has, so nothing is sent twice.
public actor ImportedQueue {
    /// How the server holds a video.
    public enum Held: Codable, Equatable, Sendable {
        /// Found in the person's Immich by its SHA-1 (its iPhone app's backup): nothing was sent.
        case inImmich(asset: String)
        /// Sent, and handed to the person's Immich by the server.
        case sentToImmich(asset: String)
        /// Sent, filed in the server's videos folder, and found there at its size.
        case filed(path: String)
    }

    public struct Entry: Codable, Equatable, Sendable {
        /// The phone's key: its path under the queue's root (`Videos/IMG_1234.mov`).
        public let key: String
        /// The day it was made, where the phone is: `yyyy-mm-dd`.
        public var day: String
        /// Its name on the server.
        public var name: String
        public var size: Int64
        /// The server's key of it (`ClipKey`).
        public var contentKey: String?
        /// The whole file's SHA-1, as Immich keys what it holds.
        public var sha1: String?
        public var sha256: String?
        public var upload: String?
        public var sent: Int64 = 0
        public var resent = 0
        /// Arrived whole; the server is handing it to Immich.
        public var handing = false
        public var held: Held?
        /// Its copy on the phone freed.
        public var freed = false
        /// Renamed once, its name being taken on the server by another file that day.
        public var renamed = false
        public var problem: String?

        public init(key: String, day: String, name: String, size: Int64) {
            (self.key, self.day, self.name, self.size) = (key, day, name, size)
        }

        public var isOnServer: Bool { held != nil }
        /// What the server files it as.
        public var take: FootageTake { FootageTake(take: takeName, day: day, files: [name]) }
        /// A video's and a picture's alike (the owner, 2026-12-16: pictures filed as the imports are).
        public var takeName: String { FootageTake.imported }
    }

    /// What the queue is doing, for a screen.
    public struct Progress: Sendable, Equatable {
        public let key: String
        public let sent: Int64
        public let size: Int64
        /// "hashing", "asking Immich", "sending", "checking", "handing to Immich"
        public let doing: String
    }

    public private(set) var entries: [Entry] = []
    private let stateURL: URL

    /// Where the files are: the places the app keeps them (a drive's folder, then the phone's, Storage.swift), looked
    /// at each time (a drive may come and go); a path from them found in the first that has it.
    private let roots: @Sendable () -> [URL]

    private func place(_ path: String) -> URL {
        let all = roots()
        return all.map { $0.appendingPathComponent(path) }.first { FileManager.default.fileExists(atPath: $0.path) }
            ?? all[0].appendingPathComponent(path)
    }

    /// A queue of the videos under `root` (the app's Documents), kept in `stateURL`.
    public init(root: URL, stateURL: URL) {
        self.init(roots: { [root] }, stateURL: stateURL)
    }

    /// A queue of the files under `roots` (the drive's folder, then the phone's), kept in `stateURL`.
    public init(roots: @escaping @Sendable () -> [URL], stateURL: URL) {
        self.roots = roots
        self.stateURL = stateURL
        if let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    /// The name a video goes under: its file's, made acceptable to the server.
    public static func name(forKey key: String) -> String {
        FootagePath.cleaned((key as NSString).lastPathComponent)
    }

    /// Adds the video (or picture) at `key`, made on `day`, under `name` on the server (else its file's), unless it is
    /// queued already or isn't there. True when added. A video
    /// freed from the phone whose name is taken again by another brought in since is queued afresh.
    @discardableResult
    public func add(key: String, day: String, name: String? = nil) -> Bool {
        let url = place(key)
        guard FootagePath.isDay(day), FileManager.default.fileExists(atPath: url.path) else { return false }
        if entries.contains(where: { $0.key == key && $0.freed }) { entries.removeAll { $0.key == key } }
        guard !entries.contains(where: { $0.key == key }) else { return false }
        entries.append(Entry(key: key, day: day, name: name.map { FootagePath.cleaned($0) } ?? Self.name(forKey: key), size: Self.size(of: url)))
        save()
        return true
    }

    /// A video deleted from the phone: out of the queue (what the server has stays there).
    public func remove(key: String) {
        entries.removeAll { $0.key == key }
        save()
    }

    public func entry(_ key: String) -> Entry? { entries.first { $0.key == key } }

    /// The server's key of the video at `key`, once the server holds it.
    public func serverKey(_ key: String) -> String? {
        entry(key).flatMap { $0.isOnServer ? $0.contentKey : nil }
    }

    /// Where each queued video is, by key.
    public func marks() -> [String: ImportedWhere] {
        var out: [String: ImportedWhere] = [:]
        for e in entries {
            if e.isOnServer {
                out[e.key] = FileManager.default.fileExists(atPath: place(e.key).path) ? .phoneAndServer : .server
            } else if e.handing {
                out[e.key] = .handingToImmich
            } else if e.upload != nil, e.size > 0 {
                out[e.key] = .sending(fraction: Double(e.sent) / Double(e.size))
            } else {
                out[e.key] = .phone
            }
        }
        return out
    }

    /// Sends what is waiting, video after video, until each is on the server or something stops it: the network (the
    /// queue keeps its place; run it again later), the task being cancelled (the same), or the server's refusal (kept
    /// as the video's `problem`). `inImmich`: the server sends footage to Immich (`footage.inImmich`), so each video's
    /// SHA-1 is asked about first. A video handed to Immich is followed for up to `immichWait`, then on the next run.
    /// Throws only when the device is no longer paired. `diary`: how each video went, for the app's diary: no name in it.
    public func run(client: ServerClient, server: URL, token: String, inImmich: Bool,
                    immichWait: Duration = .seconds(60), progress: (@Sendable (Progress) -> Void)? = nil,
                    diary: (@Sendable (String) -> Void)? = nil) async throws {
        let waiting = entries.filter { !$0.isOnServer }
        for (k, e) in waiting.enumerated() {
            let key = e.key, began = Date()
            let what = "file \(k + 1) of \(waiting.count)"
            diary?("\(what): " + (e.handing ? "with the server, on its way to Immich" : "\(DiaryWords.size(e.size - e.sent)) to go"))
            update(key) { $0.problem = nil }
            do {
                try await send(key, client: client, server: server, token: token, inImmich: inImmich,
                               immichWait: immichWait, progress: progress)
                diary?("\(what): \(outcome(key)), \(DiaryWords.seconds(since: began))")
            } catch let e as ServerError where e.unpaired {
                diary?("\(what): \(DiaryWords.why(e))")
                save()
                throw e
            } catch ServerError.unreachable(let why) where !Task.isCancelled {
                diary?("\(what): \(DiaryWords.why(ServerError.unreachable(why))), after \(DiaryWords.seconds(since: began))")
                update(key) { $0.problem = "Couldn’t reach your server: \(why)" }
                return
            } catch where Task.isCancelled || error is CancellationError {
                diary?("\(what): stopped after \(DiaryWords.seconds(since: began))")
                save()
                return
            } catch {
                diary?("\(what): " + (error is NotHere ? "its file is not on the phone" : DiaryWords.why(error)))
                update(key) { $0.problem = "\(error)" }
            }
        }
    }

    /// Where a video stands after its turn, for the diary.
    private func outcome(_ key: String) -> String {
        guard let e = entry(key) else { return "no longer queued" }
        return switch e.held {
        case .inImmich?, .sentToImmich?: "in Immich"
        case .filed?: "filed on the server"
        default: e.handing ? "with the server, on its way to Immich" : e.problem == nil ? "not sent" : "not on the server yet"
        }
    }

    private struct NotHere: Error, CustomStringConvertible {
        var description: String { "Its file isn’t on this iPhone any more." }
    }

    private func send(_ key: String, client: ServerClient, server: URL, token: String, inImmich: Bool,
                      immichWait: Duration, progress: (@Sendable (Progress) -> Void)?) async throws {
        guard var e = entry(key) else { return }
        let url = place(key)
        guard FileManager.default.fileExists(atPath: url.path) else { throw NotHere() }
        if e.handing, let id = e.upload {
            // Arrived already: where the server's hand-over to Immich stands (a failed one is tried again on asking).
            return try await follow(&e, id: id, client: client, server: server, token: token, wait: immichWait, progress: progress)
        }
        let size = Self.size(of: url)
        if size != e.size {
            // Changed since it was queued: everything about it read again.
            e = Entry(key: key, day: e.day, name: e.name, size: size)
            put(e)
        }
        guard size > 0 else { return }
        if e.contentKey == nil {
            progress?(Progress(key: key, sent: 0, size: size, doing: "hashing"))
            e.contentKey = try await Self.detached { try ClipKey.of(file: url) }
            put(e)
        }
        if inImmich {
            if e.sha1 == nil {
                progress?(Progress(key: key, sent: 0, size: size, doing: "hashing"))
                e.sha1 = try await Self.detached { try SHA1Hasher.hex(file: url) }
                put(e)
            }
            if let sha1 = e.sha1 {
                progress?(Progress(key: key, sent: 0, size: size, doing: "asking Immich"))
                if let asset = try await client.immichHolds(server: server, token: token, sha1: [sha1])?
                    .first(where: { $0.sha1 == sha1 })?.asset {
                    // Immich has it already (its iPhone app's backup): nothing is sent.
                    e.held = .inImmich(asset: asset)
                    put(e)
                    return
                }
            }
        }
        if e.sha256 == nil {
            progress?(Progress(key: key, sent: 0, size: size, doing: "hashing"))
            e.sha256 = try await Self.detached { try SHA256Hasher.hex(file: url) }
            put(e)
        }
        guard let sha256 = e.sha256 else { return }
        let standing: FootageStanding
        do {
            standing = try await upload(&e, url: url, sha256: sha256, client: client, server: server, token: token, progress: progress)
        } catch FootageError.conflict where !e.renamed {
            // Another file of that day has its name on the server: it goes under one of its own, once.
            e.renamed = true
            e.name = Self.renamed(e.name, key: e.contentKey ?? sha256)
            (e.upload, e.sent) = (nil, 0)
            put(e)
            standing = try await upload(&e, url: url, sha256: sha256, client: client, server: server, token: token, progress: progress)
        }
        e.sent = size
        if let immich = standing.immich {
            Self.apply(immich, to: &e)
            put(e)
            if e.handing, let id = e.upload {
                try await follow(&e, id: id, client: client, server: server, token: token, wait: immichWait, progress: progress)
            }
            return
        }
        // Filed in the videos folder: found in the day's listing at its size.
        progress?(Progress(key: key, sent: size, size: size, doing: "checking"))
        let listed = try await client.footageOnServer(server: server, token: token, day: e.day, take: e.takeName)
        if listed.size(of: e.name) == size {
            e.held = .filed(path: standing.path ?? FootagePath.defaultPath(day: e.day, take: e.takeName, name: e.name))
        } else {
            (e.upload, e.sent) = (nil, 0)
            e.problem = "Your server’s copy differs; it will be sent again."
        }
        put(e)
    }

    private func upload(_ e: inout Entry, url: URL, sha256: String, client: ServerClient, server: URL, token: String,
                        progress: (@Sendable (Progress) -> Void)?) async throws -> FootageStanding {
        let (key, size) = (e.key, e.size)
        return try await client.sendFootage(file: url, take: e.take, name: e.name, size: size, sha256: sha256,
                                            server: server, token: token, resent: e.resent) { event in
            switch event {
            case .started(let id):
                e.upload = id
                put(e)
            case .at(let offset):
                e.sent = offset
                put(e)
                progress?(Progress(key: key, sent: offset, size: size, doing: "sending"))
            case .resent:
                e.resent += 1
            }
        }
    }

    /// Asks where the server's hand-over to Immich stands, every two seconds for up to `wait`.
    private func follow(_ e: inout Entry, id: String, client: ServerClient, server: URL, token: String, wait: Duration,
                        progress: (@Sendable (Progress) -> Void)?) async throws {
        let until = ContinuousClock.now + wait
        while true {
            progress?(Progress(key: e.key, sent: e.size, size: e.size, doing: "handing to Immich"))
            // Stopped before the ask (the queue keeps its place): said here, since on Linux a request made from a
            // cancelled task still goes out (Foundation's URLSession there doesn't look), and the test of a hand-over
            // still going found Immich holding the file already.
            try Task.checkCancellation()
            let standing: FootageStanding
            do {
                standing = try await client.footageStatus(server: server, token: token, id: id)
            } catch ServerError.notTonalite {
                // The server no longer knows the upload: sent again on the next run (Immich keeps one copy).
                (e.handing, e.upload, e.sent) = (false, nil, 0)
                e.problem = "Your server lost track of it; it will be sent again."
                put(e)
                return
            }
            if let immich = standing.immich {
                Self.apply(immich, to: &e)
            } else if standing.done {
                // Filed rather than handed over (Immich turned off since): found in the day's listing.
                e.handing = false
                let listed = try await client.footageOnServer(server: server, token: token, day: e.day, take: e.takeName)
                if listed.size(of: e.name) == e.size {
                    e.held = .filed(path: standing.path ?? FootagePath.defaultPath(day: e.day, take: e.takeName, name: e.name))
                }
            }
            put(e)
            guard e.handing, ContinuousClock.now < until else { return }
            try await Task.sleep(for: .seconds(2))
        }
    }

    /// The server's word on its hand-over to Immich, taken.
    static func apply(_ immich: ImmichStanding, to e: inout Entry) {
        switch immich.state {
        case .sent:
            e.handing = false
            e.held = .sentToImmich(asset: immich.asset ?? "")
            if let k = immich.key, ClipKey.isKey(k) { e.contentKey = k }
            e.problem = nil
        case .sending:
            e.handing = true
        case .failed:
            e.handing = true
            e.problem = "Your server couldn’t hand it to Immich: \(immich.message ?? "it didn’t say why"). It tries again when asked."
        }
    }

    /// `IMG_1234.MOV` → `IMG_1234-0123abcd.MOV`: a name of its own, by its content.
    static func renamed(_ name: String, key: String) -> String {
        let n = name as NSString
        let ext = n.pathExtension
        let stem = n.deletingPathExtension
        return FootagePath.cleaned("\(stem.prefix(80))-\(key.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    /// Frees the phone's copy of a video once the server holds it (`Entry.isOnServer`). Never by itself: a person
    /// asks, and the app first makes sure the clip opens from the server's preview. Returns the bytes freed.
    @discardableResult
    public func freeUpSpace(key: String) -> Int64 {
        guard let e = entry(key), e.isOnServer else { return 0 }
        let url = place(key)
        let size = Self.size(of: url)
        guard FileManager.default.fileExists(atPath: url.path), size == e.size,
              (try? FileManager.default.removeItem(at: url)) != nil else { return 0 }
        update(key) { $0.freed = true }
        return size
    }

    // MARK: Keeping

    private func put(_ e: Entry) {
        guard let i = entries.firstIndex(where: { $0.key == e.key }) else { return }
        entries[i] = e
        save()
    }

    private func update(_ key: String, _ change: (inout Entry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return }
        change(&entries[i])
        save()
    }

    private func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? e.encode(entries).write(to: stateURL, options: .atomic)
    }

    private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func detached(_ work: @escaping @Sendable () throws -> String) async throws -> String {
        try await Task.detached(priority: .utility) { try work() }.value
    }
}
