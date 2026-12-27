// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What Home → Videos shows (VideosPage.swift), as Photos does (the owner, 2026-12-26: "The video library should take
// inspiration from the photo library, its confusing to look for movies in takes instead of recents"): Recent, what was
// recorded, brought in or opened lately, the latest first, timelines, films and takes together; and the Library, a tile
// for every movie on the phone, newest first. A take not developed yet is one of them, with its own picture (Capture's
// TakePoster) and Develop under it, as a burst has Merge (ShotLibrary.swift). No web counterpart: its footage is the
// server's.

import AVFoundation
import Capture
import Combine
import Cut
import Metal
import MetalKernels
import Server
import SwiftUI

/// When each timeline, clip and take was last opened, and what was taken off Recent: kept beside the photos' Recent.
@MainActor
@Observable
final class VideoRecents {
    static let shared = VideoRecents()
    /// As many as the row shows.
    static let limit = 20

    nonisolated static func timeline(_ id: String) -> String { "timeline:" + id }
    nonisolated static func clip(_ key: String) -> String { "clip:" + key }
    nonisolated static func take(_ id: String) -> String { "take:" + id }

    private struct Kept: Codable {
        var opened: [String: Date] = [:]
        var hidden: [String: Date] = [:]
    }
    private var kept = Kept()
    private let file: URL?

    private init() {
        var support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        #if DEBUG
        // A stand-in library's own, as its photos' Recent is (RecentStore.swift).
        if StandInLibrary.on { support = Storage.documents.appendingPathComponent(".support", isDirectory: true) }
        #endif
        file = support?.appendingPathComponent("Recent/videos.json")
        if let file, let data = try? Data(contentsOf: file) { kept = (try? JSONDecoder().decode(Kept.self, from: data)) ?? Kept() }
    }

    func opened(_ id: String) {
        kept.opened[id] = Date()
        kept.hidden[id] = nil
        // The oldest go: what they name is dated by its file then.
        if kept.opened.count > 200 { kept.opened = Dictionary(uniqueKeysWithValues: kept.opened.sorted { $0.value > $1.value }.prefix(150).map { ($0.key, $0.value) }) }
        save()
    }

    /// Taken off the row until it is opened or changed again.
    func hide(_ id: String) {
        kept.hidden[id] = Date()
        save()
    }

    /// When `id` was last made, changed or opened; nil where it was taken off the row since.
    func when(_ id: String, made: Date) -> Date? {
        let last = max(made, kept.opened[id] ?? .distantPast)
        if let hidden = kept.hidden[id], hidden >= last { return nil }
        return last
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(kept).write(to: file, options: .atomic)
    }
}

/// The pictures of takes not developed yet: each made once, one at a time, and kept in the app's caches.
@MainActor
final class TakePictures {
    static let shared = TakePictures()
    /// The last shown: a long library's would be a hundred megabytes, and each is in the caches.
    private let images: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        return c
    }()
    private var lengths: [String: Double] = [:]
    /// Takes no picture could be made of: not tried again while the app runs.
    private var failed: Set<String> = []
    private let maker = Maker()

    /// Makes them, on a queue of its own: the decoder and the GPU are waited for.
    private final class Maker: @unchecked Sendable {
        private let queue = DispatchQueue(label: "take.pictures", qos: .utility)
        private var kernels: Kernels?

        func make(_ take: URL, to file: URL) async -> UIImage? {
            await withCheckedContinuation { done in
                queue.async {
                    do {
                        if self.kernels == nil {
                            guard let device = MTLCreateSystemDefaultDevice() else { return done.resume(returning: nil) }
                            self.kernels = try Kernels(device: device)
                        }
                        let image = UIImage(cgImage: try TakePoster.make(take: take, kernels: self.kernels!))
                        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? image.jpegData(compressionQuality: 0.85)?.write(to: file, options: .atomic)
                        done.resume(returning: image)
                    } catch {
                        Takes.shared.say("no picture of \(take.lastPathComponent): \(error)")
                        done.resume(returning: nil)
                    }
                }
            }
        }
    }

    private static func file(_ take: TakesModel.Take) -> URL {
        URL.cachesDirectory.appendingPathComponent("Takes/\(FootagePathName.cleaned(take.id)).jpg")
    }

    /// The take's picture; nil while a develop has the GPU, or where there is none to make.
    func picture(_ take: TakesModel.Take) async -> UIImage? {
        if let image = images.object(forKey: take.id as NSString) { return image }
        let file = Self.file(take)
        if let kept = await Task.detached(priority: .utility, operation: { UIImage(contentsOfFile: file.path) }).value {
            images.setObject(kept, forKey: take.id as NSString)
            return kept
        }
        guard take.toDevelop, !failed.contains(take.id), !DevelopQueue.shared.running else { return nil }
        let image = await maker.make(take.folder, to: file)
        if let image { images.setObject(image, forKey: take.id as NSString) }
        // In the background the GPU refuses: tried again another time.
        else if UIApplication.shared.applicationState == .active { failed.insert(take.id) }
        return image
    }

    /// How long the take is, from its mosaic's movie.
    func length(_ take: TakesModel.Take) async -> Double? {
        if let known = lengths[take.id] { return known }
        guard take.toDevelop else { return nil }
        let folder = take.folder
        let length = await Task.detached(priority: .utility) {
            try? await MosaicLayout.asset(MosaicLayout.movieURL(folder)).load(.duration).seconds
        }.value
        guard let length, length > 0 else { return nil }
        lengths[take.id] = length
        return length
    }

    func forget(_ take: TakesModel.Take) {
        images.removeObject(forKey: take.id as NSString)
        try? FileManager.default.removeItem(at: Self.file(take))
    }
}

/// A take's picture, as a clip's is shown (`ClipThumbnail`); a film where there is none.
struct TakePicture: View {
    let take: TakesModel.Take
    @State private var image: UIImage?

    var body: some View {
        Color.raised
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false).accessibilityHidden(true) }
                else { Image(systemName: "film").foregroundStyle(Color.muted).accessibilityHidden(true) }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: take.id) { image = await TakePictures.shared.picture(take) }
            // Not made while a develop had the GPU.
            .onReceive(DevelopQueue.shared.$running.removeDuplicates().dropFirst()) { running in
                if !running, image == nil { Task { image = await TakePictures.shared.picture(take) } }
            }
    }
}

/// One thing the page shows: a film (a clip: a take developed, a video brought in, a clip of your server), a take not
/// developed yet, or a timeline (in Recent).
enum VideoItem: Identifiable {
    case film(Footage, TakesModel.Take?)
    case take(TakesModel.Take)
    case timeline(Project)

    var id: String {
        switch self {
        case .film(let clip, _): VideoRecents.clip(clip.key)
        case .take(let take): VideoRecents.take(take.id)
        case .timeline(let p): VideoRecents.timeline(p.id)
        }
    }

    /// When it was recorded or brought in: a film stands where its take was recorded, developed when it may be.
    var taken: Date {
        switch self {
        case .film(let clip, let take): take?.recorded ?? clip.date
        case .take(let take): take.recorded
        case .timeline(let p): Date(timeIntervalSince1970: Double(p.updated) / 1000)
        }
    }

    /// When it was made: what puts it in Recent, until it is opened.
    var made: Date {
        if case .film(let clip, _) = self { return clip.date }
        return taken
    }

    var page: HomePage {
        switch self {
        case .film(let clip, _): .clip(clip.key)
        case .take(let take): .take(take.id)
        case .timeline(let p): .timeline(p.id)
        }
    }

    /// Its name, and what tells it from others of that name: a take's is when it was recorded, then which it was
    /// (`VideoLibrary.name`).
    var name: (title: String, rest: String?) {
        let whole = switch self {
        case .film(let clip, _): clip.name
        case .take(let take): VideoLibrary.name(run: take.run, take: take.title)
        case .timeline(let p): p.name
        }
        switch self {
        case .film(_, _?), .take:
            let parts = whole.components(separatedBy: " · ")
            return parts.count == 2 ? (parts[0], parts[1]) : (whole, nil)
        default: return (whole, nil)
        }
    }

    /// What it is, in a word or two, for Recent.
    var kind: String {
        switch self {
        case .film(let clip, let take): clip.onServer ? "Your server" : take == nil ? "Video" : "Film"
        case .take(let take): take.toDevelop ? "To develop" : "Take"
        case .timeline: "Timeline"
        }
    }

    /// Every movie on the phone, the newest first: each film, and each take no film was made of.
    @MainActor static func library(_ footage: [Footage], _ takes: [TakesModel.Take]) -> [VideoItem] {
        let of = Dictionary(takes.map { ($0.folder.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
        var filmed = Set<String>()
        var out: [VideoItem] = footage.map { clip in
            let take = clip.imported || clip.onServer ? nil : of[clip.url.deletingLastPathComponent().standardizedFileURL.path]
            if let take { filmed.insert(take.id) }
            return .film(clip, take)
        }
        out += takes.filter { !filmed.contains($0.id) }.map { .take($0) }
        return out.sorted { $0.taken > $1.taken }
    }
}

/// Recent: one row, slid sideways, as Photos' is.
struct VideoRecentRow: View {
    let items: [VideoItem]
    @State private var recents = VideoRecents.shared
    @State private var library = VideoLibrary.shared
    @State private var navigation = HomeNavigation.shared

    private var row: [(item: VideoItem, when: Date)] {
        (items + library.projects.map { .timeline($0) })
            .compactMap { item in recents.when(item.id, made: item.made).map { (item, $0) } }
            .sorted { $0.1 > $1.1 }
            .prefix(VideoRecents.limit).map { $0 }
    }

    var body: some View {
        let row = row
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                .accessibilityAddTraits(.isHeader)
            if row.isEmpty {
                Text("The videos you record or open show here.").font(.footnote).foregroundStyle(Color.fg2)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(row.enumerated()), id: \.element.item.id) { i, shown in
                            Button { navigation.path.append(shown.item.page) } label: { tile(shown.item, shown.when) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Remove from Recent", systemImage: "minus.circle") { recents.hide(shown.item.id) }
                                }
                                .identified("videos.recent.\(i)")
                                .accessibilityAction(named: "Remove from Recent") { recents.hide(shown.item.id) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
            }
        }
    }

    private func tile(_ item: VideoItem, _ when: Date) -> some View {
        let name = item.name
        let note = item.kind + (when == .distantPast ? "" : " · " + when.ago)
        return VStack(alignment: .leading, spacing: 0) {
            picture(item)
            VStack(alignment: .leading, spacing: 2) {
                Text(name.title).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                Text(note).font(.caption).foregroundStyle(Color.fg2).lineLimit(1)
            }
            .padding(8)
        }
        .frame(width: 164)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name.title, name.rest].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(note)
        .accessibilityHint("Opens it")
    }

    @ViewBuilder private func picture(_ item: VideoItem) -> some View {
        switch item {
        case .film(let clip, _): ClipThumbnail(clip: clip)
        case .take(let take): TakePicture(take: take)
        case .timeline(let p): TimelinePicture(project: p)
        }
    }
}

/// A timeline's picture: its first clip's, or a film.
struct TimelinePicture: View {
    let project: Project

    var body: some View {
        if let first = project.items.first.flatMap({ VideoLibrary.shared.clip($0.key) }) {
            ClipThumbnail(clip: first)
        } else {
            Color.raised.aspectRatio(16 / 9, contentMode: .fit)
                .overlay { Image(systemName: "film").foregroundStyle(Color.fg2).accessibilityHidden(true) }
        }
    }
}

/// The library's tiles, two across, as Photos' (`ShotLibraryGrid`).
struct VideoLibraryGrid: View {
    let items: [VideoItem]
    @State private var library = VideoLibrary.shared

    /// Each with its own number, the films' and the takes' counted apart: what the tests name them by.
    private var numbered: [(id: String, item: VideoItem)] {
        var films = 0, takes = 0
        return items.map { item in
            if case .take = item { takes += 1; return ("videos.take.\(takes - 1)", item) }
            films += 1
            return ("videos.clip.\(films - 1)", item)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Library").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityValue("\(items.count)")
                    .identified("videos.library")
                Spacer()
                // Every take at once: developed one after another, or sent to your server (TakesView.swift).
                NavigationLink(value: HomePage.takes) { Text("Develop or send all") }
                    .buttonStyle(ControlButtonStyle(tone: .quiet))
                    .identified("home.takes")
            }
            if library.importing > 0 {
                HStack { ProgressView(); Text("Bringing in \(library.importing)").font(.footnote).foregroundStyle(Color.fg2) }
            }
            if items.isEmpty {
                Text(library.scanning || !library.loaded ? "Looking for videos…" : "What you record with Tonalité’s camera shows here.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(numbered, id: \.item.id) { n in
                    switch n.item {
                    case .film(let clip, let take): FilmTile(clip: clip, take: take, id: n.id)
                    case .take(let take): TakeTile(take: take, id: n.id)
                    case .timeline: EmptyView()
                    }
                }
            }
        }
    }
}

/// A tile: the picture, the name and what is said of it, which open it; the bin; and what can be done with it, under.
private struct VideoTile<Picture: View, Under: View>: View {
    let item: VideoItem
    let details: String
    let id: String
    /// Nil where it can't be deleted now.
    let delete: (() -> Void)?
    @ViewBuilder let picture: Picture
    @ViewBuilder let under: Under

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { HomeNavigation.shared.path.append(item.page) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    picture
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name.title).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                        Text(details).font(.caption.monospacedDigit()).foregroundStyle(Color.fg2).lineLimit(2)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(8)
                    .padding(.trailing, 32)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens it")
            .identified(id)
            .overlay(alignment: .bottomTrailing) {
                if let delete {
                    Button(action: delete) {
                        Image(systemName: "trash").font(.subheadline).foregroundStyle(Color.fg2)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete \(item.name.title)")
                    .identified("videos.delete")
                }
            }
            under
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

/// A film: a take developed, a video brought in, or a clip of your server on its preview.
private struct FilmTile: View {
    let clip: Footage
    let take: TakesModel.Take?
    let id: String
    @State private var library = VideoLibrary.shared
    @State private var imported = ImportedFootage.shared
    @State private var server = YourServer.shared
    @State private var deleting = false

    private var details: String {
        let edit = library.edit(clip.key)
        return [VideoItem.film(clip, take).name.rest,
                clip.onServer || TakesModel.isServerFilm(clip.url.lastPathComponent) ? "your server" : nil,
                VideoModel.time(clip.duration),
                edit.isEmpty ? nil : ClipEditorView.summary(edit).lowercased()].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VideoTile(item: .film(clip, take), details: details, id: id, delete: { deleting = true }) {
            ClipThumbnail(clip: clip)
        } under: { EmptyView() }
        .contextMenu {
            if let take {
                Button("The take’s files", systemImage: "folder") { HomeNavigation.shared.path.append(.take(take.id)) }
            }
            importedMenu
        }
        .confirmationDialog(question, isPresented: $deleting, titleVisibility: .visible) {
            Button(clip.onServer ? "Remove from this iPhone" : "Delete", role: .destructive, action: delete)
        } message: { Text(consequence) }
    }

    private var question: String {
        clip.onServer ? "Remove this clip’s preview from this iPhone?" : take == nil ? "Delete this video from the phone?" : "Delete this take?"
    }

    private var consequence: String {
        if clip.onServer { return "It is taken out of every timeline here that uses it. The clip and its edit stay on your server." }
        if take == nil { return "It is taken out of every timeline that uses it. The original in Photos or Files stays." }
        let uses = library.uses(clip.key).count
        return "Its recording and its films leave this iPhone for good."
            + (uses == 0 ? "" : uses == 1 ? " A timeline uses it." : " \(uses) timelines use it.")
            + " A copy already on your server stays there."
    }

    private func delete() {
        if clip.onServer { ServerClips.shared.remove(clip.key) }
        else if let take { Task { await TakesModel.shared.delete(take) } }
        else { library.deleteImported(clip.key) }
    }

    /// A video brought in: sent to your server, or its space freed once there (ImportedFootage.swift).
    @ViewBuilder private var importedMenu: some View {
        if clip.imported, server.credentials != nil {
            if imported.canFree(clip.key) {
                Button("Free up space", systemImage: "externaldrive.badge.checkmark") {
                    Task { await imported.freeUpSpace(clip.key) }
                }
            } else if !imported.onServer(clip.key) {
                let title = imported.standing(clip.key) == .phone ? "Send it to your server" : imported.line(for: clip.key)
                // The folder alone (a menu's second line): the server's example names a file that isn't this one.
                let goes = imported.standing(clip.key) == .phone
                    ? server.whereFilesGo()?.kind(WhereFilesGo.imports).map { "Where it goes: \($0.folder)" } : nil
                Button {
                    Task { await imported.send([clip.key], asked: true) }
                } label: {
                    Label(title, systemImage: "arrow.up.circle")
                    if let goes { Text(goes) }
                }
                // VoiceOver reads a menu's first line alone.
                .accessibilityLabel(goes.map { "\(title). \($0)" } ?? title)
                .disabled(imported.standing(clip.key) != .phone || imported.sending)
            }
        }
    }
}

/// A take not developed yet, with Develop under it, as a burst has Merge.
private struct TakeTile: View {
    let take: TakesModel.Take
    let id: String
    @State private var model = TakesModel.shared
    @State private var jobs = ServerJobs.shared
    @ObservedObject private var develop = DevelopQueue.shared
    @State private var length: Double?
    @State private var deleting = false
    @State private var asked: ToDevelop?

    var body: some View {
        let developing = model.isDeveloping(take), waits = model.waits(take)
        let details = [VideoItem.take(take).name.rest, length.map(VideoModel.time),
                       take.toDevelop ? nil : model.standing(take) == "Server" ? "on your server" : nil].compactMap { $0 }.joined(separator: " · ")
        VideoTile(item: .take(take), details: details, id: id, delete: developing || waits ? nil : { deleting = true }) {
            TakePicture(take: take)
        } under: {
            under(developing: developing, waits: waits)
                .padding(.horizontal, 8).padding(.bottom, 8)
        }
        .task(id: take.id) { length = await TakePictures.shared.length(take) }
        .confirmationDialog("Delete this take?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.delete(take) } }
        } message: {
            Text("It was not developed: its recording leaves this iPhone for good. A copy already on your server stays there.")
        }
        .developSheet($asked)
    }

    @ViewBuilder private func under(developing: Bool, waits: Bool) -> some View {
        HStack(spacing: 8) {
            if developing {
                ProgressView(value: develop.currentFraction).tint(Color.fg)
                    .accessibilityLabel("Developing")
                Button("Pause") { model.pauseDevelop() }
                    .buttonStyle(ControlButtonStyle(tone: .quiet))
                    .accessibilityLabel("Pause developing this take")
                    .identified("videos.develop.pause")
            } else if waits {
                ProgressView(value: 0).tint(Color.fg)
                // As tall as the tile beside it, with its button.
                Text("Waiting").font(.caption).foregroundStyle(Color.fg2).frame(minHeight: Metrics.control)
            } else if let job = jobs.job(for: .develop(take: take.id)), job.isActive {
                ProgressView(value: job.done).tint(Color.fg)
                Text("On your server").font(.caption).foregroundStyle(Color.fg2)
            } else if take.toDevelop || model.serverCanDevelop(take) {
                Text(take.developFailed == nil ? "To develop" : "The last develop failed").font(.caption).foregroundStyle(Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Develop") { asked = ToDevelop(takes: [take]) }
                    .buttonStyle(ControlButtonStyle(tone: .quiet))
                    .accessibilityLabel("Develop this take")
                    .identified("videos.develop")
            }
        }
    }
}
