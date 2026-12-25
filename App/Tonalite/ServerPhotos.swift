// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode: the server's photos, browsed and edited from the phone (tonality-editor, docs/DEVICES.md, "Library
// mode"; the web's folder browser, web/src/lib/components/Folders.svelte, and its Home's recent list). A photo opened
// here is developed on the phone from the server's proxy (`ProxyDecode`), and its history is the server's: every
// checkpoint goes there (`EditorModel.openServer`), nothing is kept on the phone but Recent's thumbnail.

import History
import Server
import SwiftUI

/// A photo on the server, open in the editor: its key, and how its history there is kept in step.
struct ServerPhoto {
    static let recentPrefix = "server:"

    let key: String
    let fileName: String
    /// The version the edit is, on the server (the phone's `History.head` follows it).
    var head: String
    var etag: String
    /// Each version's edit as the server holds it, by node: a save is written over the base's, so fields the phone
    /// doesn't know are kept (DESIGN.md, "The edit format").
    var trees: [String: ServerEdit]

    init(key: String, fileName: String, history: ServerHistory) {
        self.key = key
        self.fileName = fileName
        head = history.head
        etag = history.nodes.first { $0.id == history.head }?.etag ?? ""
        trees = Dictionary(history.nodes.map { ($0.id, $0.edit) }, uniquingKeysWith: { _, b in b })
    }

    /// What Recent lists it under.
    var recentKey: String { Self.recentPrefix + key }

    mutating func update(with history: ServerHistory) {
        head = history.head
        etag = history.nodes.first { $0.id == history.head }?.etag ?? etag
        trees = Dictionary(history.nodes.map { ($0.id, $0.edit) }, uniquingKeysWith: { _, b in b })
    }
}

extension History {
    /// The server's history as the phone's: the same tree, each node's edit read as a recipe.
    init(server: ServerHistory) {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ s: String) -> Date { parser.date(from: s) ?? plain.date(from: s) ?? Date() }
        let nodes = server.nodes.map { n in
            Node(
                id: n.id, parent: n.parent, recipe: n.edit.recipe, created: date(n.created), updated: date(n.created),
                kind: Kind(rawValue: n.kind) ?? .save, label: n.label, session: n.session, exported: n.exported)
        }
        self.init(nodes: nodes, head: server.head)
    }
}

// MARK: - Browsing

/// The server's folders and recent photos, as the web's Home and folder browser show them; tapping a photo opens it.
struct ServerBrowser: View {
    /// A photo chosen: its key on the server, and its file name.
    let open: (String, String) -> Void
    /// A panorama merged on this phone from the panoramas' page: its DNG.
    let openFile: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var roots: [ServerFolderRoot]?
    @State private var recent: [ServerRecent] = []
    @State private var failure: String?

    private let client = ServerClient()

    var body: some View {
        NavigationStack {
            List {
                if !recent.isEmpty {
                    // As Home lists the phone's recent photos: tiles, each as its edit renders it (the server's thumb).
                    Section("Recent on your server") {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(recent) { r in
                                Button { open(r.assetKey, r.fileName); dismiss() } label: {
                                    ServerTile(key: r.assetKey, name: r.fileName, client: client)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(r.fileName)
                                .accessibilityHint("Opens it")
                                .identified("server.recent.\(r.fileName)")
                                .contextMenu {
                                    // As the phone's Recent offers it (the server's S-16): off the server's Recent too.
                                    Button("Remove from Recent", systemImage: "minus.circle") {
                                        recent.removeAll { $0.assetKey == r.assetKey }
                                        YourServer.removeFromRecent(ServerPhoto.recentPrefix + r.assetKey)
                                    }
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    }
                }
                if YourServer.shared.mergesPanoramas || YourServer.shared.takesFinishedPanoramas {
                    // The phone's panoramas kept there, and what can be made of each (ServerPanoramas.swift).
                    Section {
                        NavigationLink(value: PanoramasPlace()) {
                            Label("Panoramas", systemImage: "pano")
                        }
                        .accessibilityHint("The panoramas on your server, and those on this phone that can go there")
                        .identified("server.panoramas")
                    }
                }
                Section("Folders") {
                    if let roots {
                        if roots.isEmpty { Text("Your server has no folders to browse.").foregroundStyle(Color.fg2) }
                        ForEach(roots) { root in
                            NavigationLink(value: Place(root: root, dir: "")) {
                                Label(root.name, systemImage: "folder")
                            }
                            .identified("server.root.\(root.name)")
                        }
                    } else if let failure {
                        Text(failure).foregroundStyle(Color.warning)
                    } else {
                        ProgressView().accessibilityLabel("Asking your server")
                    }
                }
            }
            .navigationTitle("Your server’s photos")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Place.self) { place in
                ServerFolderView(place: place, client: client) { key, name in open(key, name); dismiss() }
            }
            .navigationDestination(for: PanoramasPlace.self) { _ in
                ServerPanoramas { key, name in open(key, name); dismiss() } openFile: { url in openFile(url); dismiss() }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.tint(Color.fg) } }
            .task { await load() }
        }
        .tint(Color.pick)
    }

    /// The panoramas' page.
    struct PanoramasPlace: Hashable {}

    /// A folder on the server: a root, and a path inside it.
    struct Place: Hashable {
        let root: ServerFolderRoot
        let dir: String
        var name: String { dir.isEmpty ? root.name : String(dir.split(separator: "/").last ?? "") }
    }

    private func load() async {
        guard let (server, token) = YourServer.shared.credentials else {
            failure = "Pair a server first (Settings → Your server)."
            return
        }
        async let folders = client.folders(server: server, token: token)
        async let opened = client.recent(server: server, token: token)
        do {
            roots = try await folders
        } catch {
            failure = "\(error)"
        }
        recent = (try? await opened) ?? []
    }
}

/// One folder: its subfolders, then its photos.
struct ServerFolderView: View {
    let place: ServerBrowser.Place
    let client: ServerClient
    let open: (String, String) -> Void
    @State private var listing: ServerListing?
    @State private var failure: String?
    @State private var opening: String?

    var body: some View {
        List {
            if let listing {
                if listing.folders.isEmpty && listing.files.isEmpty {
                    Text("Nothing to open here.").foregroundStyle(Color.fg2)
                }
                ForEach(listing.folders, id: \.self) { folder in
                    NavigationLink(value: ServerBrowser.Place(root: place.root, dir: place.dir.isEmpty ? folder : place.dir + "/" + folder)) {
                        Label(folder, systemImage: "folder")
                    }
                    .identified("server.folder.\(folder)")
                }
                ForEach(listing.files) { file in
                    Button { openFile(file.name) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "photo").foregroundStyle(Color.fg2).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                                Text(Self.details(file)).font(.caption).foregroundStyle(Color.fg2)
                            }
                            Spacer()
                            if opening == file.name {
                                ProgressView()
                            } else if file.edited {
                                // The web's chip: its edit is in a sidecar beside it.
                                Text("edited").font(.caption).foregroundStyle(Color.fg2)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
                            }
                        }
                    }
                    .disabled(opening != nil)
                    .accessibilityLabel(file.edited ? "\(file.name), edited, \(Self.details(file))" : "\(file.name), \(Self.details(file))")
                    .identified("server.file.\(file.name)")
                }
                if listing.truncated {
                    Text("This folder holds more than can be listed; the first 5,000 are shown.").font(.footnote).foregroundStyle(Color.fg2)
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

    private func load() async {
        guard let (server, token) = YourServer.shared.credentials else { return }
        do {
            listing = try await client.list(server: server, token: token, root: place.root.index, dir: place.dir)
        } catch {
            failure = "\(error)"
        }
    }

    /// Its size and when it was last changed, as the web's listing shows the size ("41.2 MB · 26 Oct 2026").
    static func details(_ file: ServerListing.File) -> String {
        let size = String(format: "%.1f MB", Double(file.size) / 1e6)
        let date = Date(timeIntervalSince1970: TimeInterval(file.modified))
        return "\(size) · \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    private func openFile(_ name: String) {
        guard let (server, token) = YourServer.shared.credentials else { return }
        opening = name
        let path = place.dir.isEmpty ? name : place.dir + "/" + name
        Task {
            defer { opening = nil }
            do {
                let key = try await client.open(server: server, token: token, root: place.root.index, path: path)
                open(key, name)
            } catch {
                failure = "\(error)"
            }
        }
    }
}

/// A photo on the server as a tile: its thumbnail as its edit renders it, fetched once, and its name.
struct ServerTile: View {
    let key: String
    let name: String
    let client: ServerClient
    /// A small line under the name: where it was last open.
    var note: String?
    @State private var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.raised
                .aspectRatio(3 / 2, contentMode: .fit)
                .overlay {
                    // Cut to the box for a touch too, as Recent's tile is (PhotosPage.swift, `tile`).
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                            .allowsHitTesting(false).accessibilityHidden(true)
                    } else {
                        Image(systemName: "photo").font(.title2).foregroundStyle(Color.fg2)
                    }
                }
                .clipped()
                .contentShape(Rectangle())
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline).foregroundStyle(Color.fg)
                    .lineLimit(1).truncationMode(.middle)
                if let note { Text(note).font(.caption).foregroundStyle(Color.fg2).lineLimit(1) }
            }
            .padding(8)
        }
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .task(id: key) {
            guard image == nil, let (server, token) = YourServer.shared.credentials,
                  let data = try? await client.thumbnail(server: server, token: token, key: key)
            else { return }
            image = UIImage(data: data)
        }
    }
}

// MARK: - A conflict

/// A save the server could not merge: each setting both sides set, with its value before, theirs and yours, and
/// which to keep (the owner's rule, docs/SYNC.md: a per-setting diff for the person, never a machine's choice).
struct ConflictSheet: View {
    let conflict: ServerEditState.Conflict
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    /// The settings kept from this phone's side; the rest are theirs.
    @State private var yours: Set<String>

    init(conflict: ServerEditState.Conflict, model: EditorModel) {
        self.conflict = conflict
        self.model = model
        _yours = State(initialValue: Set(conflict.settings.map(\.path)))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("This photo was edited elsewhere since you opened it, and these settings were set both ways. Choose which to keep for each; everything else is merged already.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                }
                ForEach(conflict.settings) { setting in
                    Section(Self.label(setting.path)) {
                        row("Before", setting.base, chosen: nil)
                        row("Theirs", setting.theirs, chosen: !yours.contains(setting.path)) { yours.remove(setting.path) }
                        row("Yours", setting.yours, chosen: yours.contains(setting.path)) { yours.insert(setting.path) }
                    }
                }
            }
            .navigationTitle("Edited both ways")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Later") { model.keepConflictLater(); dismiss() }
                        .accessibilityHint("Keeps your version as a branch; the next save stays on it")
                        .tint(Color.fg)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Keep these") { model.resolveConflict(yours: yours); dismiss() }
                        .identified("conflict.keep")
                        .tint(Color.fg)
                }
            }
        }
        .tint(Color.pick)
    }

    @ViewBuilder private func row(_ side: String, _ value: JSONValue?, chosen: Bool?, choose: (() -> Void)? = nil) -> some View {
        let text = Self.text(value)
        if let choose {
            Button(action: choose) {
                HStack {
                    Text(side).foregroundStyle(Color.fg)
                    Spacer()
                    Text(text).foregroundStyle(Color.fg2)
                    Image(systemName: chosen == true ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.pick)
                }
            }
            .accessibilityLabel("\(side): \(text)")
            .accessibilityAddTraits(chosen == true ? .isSelected : [])
        } else {
            HStack {
                Text(side).foregroundStyle(Color.fg2)
                Spacer()
                Text(text).foregroundStyle(Color.fg2)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// A setting's name from its path, as the server groups them (a whole setting such as `whiteBalance`, or a leaf
    /// such as `exposure.ev` or `mixer.orange.saturation`): every part as words, a trailing "ev" dropped
    /// ("Exposure", "Mixer orange saturation", "White balance", "Tone white").
    static func label(_ path: String) -> String {
        var parts = path.split(separator: ".").map(String.init)
        if parts.count > 1, parts.last == "ev" { parts.removeLast() }
        let words = parts
            .map { part in
                part.reduce(into: "") { out, ch in
                    if ch.isUppercase { out += " " + ch.lowercased() } else { out.append(ch) }
                }
            }
            .joined(separator: " ")
        let trimmed = words.hasSuffix(" ev") ? String(words.dropLast(3)) : words
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    /// A value as a short line: a number to two decimals, a word, a list or an object by its size, nothing as "Off".
    static func text(_ value: JSONValue?) -> String {
        guard let value else { return "Off" }
        switch value {
        case .null: return "Off"
        case .bool(let b): return b ? "On" : "Off"
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(format: "%.2f", n)
        case .string(let s): return s
        case .array(let a): return "\(a.count) points"
        case .object(let o): return o.count == 1 ? "1 field" : "\(o.count) fields"
        }
    }
}
