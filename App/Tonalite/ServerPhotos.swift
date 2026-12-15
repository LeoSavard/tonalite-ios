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
    @Environment(\.dismiss) private var dismiss
    @State private var roots: [ServerFolderRoot]?
    @State private var recent: [ServerRecent] = []
    @State private var failure: String?

    private let client = ServerClient()

    var body: some View {
        NavigationStack {
            List {
                if !recent.isEmpty {
                    Section("Recent on your server") {
                        ForEach(recent) { r in
                            Button { open(r.assetKey, r.fileName); dismiss() } label: {
                                Label(r.fileName, systemImage: "photo").lineLimit(1).truncationMode(.middle)
                            }
                            .accessibilityIdentifier("server.recent.\(r.fileName)")
                        }
                    }
                }
                Section("Folders") {
                    if let roots {
                        if roots.isEmpty { Text("Your server has no folders to browse.").foregroundStyle(Color.fg2) }
                        ForEach(roots) { root in
                            NavigationLink(value: Place(root: root, dir: "")) {
                                Label(root.name, systemImage: "folder")
                            }
                            .accessibilityIdentifier("server.root.\(root.name)")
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
        .tint(Color.pick)
    }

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
                    .accessibilityIdentifier("server.folder.\(folder)")
                }
                ForEach(listing.files) { file in
                    Button { openFile(file.name) } label: {
                        HStack {
                            Label(file.name, systemImage: file.edited ? "photo.badge.checkmark" : "photo")
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if opening == file.name { ProgressView() }
                        }
                    }
                    .disabled(opening != nil)
                    .accessibilityLabel(file.edited ? "\(file.name), edited" : file.name)
                    .accessibilityIdentifier("server.file.\(file.name)")
                }
                if listing.truncated {
                    Text("This folder has more than the server lists at once.").font(.footnote).foregroundStyle(Color.fg2)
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
