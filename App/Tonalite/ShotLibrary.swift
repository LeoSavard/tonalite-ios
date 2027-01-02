// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library of what this phone's camera took (the owner, 2026-12-24: "There is no library with the images that have
// been taken recently […] have the library underneath with a small chin with the details of the image, especially if it
// has not been merged yet"): on the Photos page under Recent, a tile a shot, panorama, bracket or burst of the Shots
// folder (Storage.swift), newest first; under its picture what it is, and whether it still waits to be merged, with
// Merge there (MergeQueue.swift). No web counterpart: its folders are the server's.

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
        var id: String { folder.path }
        var mergeable: Bool { kind != .single && !merged }
    }

    private(set) var items: [Item] = []
    /// What waits to be merged and is not asked for yet.
    var toMerge: [Item] { items.filter { $0.mergeable && !MergeQueue.shared.has($0.folder) } }
    /// All of it into the queue, the oldest first.
    func mergeAll() { for item in toMerge.reversed() { MergeQueue.shared.add(item.folder, kind: item.kind) } }
    private(set) var read = false

    func refresh() async {
        let folders = Storage.shared.folders("Shots")
        items = await Task.detached(priority: .userInitiated) { Self.list(folders) }.value
        read = true
    }

    /// Deletes what was taken, its frames and its merges: for good, the app has no bin. What the server has stays there,
    /// and a photo opened from it keeps its own copy and edit.
    func delete(_ item: Item) async {
        let folder = item.folder
        // Only a folder of the library itself.
        guard Storage.shared.folders("Shots").contains(where: { $0.standardizedFileURL == folder.deletingLastPathComponent().standardizedFileURL }) else { return }
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.removeItem(at: folder)
                ShotPreviews.shared.forget(folder)
            }.value
            problem = nil
        } catch {
            problem = "\(item.title) could not be deleted: \(error.localizedDescription)"
        }
        await refresh()
    }

    /// Why the last deletion failed.
    private(set) var problem: String?

    nonisolated private static func list(_ roots: [URL]) -> [Item] {
        roots.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.creationDateKey])) ?? [] }
            .compactMap(item)
            // Of one second, by their names: the later last.
            .sorted { ($0.taken, $0.folder.lastPathComponent) > ($1.taken, $1.folder.lastPathComponent) }
    }

    nonisolated private static func item(_ folder: URL) -> Item? {
        // What the shot says itself, else its name (Library's TakenDate): a folder moved to the drive is as new as the move. Of photos
        // merged from before, which say nothing, the folder's own.
        let pano = try? Panorama.read(folder), shot = pano == nil ? try? Shot.read(folder) : nil
        let print = pano == nil && shot == nil ? try? PrintCapture.Package.read(folder) : nil
        let taken = TakenDate.of(record: pano?.taken ?? shot?.taken ?? print?.taken, name: folder.lastPathComponent)
            ?? (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        let when = taken.formatted(date: .abbreviated, time: .shortened)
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
            return Item(folder: folder, kind: n > 1 ? .panorama : .single, picture: picture, merged: !made.isEmpty,
                        title: n > 1 ? "Panorama" : "Photo", details: "\(n) frame\(n == 1 ? "" : "s"), \(lens(p.lens))\(drawn) · \(when)", taken: taken,
                        made: made, choices: Merge.choices(p))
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
            return Item(folder: folder, kind: last.kind, picture: picture, merged: made != nil, title: title,
                        details: what + (s.depth == nil ? "" : ", depth") + " · " + when, taken: taken)
        }
        // A paper print's close-ups (PrintCamera.swift): merged, or waiting to be.
        if let p = print, !p.frames.isEmpty {
            let n = p.frames.count
            guard let picture = whole ?? there(p.overview?.file ?? p.frames[0].file) ?? there(p.frames[0].file) else { return nil }
            return Item(folder: folder, kind: n > 1 ? .print : .single, picture: picture, merged: whole != nil, title: MergeKind.print.title,
                        details: "\(n) close-up\(n == 1 ? "" : "s") · \(when)", taken: taken)
        }
        // Photos taken before, merged into one (MergePhotos.swift): the merge alone.
        if let merge = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .first(where: { $0.lastPathComponent.hasPrefix("merged_") && $0.pathExtension == "dng" }) {
            let title = folder.lastPathComponent.hasPrefix(MergeKind.print.folder + "-") ? MergeKind.print.title : "Merged photos"
            return Item(folder: folder, kind: .single, picture: merge, merged: true, title: title, details: when, taken: taken)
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

/// The library's tiles, two across.
struct ShotLibraryGrid: View {
    let open: (URL) -> Void
    /// A photo of your server: its key and file name.
    let openServer: (String, String) -> Void
    @State private var sender = PanoramaSender.shared
    @State private var library = ShotLibrary.shared
    @State private var queue = MergeQueue.shared
    @State private var navigation = HomeNavigation.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Library").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue("\(library.items.count)")
                .identified("library.header")
            if let problem = library.problem { Text(problem).font(.footnote).foregroundStyle(Color.warning) }
            merging
            if library.read, library.items.isEmpty {
                Text("What you take with Tonalité’s camera shows here.").font(.footnote).foregroundStyle(Color.fg2)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(library.items) { item in
                    ShotTile(item: item, waiting: queue.has(item.folder), share: queue.share(item.folder),
                             failed: queue.failures[item.folder.lastPathComponent], open: { open(item.picture) },
                             openMade: open,
                             merge: { queue.add(item.folder, kind: item.kind, projection: $0, again: item.merged) }, openServer: openServer,
                             delete: { Task { await library.delete(item) } })
                }
            }
        }
        .task(id: "\(queue.ended) \(navigation.camera)") { await library.refresh() }
        .task(id: sender.ended) { await sender.look() }
    }

    /// Everything not merged yet, at once, as the takes page develops its takes (the owner, 2027-01-02: "The photos menu does not […]
    /// offer to merge in bulk"); and, while the queue works, how far it is and the way to stop it.
    @ViewBuilder private var merging: some View {
        let left = library.toMerge.count
        if left > 0 {
            WideButton(left == 1 ? "Merge the one that isn’t yet" : "Merge all \(left) not merged yet", systemImage: "square.2.layers.3d", quiet: true) { library.mergeAll() }
                .identified("library.merge.all")
        }
        if let what = queue.standing {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(what).font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2).lineLimit(1)
                    ProgressView(value: queue.progress).tint(Color.fg)
                }
                .accessibilityElement(children: .combine)
                .identified("library.merging")
                if !queue.waiting.isEmpty {
                    Button { queue.clear() } label: { Text("Stop after this").padding(.horizontal, 12) }
                        .controlButton()
                        .identified("library.merging.stop")
                }
            }
        }
    }
}

private struct ShotTile: View {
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
    @State private var deleting = false
    @State private var image: UIImage?
    /// The picture `image` is of: read once, not again each time the tile comes back on the screen.
    @State private var shown: URL?
    /// The tiles' pictures and sizes, those of the tiles on the screen first (Library's PictureLine.swift).
    private static let line = PictureLine("library")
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
                        Text(item.title).font(.subheadline).foregroundStyle(Color.fg)
                        Text(item.details).font(.caption).foregroundStyle(Color.fg2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(8)
                    .padding(.trailing, 32)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .identified("library.shot")
            .overlay(alignment: .bottomTrailing) {
                // Not while it is being merged or sent.
                if !waiting, sender.going[package] == nil {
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
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("Its files leave this iPhone for good, its merges too." + (sender.there[package] == nil ? "" : " Your server keeps its copy."))
            }
            if item.mergeable {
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
