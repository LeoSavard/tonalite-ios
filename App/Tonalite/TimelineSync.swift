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
// - While the app is open, the server's event stream (tonality-editor docs/DEVICES.md, "The event stream"; the web's
//   timeline page listens the same way, web/src/lib/modules/video/timeline.ts `listen`) says as it happens that a
//   timeline changed: one whose `head` and `updated` are what the link holds is this iPhone's own save, or seen
//   already; another is fetched, brought in, or deleted here. A `reset` lists everything again. The stream closes in
//   the background and picks up from the last id heard, again after a second, two, four… up to a minute. The same
//   stream says a photo's history was written to (`edit`, the server's S-43): that goes to the editor open
//   (EditorModel's `hearServerEdit`), so the stream is open with the library grant alone, timelines synced or not;
//   and its `ready` is the moment the saves kept while the server couldn't be reached are sent again (EditSaveQueue).
// - Items and sounds keep their ids (Cut's `Project.Item.id`), so the server merges item by item; a clash is named
//   and settled by its path (Server's ServerTimelineConflict.swift, TimelineConflict.swift).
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
    /// The event stream is open.
    private(set) var listening = false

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
    /// Saves on their way, by timeline (one may start another); a change heard meanwhile waits for their answer.
    private var pushing: [String: Int] = [:]
    private var heard: [String: TimelineChange] = [:]
    /// Timelines being made on the server: one heard of meanwhile may be one of them, and waits.
    private var creating = 0
    private var heardUnlinked: Set<String> = []
    /// The app is in front: the stream is open while it is.
    private var active = false
    private var listener: Task<Void, Never>?
    private var listenerRun = 0
    /// The last event's id heard, to pick up from.
    private var lastEventID: String? {
        get { UserDefaults.standard.string(forKey: "TimelineSync.lastEventID") }
        set { UserDefaults.standard.set(newValue, forKey: "TimelineSync.lastEventID") }
    }

    struct CachedKey: Codable { var size: Int64; var modified: Double; var key: String }

    private init() {
        let documents = Storage.documents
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
    /// The stream's: it carries photo edits too, so it is open with the library grant alone (a `timeline` event on a
    /// server whose timelines aren't synced here finds no link and asks nothing).
    private var streamCredentials: (server: URL, token: String)? { YourServer.shared.hasLibrary ? YourServer.shared.credentials : nil }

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

    /// The timelines that use clip `key` and wait to be sent, sent now: before the clip's new grade is, since they were just
    /// given the one they show (`VideoLibrary.keepTimelines`), and the server gives it to those that weren't (its S-73). The
    /// other way round, both would change the same pieces.
    func sendWaiting(using key: String) async {
        guard enabled else { return }
        for p in VideoLibrary.shared.uses(key) where links[p.id]?.dirty == true {
            pushes[p.id]?.cancel()
            await push(p.id)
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

    /// The phone's timeline `id` sent: made on the server first if it has none. What the event stream said of it
    /// meanwhile is looked at once the answer is in.
    func push(_ id: String) async {
        pushing[id, default: 0] += 1
        await send(id)
        pushing[id, default: 1] -= 1
        guard pushing[id] == 0 else { return }
        pushing[id] = nil
        if let change = heard.removeValue(forKey: id) { await hear(change) }
        if creating == 0, !heardUnlinked.isEmpty {
            let waiting = heardUnlinked
            heardUnlinked = []
            let linked = Set(links.values.map(\.serverID))
            for serverID in waiting where !linked.contains(serverID) { await bringIn(serverID) }
        }
    }

    private func send(_ id: String) async {
        guard let (server, token) = credentials, let p = VideoLibrary.shared.project(id) else { return }
        do {
            if links[id] == nil {
                creating += 1
                defer { creating -= 1 }
                let made = try await client.createTimeline(server: server, token: token, name: p.name)
                guard case .object(let o) = made, case .string(let serverID)? = o["id"] else { throw ServerError.notTonalite }
                let read = try await client.timeline(server: server, token: token, id: serverID)
                var link = Link(serverID: serverID, head: read.state.head, copy: read.state.timeline, dirty: true)
                Self.remember(read.state, in: &link)
                links[id] = link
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
                Self.remember(state, in: &link)
                links[id] = link
                persist()
                return await send(id)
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
            await send(id)
        } catch {
            problems[id] = "\(error)"
        }
    }

    /// The server's answer to a save: its version; where it merged in changes made elsewhere, or gave an item or
    /// sound another id than the one sent, the timeline it kept here.
    private func adopt(_ state: ServerTimelineState, into link: inout Link, id: String, sent: JSONValue) {
        Self.remember(state, in: &link)
        if state.merged != nil || Self.entryIDs(state.timeline) != Self.entryIDs(sent) { apply(state.timeline, to: id, link: link) }
    }

    /// The version `state` is, its copy and its `updated`, as the link's last seen.
    private static func remember(_ state: ServerTimelineState, in link: inout Link) {
        link.head = state.head
        link.copy = state.timeline
        if case .object(let o) = state.timeline, case .number(let u)? = o["updated"] { link.updated = UInt64(u) }
    }

    /// The ids of a timeline's items, then of its sounds.
    private static func entryIDs(_ timeline: JSONValue) -> [String] {
        guard case .object(let top) = timeline else { return [] }
        return ["items", "audio"].flatMap { list -> [String] in
            guard case .array(let a)? = top[list] else { return [] }
            return a.map { if case .object(let o) = $0, case .string(let i)? = o["id"] { i } else { "" } }
        }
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
            // A version amended in place keeps its head and moves its `updated`: either one moved is a change.
            var seen = link
            Self.remember(read.state, in: &seen)
            guard seen.head != link.head || seen.updated != link.updated else { links[id] = link; persist(); return }
            if link.dirty { links[id] = link; return await push(id) }
            link = seen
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
            Self.remember(read.state, in: &link)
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
        let previews = Set(p.items.filter { $0.kind == .video }.map(\.key) + p.sounds.map(\.key) + p.overlays.filter { $0.kind == .video }.map(\.key)).filter {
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

    /// What clashed when two saves changed the same thing, settled: each path named in `theirs` takes the other
    /// device's value (a setting, an item's or sound's field by its id, an item whole or removed, the storyline's
    /// order: `ServerTimelineState.Conflict.choose`), the rest this iPhone's; the result saved over both as the next
    /// version.
    func resolve(_ id: String, theirs: Set<String>) async {
        guard let (server, token) = credentials, let conflict = conflicts[id], var link = links[id],
              let p = VideoLibrary.shared.project(id),
              let mine = try? ServerTimeline.shared(p, id: link.serverID, keys: link.keys, over: link.copy) else { return }
        let doc = ServerTimelineState.Conflict.choose(conflict.settings.filter { theirs.contains($0.path) }, in: mine)
        do {
            let answer = try await client.saveTimeline(server: server, token: token, id: link.serverID, timeline: doc, base: link.head, session: nil)
            guard case .saved(let state) = answer else { return await pull(id) }
            Self.remember(state, in: &link)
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
        // The pictures laid over it, by their files (take `pictures`).
        let pictures = missingHere.compactMap { library.picturePath($0) }.filter { !imported.onServer($0) }
        if !videos.isEmpty || !pictures.isEmpty { await imported.send((videos + pictures).sorted(), asked: false) }
    }

    /// What is missing from timeline `id` on the server, each with where it is and what gets it there.
    func missingClips(in id: String) -> [(name: String, how: String)] {
        guard let link = links[id], let p = VideoLibrary.shared.project(id) else { return [] }
        let missing = Set(link.missing)
        let library = VideoLibrary.shared
        var seen = Set<String>()
        var out: [(String, String)] = []
        let pictured = p.overlays.filter { $0.kind == .picture }.map { ($0.key, $0.from) } + p.items.filter { $0.kind == .picture }.map { ($0.key, $0.from) }
        for o in pictured.map({ (key: $0.0, from: $0.1) }) where missing.contains(o.key) && seen.insert(o.key).inserted {
            if library.pictures[o.key] != nil {
                out.append((library.pictureNames[o.key] ?? "A picture", "On this iPhone: it sends it on its own when your network rules allow."))
            } else {
                out.append((o.from?.name ?? "A picture", "On \(o.from?.device ?? "another device"): open Tonalité there, and it sends the picture when its network rules allow."))
            }
        }
        for (key, from) in p.items.filter({ $0.kind == .video }).map({ ($0.key, $0.from) }) + p.sounds.map({ ($0.key, $0.from) })
            + p.overlays.filter({ $0.kind == .video }).map({ ($0.key, $0.from) }) {
            guard seen.insert(key).inserted else { continue }
            let server = link.keys[key] ?? (ServerClips.isServer(key) ? ServerClips.serverKey(key) : nil)
            guard let server, missing.contains(server) else { continue }
            if let url = library.clips[key], !ServerClips.isServer(key) {
                let name = library.clip(key)?.name ?? url.lastPathComponent
                if TimelineOnServer.take(of: url) != nil {
                    out.append((name, "On this iPhone: it goes when your network rules allow, or now from Takes."))
                } else {
                    out.append((name, "On this iPhone, from Photos or Files: it goes when your network rules allow."))
                }
            } else if let from {
                out.append((from.name, "On \(from.device): open Tonalité there; the clip goes by its network rules, or from Takes."))
            } else {
                out.append(("A clip", "On another device: open Tonalité there to send it."))
            }
        }
        return out
    }

    // MARK: The event stream

    /// The app came to the front (the stream opens, where the server has one and sync is on) or went to the background
    /// (it closes).
    func setActive(_ on: Bool) {
        active = on
        if on { listen() } else { stopListening() }
    }

    /// The stream opened, unless it is already, or can't be.
    func listen() {
        guard active, listener == nil, streamCredentials != nil, YourServer.shared.events != nil else { return }
        listenerRun += 1
        let run = listenerRun
        listener = Task { [weak self] in
            await self?.runEvents()
            if self?.listenerRun == run { self?.listener = nil; self?.listening = false }
        }
    }

    func stopListening() {
        listener?.cancel()
        listener = nil
        listening = false
    }

    /// The stream, read until the app goes to the background: opened again after it ends or fails, a second later,
    /// then two, four… up to a minute, from the last id heard; not again where the server refuses this iPhone.
    private func runEvents() async {
        var delay = 1.0
        while !Task.isCancelled, active {
            guard let (server, token) = streamCredentials, let events = YourServer.shared.events else { return }
            do {
                listening = true
                for try await e in client.libraryEvents(server: server, token: token, path: events.path, since: lastEventID) {
                    delay = 1
                    if let id = e.id, id != lastEventID { lastEventID = id }
                    await handle(LibraryEvent(e))
                }
            } catch let error as ServerError {
                // Unpaired, no library grant, or no stream: listening again won't help until the server changes.
                if case .refused(let status, _) = error, [401, 403, 404].contains(status) { listening = false; return }
            } catch {}
            listening = false
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 60)
        }
    }

    private func handle(_ event: LibraryEvent) async {
        switch event {
        case .ready: EditSaveQueue.shared.retryAll()
        case .other: break
        case .timeline(let change): await hear(change)
        case .edit(let change): EditorModel.current?.hearServerEdit(change)
        case .reset: await syncAll()
        }
    }

    /// A timeline's new head, as the stream says it: this iPhone's own save, or one seen already, when its `head` and
    /// `updated` are what the link holds; else fetched, brought in, or deleted here (kept and sent again where it was
    /// changed here since).
    private func hear(_ change: TimelineChange) async {
        guard let (id, link) = links.first(where: { $0.value.serverID == change.id }) else {
            guard !change.deleted else { return }
            // Perhaps one of this iPhone's being made: looked at once it is.
            if creating > 0 { heardUnlinked.insert(change.id); return }
            return await bringIn(change.id)
        }
        // A save of this timeline on its way: its answer comes first.
        if pushing[id] != nil { heard[id] = change; return }
        if change.deleted {
            links[id] = nil
            persist()
            if link.dirty { await push(id) } else { VideoLibrary.shared.delete(id, fromServer: true) }
            return
        }
        if change.head == link.head && change.updated == link.updated { return }
        await pull(id)
    }

    // MARK: Keys

    /// The server's key of each clip of `p`, as it knows it or will.
    private func serverKeys(for p: Project, known: [String: String]) async -> [String: String] {
        var out: [String: String] = [:]
        for key in Set(p.items.filter { $0.kind == .video }.map(\.key) + p.sounds.map(\.key) + p.overlays.filter { $0.kind == .video }.map(\.key)) {
            if let k = await serverKey(key) ?? known[key] { out[key] = k }
        }
        // A picture's key is its content key: the server's own.
        for o in p.overlays where o.kind == .picture { out[o.key] = o.key }
        for it in p.items where it.kind == .picture { out[it.key] = it.key }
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
        Self.remember(state, in: &link)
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
