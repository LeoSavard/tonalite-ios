// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library of what this phone's camera took (the owner, 2026-12-24: "There is no library with the images that have
// been taken recently […] have the library underneath with a small chin with the details of the image, especially if it
// has not been merged yet"): on the Photos page under Recent, a tile a shot, panorama, bracket or burst of the Shots
// folder (Storage.swift), newest first; under its picture what it is, and whether it still waits to be merged, with
// Merge there (MergeQueue.swift). What is there and its tile are here, a drive's too while it is not plugged in (Library's
// ShotIndex.swift); the page, its search and its choice of several, in ShotLibraryView.swift. No web counterpart: its folders
// are the server's.

import Library
import Server
import Still
import Stitch
import SwiftUI

@MainActor
@Observable
final class ShotLibrary {
    static let shared = ShotLibrary()

    struct Item: Identifiable, Equatable, Sendable {
        let folder: URL
        let kind: ShotMerge.Kind
        /// The merge, once there is one, else the frame that stands for the shot.
        let picture: URL
        let merged: Bool
        let title: String
        let details: String
        let taken: Date
        /// A panorama's merges, the last made first, and what each projection would make of it.
        var made: [Merge.Made] = []
        var choices: [Merge.Choice] = []
        /// What the index keeps of it, and where its files are now.
        var entry: ShotIndex.Entry
        var standing = ShotIndex.Standing.phone
        var id: String { entry.id }
        /// Its files can be read.
        var isThere: Bool { standing == .phone || standing == .drive }
        var mergeable: Bool { kind != .single && !merged && isThere }
    }

    private(set) var items: [Item] = []
    /// What waits to be merged and is not asked for yet.
    var toMerge: [Item] { items.filter { $0.mergeable && !MergeQueue.shared.has($0.folder) } }
    /// All of it into the queue, the oldest first.
    func mergeAll() { for item in toMerge.sorted(by: { $0.taken < $1.taken }) { MergeQueue.shared.add(item.folder, kind: item.kind) } }
    private(set) var read = false

    // MARK: What is looked for, and what is chosen (ShotLibraryView.swift)

    var query = ShotQuery()
    /// The search is being typed in.
    var typing = false
    /// The photos chosen, by their ids, to do one thing to all of them; nil when not choosing.
    var chosen: Set<String>?
    /// Those the search and the filters leave, in the order asked for.
    var shown: [Item] {
        guard query.filters || query.order != .newest else { return items }
        let by = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return query.of(items.map(\.entry)) { by[$0.id]?.standing ?? .phone }.compactMap { by[$0.id] }
    }
    var chosenItems: [Item] { chosen.map { c in items.filter { c.contains($0.id) } } ?? [] }

    // MARK: Reading it

    /// What is known of every shot, kept on the phone: a drive's stay in the library when it is pulled out.
    @ObservationIgnored private var index = ShotIndex.read(ShotPreviews.shared.indexFile)
    /// Each folder's reading, good while the folder is as it was: the whole library was read again after each merge.
    @ObservationIgnored private var readings: [String: Reading] = [:]
    struct Reading: Sendable {
        let changed: Date
        /// How many files: not every drive dates a folder anew as one is added.
        let files: Int
        let item: Item?
    }
    @ObservationIgnored private var looks = 0

    func refresh() async {
        looks += 1
        let mine = looks, before = readings, drive = Storage.shared.driveFolder, place = Storage.shared.drivePlace, phone = Storage.shared.phone
        let found = await Task.detached(priority: .userInitiated) { () -> (phone: [String: Reading], drive: [String: Reading]?) in
            let here = Self.list(phone.appendingPathComponent("Shots", isDirectory: true), place: .phone, known: before) ?? [:]
            guard let drive, let place else { return (here, nil) }
            let there = Self.list(drive.appendingPathComponent("Shots", isDirectory: true), place: .drive(id: place.id, name: place.name), known: before)
            // Pulled out while it was read: what was not read is not missing, only away.
            return (here, (try? drive.checkResourceIsReachable()) == true ? there : nil)
        }.value
        // A later look has the last word.
        guard mine == looks else { return }
        readings = found.phone.merging(found.drive ?? [:]) { a, _ in a }
        let (onPhone, onDrive) = (found.phone.values.compactMap(\.item), (found.drive ?? [:]).values.compactMap(\.item))
        index.found(phone: onPhone.map(\.entry), drive: onDrive.map(\.entry))
        let there = Dictionary(onDrive.map { ($0.id, $0) } + onPhone.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = found.drive == nil ? nil : place?.id
        items = index.entries.values.map { e in
            var item = there[e.id] ?? Self.away(e)
            item.standing = index.standing(e, drive: now)
            return item
        }.sorted { ($0.taken, $0.id) > ($1.taken, $1.id) }
        read = true
        if let chosen { self.chosen = chosen.intersection(items.map(\.id)) }
        keep()
        ShotPreviews.Maker.shared.fill(items.filter(\.isThere).map(\.picture))
    }

    /// A photo whose files are not to be reached: what the index has of it.
    private static func away(_ e: ShotIndex.Entry) -> Item {
        let folder = Storage.shared.phone.appendingPathComponent("Shots", isDirectory: true).appendingPathComponent(e.id, isDirectory: true)
        return Item(folder: folder, kind: .single, picture: folder.appendingPathComponent(e.picture), merged: e.merged, title: e.title,
                    details: [e.what, e.taken.formatted(date: .abbreviated, time: .shortened)].filter { !$0.isEmpty }.joined(separator: " · "), taken: e.taken, entry: e)
    }

    /// Out of the library, by their folders' names: on their drive no more, or deleted elsewhere in the app.
    func forget(_ ids: [String]) {
        for id in ids { index.forget(id) }
        items.removeAll { ids.contains($0.id) }
        keep()
        let folders = ids.map { Storage.shared.phone.appendingPathComponent($0, isDirectory: true) }
        Task.detached(priority: .utility) { for folder in folders { ShotPreviews.shared.forget(folder) } }
    }

    private func keep() {
        let (now, file) = (index, ShotPreviews.shared.indexFile)
        Task.detached(priority: .utility) { try? now.write(file) }
    }

    // MARK: One thing done to several

    /// How a move between the phone and the drive goes; nil when there is none.
    struct Moving: Equatable, Sendable {
        var done = 0
        let of: Int
        var bytes: Int64 = 0
        /// Their pictures are made first, to be shown without the drive.
        var pictures = true
        var words: String { pictures ? "Keeping a picture of each: \(done) of \(of)" : "Moving \(min(done + 1, of)) of \(of) · \(PanoramaWords.bytes(bytes))" }
    }
    private(set) var moving: Moving?

    /// The chosen ones moved to the drive, or to the phone, each with its large picture made first. What a merge has in hand stays.
    func move(_ items: [Item], toDrive: Bool) async {
        let busy = MergeQueue.shared.paths
        let free = items.filter { $0.standing == (toDrive ? .phone : .drive) && !busy.contains($0.folder.standardizedFileURL.path) }
        guard moving == nil, !free.isEmpty else { return }
        moving = Moving(of: free.count, pictures: toDrive)
        let of = free.count
        if toDrive { await ShotPreviews.makeLarge(of: free.map(\.picture)) { done in Task { @MainActor in ShotLibrary.shared.say(Moving(done: done, of: of)) } } }
        moving = Moving(of: of, pictures: false)
        let moved = await Storage.shared.move(free.map(\.folder), toDrive: toDrive) { done, bytes in
            Task { @MainActor in ShotLibrary.shared.say(Moving(done: done, of: of, bytes: bytes, pictures: false)) }
        }
        moving = nil
        problem = moved.problem ?? (free.count < items.count(where: { $0.standing == (toDrive ? .phone : .drive) }) ? "Those being merged stay until they are." : nil)
        await refresh()
    }

    /// Of a step that has not ended since.
    private func say(_ now: Moving) { if let m = moving, m.pictures == now.pictures, now.done >= m.done { moving = now } }

    /// Each that is there; one that is on its drive no more leaves the library.
    func delete(_ items: [Item]) async {
        for item in items {
            if item.standing == .missing { forget([item.id]) } else if item.isThere { await delete(item, refreshing: false) }
        }
        await refresh()
    }

    /// Deletes what was taken, its frames and its merges: for good, the app has no bin. What the server has stays there,
    /// and a photo opened from it keeps its own copy and edit.
    func delete(_ item: Item) async { await delete(item, refreshing: true) }

    private func delete(_ item: Item, refreshing: Bool) async {
        let folder = item.folder
        // Only a folder of the library itself.
        guard Storage.shared.folders("Shots").contains(where: { $0.standardizedFileURL == folder.deletingLastPathComponent().standardizedFileURL }) else { return }
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.removeItem(at: folder)
                ShotPreviews.shared.forget(folder)
            }.value
            problem = nil
            // A drive's would be said to be missing from it.
            index.forget(item.id)
        } catch {
            problem = "\(item.title) could not be deleted: \(error.localizedDescription)"
        }
        if refreshing { await refresh() }
    }

    /// Why the last deletion failed.
    private(set) var problem: String?

    /// Every shot of a Shots folder, by its path; nil where the folder is there and cannot be read. `known`: the readings before.
    nonisolated private static func list(_ top: URL, place: ShotIndex.Place, known: [String: Reading]) -> [String: Reading]? {
        guard FileManager.default.fileExists(atPath: top.path) else { return [:] }
        guard let folders = try? FileManager.default.contentsOfDirectory(at: top, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return nil }
        var out: [String: Reading] = [:]
        // Not one on its way from elsewhere (Storage's `halfway`), nor any other hidden.
        for folder in folders where !folder.lastPathComponent.hasPrefix(".") {
            let changed = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count else { continue }
            if let was = known[folder.path], was.changed == changed, was.files == files, was.item?.entry.place == place || was.item == nil { out[folder.path] = was; continue }
            out[folder.path] = Reading(changed: changed, files: files, item: item(folder, place: place))
        }
        return out
    }

    nonisolated private static func item(_ folder: URL, place: ShotIndex.Place) -> Item? {
        // What the shot says itself, else its name (Library's TakenDate): a folder moved to the drive is as new as the move. Of photos
        // merged from before, which say nothing, the folder's own.
        let pano = try? Panorama.read(folder), shot = pano == nil ? try? Shot.read(folder) : nil
        let print = pano == nil && shot == nil ? try? PrintCapture.Package.read(folder) : nil
        let taken = TakenDate.of(record: pano?.taken ?? shot?.taken ?? print?.taken, name: folder.lastPathComponent)
            ?? (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        let when = taken.formatted(date: .abbreviated, time: .shortened)
        let bytes = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        func entry(_ kind: String, _ title: String, _ what: String, _ picture: URL, lenses: [String], merged: Bool, depth: Bool = false, iso: Double? = nil, seconds: Double? = nil,
                   projection: String? = nil) -> ShotIndex.Entry {
            ShotIndex.Entry(id: folder.lastPathComponent, kind: kind, title: title, what: what, taken: taken, lenses: lenses, merged: merged, depth: depth, iso: iso,
                            seconds: seconds, projection: projection, picture: picture.lastPathComponent, bytes: bytes, place: place)
        }
        func there(_ name: String) -> URL? {
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        let whole = there(Shot.mergedName(in: folder))
        if let p = pano, let first = p.frames.first {
            let n = p.frames.count
            let made = Merge.made(in: folder)
            guard let picture = made.first?.picture ?? there(first.file) else { return nil }
            let drawn = made.first?.projection.map { ", " + $0.title.lowercased() } ?? ""
            let title = n > 1 ? "Panorama" : "Photo", what = "\(n) frame\(n == 1 ? "" : "s"), \(lens(p.lens))\(drawn)"
            return Item(folder: folder, kind: n > 1 ? .panorama : .single, picture: picture, merged: !made.isEmpty, title: title, details: what + " · " + when, taken: taken,
                        made: made, choices: Merge.choices(p),
                        entry: entry(n > 1 ? "panorama" : "photo", title, what, picture, lenses: [p.lens], merged: !made.isEmpty || n == 1, iso: first.iso, seconds: first.exposureSeconds,
                                     projection: made.first?.projection?.rawValue))
        }
        if let s = shot, let main = s.cameras.first(where: { $0.name == "main" }) ?? s.cameras.first {
            let last = PhotoModel.LastShot(folder: folder, shot: s)
            // Three cameras' merge is named after its main frame (Stitch's Merge.shot).
            let base = main.file.replacingOccurrences(of: "-\(main.name).dng", with: "")
            let made = whole ?? there(base + "-merged.dng")
            guard let picture = made ?? there(last.edit.lastPathComponent) else { return nil }
            let (title, what): (String, String) = switch last.kind {
            case .bracket: ("HDR", "\(s.frames?.count ?? s.cameras.count) exposures")
            case .burst: ("Burst", "\(s.frames?.count ?? s.cameras.count) frames")
            case .lowLight: ("Low light", "\(s.frames?.count ?? s.cameras.count) frames")
            case .cameras: ("Three cameras", "\(s.cameras.count) frames")
            case .panorama, .single, .print: ("Photo", lens(main.name))
            }
            let said = what + (s.depth == nil ? "" : ", depth"), kind = switch last.kind {
            case .bracket: "hdr"
            case .burst: "burst"
            case .lowLight: "lowLight"
            case .cameras: "cameras"
            case .panorama, .single, .print: "photo"
            }
            return Item(folder: folder, kind: last.kind, picture: picture, merged: made != nil, title: title, details: said + " · " + when, taken: taken,
                        entry: entry(kind, title, said, picture, lenses: s.cameras.map(\.name), merged: made != nil || last.kind == .single, depth: s.depth != nil, iso: main.iso, seconds: main.exposureSeconds))
        }
        // A paper print's close-ups (PrintCamera.swift): merged, or waiting to be.
        if let p = print, !p.frames.isEmpty {
            let n = p.frames.count
            guard let picture = whole ?? there(p.overview?.file ?? p.frames[0].file) ?? there(p.frames[0].file) else { return nil }
            let what = "\(n) close-up\(n == 1 ? "" : "s")"
            return Item(folder: folder, kind: n > 1 ? .print : .single, picture: picture, merged: whole != nil, title: MergeKind.print.title, details: what + " · " + when,
                        taken: taken, entry: entry("print", MergeKind.print.title, what, picture, lenses: [p.lens], merged: whole != nil || n == 1))
        }
        // Photos taken before, merged into one (MergePhotos.swift): the merge alone.
        if let merge = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .first(where: { $0.lastPathComponent.hasPrefix("merged_") && $0.pathExtension == "dng" }) {
            let title = folder.lastPathComponent.hasPrefix(MergeKind.print.folder + "-") ? MergeKind.print.title : "Merged photos"
            return Item(folder: folder, kind: .single, picture: merge, merged: true, title: title, details: when, taken: taken,
                        entry: entry("merged", title, "", merge, lenses: [], merged: true))
        }
        return nil
    }

    nonisolated private static func lens(_ name: String) -> String {
        switch name {
        case "ultraWide": "ultra wide"
        case "telephoto": "telephoto"
        case "front": "front camera"
        default: "main camera"
        }
    }
}

struct ShotTile: View {
    let item: ShotLibrary.Item
    let waiting: Bool
    let share: Double?
    let failed: String?
    let open: () -> Void
    /// Another of a panorama's merges than the last.
    let openMade: (URL) -> Void
    /// Merges it, a panorama as a projection where one is asked for; one merged already, again.
    let merge: (Projection?) -> Void
    let openServer: (String, String) -> Void
    let delete: () -> Void
    /// Choosing: whether it is, and nothing else to do on the tile; nil, not choosing.
    var chosen: Bool?
    @State private var deleting = false
    @State private var image: UIImage?
    /// The picture `image` is of: read once, not again each time the tile comes back on the screen.
    @State private var shown: URL?
    /// The tiles' pictures and sizes, those of the tiles on the screen first (Library's PictureLine.swift).
    static let line = PictureLine("library")
    @State private var sender = PanoramaSender.shared
    @State private var bytes: Int64 = 0
    @State private var asked: ToSend?
    private var package: String { item.folder.lastPathComponent }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.raised
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .overlay {
                            if let image {
                                Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .clipped()
                        .overlay(alignment: .topLeading) {
                            if let chosen {
                                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette)
                                    .font(.title3).foregroundStyle(chosen ? Color.ground : Color.fg, Color.pick).shadow(color: .black.opacity(0.5), radius: 2).padding(8)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            // The server's picture of it is there, not opened yet (the owner, 2026-12-24).
                            if item.kind == .panorama, sender.news(package) {
                                Image(systemName: "exclamationmark.circle.fill").font(.title3)
                                    .foregroundStyle(Color.black, Color.warning)
                                    .shadow(color: .black.opacity(0.5), radius: 2).padding(8)
                                    .accessibilityLabel("Back from your server")
                            }
                        }
                        .contentShape(Rectangle())
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(item.title).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                            Spacer(minLength: 0)
                            PlaceMark(entry: item.entry, standing: item.standing)
                        }
                        // Room at its right for the bin.
                        Text(item.details).font(.caption).foregroundStyle(Color.fg2)
                            .fixedSize(horizontal: false, vertical: true).padding(.trailing, 32)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(8)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(chosen == true ? .isSelected : [])
            .accessibilityHint(chosen == nil ? "Opens it" : "Chooses it")
            .identified("library.shot")
            .overlay(alignment: .bottomTrailing) {
                // Not while it is being merged or sent.
                if !waiting, sender.going[package] == nil, chosen == nil, item.standing != .away {
                    Button { deleting = true } label: {
                        Image(systemName: "trash").font(.subheadline).foregroundStyle(Color.fg2)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete this \(item.title.lowercased())")
                    .identified("library.delete")
                }
            }
            .confirmationDialog("Delete this \(item.title.lowercased())?", isPresented: $deleting, titleVisibility: .visible) {
                Button(item.isThere ? "Delete" : "Remove from the library", role: .destructive, action: delete)
            } message: {
                Text(!item.isThere ? "It is not on its drive any more: only its picture here is left." : "Its files leave \(item.standing == .drive ? "the drive" : "this iPhone") for good, its merges too." + (sender.there[package] == nil ? "" : " Your server keeps its copy."))
            }
            if chosen != nil || !item.isThere {
                EmptyView()
            } else if item.mergeable {
                HStack(spacing: 8) {
                    if waiting {
                        ProgressView(value: share ?? 0).tint(Color.fg)
                        Text(share == nil ? "Waiting" : "Merging").font(.caption).foregroundStyle(Color.fg2)
                    } else {
                        Text(failed ?? "Not merged yet").font(.caption).foregroundStyle(Color.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if item.choices.isEmpty {
                            Button("Merge") { merge(nil) }
                                .controlButton(.quiet)
                                .accessibilityLabel("Merge this \(item.title.lowercased())")
                                .identified("library.merge")
                        } else {
                            Menu("Merge") { ProjectionItems(choices: item.choices, automatic: true, merge: merge) }
                                .menuStyle(.button)
                                .controlButton(.quiet)
                                .accessibilityLabel("Merge this panorama")
                                .identified("library.merge")
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            } else if item.kind == .panorama {
                again.padding(.horizontal, 8).padding(.bottom, 8)
                if YourServer.shared.mergesPanoramas || YourServer.shared.takesFinishedPanoramas {
                    server.padding(.horizontal, 8).padding(.bottom, 8)
                }
            } else if YourServer.shared.takesPhotos {
                photo.padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .sendSheet($asked)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .task(id: item.picture) {
            let url = item.picture
            guard shown != url else { return }
            // Edited before the library kept its own: Recent's, under the shot's file name, which holds its second.
            let recent = RecentStore.shared.entries.first { $0.fileName == url.lastPathComponent }.flatMap { RecentStore.shared.thumbnailURL($0.key) }
            guard let read = await Self.line.run({ ShotPreviews.shared.image(for: url, recent: recent) }), !Task.isCancelled else { return }
            // One that could not be read is tried again when the tile comes back.
            (image, shown) = (read, read == nil ? nil : url)
        }
    }

    /// A merged panorama merged again as another projection, beside what it has, and its other merges to open.
    @ViewBuilder private var again: some View {
        let others = item.choices.filter { c in !item.made.contains { $0.projection == c.projection } }
        if waiting {
            HStack(spacing: 8) {
                ProgressView(value: share ?? 0).tint(Color.fg)
                Text(share == nil ? "Waiting" : "Merging").font(.caption).foregroundStyle(Color.fg2)
            }
        } else if !others.isEmpty || item.made.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                if let failed {
                    Text(failed).font(.caption).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
                }
                Menu("Merge again as…") {
                    ProjectionItems(choices: others, merge: merge)
                    if item.made.count > 1 {
                        Section("Merged already") {
                            ForEach(item.made.dropFirst()) { m in
                                Button("Open the \(m.projection?.title.lowercased() ?? "first") one") { openMade(m.picture) }
                                    .identified("library.open.\(m.projection?.rawValue ?? "first")")
                            }
                        }
                    }
                }
                .menuStyle(.button)
                .controlButton(.quiet)
                .accessibilityLabel("Merge this panorama again as another projection")
                .identified("library.merge.again")
            }
        }
    }

    /// Any other shot and your server: its picture sent to be a photo among the server's, on its way, or there.
    private var photo: some View {
        HStack(spacing: 8) {
            if let going = sender.going[package] {
                ProgressView(value: going.share).tint(Color.pick)
                Button("Pause") { sender.pause(package) }
                    .controlButton(.quiet)
                    .accessibilityLabel("Pause sending this \(item.title.lowercased())")
                    .identified("library.pause")
            } else if sender.has(item.picture) {
                Text("On your server").font(.caption).foregroundStyle(Color.fg2)
                Spacer(minLength: 0)
            } else {
                Text(sender.failures[package] ?? (bytes > 0 ? PanoramaWords.bytes(bytes) : "")).font(.caption)
                    .foregroundStyle(sender.failures[package] == nil ? Color.fg2 : Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Send") {
                    let (picture, title) = (item.picture, item.title)
                    // What, how much and where it is filed, before it goes (WhereFilesGoView.swift).
                    asked = ToSend(what: title, bytes: bytes > 0 ? bytes : nil, kinds: [WhereFilesGo.photos], day: FootagePath.day(of: item.taken)) {
                        sender.send(photo: picture, title: title)
                    }
                }
                .controlButton(.quiet)
                .accessibilityLabel("Send this \(item.title.lowercased()) to your server")
                .identified("library.send")
            }
        }
        .frame(minHeight: 44)
        .task(id: item.picture) {
            let picture = item.picture
            bytes = await Self.line.run { ((try? FileManager.default.attributesOfItem(atPath: picture.path))?[.size] as? NSNumber)?.int64Value ?? 0 } ?? bytes
        }
    }

    /// A merged panorama and your server: sent from here, on its way, or there, with what the server has made of it.
    @ViewBuilder private var server: some View {
        let pictures = sender.pictures(package)
        HStack(spacing: 8) {
            if let going = sender.going[package] {
                ProgressView(value: going.share).tint(Color.pick)
                Button("Pause") { sender.pause(package) }
                    .controlButton(.quiet)
                    .accessibilityLabel("Pause sending this panorama")
                    .identified("library.pause")
            } else if !pictures.isEmpty {
                Text(sender.news(package) ? "Back from your server" : "On your server").font(.caption)
                    .foregroundStyle(sender.news(package) ? Color.warning : Color.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Menu("Open") {
                    ForEach(pictures) { p in
                        Button(p.name) {
                            sender.opened(p)
                            openServer(p.key, p.fileName)
                        }
                    }
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(Color.fg).frame(minHeight: 44)
                .accessibilityLabel("Open your server’s picture of it")
                .identified("library.server.open")
            } else if let there = sender.there[package], there.state != .receiving {
                Text(there.underWay ? "Your server is merging it" : "On your server").font(.caption).foregroundStyle(Color.fg2)
                Spacer(minLength: 0)
            } else {
                Text(sender.failures[package] ?? (bytes > 0 ? PanoramaWords.bytes(bytes) : "")).font(.caption)
                    .foregroundStyle(sender.failures[package] == nil ? Color.fg2 : Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Send") {
                    let folder = item.folder, finished = YourServer.shared.takesFinishedPanoramas
                    Task {
                        guard let files = await Task.detached(operation: { ServerPanoramas.local(folder, finished: finished)?.sent }).value else { return }
                        sender.send(folder, names: files.names)
                    }
                }
                .controlButton(.quiet)
                .accessibilityLabel("Send this panorama to your server")
                .identified("library.send")
            }
        }
        .task(id: item.picture) {
            let folder = item.folder, finished = YourServer.shared.takesFinishedPanoramas
            bytes = await Self.line.run { ServerPanoramas.local(folder, finished: finished)?.sent?.bytes ?? 0 } ?? bytes
        }
    }
}
