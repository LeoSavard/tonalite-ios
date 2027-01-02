// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library of what the camera took (ShotLibrary.swift) on the Photos page: searched, sorted and filtered by what each photo says
// of itself, several chosen to do one thing to all, and where each one is (the owner, 2027-01-02: "Since all the images already hold
// tags, we could sort and search the library using them. There should be a select function where we can do an action on multiple
// images. We should also show a "external drive" icon for files stored on the external device and a phone icon for the ones stored in
// the phone's folder. Images that are on the external drive should still be shown in the library, with the drive icon turning yellow
// when the disk is absent and red if the disk is present but the file is not on it"). A photo that cannot be reached is shown from the
// picture kept on the phone (ShotPreviews.swift). What is searched and how is Library's (ShotIndex.swift). No web counterpart: its
// folders are the server's.

import Library
import Server
import Stitch
import SwiftUI

/// The library's tiles, two across, under its search and its filters.
struct ShotLibraryGrid: View {
    let open: (URL) -> Void
    /// A photo of your server: its key and file name.
    let openServer: (String, String) -> Void
    @State private var sender = PanoramaSender.shared
    @State private var library = ShotLibrary.shared
    @State private var queue = MergeQueue.shared
    @State private var navigation = HomeNavigation.shared
    /// The filters' rows are unfolded.
    @State private var filtering = false
    /// A photo out of reach, its kept picture looked at.
    @State private var looking: ShotLibrary.Item?

    var body: some View {
        let shown = library.shown
        VStack(alignment: .leading, spacing: 12) {
            header(shown.count)
            if let problem = library.problem { Text(problem).font(.footnote).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true) }
            merging
            if let moving = library.moving {
                VStack(alignment: .leading, spacing: 6) {
                    Text(moving.words).font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2)
                    ProgressView(value: Double(moving.done), total: Double(max(moving.of, 1))).tint(Color.fg)
                }
                .keepsScreenOn("moving photos")
                .accessibilityElement(children: .combine)
                .identified("library.moving")
            }
            if library.read, library.items.isEmpty {
                Text("What you take with Tonalité’s camera shows here.").font(.footnote).foregroundStyle(Color.fg2)
            } else if library.read {
                LibrarySearch(filtering: $filtering)
                if filtering { LibraryFilters() }
                if shown.isEmpty {
                    Text("No photo is all of that.").font(.footnote).foregroundStyle(Color.fg2).identified("library.none")
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(Self.months(shown, by: library.query.order)) { month in
                    Section {
                        ForEach(month.items) { tile($0) }
                    } header: {
                        if let title = month.title {
                            Text(title).font(.subheadline).foregroundStyle(Color.fg2)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                                .accessibilityAddTraits(.isHeader)
                                .identified("library.month")
                        }
                    }
                }
            }
        }
        .task(id: "\(queue.ended) \(navigation.camera)") { await library.refresh() }
        // A drive plugged in or pulled out while this is looked at: iOS tells no app.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                if Storage.shared.hasDrive, await Storage.shared.changed() { await library.refresh() }
            }
        }
        .task(id: sender.ended) { await sender.look() }
        .fullScreenCover(item: $looking) { OutOfReach(item: $0) }
    }

    private func header(_ shown: Int) -> some View {
        HStack {
            let all = library.items.count
            Text(shown == all ? "Library" : "Library · \(shown) of \(all)").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue("\(shown)")
                .identified("library.header")
            Spacer(minLength: 0)
            if !library.items.isEmpty {
                Button(library.chosen == nil ? "Select" : "Cancel") { library.chosen = library.chosen == nil ? [] : nil }
                    .controlButton(.quiet)
                    .identified("library.select")
            }
        }
    }

    private func tile(_ item: ShotLibrary.Item) -> some View {
        let id = item.id, chosen = library.chosen?.contains(id)
        return ShotTile(item: item, waiting: queue.has(item.folder), share: queue.share(item.folder),
                        failed: queue.failures[item.folder.lastPathComponent], open: {
                            if chosen != nil { library.chosen?.formSymmetricDifference([id]) } else if item.isThere { open(item.picture) } else { looking = item }
                        },
                        openMade: open,
                        merge: { queue.add(item.folder, kind: item.kind, projection: $0, again: item.merged) }, openServer: openServer,
                        delete: { Task { await library.delete([item]) } }, chosen: chosen)
    }

    /// The tiles by the month they were taken in, where they are in the order of their dates; else all together.
    struct Month: Identifiable {
        let id: String
        let title: String?
        var items: [ShotLibrary.Item]
    }
    static func months(_ items: [ShotLibrary.Item], by order: ShotQuery.Order) -> [Month] {
        guard order == .newest || order == .oldest else { return [Month(id: "all", title: nil, items: items)] }
        var out: [Month] = []
        for item in items {
            let c = Calendar.current.dateComponents([.year, .month], from: item.taken), id = "\(c.year ?? 0)-\(c.month ?? 0)"
            if out.last?.id == id { out[out.count - 1].items.append(item) } else {
                out.append(Month(id: id, title: item.taken.formatted(.dateTime.month(.wide).year()), items: [item]))
            }
        }
        return out
    }

    /// Everything not merged yet, at once, as the takes page develops its takes (the owner, 2027-01-02: "The photos menu does not […]
    /// offer to merge in bulk"); and, while the queue works, how far it is and the way to stop it.
    @ViewBuilder private var merging: some View {
        let left = library.toMerge.count
        if left > 0, library.chosen == nil {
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

/// Where a photo's files are: the phone; the drive, yellow where it is not plugged in, red where the photo is not on it any more.
struct PlaceMark: View {
    let entry: ShotIndex.Entry
    let standing: ShotIndex.Standing

    var body: some View {
        Image(systemName: standing == .phone ? "iphone" : standing == .missing ? "externaldrive.badge.xmark" : "externaldrive")
            .font(.caption).foregroundStyle(standing == .away ? Color.warning : standing == .missing ? Color.danger : Color.fg2)
            .accessibilityLabel(Self.words(standing, entry.place))
            .identified("library.place.\(standing.rawValue)")
    }

    static func words(_ standing: ShotIndex.Standing, _ place: ShotIndex.Place) -> String {
        let name = if case .drive(_, let name) = place { name } else { "the drive" }
        return switch standing {
        case .phone: "On this iPhone"
        case .drive: "On \(name)"
        case .away: "On \(name), which isn’t plugged in"
        case .missing: "Not on \(name) any more"
        }
    }
}

// MARK: Looking for one

private struct LibrarySearch: View {
    @Binding var filtering: Bool
    @State private var library = ShotLibrary.shared
    @FocusState private var typing: Bool

    /// How many of the filters' rows leave something out.
    private var on: Int {
        let q = library.query
        return [!q.kinds.isEmpty, !q.lenses.isEmpty, !q.standings.isEmpty, q.toMerge, q.depth].count { $0 } + (q.order == .newest ? 0 : 1)
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.muted).accessibilityHidden(true)
                TextField("Kind, lens, date, ISO…", text: $library.query.words)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($typing)
                    .onChange(of: typing) { library.typing = typing }
                    .onDisappear { library.typing = false }
                    .foregroundStyle(Color.fg)
                    .accessibilityLabel("Search the library")
                    .identified("library.search")
                if !library.query.words.isEmpty {
                    Button { library.query.words = "" } label: { Label("Clear the search", systemImage: "xmark.circle.fill") }
                        .labelStyle(.iconOnly).foregroundStyle(Color.muted)
                        .identified("library.search.clear")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).strokeBorder(Color.line, lineWidth: 1))
            Button(on == 0 ? "Filter" : "Filter · \(on)") { withAnimation(.easeOut(duration: 0.2)) { filtering.toggle() } }
                .chip(pressed: filtering || on > 0)
                .accessibilityValue(on == 0 ? "None" : "\(on)")
                .accessibilityHint(filtering ? "Folds the filters away" : "Unfolds the filters and the order")
                .identified("library.filter")
        }
    }
}

/// The filters under the search, a row each: what the photos there are, and no other.
private struct LibraryFilters: View {
    @State private var library = ShotLibrary.shared

    private static let kinds: [(String, String)] = [("panorama", "Panorama"), ("hdr", "HDR"), ("burst", "Burst"), ("lowLight", "Low light"), ("cameras", "Three cameras"),
                                                    ("print", "Printed photo"), ("photo", "Single"), ("merged", "Merged photos")]
    private static let lenses: [(String, String)] = [("main", "Main"), ("telephoto", "Telephoto"), ("ultraWide", "Ultra wide"), ("front", "Front")]
    private static let standings: [(ShotIndex.Standing, String)] = [(.phone, "This iPhone"), (.drive, "The drive"), (.away, "Drive unplugged"), (.missing, "Gone from the drive")]

    var body: some View {
        let items = library.items, kinds = Set(items.map(\.entry.kind)), lenses = Set(items.flatMap(\.entry.lenses)), places = Set(items.map(\.standing))
        VStack(alignment: .leading, spacing: 12) {
            row("Order") {
                ForEach([(ShotQuery.Order.newest, "Newest"), (.oldest, "Oldest"), (.largest, "Largest"), (.kind, "By kind")], id: \.0) { order, name in
                    Button(name) { library.query.order = order }
                        .chip(pressed: library.query.order == order)
                        .accessibilityAddTraits(library.query.order == order ? .isSelected : [])
                        .identified("library.order.\(order.rawValue)")
                }
            }
            if kinds.count > 1 {
                row("Kind") { ForEach(Self.kinds.filter { kinds.contains($0.0) }, id: \.0) { k, name in toggle(name, k, in: \.kinds, id: "library.kind.\(k)") } }
            }
            if lenses.count > 1 {
                row("Lens") { ForEach(Self.lenses.filter { lenses.contains($0.0) }, id: \.0) { l, name in toggle(name, l, in: \.lenses, id: "library.lens.\(l)") } }
            }
            if places.count > 1 {
                row("Where") { ForEach(Self.standings.filter { places.contains($0.0) }, id: \.0) { s, name in toggle(name, s, in: \.standings, id: "library.where.\(s.rawValue)") } }
            }
            row("Only") {
                Button("Not merged") { library.query.toMerge.toggle() }.chip(pressed: library.query.toMerge).identified("library.only.toMerge")
                Button("With depth") { library.query.depth.toggle() }.chip(pressed: library.query.depth).identified("library.only.depth")
            }
            if library.query != ShotQuery() {
                Button("Clear all") { library.query = ShotQuery() }.controlButton(.quiet).identified("library.clear")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .identified("library.filters")
    }

    private func row(_ title: String, @ViewBuilder _ chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Color.fg2)
            Wrap(spacing: 6) { chips() }
        }
    }

    private func toggle<V: Hashable>(_ name: String, _ value: V, in set: WritableKeyPath<ShotQuery, Set<V>>, id: String) -> some View {
        let on = library.query[keyPath: set].contains(value)
        return Button(name) { library.query[keyPath: set].formSymmetricDifference([value]) }
            .chip(pressed: on).accessibilityAddTraits(on ? .isSelected : []).identified(id)
    }
}

// MARK: Several at once

/// At the foot of the Photos page while photos of the library are chosen: what can be done to all of them. Each says how many of them it
/// is for, and is greyed where it is for none.
struct LibrarySelectionBar: View {
    @State private var library = ShotLibrary.shared
    @State private var queue = MergeQueue.shared
    @State private var sender = PanoramaSender.shared
    @State private var deleting = false

    var body: some View {
        let chosen = library.chosenItems
        let merge = chosen.filter { $0.mergeable && !queue.has($0.folder) }
        let send = chosen.filter(sendable)
        let out = chosen.filter { $0.standing == .phone }, back = chosen.filter { $0.standing == .drive }
        let gone = chosen.filter { $0.standing != .away && !queue.has($0.folder) && sender.going[$0.id] == nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(chosen.count) selected").font(.subheadline.monospacedDigit()).foregroundStyle(Color.fg2)
                    .identified("library.selected")
                Spacer()
                let all = Set(library.shown.map(\.id)), every = !all.isEmpty && library.chosen == all
                Button(every ? "None" : "All") { library.chosen = every ? [] : all }
                    .controlButton(.quiet)
                    .accessibilityHint(every ? "" : "Every photo the search and the filters leave")
                    .identified("library.selected.all")
                Button("Done") { library.chosen = nil }
                    .controlButton(.quiet)
                    .identified("library.selected.done")
            }
            Wrap {
                action("Merge", merge.count, id: "merge") {
                    for item in merge.sorted(by: { $0.taken < $1.taken }) { queue.add(item.folder, kind: item.kind) }
                    library.chosen = nil
                }
                if YourServer.shared.takesPhotos || YourServer.shared.takesFinishedPanoramas || YourServer.shared.mergesPanoramas {
                    action("Send", send.count, id: "send") { self.send(send) }
                }
                if Storage.shared.hasDrive {
                    let plugged = Storage.shared.driveFolder != nil && library.moving == nil
                    action("Move to the drive", plugged ? out.count : 0, id: "toDrive") { move(out, toDrive: true) }
                    action("Bring to this iPhone", plugged ? back.count : 0, id: "toPhone") { move(back, toDrive: false) }
                }
                action("Delete", gone.count, id: "delete") { deleting = true }
            }
        }
        .padding(12)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        .confirmationDialog("Delete \(gone.count == 1 ? "this photo" : "these \(gone.count) photos")?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete \(gone.count)", role: .destructive) {
                library.chosen = nil
                Task { await library.delete(gone) }
            }
        } message: {
            Text("Their files are deleted for good, their merges too, on this iPhone and on the drive.")
        }
    }

    private func action(_ name: String, _ n: Int, id: String, _ act: @escaping () -> Void) -> some View {
        Button(n == 0 ? name : "\(name) · \(n)", action: act)
            .chip().disabled(n == 0)
            .accessibilityLabel(name).accessibilityValue(n == 0 ? "None of them" : "\(n)")
            .identified("library.selected.\(id)")
    }

    private func move(_ items: [ShotLibrary.Item], toDrive: Bool) {
        library.chosen = nil
        Task { await library.move(items, toDrive: toDrive) }
    }

    /// One the server takes, that it does not have and that is not on its way.
    private func sendable(_ item: ShotLibrary.Item) -> Bool {
        guard item.isThere, !item.mergeable, !queue.has(item.folder), sender.going[item.id] == nil else { return false }
        let server = YourServer.shared
        return item.kind == .panorama ? (server.mergesPanoramas || server.takesFinishedPanoramas) && sender.there[item.id] == nil
            : server.takesPhotos && !sender.has(item.picture)
    }

    private func send(_ items: [ShotLibrary.Item]) {
        library.chosen = nil
        let finished = YourServer.shared.takesFinishedPanoramas
        for item in items where item.kind != .panorama { sender.send(photo: item.picture, title: item.title) }
        Task {
            for item in items where item.kind == .panorama {
                let folder = item.folder
                guard let files = await Task.detached(operation: { ServerPanoramas.local(folder, finished: finished)?.sent }).value else { continue }
                sender.send(folder, names: files.names)
            }
        }
    }
}

// MARK: One out of reach

/// A photo whose drive is not there, or that is not on it any more, as the phone keeps it.
private struct OutOfReach: View {
    let item: ShotLibrary.Item
    @State private var image: UIImage?
    @State private var zoom = 1.0
    @GestureState private var pinch = 1.0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: { Label("Back", systemImage: "chevron.backward") }
                    .controlButton(.quiet).identified("library.kept.back")
                Spacer()
            }
            .padding(.horizontal, 12)
            Color.clear.overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().scaleEffect(max(1, zoom * pinch))
                        .accessibilityLabel("\(item.title), \(item.details)").accessibilityAddTraits(.isImage)
                        .identified("library.kept")
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }.onEnded { v in withAnimation { zoom = min(max(1, zoom * v.magnification), 6) } })
            VStack(alignment: .leading, spacing: 8) {
                Text(item.details).font(.subheadline).foregroundStyle(Color.fg)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    PlaceMark(entry: item.entry, standing: item.standing).accessibilityHidden(true)
                    Text(PlaceMark.words(item.standing, item.entry.place) + ".").font(.footnote).foregroundStyle(Color.fg2)
                        .fixedSize(horizontal: false, vertical: true).identified("library.kept.where")
                }
                if item.standing == .missing {
                    Button("Remove from the library") {
                        ShotLibrary.shared.forget([item.id])
                        dismiss()
                    }
                    .chip().identified("library.kept.forget")
                } else {
                    Text("Plug the drive in to edit it.").font(.footnote).foregroundStyle(Color.fg2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .background(Color.ground)
        .goesBack(bySwipe: true) { dismiss() }
        .task {
            let picture = item.picture
            image = await Task.detached(priority: .userInitiated) { ShotPreviews.shared.shown(of: picture) }.value
        }
    }
}
