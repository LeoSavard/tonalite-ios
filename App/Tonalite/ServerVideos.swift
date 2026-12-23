// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode for video: your server's clips, browsed and edited from the phone on their proxies (tonality-editor,
// docs/DEVICES.md "Library mode"; the web's Videos page, web/src/routes/videos/+page.svelte with
// web/src/lib/modules/video/ClipBrowser.svelte and video.ts, and a clip's page, web/src/routes/videos/[key]/+page.svelte).
// A clip opened here is its proxy, brought into the phone's cache as a file: the clip editor, the steadying's measure
// and a timeline's export read a film from a file (an `AVAssetReader` reads no film over the network, and a
// composition of a remote film is not reliable), so the proxy is downloaded once with the bearer header rather than
// streamed by ranges. Its edit is the server's: read with the clip, saved back a moment after each change
// (TonaliteKit's `Server/LibraryVideo.swift`, `ServerClipDocument`).

import AVFoundation
import Cut
import Server
import SwiftUI
import VideoToolbox

/// The server's clips opened on this phone: each one's proxy in the cache, what the server said of it, and its edit
/// there kept in step.
@MainActor
@Observable
final class ServerClips {
    static let shared = ServerClips()

    /// A server clip's key in the phone's video library: this, the server's key, `.mp4`.
    nonisolated static let keyPrefix = "Server/"
    nonisolated static func isServer(_ key: String) -> Bool { key.hasPrefix(keyPrefix) }
    nonisolated static func localKey(_ serverKey: String) -> String { keyPrefix + serverKey + ".mp4" }
    nonisolated static func serverKey(_ key: String) -> String {
        String(key.dropFirst(keyPrefix.count).dropLast(4))
    }

    struct Entry: Codable {
        var clip: ServerClip
        /// The proxy is upright already (Immich's encode); the server's own is as stored.
        var proxyUpright: Bool
        var opened: Date
        /// The clip's edit as the server holds it, whole: saves are written over it.
        var document = ServerClipDocument()
        /// The grade as it stands on the server (a still's edit, where it is made on one).
        var resolved: ServerEdit?
        /// A change made here the server doesn't have yet.
        var unsaved = false
    }

    enum Saving: Equatable {
        case saving
        case failed(String)
    }

    private(set) var entries: [String: Entry] = [:]
    /// Where each clip's save stands, by local key; none is saved.
    private(set) var saving: [String: Saving] = [:]

    private let folder: URL
    private let client = ServerClient()
    private var pending: [String: Task<Void, Never>] = [:]

    private init() {
        folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Server clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    private var index: URL { folder.appendingPathComponent("index.json") }
    private func file(_ serverKey: String) -> URL { folder.appendingPathComponent(serverKey + ".mp4") }
    private func keep() { try? JSONEncoder().encode(entries).write(to: index, options: .atomic) }

    /// The clips whose proxy is on this phone, as the video library lists them.
    var footage: [Footage] {
        entries.compactMap { key, e in
            let url = file(key)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return Footage(key: Self.localKey(key), url: url, name: e.clip.name, duration: e.clip.duration, date: e.opened,
                           soundOnly: e.clip.soundOnly)
        }
    }

    /// Quarter turns clockwise each proxy is shown with, by local key.
    var turns: [String: Int] {
        Dictionary(uniqueKeysWithValues: entries.map { key, e in
            (Self.localKey(key), e.document.shownTurns(clip: e.clip, proxyUpright: e.proxyUpright))
        })
    }

    func entry(_ localKey: String) -> Entry? { entries[Self.serverKey(localKey)] }

    /// What the server's edit holds that the clip editor has no control for, as sentences.
    func kept(_ localKey: String) -> [String] {
        guard let e = entry(localKey) else { return [] }
        return e.document.kept(resolved: e.resolved, proxyTurns: ServerClipDocument.proxyTurns(clip: e.clip, proxyUpright: e.proxyUpright))
    }

    /// The server's still the grade is made on, if it is: a photo there, opened in the photo editor in library mode.
    func still(_ localKey: String) -> (key: String, name: String)? {
        guard let e = entry(localKey), let still = e.document.still else { return nil }
        return (still, "\((e.clip.name as NSString).deletingPathExtension) still")
    }

    // MARK: Opening

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Opens a clip: its proxy asked for and waited on, brought into the cache, and its edit read. `says` is told
    /// where it stands, and how far (0…1) where that is known. Returns its key in the video library.
    func open(_ clip: ServerClip, says: @escaping @MainActor (String, Double?) -> Void) async throws -> String {
        guard let (server, token) = YourServer.shared.credentials else {
            throw Failure(description: "Pair a server first (Settings → Your server).")
        }
        says("Asking your server", nil)
        var state = try await client.askProxy(server: server, token: token, key: clip.key)
        while state.state == .queued || state.state == .making {
            says(state.state == .queued ? "Waiting for its preview to be made" : "Your server is making its preview", state.progress)
            try await Task.sleep(for: .seconds(1))
            state = try await client.askProxy(server: server, token: token, key: clip.key)
        }
        switch state.state {
        case .failed: throw Failure(description: "Your server couldn’t make this clip’s preview: \(state.why ?? "it didn’t say why").")
        case .none: throw Failure(description: "This clip can’t have a preview yet: \(state.why ?? "your server didn’t say why").")
        default: break
        }
        let url = file(clip.key)
        if !FileManager.default.fileExists(atPath: url.path) {
            says("Bringing its preview in", 0)
            try await Self.download(client.proxyFileRequest(server: server, token: token, key: clip.key), to: url) { done in
                says("Bringing its preview in", done)
            }
            if let why = await Self.unplayable(url) {
                try? FileManager.default.removeItem(at: url)
                throw Failure(description: why)
            }
        }
        var entry = entries[clip.key] ?? Entry(clip: clip, proxyUpright: state.upright, opened: .now)
        (entry.clip, entry.proxyUpright, entry.opened) = (clip, state.upright, .now)
        entries[clip.key] = entry
        keep()
        let key = Self.localKey(clip.key)
        await refresh(key)
        await VideoLibrary.shared.rescan()
        return key
    }

    /// Why this iPhone can't play the film at `url`, if it can't. The server's own proxy is AV1, which AVFoundation
    /// decodes only in hardware (iPhone 15 Pro and later); Immich's encode plays everywhere.
    private nonisolated static func unplayable(_ url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let format = try? await track.load(.formatDescriptions).first
        else { return "The preview your server sent is not a film this iPhone can read." }
        if format.mediaSubType.rawValue == kCMVideoCodecType_AV1, !VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) {
            return "This clip’s preview is AV1, which this iPhone can’t play (iPhone 15 Pro and later can). Clips your server’s Immich has encoded play on every iPhone."
        }
        if (try? await asset.load(.isPlayable)) == false { return "This iPhone can’t play the preview your server sent." }
        return nil
    }

    /// A file fetched into `url`, its progress told on the way; a refusal is the server's sentence.
    private nonisolated static func download(_ request: URLRequest, to url: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        final class Box: @unchecked Sendable {
            var task: URLSessionDownloadTask?
            var watch: NSKeyValueObservation?
        }
        let box = Box()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let task = URLSession.shared.downloadTask(with: request) { tmp, response, error in
                    box.watch = nil
                    if let error {
                        return done.resume(throwing: error is CancellationError || (error as? URLError)?.code == .cancelled
                                           ? CancellationError() : ServerError.unreachable(error.localizedDescription))
                    }
                    guard let tmp, let http = response as? HTTPURLResponse else { return done.resume(throwing: ServerError.notTonalite) }
                    guard (200..<300).contains(http.statusCode) else {
                        let text = (try? String(contentsOf: tmp, encoding: .utf8))?.prefix(300).trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let sentence = !text.isEmpty && !text.hasPrefix("<") && !text.hasPrefix("{")
                        return done.resume(throwing: ServerError.refused(status: http.statusCode, message: sentence ? text : "Your server answered \(http.statusCode) for the preview."))
                    }
                    do {
                        try? FileManager.default.removeItem(at: url)
                        try FileManager.default.moveItem(at: tmp, to: url)
                        done.resume()
                    } catch {
                        done.resume(throwing: error)
                    }
                }
                box.task = task
                box.watch = task.progress.observe(\.fractionCompleted) { p, _ in
                    let f = p.fractionCompleted
                    Task { @MainActor in progress(f) }
                }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    // MARK: The edit

    /// The clip's edit read from the server and taken as the phone's; a change made here the server doesn't have yet
    /// is sent instead.
    func refresh(_ localKey: String) async {
        let key = Self.serverKey(localKey)
        guard var entry = entries[key], let (server, token) = YourServer.shared.credentials else { return }
        if entry.unsaved { return await save(localKey) }
        do {
            let state = try await client.clip(server: server, token: token, key: key)
            // The phone's own still stays the grade's source while the grade is the one last seen here.
            let mine = VideoLibrary.shared.edit(localKey)
            let localStill = mine.gradeFrom.flatMap { from in
                !from.hasPrefix("server") && state.edit.tree["grade"] == entry.document.tree["grade"] ? from : nil
            }
            (entry.clip, entry.document, entry.resolved) = (state.clip, state.edit, state.grade)
            entries[key] = entry
            keep()
            let turns = ServerClipDocument.proxyTurns(clip: entry.clip, proxyUpright: entry.proxyUpright)
            VideoLibrary.shared.adopt(localKey, state.edit.clipEdit(resolved: state.grade, localStill: localStill, proxyTurns: turns))
            saving[localKey] = nil
        } catch {
            saving[localKey] = .failed(ServerError.librarySentence(error))
        }
    }

    /// The clip's edit changed on the phone: sent to the server in a moment, once the changes pause.
    func changed(_ localKey: String) {
        let key = Self.serverKey(localKey)
        guard entries[key] != nil else { return }
        entries[key]?.unsaved = true
        keep()
        saving[localKey] = .saving
        pending[localKey]?.cancel()
        pending[localKey] = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await save(localKey)
        }
    }

    /// The phone's edit written over the server's and kept there.
    func save(_ localKey: String) async {
        let key = Self.serverKey(localKey)
        guard let entry = entries[key] else { return }
        guard let (server, token) = YourServer.shared.credentials else {
            saving[localKey] = .failed("Pair a server first (Settings → Your server).")
            return
        }
        saving[localKey] = .saving
        let mine = VideoLibrary.shared.edit(localKey)
        let turns = ServerClipDocument.proxyTurns(clip: entry.clip, proxyUpright: entry.proxyUpright)
        do {
            let kept = try await client.saveClip(server: server, token: token, key: key, edit: entry.document.applying(mine, proxyTurns: turns))
            entries[key]?.document = kept
            if kept.still == nil { entries[key]?.resolved = kept.grade }
            // Changed again while this was on its way: that save follows.
            if VideoLibrary.shared.edit(localKey) == mine {
                entries[key]?.unsaved = false
                saving[localKey] = nil
            }
            keep()
        } catch {
            saving[localKey] = .failed(ServerError.librarySentence(error))
        }
    }

    /// The clip's proxy taken off this phone; the clip and its edit stay on the server.
    func remove(_ localKey: String) {
        let key = Self.serverKey(localKey)
        pending[localKey]?.cancel()
        try? FileManager.default.removeItem(at: file(key))
        entries[key] = nil
        saving[localKey] = nil
        keep()
        VideoLibrary.shared.forget(localKey)
    }
}

// MARK: - Browsing

/// A clip being opened from the browser: which, where it stands, and what went wrong.
@MainActor
@Observable
final class ServerClipOpener {
    var opening: String?
    var line = ""
    var done: Double?
    var failure: String?
    private var task: Task<Void, Never>?

    func open(_ clip: ServerClip, then opened: @escaping (String) -> Void) {
        guard opening == nil else { return }
        opening = clip.key
        (line, done) = ("Asking your server", nil)
        task = Task {
            defer { opening = nil }
            do {
                let key = try await ServerClips.shared.open(clip) { line, done in (self.line, self.done) = (line, done) }
                opened(key)
            } catch is CancellationError {
            } catch {
                failure = ServerError.librarySentence(error)
            }
        }
    }

    func cancel() { task?.cancel() }
}

/// Your server's videos: its clips, the latest first, searched by name, folder or camera and filtered by their tags, and
/// its folders of footage. A tap opens a clip on its preview. The tags are the web's (ClipBrowser.svelte): each value
/// with its count, the chosen one chosen again to turn it off; typed, a tag's value is offered
/// as a suggestion (the owner's note, 2026-12-16: typing "4K" or "portrait" found nothing, the text search reading
/// only paths and cameras).
struct ServerVideoBrowser: View {
    /// A clip opened: its key in the phone's video library.
    let opened: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    /// The tags chosen: a tag's name → its value.
    @State private var asked: [String: String] = [:]
    @State private var facets: [String: [ServerClipPage.Facet]] = [:]
    /// The tags of the list before any text was typed: what the suggestions offer, since a text no clip's path or camera
    /// holds ("portrait") leaves the list, and its tags, empty.
    @State private var untyped: [String: [ServerClipPage.Facet]] = [:]
    @State private var known = 0
    @State private var clips: [ServerClip] = []
    @State private var total: Int?
    @State private var scanning = false
    @State private var roots: [ServerFolderRoot] = []
    @State private var failure: String?
    @State private var loadingMore = false
    @State private var opener = ServerClipOpener()

    private let client = ServerClient()
    private static let page = 60
    /// The server's tags, in the web's order and words (video.ts `TAG_NAMES`).
    static let tags: [(id: String, label: String)] = [
        ("make", "Make"), ("model", "Camera"), ("orientation", "Orientation"), ("resolution", "Resolution"),
        ("rate", "Frame rate"), ("length", "Length"), ("colour", "Colour"), ("year", "Year"),
    ]

    /// What the list is asked for: the text and the tags.
    private struct Query: Equatable {
        let text: String
        let tags: [String: String]
    }

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Text(failure).foregroundStyle(Color.warning).accessibilityIdentifier("server.videos.failure")
                }
                if !roots.isEmpty, search.isEmpty, asked.isEmpty {
                    Section("Folders") {
                        ForEach(roots) { root in
                            NavigationLink(value: ServerBrowser.Place(root: root, dir: "")) {
                                Label(root.name, systemImage: "folder")
                            }
                            .accessibilityIdentifier("server.videos.root.\(root.name)")
                        }
                    }
                }
                if !facets.isEmpty { tagRows }
                Section {
                    if let total {
                        if clips.isEmpty {
                            Text(search.isEmpty && asked.isEmpty
                                 ? (scanning ? "Your server is still reading its films." : "No clip known yet: open a folder, and its films are read.")
                                 : search.isEmpty ? "No clip has these tags." : "No clip answers “\(search)”.")
                                .foregroundStyle(Color.fg2)
                        }
                        ForEach(Array(clips.enumerated()), id: \.element.id) { i, clip in
                            ServerClipRow(clip: clip, opener: opener, client: client) { open(clip) }
                                .accessibilityIdentifier("server.videos.clip.\(i)")
                                .onAppear { if i == clips.count - 1, clips.count < total { Task { await more() } } }
                        }
                        if loadingMore { ProgressView().accessibilityLabel("Asking your server for more") }
                    } else if failure == nil {
                        ProgressView().accessibilityLabel("Asking your server")
                    }
                } header: {
                    Text(total.map {
                        "\($0.formatted()) clip\($0 == 1 ? "" : "s")"
                            + (search.isEmpty && asked.isEmpty ? "" : " with these, of the \(known.formatted()) known")
                            + (scanning ? " so far" : "")
                    } ?? "Clips")
                } footer: {
                    Text("A clip opens on a preview your server makes of it, kept on this iPhone while there is room. Its edit is kept on your server.")
                }
            }
            .searchable(text: $search, prompt: "Name, folder or camera")
            .searchSuggestions {
                ForEach(suggestions, id: \.id) { s in
                    Button {
                        choose(s.tag, s.value)
                        search = ""
                    } label: {
                        Label("\(s.label): \(s.value)", systemImage: "tag")
                    }
                    .accessibilityHint("Shows the clips with this tag")
                }
            }
            .navigationTitle("Your server’s videos")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ServerBrowser.Place.self) { place in
                ServerVideoFolderView(place: place, client: client, opener: opener) { open($0) }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { opener.cancel(); dismiss() } } }
            .alert("Can’t open the clip", isPresented: Binding(get: { opener.failure != nil }, set: { if !$0 { opener.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(opener.failure ?? "") }
            .task(id: Query(text: search, tags: asked)) {
                // A moment for the typing to pause.
                if !search.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
                guard !Task.isCancelled else { return }
                await load()
            }
        }
        .tint(Color.pick)
    }

    /// A row of chips a tag with more than one value (or one chosen), as the web's: the twelve commonest, and the one
    /// chosen wherever it ranks.
    /// The tags in one row of menus, so the clips stay in view: each tag's values with their counts, the chosen one
    /// ticked and chosen again to turn it off; a chosen tag shows its value on its chip. (The web lays a row of chips
    /// out a tag; on a phone the eight rows took the screen.)
    private var tagRows: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Self.tags, id: \.id) { tag in tagMenu(tag.id, tag.label) }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .edgeShade(.horizontal, over: Color.ground)
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tags")
    }

    @ViewBuilder
    private func tagMenu(_ id: String, _ label: String) -> some View {
        let values = facets[id] ?? []
        let chosen = asked[id]
        if values.count > 1 || chosen != nil {
            Menu {
                ForEach(values.prefix(30), id: \.value) { v in
                    Button { choose(id, v.value) } label: {
                        if chosen == v.value {
                            Label("\(v.value) · \(v.count.formatted())", systemImage: "checkmark")
                        } else {
                            Text("\(v.value) · \(v.count.formatted())")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(chosen ?? label)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.subheadline).lineLimit(1).fixedSize().padding(.horizontal, 10)
            }
            .buttonStyle(ControlButtonStyle(tone: .panel, pressed: chosen != nil, chip: true))
            .accessibilityLabel(chosen.map { "\(label): \($0)" } ?? label)
            .accessibilityAddTraits(chosen != nil ? .isSelected : [])
            .accessibilityIdentifier("server.videos.tag.\(id)")
        }
    }

    /// A tag's value chosen, or, tapped again, turned off (the web's `choose`).
    private func choose(_ tag: String, _ value: String) {
        if asked[tag] == value { asked[tag] = nil } else { asked[tag] = value }
    }

    /// The tags' values that hold the text typed, as suggestions.
    private var suggestions: [(id: String, tag: String, label: String, value: String)] {
        let typed = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { return [] }
        var out: [(id: String, tag: String, label: String, value: String)] = []
        for tag in Self.tags {
            for v in untyped[tag.id] ?? [] where v.value.lowercased().contains(typed) && asked[tag.id] != v.value {
                out.append(("\(tag.id)=\(v.value)", tag.id, tag.label, v.value))
            }
        }
        return Array(out.prefix(8))
    }

    private func open(_ clip: ServerClip) {
        opener.open(clip) { key in
            dismiss()
            opened(key)
        }
    }

    private func load() async {
        guard let (server, token) = YourServer.shared.credentials else {
            failure = "Pair a server first (Settings → Your server)."
            return
        }
        do {
            if roots.isEmpty { roots = (try? await client.videoLibrary(server: server, token: token).folders) ?? [] }
            let page = try await client.clips(server: server, token: token, offset: 0, limit: Self.page, search: search, tags: asked)
            guard !Task.isCancelled else { return }
            (clips, total, scanning, failure) = (page.clips, page.total, page.scanning, nil)
            (facets, known) = (page.facets, page.known)
            if search.isEmpty { untyped = page.facets }
        } catch {
            guard !Task.isCancelled else { return }
            failure = ServerError.librarySentence(error)
        }
    }

    private func more() async {
        guard !loadingMore, let (server, token) = YourServer.shared.credentials else { return }
        loadingMore = true
        defer { loadingMore = false }
        let query = Query(text: search, tags: asked)
        guard let page = try? await client.clips(server: server, token: token, offset: clips.count, limit: Self.page,
                                                 search: query.text, tags: query.tags),
              query == Query(text: search, tags: asked) else { return }
        let have = Set(clips.map(\.key))
        clips += page.clips.filter { !have.contains($0.key) }
        // Nothing new: the list is whole, whatever the count said.
        total = page.clips.isEmpty ? clips.count : page.total
    }
}

/// One folder of footage on the server: its folders, then its films.
struct ServerVideoFolderView: View {
    let place: ServerBrowser.Place
    let client: ServerClient
    let opener: ServerClipOpener
    let open: (ServerClip) -> Void
    @State private var listing: ServerVideoListing?
    @State private var failure: String?

    var body: some View {
        List {
            if let listing {
                if listing.folders.isEmpty && listing.films.isEmpty {
                    Text("Nothing to open here.").foregroundStyle(Color.fg2)
                }
                ForEach(listing.folders) { folder in
                    NavigationLink(value: ServerBrowser.Place(root: place.root, dir: place.dir.isEmpty ? folder.name : place.dir + "/" + folder.name)) {
                        Label(folder.name, systemImage: folder.take ? "film.stack" : "folder").lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityLabel(folder.take ? "\(folder.name), a take" : folder.name)
                    .accessibilityIdentifier("server.videos.folder.\(folder.name)")
                }
                ForEach(listing.films) { film in
                    if let clip = film.clip {
                        ServerClipRow(clip: clip, opener: opener, client: client) { open(clip) }
                            .accessibilityIdentifier("server.videos.film.\(film.name)")
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: film.unreadable ? "exclamationmark.triangle" : "film").foregroundStyle(Color.fg2).frame(width: 96)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(film.name).foregroundStyle(Color.fg2).lineLimit(1).truncationMode(.middle)
                                Text(film.unreadable ? "Your server can’t read this film." : "Your server is reading it…")
                                    .font(.caption).foregroundStyle(Color.fg2)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if listing.truncated {
                    Text("This folder holds more than can be listed; the first are shown.").font(.footnote).foregroundStyle(Color.fg2)
                }
            } else if let failure {
                Text(failure).foregroundStyle(Color.warning)
            } else {
                ProgressView().accessibilityLabel("Asking your server")
            }
        }
        .navigationTitle(place.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: place) { await load() }
    }

    /// Asked again while the server still reads films of this folder.
    private func load() async {
        guard let (server, token) = YourServer.shared.credentials else { return }
        while !Task.isCancelled {
            do {
                let l = try await client.videoList(server: server, token: token, root: place.root.index, dir: place.dir)
                (listing, failure) = (l, nil)
                if l.pending == 0 { return }
            } catch {
                if listing == nil { failure = ServerError.librarySentence(error) }
                return
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

/// A clip of the server as a row: its poster, its name, what it is; while it opens, where that stands.
struct ServerClipRow: View {
    let clip: ServerClip
    let opener: ServerClipOpener
    let client: ServerClient
    let open: () -> Void

    var body: some View {
        let opening = opener.opening == clip.key
        Button(action: open) {
            HStack(spacing: 12) {
                ServerPoster(clipKey: clip.key, client: client)
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.name).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                    if opening {
                        Text(opener.done.map { "\(opener.line): \(Int(($0 * 100).rounded())) %" } ?? "\(opener.line)…")
                            .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                        if let done = opener.done { ProgressView(value: done).tint(Color.pick) }
                    } else {
                        Text(clip.details).font(.caption.monospacedDigit()).foregroundStyle(Color.fg2).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if opening, opener.done == nil { ProgressView() }
            }
        }
        .disabled(opener.opening != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(opening ? "\(clip.name), \(opener.line)" : "\(clip.name), \(clip.details)")
        .accessibilityHint("Opens it on its preview")
    }
}

/// A clip's poster from the server, through its edit; fetched once while the app runs.
struct ServerPoster: View {
    let clipKey: String
    let client: ServerClient
    @State private var image: UIImage?
    @MainActor private static var known: [String: UIImage] = [:]

    var body: some View {
        Color.raised
            .overlay {
                // Cut to the box for a touch too, as Recent's tile is (PhotosPage.swift, `tile`).
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else {
                    Image(systemName: "film").foregroundStyle(Color.fg2)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: clipKey) {
                if let had = Self.known[clipKey] { image = had; return }
                guard let (server, token) = YourServer.shared.credentials,
                      let data = try? await client.poster(server: server, token: token, key: clipKey, longEdge: 320),
                      let made = UIImage(data: data)
                else { return }
                if Self.known.count > 300 { Self.known.removeAll() }
                Self.known[clipKey] = made
                image = made
            }
    }
}
