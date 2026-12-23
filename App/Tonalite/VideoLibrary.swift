// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's videos (docs/VIDEO-EDITOR.md): the timelines (the web NLE's projects, Cut's Project), the clips they
// can use (what the phone developed of its takes, and videos brought in from Photos or Files), and each clip's own
// edit (Cut's ClipEdit, made in the clip editor and applied in every timeline). One for the app, shared by the
// Videos page, the timeline and the clip editor. The web editor keeps its footage on the server; this is the phone's,
// with the clips of your server opened here on their previews (ServerVideos.swift), whose edits are the server's.

import AVFoundation
import CoreTransferable
import Cut
import Decode
import Develop
import Export
import ImageIO
import History
import PhotosUI
import Render
import Server
import SwiftUI
import UniformTypeIdentifiers

/// A movie on the phone a timeline can use.
struct Footage: Identifiable, Equatable {
    /// Its path under Documents: the timeline's key for it.
    let key: String
    let url: URL
    let name: String
    let duration: Double
    /// When it was made or brought in: the newest first.
    let date: Date
    /// Brought in from Photos or Files, rather than developed from a take.
    var imported: Bool { key.hasPrefix(VideoLibrary.importedFolder + "/") }
    /// A clip of your server, here as its preview (ServerVideos.swift): its edit is kept there.
    var onServer: Bool { ServerClips.isServer(key) }
    var id: String { key }
    /// A clip of sound alone (a recorder's file brought in, or one of your server's): no picture; a timeline lays it
    /// as a sound (`VideoModel.wait`).
    var soundOnly = false
}

/// A movie handed over by the Photos picker: copied out of its temporary place into Documents/Videos.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            PickedMovie(url: try VideoLibrary.keep(received.file))
        }
    }
}

@MainActor
@Observable
final class VideoLibrary {
    static let shared = VideoLibrary()
    /// Where videos brought in are kept, under Documents.
    nonisolated static let importedFolder = "Videos"

    private(set) var projects: [Project] = []
    private(set) var footage: [Footage] = []
    private(set) var edits: [String: ClipEdit] = [:]

    /// Hands the clip grader the files the grades of `project` name (each LUT's table, each black-and-white stock's
    /// model), as the photo editor loads a photo's: before a storyline is played or exported. A file not on this
    /// iPhone leaves that grade without it, as a photo's edit renders without its files.
    func provideGradeFiles(_ project: Project) async {
        guard let grader = GradeCompositor.grader else { return }
        // The storyline's clips and the videos on lanes: each plays with its grade (the owner, 2026-12-21), a LUT's or
        // a stock's file given before (a lane clip's were not, so its look was left out).
        let grades = project.items.compactMap { edits[$0.key]?.grade ?? $0.grade }
            + project.overlays.filter { $0.kind == .video }.compactMap { edits[$0.key]?.grade }
        for recipe in grades where !grader.has(filesFor: recipe) {
            if let l = recipe.lut { grader.provide(lut: l.id, LutLibrary.shared.table(l.id)) }
            if let id = recipe.monochrome?.stock { grader.provide(stock: id, await StockShelf.shared.model(id)) }
        }
    }
    private(set) var scanning = false
    private(set) var loaded = false
    /// Videos being brought in.
    private(set) var importing = 0
    var problem: String?

    private let documents: URL
    private let store: ProjectStore
    private let editStore: ClipEditStore
    let stills: URL
    private var thumbnails: [String: UIImage] = [:]

    private init() {
        documents = Storage.documents
        store = ProjectStore(folder: documents.appendingPathComponent("Projects", isDirectory: true))
        editStore = ClipEditStore(folder: documents.appendingPathComponent("Clips", isDirectory: true))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        stills = support.appendingPathComponent("Grade stills", isDirectory: true)
    }

    var clips: [String: URL] { Dictionary(footage.map { ($0.key, $0.url) }, uniquingKeysWith: { a, _ in a }) }
    var durations: [String: Double] { Dictionary(footage.map { ($0.key, $0.duration) }, uniquingKeysWith: { a, _ in a }) }
    func clip(_ key: String) -> Footage? { footage.first { $0.key == key } }
    func project(_ id: String) -> Project? { projects.first { $0.id == id } }
    func edit(_ key: String) -> ClipEdit { readEdits(); return edits[key] ?? ClipEdit() }
    /// Quarter turns clockwise for the clips whose files don't say their own (your server's previews).
    var turns: [String: Int] { ServerClips.shared.turns }

    /// The timelines that use a clip.
    func uses(_ key: String) -> [Project] { projects.filter { $0.items.contains { $0.key == key } } }

    // MARK: Loading

    /// The edits and timelines read from their files, once, before anything reads or changes an edit: a change
    /// made before they were read was saved over them (2026-12-15: the owner's clip lost its grade after a relaunch,
    /// Steady tapped on the clip's page while the kernels below still compiled).
    private var read = false
    private func readEdits() {
        guard !read else { return }
        read = true
        projects = store.list()
        edits = editStore.load()
        migrateGrades()
    }

    /// Once: the timelines, the clips and their edits, and the grader's kernels. Again: the clips and grades only.
    func load() async {
        if !loaded {
            readEdits()
            let stills = stills
            // The grader's kernels compile once, off the main thread (on the simulator this takes seconds).
            await Task.detached(priority: .userInitiated) {
                try? FileManager.default.createDirectory(at: stills, withIntermediateDirectories: true)
                if GradeCompositor.grader == nil, let gpu = try? GPU() { GradeCompositor.grader = try? FrameGrader(gpu: gpu) }
            }.value
            loaded = true
        }
        await rescan()
        scanPictures()
        refreshGrades()
    }

    // MARK: Pictures, for overlays (the owner, 2026-12-16: "overlaying videos, text, images")

    /// Where the pictures brought in for overlays are kept (Documents/Pictures), each named by its key: its content
    /// key, the function a clip's is (Server's `ClipKey`; the server's answer, 2026-12-16), so every device and the
    /// server name a picture alike. Their names as the person knows them in `names.json` beside them.
    nonisolated static let picturesFolder = "Pictures"
    /// Each picture's file, by key, on the drive or the phone (Storage.swift).
    private(set) var pictures: [String: URL] = [:]
    private(set) var pictureNames: [String: String] = [:]
    /// The names stay on the phone, with the library's index.
    private var pictureNamesURL: URL {
        let folder = Storage.shared.phone.appendingPathComponent(Self.picturesFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("names.json")
    }

    /// The pictures on this iPhone, by key; one not yet named by its key (before 2026-12-16) renamed so, and the
    /// overlays that named it by its path given its key.
    func scanPictures() {
        pictureNames = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: pictureNamesURL))) ?? [:]
        var files: [String: URL] = [:]
        var renamed: [String: String] = [:]
        // The phone's last, so a picture on both is the drive's.
        for folder in Storage.shared.folders(Self.picturesFolder).reversed() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !name.hasPrefix(".") && name != "names.json" {
            let stem = (name as NSString).deletingPathExtension
            if ClipKey.isKey(stem) {
                files[stem] = folder.appendingPathComponent(name)
                continue
            }
            let url = folder.appendingPathComponent(name)
            guard let key = try? ClipKey.of(file: url) else { continue }
            let to = key + "." + (name as NSString).pathExtension
            if (try? FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(to))) != nil
                || FileManager.default.fileExists(atPath: folder.appendingPathComponent(to).path) {
                files[key] = folder.appendingPathComponent(to)
                renamed[Self.picturesFolder + "/" + name] = key
                pictureNames[key] = pictureNames[key] ?? stem
            }
        }
        }
        pictures = files
        if !renamed.isEmpty {
            keepPictureNames()
            for var p in projects where p.overlays.contains(where: { renamed[$0.key] != nil }) {
                for k in p.overlays.indices { if let key = renamed[p.overlays[k].key] { p.overlays[k].key = key } }
                save(p)
            }
        }
    }

    private func keepPictureNames() {
        try? JSONEncoder().encode(pictureNames).write(to: pictureNamesURL, options: .atomic)
    }

    /// Pictures chosen in Photos, as Photos holds them now (with their edits), kept in Documents/Pictures under their
    /// keys; their keys, in order.
    func bringInPictures(_ items: [PhotosPickerItem]) async -> [String] {
        importing += items.count
        defer { importing -= items.count }
        let folder = Storage.shared.folder(Self.picturesFolder)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        var keys: [String] = []
        for (n, item) in items.enumerated() {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "heic"
                let name = "picture-\(f.string(from: Date()))-\(n + 1)"
                let incoming = folder.appendingPathComponent(".\(name).\(ext)")
                try data.write(to: incoming, options: .atomic)
                let key = try await Task.detached(priority: .userInitiated) { try ClipKey.of(file: incoming) }.value
                let target = folder.appendingPathComponent("\(key).\(ext)")
                if FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.removeItem(at: incoming)
                } else {
                    try FileManager.default.moveItem(at: incoming, to: target)
                }
                pictureNames[key] = pictureNames[key] ?? name
                keys.append(key)
            } catch {
                problem = "A picture couldn't be brought in: \(error.localizedDescription)"
            }
        }
        keepPictureNames()
        scanPictures()
        return keys
    }

    /// Pictures chosen in Files, copied in under their keys (Files lends them only for a moment); their keys.
    func bringInPictures(_ urls: [URL]) async -> [String] {
        let folder = Storage.shared.folder(Self.picturesFolder)
        var keys: [String] = []
        for url in urls {
            let lent = url.startAccessingSecurityScopedResource()
            defer { if lent { url.stopAccessingSecurityScopedResource() } }
            do {
                let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased()
                let incoming = folder.appendingPathComponent(".incoming-\(UUID().uuidString).\(ext)")
                try FileManager.default.copyItem(at: url, to: incoming)
                let key = try await Task.detached(priority: .userInitiated) { try ClipKey.of(file: incoming) }.value
                let target = folder.appendingPathComponent("\(key).\(ext)")
                if FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.removeItem(at: incoming)
                } else {
                    try FileManager.default.moveItem(at: incoming, to: target)
                }
                pictureNames[key] = pictureNames[key] ?? url.deletingPathExtension().lastPathComponent
                keys.append(key)
            } catch {
                problem = "\(url.lastPathComponent) couldn't be brought in: \(error.localizedDescription)"
            }
        }
        keepPictureNames()
        scanPictures()
        return keys
    }

    /// A picture's path from Documents (the send queue's key), by its key.
    func picturePath(_ key: String) -> String? { pictures[key].flatMap { Storage.shared.key(of: $0) } }

    /// A picture's size, the right way up, read from its file's header.
    nonisolated static func pictureSize(_ url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let turned = ((p[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        return turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// A storyline item graded before clips had edits: its grade moves to its clip, where the clip has none.
    private func migrateGrades() {
        var changedEdits = false
        for p in projects.indices {
            var changed = false
            for i in projects[p].items.indices where projects[p].items[i].gradeFrom != nil {
                let key = projects[p].items[i].key
                if edits[key]?.gradeFrom == nil {
                    var e = edits[key] ?? ClipEdit()
                    (e.grade, e.gradeFrom) = (projects[p].items[i].grade, projects[p].items[i].gradeFrom)
                    edits[key] = e
                    changedEdits = true
                }
                (projects[p].items[i].grade, projects[p].items[i].gradeFrom) = (nil, nil)
                changed = true
            }
            if changed { _ = try? store.save(projects[p]) }
        }
        if changedEdits { try? editStore.save(edits) }
    }

    /// Each graded clip takes its still's edit as it now is (made in the photo editor since).
    func refreshGrades() {
        guard let photoEdits = try? EditStore.standard() else { return }
        var changed: [String] = []
        for (key, e) in edits {
            // A grade your server holds (`server:`, `server-grade:`) has no still on the phone to follow.
            guard let from = e.gradeFrom, !from.hasPrefix("server"), let edit = try? photoEdits.load(from) else { continue }
            let grade: EditRecipe? = edit.current == EditRecipe() ? nil : edit.current
            if e.grade != grade {
                edits[key]?.grade = grade
                changed.append(key)
            }
        }
        if !changed.isEmpty { try? editStore.save(edits) }
        for key in changed where ServerClips.isServer(key) { ServerClips.shared.changed(key) }
    }

    /// The clips: what the phone developed of its takes, and the videos brought in, the newest first.
    func rescan() async {
        scanning = true
        defer { scanning = false }
        // The drive's and the phone's (Storage.swift): each file's key from the top of its own root.
        let roots = Storage.shared.roots
        // The phone's films of a take, and the ones your server developed and sent back (ServerJobs.swift).
        let names = Set(Takes.filmNames)
        let found: [(String, URL, Date)] = await Task.detached(priority: .utility) {
            var out: [(String, URL, Date)] = []
            var seen = Set<String>()
            for base in roots {
                func add(_ url: URL) {
                    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let key = String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
                    // A key on both: the drive's, read first.
                    if seen.insert(key).inserted { out.append((key, url, date)) }
                }
                let root = base.appendingPathComponent("Takes", isDirectory: true)
                let imported = base.appendingPathComponent(VideoLibrary.importedFolder, isDirectory: true)
                let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
                while let url = walk?.nextObject() as? URL {
                    if names.contains(url.lastPathComponent) || TakesModel.isServerFilm(url.lastPathComponent) { add(url) }
                }
                for url in (try? FileManager.default.contentsOfDirectory(at: imported, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                where !url.lastPathComponent.hasPrefix(".") { add(url) }
            }
            return out.sorted { $0.2 > $1.2 }
        }.value
        var list: [Footage] = []
        for (key, url, date) in found {
            // Known already: its duration needn't be read again.
            if let known = footage.first(where: { $0.key == key }) {
                list.append(known)
                continue
            }
            guard let d = try? await AVURLAsset(url: url).load(.duration).seconds, d > 0 else { continue }
            list.append(Footage(key: key, url: url, name: Self.name(key: key), duration: d, date: date,
                                soundOnly: Project.isSoundFile(url.lastPathComponent)))
        }
        // Your server's clips opened here, among the phone's own by when they were opened.
        footage = (list + ServerClips.shared.footage).sorted { $0.date > $1.date }
    }

    /// A clip's name: a take's, and when its run began (`run-20261213-105028-camera` → 13 Dec, 10:50:28); a video
    /// brought in, its file's.
    static func name(key: String) -> String {
        let parts = key.split(separator: "/").map(String.init)
        if parts.first == importedFolder, let file = parts.last { return (file as NSString).deletingPathExtension }
        guard parts.count >= 3 else { return parts.last ?? key }
        let take = parts[parts.count - 2], run = parts[parts.count - 3]
        let digits = run.dropFirst(4).prefix(15)
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyyMMdd-HHmmss"
        guard run.hasPrefix("run-"), let date = parse.date(from: String(digits)) else { return "\(take) · \(run)" }
        return "\(take) · " + date.formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
    }

    // MARK: Timelines

    @discardableResult
    func create(_ name: String) -> Project? {
        guard let p = try? store.save(Project.create(name: name)) else {
            problem = "The timeline could not be made."
            return nil
        }
        projects.insert(p, at: 0)
        keepHistory(VersionTree(original: Self.versioned(p)), for: p.id)
        TimelineSync.shared.changed(p.id)
        return p
    }

    /// Kept here, recorded in its history, and sent to your server a moment later (TimelineSync.swift), unless it came
    /// from there.
    func save(_ project: Project, fromServer: Bool = false) {
        guard let saved = try? store.save(project) else { return problem = "The timeline could not be saved." }
        projects.removeAll { $0.id == saved.id }
        projects.insert(saved, at: 0)
        record(saved, fromServer: fromServer)
        if !fromServer { TimelineSync.shared.changed(saved.id) }
    }

    // MARK: A timeline's versions (the photo editor's history tree, History's VersionTree; the owner, 2026-12-16)

    /// Each timeline's versions, by its id, read when first asked for (Documents/Projects/History/<id>.json).
    private var histories: [String: VersionTree<Project>] = [:]
    private var historyFolder: URL {
        Storage.documents.appendingPathComponent("Projects/History", isDirectory: true)
    }
    /// This run's editing session: its saves within minutes, of the same settings, are one step.
    private let historySession = String(UUID().uuidString.prefix(12))
    /// The session of the versions that came from your server.
    static let fromServerSession = "server"

    /// Timeline `id`'s versions: its own, or a new tree from it as it stands. The original is the timeline as it was
    /// made, empty; a tree begun from the blank timeline (before 2026-12-16) is given that start, since opening the
    /// blank one brought back the default frame and its name as a new step (the owner, 2026-12-16).
    func history(_ id: String) -> VersionTree<Project> {
        if let h = histories[id] { return h }
        let url = historyFolder.appendingPathComponent("\(id).json")
        var h: VersionTree<Project>
        if var read = try? JSONDecoder().decode(VersionTree<Project>.self, from: Data(contentsOf: url)) {
            if read.node(VersionTree<Project>.original)?.recipe == .blank,
               let first = read.nodes.dropFirst().first?.recipe ?? project(id).map(Self.versioned) {
                read.replaceOriginal(Self.emptied(first, id: id))
                histories[id] = read
                keepHistory(read, for: id)
            }
            h = read
        } else if let now = project(id).map(Self.versioned) {
            h = VersionTree(original: Self.emptied(now, id: id), current: now)
        } else {
            h = VersionTree()
        }
        histories[id] = h
        return h
    }

    /// A timeline as its history keeps it: without when it was saved, which alone is no step.
    private static func versioned(_ p: Project) -> Project {
        var p = p
        p.updated = 0
        return p
    }

    /// The timeline `p` with nothing in it: the start of its history, its name, frame and settings kept.
    private static func emptied(_ p: Project, id: String) -> Project {
        var p = versioned(p)
        p.id = id
        p.items = []
        p.sounds = []
        p.overlays = []
        return p
    }

    private func record(_ p: Project, fromServer: Bool) {
        var h = history(p.id)
        // Set up before its first clip (its shape, rate, name), the empty timeline is still being made: its original
        // takes the settings, so opening it never brings back a frame chosen against (the owner, 2026-12-16).
        if h.head == VersionTree<Project>.original, h.children(of: h.head).isEmpty, p.items.isEmpty, p.sounds.isEmpty, p.overlays.isEmpty {
            h.replaceOriginal(Self.versioned(p))
            return keepHistory(h, for: p.id)
        }
        h.commit(Self.versioned(p), base: h.head, checkpoint: !fromServer,
                 session: fromServer ? Self.fromServerSession : historySession)
        keepHistory(h, for: p.id)
    }

    private func keepHistory(_ h: VersionTree<Project>, for id: String) {
        histories[id] = h
        try? FileManager.default.createDirectory(at: historyFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(h).write(to: historyFolder.appendingPathComponent("\(id).json"), options: .atomic)
    }

    /// Version `node` of timeline `id` made current: the timeline exactly as it was then, for the page to show and
    /// keep (keeping it records no new version: it is the head's own).
    func checkoutVersion(_ id: String, node: String) -> Project? {
        var h = history(id)
        guard var p = h.checkout(node) else { return nil }
        keepHistory(h, for: id)
        p.id = id
        return p
    }

    func labelVersion(_ id: String, node: String, _ label: String?) {
        var h = history(id)
        h.setLabel(node, label)
        keepHistory(h, for: id)
    }

    /// Every version after `node` deleted, and `node` made current: the timeline as it was then.
    func deleteVersions(after node: String, of id: String) -> Project? {
        var h = history(id)
        h.deleteAfter(node)
        keepHistory(h, for: id)
        return checkoutVersion(id, node: node)
    }

    /// Deleted here, and on your server unless it was deleted there.
    func delete(_ id: String, fromServer: Bool = false) {
        do {
            try store.delete(id)
            projects.removeAll { $0.id == id }
            histories[id] = nil
            try? FileManager.default.removeItem(at: historyFolder.appendingPathComponent("\(id).json"))
            if !fromServer { TimelineSync.shared.deleted(id) }
        } catch {
            problem = "The timeline could not be deleted: \(error.localizedDescription)"
        }
    }

    // MARK: Clips

    func setEdit(_ key: String, _ edit: ClipEdit) {
        adopt(key, edit)
        // A clip of your server: its edit goes back there (ServerVideos.swift).
        if ServerClips.isServer(key) { ServerClips.shared.changed(key) }
    }

    /// An edit kept on the phone as it is: a change made here goes through `setEdit`; your server's own edit of its
    /// clip, read from it, comes here.
    func adopt(_ key: String, _ edit: ClipEdit) {
        readEdits()
        guard edits[key] != edit, !(edits[key] == nil && edit.isEmpty) else { return }
        edits[key] = edit
        do { try editStore.save(edits) } catch { problem = "The clip's edit could not be saved." }
    }

    /// Videos chosen in Photos, kept in Documents/Videos; their keys, in order.
    func bringIn(_ items: [PhotosPickerItem]) async -> [String] {
        importing += items.count
        var keys: [String] = []
        for item in items {
            do {
                if let movie = try await item.loadTransferable(type: PickedMovie.self) { keys.append(key(movie.url)) }
            } catch {
                problem = "A video couldn't be brought in: \(error.localizedDescription)"
            }
            importing -= 1
        }
        await rescan()
        return keys
    }

    /// Videos chosen in Files, copied (Files lends them only for a moment); their keys, in order.
    func bringIn(_ urls: [URL]) async -> [String] {
        var keys: [String] = []
        for url in urls {
            let lent = url.startAccessingSecurityScopedResource()
            defer { if lent { url.stopAccessingSecurityScopedResource() } }
            do { keys.append(key(try Self.keep(url))) } catch {
                problem = "\(url.lastPathComponent) couldn't be brought in: \(error.localizedDescription)"
            }
        }
        await rescan()
        return keys
    }

    /// A file's key: its path from the top of the root it is in, the drive's or the phone's (Storage.swift).
    private func key(_ url: URL) -> String {
        Storage.shared.key(of: url) ?? String(url.standardizedFileURL.path.dropFirst(documents.standardizedFileURL.path.count + 1))
    }

    /// Copies a movie into Documents/Videos under its own name, numbered where the name is taken.
    nonisolated static func keep(_ url: URL) throws -> URL {
        // On the drive while it is there, else the phone (Storage.swift).
        let folder = Storage.shared.root.appendingPathComponent(importedFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let stem = FootagePathName.cleaned((url.lastPathComponent as NSString).deletingPathExtension)
        var target = folder.appendingPathComponent(stem).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(stem)-\(n)").appendingPathExtension(ext)
            n += 1
        }
        try FileManager.default.copyItem(at: url, to: target)
        return target
    }

    /// A video brought in, deleted from the phone, and from the timelines that use it.
    func deleteImported(_ key: String) {
        guard let clip = clip(key), clip.imported else { return }
        try? FileManager.default.removeItem(at: clip.url)
        // Not to be sent any more (ImportedFootage.swift).
        Task { await ImportedFootage.shared.queue.remove(key: key) }
        forget(key)
    }

    /// A clip no longer on the phone: out of the list, its edit here, and the timelines that use it.
    func forget(_ key: String) {
        readEdits()
        footage.removeAll { $0.key == key }
        edits[key] = nil
        try? editStore.save(edits)
        for var p in projects where p.items.contains(where: { $0.key == key }) {
            p.items.removeAll { $0.key == key }
            save(p)
        }
    }

    // MARK: The grade

    /// The frame of clip `key` at `time`, ungraded, as a 10-bit HLG still for the photo editor; the clip's grade
    /// follows that still's edit from now on. Returns the still, for the editor to open.
    func gradeStill(_ key: String, at time: Double) async -> URL? {
        guard let url = clips[key] else { return nil }
        let still = stills.appendingPathComponent("\(FootagePathName.cleaned(key))-\(Int(time * 1000)).heic")
        do {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.dynamicRangePolicy = .matchSource
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let (frame, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
            let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
            // Turned as the clip is shown, where its file doesn't say (the grade's crop is of the turned picture).
            var picture = CIImage(cgImage: frame)
            switch (turns[key] ?? 0) % 4 {
            case 1: picture = picture.oriented(.right)
            case 2: picture = picture.oriented(.down)
            case 3: picture = picture.oriented(.left)
            default: break
            }
            try CIContext().writeHEIF10Representation(of: picture, to: still, colorSpace: hlg)
            guard let shared = RecentStore.shared.sharedDirectory else { return nil }
            let received = try ReceivedFiles.receive(still, into: shared)
            var e = edit(key)
            // A grade your server holds without a still: the phone's still starts from it, so the grade goes on.
            if e.gradeFrom == ServerClipDocument.ownGrade, let grade = e.grade {
                try? EditStore.standard().save(PhotoEdit(history: History(current: grade)), for: received.key)
            }
            e.gradeFrom = received.key
            setEdit(key, e)
            return still
        } catch {
            problem = "The frame could not be kept: \(error)"
            return nil
        }
    }

    // MARK: Thumbnails

    /// A frame of the clip a second in (or its middle, if shorter), small; kept while the app runs.
    func thumbnail(_ clip: Footage) async -> UIImage? {
        // A sound has no frame.
        guard !clip.soundOnly else { return nil }
        if let t = thumbnails[clip.key] { return t }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        guard let (frame, _) = try? await generator.image(at: CMTime(seconds: min(1, clip.duration / 2), preferredTimescale: 600))
        else { return nil }
        let turned: [UIImage.Orientation] = [.up, .right, .down, .left]
        let image = UIImage(cgImage: frame, scale: 1, orientation: turned[(turns[clip.key] ?? 0) % 4])
        thumbnails[clip.key] = image
        return image
    }
}

/// A file's name made safe: letters, digits, `.`, `_` and `-` (as the server's footage names).
enum FootagePathName {
    static func cleaned(_ s: String) -> String {
        let out = String(s.unicodeScalars.map { u in
            u.isASCII && (CharacterSet.alphanumerics.contains(u) || "._-".unicodeScalars.contains(u)) ? Character(u) : "-"
        })
        return out.isEmpty ? "edit" : out
    }
}

/// A clip's picture, as a card's top: its thumbnail once made.
struct ClipThumbnail: View {
    let clip: Footage
    @State private var image: UIImage?

    var body: some View {
        Color.raised
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                // Cut to the box for a touch too, as Recent's tile is (PhotosPage.swift, `tile`): an upright clip's
                // picture is far taller than its card.
                if let image { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false).accessibilityHidden(true) }
                // A sound alone: its mark where a film's picture is.
                if clip.soundOnly {
                    Image(systemName: "waveform").font(.title).foregroundStyle(Color.fg2).accessibilityHidden(true)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: clip.key) { image = await VideoLibrary.shared.thumbnail(clip) }
    }
}
