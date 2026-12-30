// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Footage from the camera into the server's videos folder: the phone's side of tonality-editor's footage intake
// (its docs/DEVICES.md, "Footage"; crates/api/src/footage.rs; pull requests #38 and #41). The server files each file
// at `<videos>/<the day's folders>/<take>/<name>`: the day the phone says the take was recorded, written by the
// server's `videos_template` (`2026/2026-12-12` unless set), then the take's folder as the phone names it, then the
// file. So the phone gives each file its take, its day and its name, and the server answers where it filed it.
// Plain Foundation, so it builds and tests on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Where a take goes

/// The server's rules for a take, a day and a name (`segment`, `take_ok`, `day_ok` in crates/api/src/footage.rs), so
/// the phone never sends what the server would refuse.
public enum FootagePath {
    /// A folder's or file's name: letters, digits, `.`, `_` and `-`, not starting with a dot, at most 100 bytes.
    public static func isName(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 100 && !s.hasPrefix(".")
            && s.utf8.allSatisfy { b in (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2E || b == 0x5F || b == 0x2D }
    }

    /// A take: one to four names joined by `/`.
    public static func isTake(_ s: String) -> Bool {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count) && parts.allSatisfy { isName(String($0)) }
    }

    /// `yyyy-mm-dd`, and a day of the calendar.
    public static func isDay(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard b.count == 10, b[4] == 0x2D, b[7] == 0x2D,
              b.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || ($0.element >= 0x30 && $0.element <= 0x39) })
        else { return false }
        let f = dayFormatter(TimeZone(secondsFromGMT: 0)!)
        return f.date(from: s).map { f.string(from: $0) == s } ?? false
    }

    /// The day of `date` where the phone is: what the server files the take under.
    public static func day(of date: Date, timeZone: TimeZone = .current) -> String {
        dayFormatter(timeZone).string(from: date)
    }

    /// The day a name begins with, `yyyyMMdd…`, as `yyyy-mm-dd`.
    public static func day(stamp: some StringProtocol) -> String? {
        let digits = Array(stamp.prefix(8))
        guard digits.count == 8, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        let s = String(digits)
        let day = "\(s.prefix(4))-\(s.dropFirst(4).prefix(2))-\(s.suffix(2))"
        return isDay(day) ? day : nil
    }

    /// A name made acceptable: any other character becomes `-`, and a leading dot goes.
    public static func cleaned(_ s: String) -> String {
        var out = String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            u.isASCII && (CharacterSet.alphanumerics.contains(u) || "._-".unicodeScalars.contains(u)) ? u : "-"
        }))
        while out.hasPrefix(".") { out.removeFirst() }
        if out.count > 100 { out = String(out.prefix(100)) }  // ASCII by now
        return out.isEmpty ? "take" : out
    }

    /// Where a server with the default template files a take's file: `2026/2026-12-12/<take>/<name>`. A server set
    /// another way says where in its answer (`FootageStanding.path`).
    public static func defaultPath(day: String, take: String, name: String) -> String {
        "\(day.prefix(4))/\(day)/\(take)/\(name)"
    }

    private static func dayFormatter(_ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }
}

/// A take folder on the phone, as the server will file it.
public struct FootageTake: Codable, Equatable, Sendable {
    /// The take's folder, relative to the folder takes are recorded in (`run-20261212-114726-camera/take-01`).
    public let take: String
    /// The day it was recorded, where it was recorded: `yyyy-mm-dd`.
    public let day: String
    /// The files that go, in the order they go.
    public let files: [String]

    /// A take as given: an imported video's (`imported`, its day, its name), where there is no take folder.
    public init(take: String, day: String, files: [String]) {
        (self.take, self.day, self.files) = (take, day, files)
    }

    /// The take a video brought in from Photos or Files goes as (the server's `imported/…`; docs/DEVICES.md, "Footage
    /// in Immich"): with Immich, the server hands it to the person's Immich; without, it is filed in the videos folder
    /// under its day, in `imported/`.
    public static let imported = "imported"

    /// The capture stage's files, in the order they are sent: the layout first, so the server can tell what is coming,
    /// then the mosaic, then what the editor needs beside it. The phone's own develop (`developed*.mov`), the reference
    /// frames (`ref/`) and the logs stay on the phone (tonality-nle docs/APP.md, "What goes").
    public static let sidecars = ["mosaic-frames.jsonl", "motion.csv", "frames.csv", "stats.json", "settings.json",
                                  "depth.json", "depth.jsonl", "depth.bin"]

    /// The take in `folder`, recorded under `root`. Its day is the one its mosaic's name begins with
    /// (`20261213-101530.mosaic`), else the day its layout was written; its take is its path under `root`, made
    /// acceptable to the server. Nil when the folder holds no mosaic.
    public init?(folder: URL, root: URL, timeZone: TimeZone = .current) {
        let fm = FileManager.default
        let layout = folder.appendingPathComponent("mosaic.json")
        guard fm.fileExists(atPath: layout.path) else { return nil }
        let movie = Self.movieName(layoutAt: layout)
        guard fm.fileExists(atPath: folder.appendingPathComponent(movie).path) else { return nil }
        let rootParts = root.standardizedFileURL.pathComponents, parts = folder.standardizedFileURL.pathComponents
        let relative = parts.starts(with: rootParts) ? Array(parts.dropFirst(rootParts.count)) : [folder.lastPathComponent]
        take = relative.suffix(4).map(FootagePath.cleaned).joined(separator: "/")
        if let d = Self.day(movieName: movie) {
            day = d
        } else {
            let written = (try? fm.attributesOfItem(atPath: layout.path))?[.modificationDate] as? Date ?? Date()
            day = FootagePath.day(of: written, timeZone: timeZone)
        }
        files = ["mosaic.json", movie] + Self.sidecars.filter { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// The mosaic's name, as the layout says (`movie`), or `mosaic.mov` for a take written before it said.
    static func movieName(layoutAt url: URL) -> String {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let movie = json["movie"] as? String, FootagePath.isName(movie)
        else { return "mosaic.mov" }
        return movie
    }

    /// `yyyy-mm-dd` from a mosaic named `yyyyMMdd-HHmmss.mosaic`.
    static func day(movieName: String) -> String? { FootagePath.day(stamp: movieName) }
}

// MARK: - The requests

/// Where an upload stands, as the server answers each request about it.
public struct FootageStanding: Codable, Equatable, Sendable {
    public let id: String
    /// Bytes the server has.
    public let offset: Int64
    public let size: Int64
    /// The whole file is filed, checked against its SHA-256.
    public let done: Bool
    /// The piece size to send, on a new or resumed upload.
    public let piece: Int64?
    /// Where it was filed, relative to the videos folder, once done.
    public let path: String?
    /// Sent on to the person's Immich rather than filed (footage in Immich: an imported video, a take's film).
    public let immich: ImmichStanding?

    public init(id: String, offset: Int64, size: Int64, done: Bool, piece: Int64? = nil, path: String? = nil,
                immich: ImmichStanding? = nil) {
        (self.id, self.offset, self.size, self.done, self.piece, self.path, self.immich) = (id, offset, size, done, piece, path, immich)
    }
}

/// A file the server sends on to the person's Immich once it has it whole (tonality-editor docs/DEVICES.md, "Footage
/// in Immich"): `immich { state, asset, key, message }` in the last `PATCH`'s answer and in `GET` of the upload. A
/// failed one is tried again by the server when the phone asks about it.
public struct ImmichStanding: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case sending, sent, failed

        /// A state this phone doesn't know yet reads as still on its way.
        public init(from decoder: Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .sending
        }
    }
    public let state: State
    /// Its asset in Immich, once sent.
    public let asset: String?
    /// Its key in the server's video library (`ClipKey`), once sent.
    public let key: String?
    /// Why it failed.
    public let message: String?

    public init(state: State, asset: String? = nil, key: String? = nil, message: String? = nil) {
        (self.state, self.asset, self.key, self.message) = (state, asset, key, message)
    }
}

/// Whether the person's Immich holds a whole file already, by its SHA-1: `POST /api/device/footage/immich/check`.
public struct ImmichHeld: Codable, Equatable, Sendable {
    public let sha1: String
    /// Its asset there; nil where Immich hasn't it.
    public let asset: String?
}

/// A take's files as filed on the server: `GET /api/device/footage/take`.
public struct FootageOnServer: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let name: String
        public let size: Int64
    }
    public let day: String
    public let take: String
    public let files: [File]

    public func size(of name: String) -> Int64? { files.first { $0.name == name }?.size }
}

public enum FootageError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The file arrived damaged (its SHA-256 didn't match) and the server threw it away.
    case damaged
    /// The server has a different file under that take and name.
    case conflict(String)

    public var description: String {
        switch self {
        case .damaged: "The file arrived damaged and your server threw it away."
        case let .conflict(why): why
        }
    }
}

extension ServerClient {
    /// `POST /api/device/footage/uploads`: a file about to be sent. The answer says how much of it is there already.
    public func startFootage(server: URL, token: String, take: FootageTake, name: String, size: Int64,
                             sha256: String) async throws -> FootageStanding {
        var request = authorized(server, "footage/uploads", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["take": take.take, "day": take.day, "name": name, "size": size, "sha256": sha256]
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (http, data) = try await exchange(request)
        if http.statusCode == 409 { throw FootageError.conflict(Self.sentence(data) ?? "A different file is already on your server under that name.") }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// `GET /api/device/footage/uploads/{id}`: how much of it the server has.
    public func footageStatus(server: URL, token: String, id: String) async throws -> FootageStanding {
        let (http, data) = try await exchange(authorized(server, "footage/uploads/\(id)", token: token))
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// The request that sends a piece starting at `offset`: `PATCH /api/device/footage/uploads/{id}`. A background
    /// session sends it from a file (`uploadTask(with:fromFile:)`); `sendPiece` sends it from memory.
    public func pieceRequest(server: URL, token: String, id: String, offset: Int64) -> URLRequest {
        var request = authorized(server, "footage/uploads/\(id)", token: token)
        request.httpMethod = "PATCH"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(offset), forHTTPHeaderField: "Upload-Offset")
        return request
    }

    /// Sends one piece. The answer is where the file stands: further on after a piece, or where the server says it
    /// is when the offset was wrong (a `409`, which is not an error: the next piece starts from there).
    public func sendPiece(server: URL, token: String, id: String, offset: Int64, data piece: Data) async throws -> FootageStanding {
        var request = pieceRequest(server: server, token: token, id: id, offset: offset)
        request.httpBody = piece
        let (http, data) = try await exchange(request, timeout: 300)
        return try Self.standing(afterPiece: http, data)
    }

    /// What a piece's answer means, however it was sent.
    public static func standing(afterPiece http: HTTPURLResponse, _ data: Data) throws -> FootageStanding {
        if http.statusCode == 422 { throw FootageError.damaged }
        if http.statusCode == 409, let s = try? JSONDecoder().decode(FootageStanding.self, from: data) { return s }
        guard (200..<300).contains(http.statusCode) else { throw refusal(http, data) }
        do { return try JSONDecoder().decode(FootageStanding.self, from: data) } catch { throw ServerError.notTonalite }
    }

    /// `DELETE /api/device/footage/uploads/{id}`: an upload given up; what arrived is removed.
    public func cancelFootage(server: URL, token: String, id: String) async throws {
        var request = authorized(server, "footage/uploads/\(id)", token: token)
        request.httpMethod = "DELETE"
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
    }

    /// `GET /api/device/footage/take`: the take's files as filed on the server.
    public func footageOnServer(server: URL, token: String, day: String, take: String) async throws -> FootageOnServer {
        var request = authorized(server, "footage/take", token: token)
        var c = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "day", value: day), URLQueryItem(name: "take", value: take)]
        request.url = c.url
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// `POST /api/device/footage/immich/check { sha1: [...] }`: which of these whole files the person's Immich holds
    /// already (its iPhone app's backup), so a video brought in from Photos needn't be sent. Nil where the server
    /// doesn't send footage to Immich (its `404`). At most 1000 at a time, as the server takes them.
    public func immichHolds(server: URL, token: String, sha1: [String]) async throws -> [ImmichHeld]? {
        struct Answer: Decodable { let results: [ImmichHeld] }
        var request = authorized(server, "footage/immich/check", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["sha1": sha1.map { $0.lowercased() }])
        let (http, data) = try await exchange(request, timeout: 60)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        let answer: Answer = try decode(data)
        return answer.results
    }

    /// What happens to one file on its way: its upload's id, how far it stands before each piece, a damaged arrival
    /// sent again from the start.
    public enum FootageEvent: Sendable {
        case started(id: String)
        case at(offset: Int64)
        case resent
    }

    /// Sends one file of `take`, piece after piece, from where the server says it stands, until it is whole: the
    /// resumable upload Takes' queue (`FootageQueue`) and an imported video's (`ImportedQueue`) share. A file the
    /// server threw away as damaged is sent again from the start once (`resent`: times already sent again); an upload
    /// the server swept (left too long) is started again from what it still has, up to three times. `event` is told
    /// on the caller's isolation. Answers the last standing: `done`, with where it was filed (`path`) or how it stands
    /// on its way to Immich (`immich`).
    public func sendFootage(file url: URL, take: FootageTake, name: String, size: Int64, sha256: String,
                            server: URL, token: String, resent: Int = 0,
                            isolation: isolated (any Actor)? = #isolation,
                            _ event: (FootageEvent) -> Void) async throws -> FootageStanding {
        var standing = try await startFootage(server: server, token: token, take: take, name: name, size: size, sha256: sha256)
        event(.started(id: standing.id))
        let piece = max(1 << 20, Int(standing.piece ?? 64 << 20))
        var resent = resent, restarts = 0
        while !standing.done {
            event(.at(offset: standing.offset))
            // After `event`, which may be what cancels it: on Linux a request made from a cancelled task still goes out,
            // and cancelling it as it is answered can crash Foundation there (`TaskRegistry`, "a behaviour for a task
            // that in not in the registry": ten runs of the Linux tests, 23 to 27 December 2026).
            try Task.checkCancellation()
            let data = try Self.read(url, at: standing.offset, count: piece)
            guard !data.isEmpty else { throw ServerError.refused(status: 0, message: "\(name) is shorter than when it was queued.") }
            do {
                standing = try await sendPiece(server: server, token: token, id: standing.id, offset: standing.offset, data: data)
            } catch FootageError.damaged where resent == 0 {
                // Thrown away by the server: sent again from the start, once.
                resent += 1
                event(.resent)
                standing = try await startFootage(server: server, token: token, take: take, name: name, size: size, sha256: sha256)
            } catch ServerError.notTonalite where restarts < 3 {
                // The upload was swept on the server (left too long): started again, from what it still has.
                restarts += 1
                standing = try await startFootage(server: server, token: token, take: take, name: name, size: size, sha256: sha256)
            }
        }
        return standing
    }

    static func read(_ url: URL, at offset: Int64, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }

    private static func sentence(_ data: Data) -> String? {
        let text = String(decoding: data.prefix(500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.hasPrefix("{") || text.hasPrefix("<") ? nil : text
    }
}

// MARK: - The queue

/// Where one of a take's files is, at a glance (tonality-nle docs/APP.md, "Where each file is").
public enum FootageWhere: Equatable, Sendable {
    /// On the phone only: not sent yet.
    case phone
    /// On its way; the part on the server counts for nothing until the file is checked.
    case sending(fraction: Double)
    /// On both, the server's copy checked against the phone's SHA-256.
    case phoneAndServer
    /// On the server only: freed from the phone.
    case server
}

/// The takes waiting to go to the server, and how far each has gone. Kept in a file, so a closed app carries on where
/// it stopped; the server says how much of each file it has, so nothing is sent twice.
public actor FootageQueue {
    public struct File: Codable, Equatable, Sendable {
        public let name: String
        public var size: Int64
        public var sha256: String?
        public var upload: String?
        public var sent: Int64 = 0
        public var filed: String?
        public var resent = 0

        public var isOnServer: Bool { filed != nil }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let take: FootageTake
        /// The take's folder, relative to the root the queue was made with.
        public let folder: String
        public var files: [File]
        /// The server's listing matched the phone's files, size for size.
        public var checked = false
        public var problem: String?

        public var isOnServer: Bool { checked && files.allSatisfy(\.isOnServer) }
    }

    /// What the queue is doing, for a screen.
    public struct Progress: Sendable, Equatable {
        public let take: String
        public let file: String
        public let sent: Int64
        public let size: Int64
        /// "hashing", "sending", "checking"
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

    /// A queue of the takes recorded under `root`, kept in `stateURL`.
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

    /// Adds the take in `folder`, unless it is queued already or holds no mosaic. True when added.
    @discardableResult
    public func add(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.path
        let root = roots().first { path.hasPrefix($0.standardizedFileURL.path + "/") } ?? roots()[0]
        guard let take = FootageTake(folder: folder, root: root) else { return false }
        if entries.contains(where: { $0.take.take == take.take && $0.take.day == take.day }) { return false }
        let files = take.files.map { name in
            File(name: name, size: Self.size(of: folder.appendingPathComponent(name)))
        }
        entries.append(Entry(take: take, folder: take.take, files: files))
        save()
        return true
    }

    public func remove(take: String, day: String) {
        entries.removeAll { $0.take.take == take && $0.take.day == day }
        save()
    }

    /// Where each file of the take in `folder` is.
    public func marks(take: String, day: String) -> [String: FootageWhere] {
        guard let e = entries.first(where: { $0.take.take == take && $0.take.day == day }) else { return [:] }
        var out: [String: FootageWhere] = [:]
        for f in e.files {
            let onPhone = FileManager.default.fileExists(atPath: place(e.folder).appendingPathComponent(f.name).path)
            if f.isOnServer {
                out[f.name] = onPhone ? .phoneAndServer : .server
            } else if f.upload != nil, f.size > 0 {
                out[f.name] = .sending(fraction: Double(f.sent) / Double(f.size))
            } else {
                out[f.name] = .phone
            }
        }
        return out
    }

    /// Sends what is waiting, take after take, file after file, piece after piece, until everything is on the server
    /// or something stops it: the network (the queue keeps its place; run it again later), the task being cancelled
    /// (the system ending the time it gave in the background: the same), or the server's refusal (kept as the take's
    /// `problem`). Throws only when the device is no longer paired. `diary`: how each take went, for the app's diary: no
    /// name in it.
    public func run(client: ServerClient, server: URL, token: String, progress: (@Sendable (Progress) -> Void)? = nil,
                    diary: (@Sendable (String) -> Void)? = nil) async throws {
        let waiting = entries.indices.filter { !entries[$0].isOnServer }
        for (k, i) in waiting.enumerated() {
            entries[i].problem = nil
            let files = entries[i].files.filter { !$0.isOnServer }, began = Date()
            let what = "take \(k + 1) of \(waiting.count)"
            diary?("\(what): \(files.count) file(s), \(DiaryWords.size(files.reduce(0) { $0 + $1.size - $1.sent })) to go")
            do {
                try await send(i, client: client, server: server, token: token, progress: progress)
                diary?("\(what): " + (entries[i].checked ? "on the server, checked" : "the server’s copy differs") + ", \(DiaryWords.seconds(since: began))")
            } catch let e as ServerError where e.unpaired {
                diary?("\(what): \(DiaryWords.why(e))")
                save()
                throw e
            } catch ServerError.unreachable(let why) where !Task.isCancelled {
                diary?("\(what): \(DiaryWords.why(ServerError.unreachable(why))), after \(DiaryWords.seconds(since: began))")
                entries[i].problem = "Couldn’t reach your server: \(why)"
                save()
                return
            } catch where Task.isCancelled || error is CancellationError {
                diary?("\(what): stopped after \(DiaryWords.seconds(since: began))")
                save()
                return
            } catch {
                diary?("\(what): \(DiaryWords.why(error))")
                entries[i].problem = "\(error)"
            }
            save()
        }
    }

    private func send(_ i: Int, client: ServerClient, server: URL, token: String,
                      progress: (@Sendable (Progress) -> Void)?) async throws {
        let folder = place(entries[i].folder)
        let take = entries[i].take
        for j in entries[i].files.indices where !entries[i].files[j].isOnServer {
            let url = folder.appendingPathComponent(entries[i].files[j].name)
            let name = entries[i].files[j].name
            let size = Self.size(of: url)
            if size != entries[i].files[j].size || entries[i].files[j].sha256 == nil {
                // Changed since it was queued (the take was still being written), or never hashed.
                entries[i].files[j] = File(name: name, size: size)
                progress?(Progress(take: take.take, file: name, sent: 0, size: size, doing: "hashing"))
                entries[i].files[j].sha256 = try await Self.hash(url)
                save()
            }
            guard size > 0, let sha256 = entries[i].files[j].sha256 else { continue }
            let standing = try await client.sendFootage(file: url, take: take, name: name, size: size, sha256: sha256,
                                                        server: server, token: token, resent: entries[i].files[j].resent) { event in
                switch event {
                case .started(let id):
                    entries[i].files[j].upload = id
                case .at(let offset):
                    entries[i].files[j].sent = offset
                    save()
                    progress?(Progress(take: take.take, file: name, sent: offset, size: size, doing: "sending"))
                case .resent:
                    entries[i].files[j].resent += 1
                }
            }
            entries[i].files[j].sent = size
            entries[i].files[j].filed = standing.path ?? FootagePath.defaultPath(day: take.day, take: take.take, name: name)
            save()
        }
        progress?(Progress(take: take.take, file: "", sent: 0, size: 0, doing: "checking"))
        let listed = try await client.footageOnServer(server: server, token: token, day: take.day, take: take.take)
        let mismatched = entries[i].files.filter { listed.size(of: $0.name) != $0.size }.map(\.name)
        if mismatched.isEmpty {
            entries[i].checked = true
        } else {
            // Removed or changed on the server since: sent again on the next run.
            for j in entries[i].files.indices where mismatched.contains(entries[i].files[j].name) {
                entries[i].files[j].filed = nil
                entries[i].files[j].sent = 0
            }
            entries[i].problem = "Your server’s copy of \(mismatched.joined(separator: ", ")) differs; it will be sent again."
        }
    }

    /// Frees the phone's copies of a take's files once the server has them, checked (`Entry.isOnServer`), keeping
    /// `keep` (the take's description, so the take is still listed, and what the phone made of it). Never by itself:
    /// a person asks. Returns the bytes freed; nothing when the take isn't all on the server.
    @discardableResult
    public func freeUpSpace(take: String, day: String, keep: Set<String> = ["mosaic.json"]) -> Int64 {
        guard let e = entries.first(where: { $0.take.take == take && $0.take.day == day }), e.isOnServer else { return 0 }
        let folder = place(e.folder)
        var freed: Int64 = 0
        for f in e.files where f.isOnServer && !keep.contains(f.name) {
            let url = folder.appendingPathComponent(f.name)
            let size = Self.size(of: url)
            guard FileManager.default.fileExists(atPath: url.path), size == f.size else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { freed += size }
        }
        return freed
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

    private static func hash(_ url: URL) async throws -> String {
        try await Task.detached(priority: .utility) { try SHA256Hasher.hex(file: url) }.value
    }

}
