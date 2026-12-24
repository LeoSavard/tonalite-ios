// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home → Photos: Tonalité's Home (tonality-editor, web/src/routes/+page.svelte): the photos opened lately, as their
// edits render them, and the way to the rest, here the Photos library and Files, where the web editor has its
// folders. The phone adds "Merge photos into a panorama" (MergePhotos.swift) and the camera in photo mode. Select
// chooses photos in Recent to give them all one look (SelectionBar.swift), as the web's Photos page does.

import SwiftUI
import UniformTypeIdentifiers

struct PhotosPage: View {
    let choose: () -> Void
    let open: (String) -> Void
    /// A file chosen in Files: kept as a shared photo is (`EditorModel.receive`).
    let openFile: (URL) -> Void
    /// A photo on the server chosen in its browser: its key and file name (`EditorModel.openServer`).
    let openServer: (String, String) -> Void
    @State private var recent = RecentStore.shared
    @State private var server = YourServer.shared
    @State private var browsing = false
    @State private var browsingServer = false
    @State private var merging = false
    /// Choosing several photos, to give them all one look (`SelectionBar`); nil when not choosing.
    @State private var selected: [String]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Develop your photos: open one from your library or from Files and edit it. The edit is kept as you work, and saved into the photo in Photos when you choose; the original is never lost.")
                    .font(.subheadline).foregroundStyle(Color.fg2)
                // Two ways in, side by side (the owner, 2026-12-08): the library, and the file system, where a
                // RAW from another camera usually is.
                HStack(spacing: 8) {
                    openButton("From Photos", systemImage: "photo.on.rectangle", action: choose)
                        .accessibilityIdentifier("open.photos")
                    openButton("From Files", systemImage: "folder") { browsing = true }
                        .accessibilityIdentifier("open.files")
                }
                .padding(.top, 16)
                // The server's folders, when it lets this phone in (ServerPhotos.swift: library mode).
                if server.hasLibrary {
                    openButton("From your server", systemImage: "externaldrive") { browsingServer = true }
                        .accessibilityIdentifier("open.server")
                        .padding(.top, 8)
                }
                // Photos taken before, merged into one (MergePhotos.swift): the phone's own, as its camera is.
                Button { merging = true } label: {
                    Label("Merge photos into a panorama", systemImage: "rectangle.split.3x1")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(Color.fg)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.fg2, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("open.merge")
                .padding(.top, 8)
                HStack {
                    Text("Recent").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                    Spacer()
                    if !recent.entries.isEmpty {
                        Button(selected == nil ? "Select" : "Cancel") { selected = selected == nil ? [] : nil }
                            .controlButton(.quiet)
                            .accessibilityIdentifier("recent.select")
                    }
                }
                .padding(.top, 32).padding(.bottom, 12)
                if recent.entries.isEmpty {
                    Text("The photos you open show here.").font(.footnote).foregroundStyle(Color.fg2)
                }
                // One row, slid sideways (the owner, 2026-12-24), the library under it.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(recent.entries) { entry in
                            let chosen = selected?.contains(entry.key) ?? false
                            Button {
                                if var keys = selected {
                                    if let i = keys.firstIndex(of: entry.key) { keys.remove(at: i) } else { keys.append(entry.key) }
                                    selected = keys
                                } else {
                                    open(entry.key)
                                }
                            } label: {
                                tile(entry).frame(width: 164)
                                    .overlay(alignment: .topTrailing) {
                                        if selected != nil {
                                            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                                .font(.title3).foregroundStyle(Color.fg)
                                                .shadow(color: .black.opacity(0.5), radius: 2)
                                                .padding(8)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .accessibilityHint(selected == nil ? "Opens it" : "Chooses it")
                            .accessibilityIdentifier("recent.photo")
                                .contextMenu {
                                    Button("Remove from Recent", systemImage: "minus.circle") { YourServer.removeFromRecent(entry.key) }
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
                ShotLibraryGrid(open: openFile)
                    .padding(.top, 32)
            }
            .padding(16)
            .padding(.bottom, 76)
        }
        .overlay(alignment: .bottomTrailing) { if selected == nil { SectionCameraButton(mode: .photo) } }
        .safeAreaInset(edge: .bottom) {
            if let keys = selected {
                SelectionBar(
                    keys: keys,
                    names: Dictionary(recent.entries.map { ($0.key, $0.fileName) }, uniquingKeysWith: { a, _ in a }),
                    onDone: { selected = nil },
                    onRemove: {
                        for key in keys { YourServer.removeFromRecent(key) }
                        selected = nil
                    })
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .background(Color.ground)
        .navigationTitle("Photos")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $merging) { MergePhotosView(open: openFile) }
        .sheet(isPresented: $browsingServer) { ServerBrowser(open: openServer, openFile: openFile) }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.rawImage, .image]) { result in
            if case .success(let url) = result { openFile(url) }
        }
    }

    private func openButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(Color.ground)
                .background(Color.fg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func tile(_ entry: RecentStore.Entry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.raised
                .aspectRatio(3 / 2, contentMode: .fit)
                .overlay {
                    // The picture fills the box and is cut to it, but a touch and VoiceOver's frame are not cut with
                    // it: a panorama's picture lay, unseen, over the tile beside it, whose taps then did nothing, and
                    // its tile's frame ran off the screen (Regress.testATileBesideAWidePhoto). The box takes the touch.
                    if let url = recent.thumbnailURL(entry.key), let image = thumbnail(url) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .clipped()
                .contentShape(Rectangle())
            Text(entry.fileName).font(.subheadline).foregroundStyle(Color.fg)
                .lineLimit(1).truncationMode(.middle)
                .padding(8)
        }
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Read again when a thumbnail changes (`thumbnailVersion`).
    private func thumbnail(_ url: URL) -> UIImage? {
        _ = recent.thumbnailVersion
        return UIImage(contentsOfFile: url.path)
    }
}
