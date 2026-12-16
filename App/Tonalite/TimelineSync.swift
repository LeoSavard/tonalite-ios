// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Every timeline on your server, the same on every device (docs/TIMELINES-ON-SERVER.md, "One timeline on every
// device", step 5; the owner's call, 2026-12-16: every timeline shared). No web counterpart: the web edits the
// server's timelines in place (tonality-editor web/src/routes/videos/timelines).
//
// - Each timeline of the phone is linked to one of the server's (`Link`, kept in Documents/Projects/sync.json): the
//   server's id, the version last seen (`head`), the server's last copy, the keys sent.
// - A change made here is sent a moment later from the version last seen, in this run's editing session; the server
//   merges it with what changed elsewhere (the merged timeline comes back here), or keeps it apart with its conflict
//   (shown per setting, ConflictSheet below in the timeline's page), or, the version gone, takes it as the next.
// - On opening the app, coming back to it, and opening Videos, the server's timelines are listed: one changed
//   elsewhere comes in (unless changed here too, when it is sent and merged), one made elsewhere is added here, one
//   deleted elsewhere goes here too (kept and sent again if it was changed here since).
// - Keys: a clip goes as the server knows it, or will (`serverKey`): your server's clip by its key, a take's film as the
//   server's film of that take and size where it has one, else (as a video from Photos or Files) by its content
//   (`ClipKey`). Coming back, a key becomes the phone's (`localKey`): one sent from here, a take this phone holds (by
//   the clip's `from`), a video it holds (by content), else your server's clip, played from its preview.

import Cut
import Foundation
import Server

@MainActor
@Observable
final class TimelineSync {
    static let shared = TimelineSync()

    struct Link: Codable, Equatable {
        var serverID: String
        /// The version last seen.
        var head: String
        /// The server's copy as last seen, for the fields only it knows.
        var copy: JSONValue?
        /// Its `updated` as last seen, to tell a change elsewhere from the list.
        var updated: UInt64 = 0
        /// Changed here and not sent yet.
        var dirty = false
        /// The phone's key of each clip → the server's, as last sent.
        var keys: [String: String] = [:]
        /// The server's keys of clips it hasn't got.
        var missing: [String] = []
    }

    private(set) var links: [String: Link] = [:]
    /// A save kept apart on the server, by the phone's timeline id: the settings changed both ways.
    var conflicts: [String: ServerTimelineState.Conflict] = [:]
    /// What the last sync of a timeline said, by its id, where it failed.
    private(set) var problems: [String: String] = [:]
    private(set) var syncing = false

    private let client = ServerClient()
    private let file: URL
    /// One editing session a timeline a run of the app, so a run of trims is one version on the server.
    private var sessions: [String: String] = [:]
    private var pushes: [String: Task<Void, Never>] = [:]
    /// Content keys of the phone's files, by path, with the size and date they were read at.
    private var contentKeys: [String: CachedKey] = [:]
    private let keysFile: URL
    /// A take's films on the server, by take, for one pass.
    private var takeFilms: [String: [ClipOnServer]] = [:]

    struct CachedKey: Codable { var size: Int64; var modified: Double; var key: String }

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        file = documents.appendingPathComponent("Projects/sync.json")
        keysFile = documents.appendingPathComponent("Clips/content-keys.json")
        links = (try? JSONDecoder().decode([String: Link].self, from: Data(contentsOf: file))) ?? [:]
        contentKeys = (try? JSONDecoder().decode([String: CachedKey].self, from: Data(contentsOf: keysFile))) ?? [:]
    }

    /// Paired with a server that keeps timelines and lets this device into its library.
    var enabled: Bool {
        #if DEBUG
        // The crawl's pairing (`-TonaliteDevice`) syncs only when its test asks (`-TonaliteSync YES`): a crawl must
        // never send the simulator's timelines to a real server by the way.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "TonaliteDevice") != nil, !defaults.bool(forKey: "TonaliteSync") { return false }
        #endif
        return YourServer.shared.exportsTimelines && YourServer.shared.hasLibrary
    }

    private var credentials: (server: URL, token: String)? { enabled ? YourServer.shared.credentials : nil }

    private func persist() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(links).write(to: file, options: .atomic)
    }

    // MARK: From the library

    /// A timeline saved here (VideoLibrary.save): sent a moment after the last of a run of changes.
    func changed(_ id: String) {
        guard enabled else { return }
        if links[id] != nil { links[id]?.dirty = true; persist() }
        pushes[id]?.cancel()
        pushes[id] = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await push(id)
        }
    }

    /// A timeline deleted here: deleted on the server too.
    func deleted(_ id: String) {
        pushes[id]?.cancel()
        guard let link = links.removeValue(forKey: id) else { return }
        persist()
        guard let (server, token) = credentials else { return }
        Task { try? await client.deleteTimeline(server: server, token: token, id: link.serverID) }
    }

    // MARK: Sending

    /// The phone's timeline `id` sent: made on the server first if it has none.
    func push(_ id: String) async {
        guard let (server, token) = credentials, let p = VideoLibrary.shared.project(id) else { return }
        do {
            if links[id] == nil {
                let made = try await client.createTimeline(server: server, token: token, name: p.name)
                guard case .object(let o) = made, case .string(let serverID)? = o["id"] else { throw ServerError.notTonalite }
                let read = try await client.timeline(server: server, token: token, id: serverID)
                links[id] = Link(serverID: serverID, head: read.state.head, copy: read.state.timeline, dirty: true)
            }
            guard var link = links[id] else { return }
            let keys = await serverKeys(for: p, known: link.keys)
            let doc = try ServerTimeline.shared(p, id: link.serverID, keys: keys, over: link.copy)
            let session = sessions[id] ?? String(UUID().uuidString.prefix(12))
            sessions[id] = session
            let answer = try await client.saveTimeline(server: server, token: token, id: link.serverID, timeline: doc, base: link.head, session: session)
            switch answer {
            case .saved(let state):
                link.keys = keys
                adopt(state, into: &link, id: id, sent: doc)
                if let conflict = state.conflict { conflicts[id] = conflict }
            case .stale(let state):
                // The version it was made from is gone: this one goes as the next, over the server's.
                link.head = state.head
                link.copy = state.timeline
                links[id] = link
                persist()
                return await push(id)
            }
            link.dirty = false
            links[id] = link
            problems[id] = nil
            persist()
            await refreshMissing(id)
        } catch ServerError.refused(404, _) {
            // Deleted on the server since: made there again.
            links[id] = nil
            persist()
            await push(id)
        } catch {
            problems[id] = "\(error)"
        }
    }

    /// The server's answer to a save: its version; where it merged in changes made elsewhere, the merged timeline here.
    private func adopt(_ state: ServerTimelineState, into link: inout Link, id: String, sent: JSONValue) {
        link.head = state.head
        link.copy = state.timeline
        if case .object(let o) = state.timeline, case .number(let u)? = o["updated"] { link.updated = UInt64(u) }
        if state.merged != nil { apply(state.timeline, to: id, link: link) }
    }

    // MARK: Bringing in

    /// Every timeline, both ways: what changed or was made or deleted elsewhere comes here, what changed here goes.
    func syncAll() async {
        guard let (server, token) = credentials, !syncing else { return }
        syncing = true
        defer { syncing = false }
        takeFilms = [:]
        let library = VideoLibrary.shared
        await library.load()
        guard let list = try? await client.timelines(server: server, token: token) else { return }
        let onServer = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        // Here: sent, brought in, or gone.
        for p in library.projects {
            guard let link = links[p.id] else { await push(p.id); continue }
            if let summary = onServer[link.serverID] {
                if link.dirty { await push(p.id) } else if summary.updated != link.updated { await pull(p.id) } else { await refreshMissing(p.id) }
            } else if link.dirty {
                links[p.id] = nil
                await push(p.id)
            } else {
                // Deleted elsewhere.
                links[p.id] = nil
                persist()
                library.delete(p.id, fromServer: true)
            }
        }
        // Made elsewhere.
        let linked = Set(links.values.map(\.serverID))
        for summary in list where !linked.contains(summary.id) {
            await bringIn(summary.id)
        }
    }

    /// The server's copy of timeline `id`, brought here if it moved on.
    func pull(_ id: String) async {
        guard let (server, token) = credentials, var link = links[id] else { return }
        do {
            let read = try await client.timeline(server: server, token: token, id: link.serverID)
            link.missing = read.missing
            guard read.state.head != link.head else { links[id] = link; persist(); return }
            if link.dirty { links[id] = link; return await push(id) }
            link.head = read.state.head
            link.copy = read.state.timeline
            if case .object(let o) = read.state.timeline, case .number(let u)? = o["updated"] { link.updated = UInt64(u) }
            links[id] = link
            persist()
            apply(read.state.timeline, to: id, link: link)
        } catch ServerError.refused(404, _) {
            links[id] = nil
            persist()
        } catch {
            problems[id] = "\(error)"
        }
    }

    /// A timeline made elsewhere, added here under the server's id.
    private func bringIn(_ serverID: String) async {
        guard let (server, token) = credentials, Project.isID(serverID), VideoLibrary.shared.project(serverID) == nil else { return }
        do {
            let read = try await client.timeline(server: server, token: token, id: serverID)
            var link = Link(serverID: serverID, head: read.state.head, copy: read.state.timeline)
            if case .object(let o) = read.state.timeline, case .number(let u)? = o["updated"] { link.updated = UInt64(u) }
            link.missing = read.missing
            links[serverID] = link
            persist()
            apply(read.state.timeline, to: serverID, link: link)
        } catch {
            problems[serverID] = "\(error)"
        }
    }

    /// The server's timeline as the phone keeps it, saved here without being sent back; your server's clips it uses
    /// that this iPhone hasn't opened yet are fetched on their previews.
    private func apply(_ timeline: JSONValue, to id: String, link: Link) {
        let reverse = Dictionary(link.keys.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        guard var p = try? ServerTimeline.local(timeline, id: id, local: { key, from in self.localKey(key, from: from, sent: reverse) }) else { return }
        if let here = VideoLibrary.shared.project(id) { p.encoding = here.encoding }
        VideoLibrary.shared.save(p, fromServer: true)
        let missing = Set(link.missing)
        let previews = Set(p.items.map(\.key) + p.sounds.map(\.key)).filter {
            ServerClips.isServer($0) && VideoLibrary.shared.clips[$0] == nil && !missing.contains(ServerClips.serverKey($0))
        }
        if !previews.isEmpty { Task { await fetchPreviews(previews) } }
    }

    /// Your server's clips, on their previews, kept here (ServerClips).
    private func fetchPreviews(_ keys: Set<String>) async {
        guard let (server, token) = credentials else { return }
        for key in keys {
            guard let state = try? await client.clip(server: server, token: token, key: ServerClips.serverKey(key)) else { continue }
            _ = try? await ServerClips.shared.open(state.clip) { _, _ in }
        }
        await VideoLibrary.shared.rescan()
    }

    /// The settings two saves changed both ways, settled: each named in `theirs` takes the other device's value, the
    /// rest this iPhone's; the result saved over both as the next version.
    func resolve(_ id: String, theirs: Set<String>) async {
        guard let (server, token) = credentials, let conflict = conflicts[id], var link = links[id],
              let p = VideoLibrary.shared.project(id),
              case .object(var top)? = try? ServerTimeline.shared(p, id: link.serverID, keys: link.keys, over: link.copy) else { return }
        for s in conflict.settings where theirs.contains(s.path) {
            let v = s.theirs ?? .null
            switch s.path {
            case "size":
                if case .object(let o) = v { top["width"] = o["width"]; top["height"] = o["height"] }
            case "rate":
                if case .object(let o) = v { top["fps_num"] = o["fps_num"]; top["fps_den"] = o["fps_den"] }
            default:
                top[s.path] = v == .null ? nil : v
            }
        }
        do {
            let answer = try await client.saveTimeline(server: server, token: token, id: link.serverID, timeline: .object(top), base: link.head, session: nil)
            guard case .saved(let state) = answer else { return await pull(id) }
            link.head = state.head
            link.copy = state.timeline
            link.dirty = false
            links[id] = link
            conflicts[id] = state.conflict
            persist()
            apply(state.timeline, to: id, link: link)
        } catch {
            problems[id] = "\(error)"
        }
    }

    private func refreshMissing(_ id: String) async {
        guard let (server, token) = credentials, var link = links[id],
              let read = try? await client.timeline(server: server, token: token, id: link.serverID) else { return }
        link.missing = read.missing
        links[id] = link
        persist()
        await sendMissing(id)
    }

    /// The takes and the videos brought in from Photos or Files of this iPhone's that a timeline needs and the server
    /// hasn't got, queued to send by the person's network rules (Takes' automatic send; ImportedFootage): the device
    /// that holds a missing clip sends it.
    private func sendMissing(_ id: String) async {
        let library = VideoLibrary.shared, takes = TakesModel.shared, imported = ImportedFootage.shared
        var queued = Set<String>()
        let missingHere = missing(in: id)
        let toSend: [TakesModel.Take] = missingHere.compactMap { key in
            guard let url = library.clips[key], let take = TimelineOnServer.take(of: url), !takes.onServer(take),
                  queued.insert(take.id).inserted else { return nil }
            return take
        }
        if !toSend.isEmpty { await takes.send(toSend, asked: false) }
        let videos = missingHere.filter { ImportedFootage.isImported($0) && library.clips[$0] != nil && !imported.onServer($0) }
        if !videos.isEmpty { await imported.send(videos.sorted(), asked: false) }
    }

    /// What is missing from timeline `id` on the server, each with where it is and what gets it there.
    func missingClips(in id: String) -> [(name: String, how: String)] {
        guard let link = links[id], let p = VideoLibrary.shared.project(id) else { return [] }
        let missing = Set(link.missing)
        let library = VideoLibrary.shared
        var seen = Set<String>()
        var out: [(String, String)] = []
        for (key, from) in p.items.map({ ($0.key, $0.from) }) + p.sounds.map({ ($0.key, $0.from) }) {
            guard seen.insert(key).inserted else { continue }
            let server = link.keys[key] ?? (ServerClips.isServer(key) ? ServerClips.serverKey(key) : nil)
            guard let server, missing.contains(server) else { continue }
            if let url = library.clips[key], !ServerClips.isServer(key) {
                let name = library.clip(key)?.name ?? url.lastPathComponent
                if TimelineOnServer.take(of: url) != nil {
                    out.append((name, "On this iPhone: it sends the take on its own when your network rules allow (Takes, Send, to send it now)."))
                } else {
                    out.append((name, "On this iPhone, from Photos or Files: it sends it on its own when your network rules allow."))
                }
            } else if let from {
                out.append((from.name, "On \(from.device): open Tonalité there. It sends the clip on its own when its network rules allow (Takes, Send, to send it now)."))
            } else {
                out.append(("A clip", "On another device: open Tonalité there to send it."))
            }
        }
        return out
    }

    // MARK: Keys

    /// The server's key of each clip of `p`, as it knows it or will.
    private func serverKeys(for p: Project, known: [String: String]) async -> [String: String] {
        var out: [String: String] = [:]
        for key in Set(p.items.map(\.key) + p.sounds.map(\.key)) {
            if let k = await serverKey(key) ?? known[key] { out[key] = k }
        }
        return out
    }

    /// A clip of the phone's, by the key the server knows it by or will: your server's clip by its own; a take's film
    /// as the server's film of that take and size where it has one; else the file's content key.
    func serverKey(_ key: String) async -> String? {
        if ServerClips.isServer(key) { return ServerClips.serverKey(key) }
        guard let url = VideoLibrary.shared.clips[key] else { return nil }
        if let take = TimelineOnServer.take(of: url), TakesModel.shared.onServer(take), let (server, token) = credentials {
            if takeFilms[take.id] == nil {
                takeFilms[take.id] = (try? await client.takeClips(server: server, token: token, day: take.footage.day, take: take.footage.take).clips) ?? []
            }
            if let k = TimelineOnServer.serverFilm(for: url.lastPathComponent, in: takeFilms[take.id] ?? []) { return k }
        }
        return await contentKey(url)
    }

    /// The server's `key` as the phone's: one sent from here; a take this phone holds (by where the clip came from);
    /// a video it holds (by content); else your server's clip, played from its preview.
    private func localKey(_ key: String, from: Project.Source?, sent: [String: String]) -> String {
        let library = VideoLibrary.shared
        if let k = sent[key], library.clips[k] != nil { return k }
        if let ref = from?.take,
           let take = TakesModel.shared.takes.first(where: { $0.footage.day == ref.day && $0.footage.take == ref.take }) {
            let names = ref.size == "half" ? ["developed-half.mov", "developed-half-server.mov", "developed-half-server.mp4"]
                : ["developed.mov", "opengate.mov", "developed-server.mov", "developed-server.mp4"]
            for name in names {
                let url = take.folder.appendingPathComponent(name).standardizedFileURL
                if let k = library.clips.first(where: { $0.value.standardizedFileURL == url })?.key { return k }
            }
        }
        if let path = contentKeys.first(where: { $0.value.key == key })?.key,
           let k = library.clips.first(where: { $0.value.path == path })?.key { return k }
        return ServerClips.localKey(key)
    }

    /// The content key of a file of the phone's, read once per size and date.
    private func contentKey(_ url: URL) async -> String? {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(v?.fileSize ?? -1), modified = v?.contentModificationDate?.timeIntervalSince1970 ?? 0
        if let c = contentKeys[url.path], c.size == size, c.modified == modified { return c.key }
        guard let key = try? await Task.detached(priority: .utility, operation: { try ClipKey.of(file: url) }).value else { return nil }
        contentKeys[url.path] = CachedKey(size: size, modified: modified, key: key)
        try? FileManager.default.createDirectory(at: keysFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(contentKeys).write(to: keysFile, options: .atomic)
        return key
    }

    // MARK: Versions

    struct NotShared: Error, CustomStringConvertible { var description: String { "This timeline isn’t on your server yet." } }

    /// Timeline `id`'s versions on the server, oldest first, and the current one.
    func versions(_ id: String) async throws -> (head: String, versions: [ServerTimelineVersion]) {
        guard let (server, token) = credentials, let link = links[id] else { throw NotShared() }
        return try await client.timelineHistory(server: server, token: token, id: link.serverID)
    }

    /// Version `version` made current again, and brought here.
    func restore(_ id: String, version: String) async throws {
        guard let (server, token) = credentials, var link = links[id] else { throw NotShared() }
        let state = try await client.checkoutTimeline(server: server, token: token, id: link.serverID, node: version)
        link.head = state.head
        link.copy = state.timeline
        link.dirty = false
        links[id] = link
        persist()
        apply(state.timeline, to: id, link: link)
    }

    /// Version `version` named (empty: unnamed).
    func label(_ id: String, version: String, _ name: String) async throws {
        guard let (server, token) = credentials, let link = links[id] else { throw NotShared() }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        try await client.labelTimelineVersion(server: server, token: token, id: link.serverID, node: version, label: trimmed.isEmpty ? nil : trimmed)
    }

    // MARK: For the timeline's page

    /// The clips of timeline `id` the server hasn't got, by the phone's key.
    func missing(in id: String) -> Set<String> {
        guard let link = links[id] else { return [] }
        let missing = Set(link.missing)
        return Set(link.keys.filter { missing.contains($0.value) }.map(\.key))
    }

    /// One line for the timeline's page.
    func line(for id: String) -> String? {
        guard enabled else { return nil }
        if let problem = problems[id] { return "Not saved on your server: \(problem)" }
        guard let link = links[id] else { return "Being saved on your server…" }
        if link.dirty { return "Being saved on your server…" }
        let n = missing(in: id).count + Set(link.missing).subtracting(link.keys.values).count
        return n == 0 ? "On your server" : "On your server · \(n) \(n == 1 ? "clip" : "clips") not there yet"
    }
}
