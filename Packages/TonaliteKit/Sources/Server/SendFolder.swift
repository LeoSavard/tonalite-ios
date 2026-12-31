// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A folder sent to the user's own server: a camera's card in a reader, a drive, any folder Files gives (the owner, 2026-12-30:
// "add the "send to server" option that the mobile version of the server's deployment has. It can read the files on a connected
// SD card"). Tonalité's Send footage page (tonality-editor, web/src/lib/modules/push/Send.svelte and push.ts; its
// docs/VIDEO.md) and its tool for a computer's Terminal (docs/SEND.md): the folder is listed, the server answers a plan
// (what each file is, where it goes, what is there already), and what is wanted goes in pieces that resume where they
// stopped, over the device's push routes (crates/api/src/push.rs). Every rule of what goes where is the server's: nothing here
// guesses a kind, a folder or a name. Plain Foundation, so it builds and tests on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - The folder

/// One file of the folder chosen: where it is, and how it is listed to the server.
public struct FolderFile: Equatable, Sendable {
    public let url: URL
    public let listed: PushFile

    public init(url: URL, listed: PushFile) { (self.url, self.listed) = (url, listed) }
}

public enum SendFolder {
    /// Every file under `folder`, its path beginning with `name` (`NIKON D850/DCIM/100NIKON/DSC_0001.NEF`), by path. As the
    /// web's tool lists a folder: a hidden folder is not entered (`.Spotlight-V100`, `.Trashes`), a hidden file is listed, for
    /// the server to say that it leaves it out (but a Mac's `._…`, which Apple's own listing passes over). A link is followed nowhere. Throws where the folder itself can't be read.
    public static func files(in folder: URL, named name: String, timeZone: TimeZone = .current, stopped: () -> Bool = { false }) throws -> [FolderFile] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var out: [FolderFile] = []
        func read(_ dir: URL, _ path: String, top: Bool) throws {
            let inside: [URL]
            do {
                inside = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)
            } catch {
                // One folder of the card that can't be read is not the end of the others.
                if top { throw error }
                return
            }
            for url in inside {
                if stopped() { throw CancellationError() }
                let own = url.lastPathComponent
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
                if v.isDirectory == true {
                    if !own.hasPrefix(".") { try read(url, path + "/" + own, top: false) }
                    continue
                }
                let changed = v.contentModificationDate ?? Date()
                out.append(FolderFile(url: url, listed: PushFile(path: path + "/" + own, size: Int64(v.fileSize ?? 0),
                                                                 modified: Int64((changed.timeIntervalSince1970 * 1000).rounded()),
                                                                 day: FootagePath.day(of: changed, timeZone: timeZone))))
            }
        }
        try read(folder, name.replacingOccurrences(of: "/", with: "-"), top: true)
        return out.sorted { $0.listed.path < $1.listed.path }
    }
}

// MARK: - The plan, as a person reads it

/// The server's plan with the two choices the page offers, and what the page says of it.
public struct FolderPlan: Equatable, Sendable {
    public let plan: PushPlan
    /// The films the phone rendered (`Exports/`) go too: offered, not ticked (the owner's call on the web's page).
    public var exports = false

    public init(_ plan: PushPlan, exports: Bool = false) { (self.plan, self.exports) = (plan, exports) }

    /// The files to send, in the order they go: photos, films and takes, then the sidecars beside them, then each panorama's
    /// record, which makes its package whole.
    public var toSend: [PushPlan.File] { passes.flatMap { $0 } }

    var passes: [[PushPlan.File]] {
        let kinds = Dictionary(plan.files.map { ($0.path, $0.kind) }, uniquingKeysWith: { a, _ in a })
        let wanted = plan.files.filter { f in
            guard f.state == .send else { return false }
            if f.kind == "export" { return exports }
            // A sidecar goes with its photo or clip.
            if f.kind == "sidecar", let of = f.of, let kind = kinds[of] { return kind != "export" || exports }
            return f.ticked ?? true
        }
        let record = { (f: PushPlan.File) in f.kind == "panorama" && f.name == ServerClient.recordName }
        return [wanted.filter { $0.kind != "sidecar" && !record($0) }, wanted.filter { $0.kind == "sidecar" }, wanted.filter(record)]
    }

    public var bytes: Int64 { toSend.reduce(0) { $0 + $1.size } }
    public var here: Int { plan.files.count { $0.state == .here } }
    public var offersExports: Int { plan.files.count { $0.kind == "export" && $0.state == .send } }
    public var panoramas: Int { Set(plan.files.filter { $0.kind == "panorama" && $0.state == .send }.compactMap(\.package)).count }

    /// "12 photos, 3 videos, 1 take to send".
    public var summary: String { what.map { $0 + " to send" } ?? "Nothing to send" }

    /// "12 photos, 3 videos, 1 take"; nil where nothing goes.
    public var what: String? {
        let going = toSend
        func n(_ kinds: Set<String>) -> Int { going.count { kinds.contains($0.kind) } }
        let takes = Set(going.filter { $0.kind == "take" }.map { "\($0.day ?? "")/\($0.take ?? "")" }).count
        let what = [(n(["photo"]), "photo"), (n(["video", "export"]), "video"), (n(["picture"]), "picture"), (takes, "take"), (panoramas, "panorama")]
            .filter { $0.0 > 0 }.map { Self.count($0.0, $0.1) }
        if what.isEmpty { return going.isEmpty ? nil : Self.count(going.count, "file") }
        return what.joined(separator: ", ")
    }

    /// "4 already there · 2 not a photo or a video · 3 left out"; nil where every file goes.
    public var others: String? {
        let n = { (s: PushPlan.File.State) in plan.files.count { $0.state == s } }
        let parts = [(here, "already there"), (n(.unreadable), "your server can’t read"), (n(.refused), "refused"), (n(.skipped), "left out")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Where files go, or why they don't: each place with its files, the places first.
    public struct Place: Equatable, Sendable, Identifiable {
        /// "Videos › 2026/2026-12-21".
        public let label: String
        public let files: [PushPlan.File]
        /// Its files go there, or are there.
        public let goes: Bool
        public var id: String { label }
    }

    public var places: [Place] {
        var out: [String: (goes: Bool, files: [PushPlan.File])] = [:]
        for f in plan.files {
            let label: String, goes = f.state == .send || f.state == .here
            if goes {
                let day = f.to == "immich" ? "" : (f.dest ?? "").split(separator: "/").dropLast().joined(separator: "/")
                let folder = switch f.to {
                case "immich": f.folder ?? "Your Immich library"
                case "panoramas": "Panoramas"
                case "photos": f.folder ?? "Photos"
                default: f.folder ?? "Videos"
                }
                label = day.isEmpty ? folder : folder + " › " + day
            } else {
                label = f.state == .skipped ? "Left out" : "Not sent"
            }
            out[label, default: (goes, [])].files.append(f)
        }
        return out.map { Place(label: $0.key, files: $0.value.files, goes: $0.value.goes) }
            .sorted { ($0.goes ? 0 : 1, $0.label) < ($1.goes ? 0 : 1, $1.label) }
    }

    public static func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
}

// MARK: - Sending

/// What happens to a file on its way.
public enum FolderSendEvent: Equatable, Sendable {
    /// Read through for its SHA-256, which the server checks before it files it.
    case reading(path: String)
    /// So much of it is on the server.
    case at(path: String, bytes: Int64)
    /// The whole of it: where it was filed, relative to its folder there.
    case sent(path: String, filed: String?)
    /// This one can't go: why. The others do.
    case failed(path: String, why: String)
}

/// What stops the whole send: what arrived is kept, and sending again goes on from there.
public enum FolderSendError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The card or the drive was pulled out.
    case gone
    /// The connection, for good.
    case lost(String)

    public var description: String {
        switch self {
        case .gone: "The folder is no longer there. Plug it in again, then press Resume."
        case let .lost(why): why
        }
    }
}

extension ServerClient {
    /// The largest piece the phone holds in memory: three files go at once.
    static let folderPiece: Int64 = 16 << 20

    /// Sends the files `plan` wants of `files`, three at a time, `done` left out (what an earlier run sent). Each is read through
    /// once for its SHA-256 first, whatever its size, as the web's tool does (the owner, 2026-12-27: always). A file the server
    /// refuses is told and the others go on; a connection lost is tried again, `patience` times, a little longer each; what stops
    /// it all is thrown. Cancelled, it throws and what arrived stays.
    public func sendFolder(_ plan: FolderPlan, files: [FolderFile], done: Set<String> = [], merge when: PanoramaMergeWhen = .arrival,
                           folder: URL, server: URL, token: String, patience: [Duration] = [.seconds(2), .seconds(4), .seconds(6), .seconds(8), .seconds(10)],
                           _ event: @escaping @Sendable (FolderSendEvent) -> Void) async throws {
        let byPath = Dictionary(files.map { ($0.listed.path, $0) }, uniquingKeysWith: { a, _ in a })
        let kept = PlanKept(id: plan.plan.plan) { [self] in
            try await planPush(server: server, token: token, files: files.map(\.listed), panoramaMerge: when).plan
        }
        for pass in plan.passes {
            var queue = pass.filter { !done.contains($0.path) }.makeIterator()
            try await withThrowingTaskGroup(of: Void.self) { group in
                func next() {
                    guard let f = queue.next() else { return }
                    group.addTask { [self] in
                        guard let file = byPath[f.path] else { return event(.failed(path: f.path, why: "It is no longer in the folder.")) }
                        try await sendOne(file, piece: min(plan.plan.piece, Self.folderPiece), kept: kept, merge: when, folder: folder,
                                          server: server, token: token, patience: patience, event)
                    }
                }
                for _ in 0..<3 { next() }
                while try await group.next() != nil { next() }
            }
        }
    }

    private func sendOne(_ file: FolderFile, piece: Int64, kept: PlanKept, merge when: PanoramaMergeWhen, folder: URL, server: URL, token: String,
                         patience: [Duration], _ event: @escaping @Sendable (FolderSendEvent) -> Void) async throws {
        let path = file.listed.path
        // The card pulled out, and not this file alone: everything stops.
        func missing() throws {
            guard (try? folder.checkResourceIsReachable()) == true else { throw FolderSendError.gone }
            event(.failed(path: path, why: "It couldn’t be read."))
        }
        event(.reading(path: path))
        let url = file.url
        let sha: String
        do {
            sha = try await SlowRead.run { stopped in try SHA256Hasher.hex(file: url, stopped: stopped) }
        } catch let stop as CancellationError {
            throw stop
        } catch {
            return try missing()
        }
        var tried = 0, replanned = 0, again = false
        var standing: PushStanding?
        while true {
            // Whole there: said, even as the others are stopped.
            if standing?.done != true { try Task.checkCancellation() }
            do {
                if standing == nil {
                    let id = await kept.id
                    standing = try await startPush(server: server, token: token, plan: id, path: path, sha256: sha, merge: when)
                    if standing == nil {
                        guard replanned < 2 else { throw FolderSendError.lost("\(PanoramaSendError.planGone)") }
                        replanned += 1
                        try await kept.renew(from: id)
                        continue
                    }
                }
                guard let at = standing else { continue }
                event(.at(path: path, bytes: at.offset))
                if at.done || at.id == nil { return event(.sent(path: path, filed: at.path)) }
                let data: Data
                do {
                    let from = at.offset, count = Int(max(1 << 20, piece))
                    data = try await SlowRead.run { _ in try Self.read(url, at: from, count: count) }
                } catch {
                    return try missing()
                }
                guard !data.isEmpty else { return event(.failed(path: path, why: "It changed while it was sent.")) }
                // Nil: an upload the server no longer has, started again from what it kept.
                standing = try await sendPushPiece(server: server, token: token, id: at.id ?? "", offset: at.offset, data: data)
                tried = 0
            } catch let error as ServerError {
                try Task.checkCancellation()
                switch error {
                case .refused(401, _):
                    throw FolderSendError.lost(error.description)
                case .refused(422, let why):
                    // To a piece: damaged on its way, by its SHA-256, and once more from the start. To a file about to go: refused.
                    guard !again, standing != nil else { return event(.failed(path: path, why: why)) }
                    (again, standing) = (true, nil)
                case .refused(502...504, _), .unreachable:
                    guard tried < patience.count else { throw FolderSendError.lost(error.description) }
                    try await Task.sleep(for: patience[tried])
                    tried += 1
                    standing = nil
                case .refused, .notTonalite:
                    return event(.failed(path: path, why: error.description))
                }
            }
        }
    }
}

/// Reading a card or a drive: minutes for a large film, three at once, on threads of their own. Swift's workers, as many as
/// the phone has cores, are everything else's behind the screen too: a few held so and thumbnails, merges and the rest wait
/// (docs/DESIGN.md, what must not hold a Swift worker).
public enum SlowRead {
    /// Runs `body` on a thread of its own; `stopped` says, whenever it asks, that nobody waits for it any more.
    public static func run<T: Sendable>(_ body: @escaping @Sendable (_ stopped: () -> Bool) throws -> T) async throws -> T {
        let asked = Asked()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue(label: "send.read", qos: .utility).async { done.resume(with: Result { try body { asked.toStop } }) }
            }
        } onCancel: {
            asked.stop()
        }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var toStop: Bool { lock.withLock { stopped } }
        func stop() { lock.withLock { stopped = true } }
    }
}

/// The plan's name on the server, shared by the files going at once: made again once, by the first that finds it gone.
private actor PlanKept {
    private(set) var id: String
    private let make: @Sendable () async throws -> String
    private var making: Task<String, any Error>?

    init(id: String, make: @escaping @Sendable () async throws -> String) { (self.id, self.make) = (id, make) }

    func renew(from gone: String) async throws {
        guard id == gone else { return }
        if making == nil { making = Task { [make] in try await make() } }
        guard let task = making else { return }
        let result = await task.result
        making = nil
        let fresh = try result.get()
        if id == gone { id = fresh }
    }
}
