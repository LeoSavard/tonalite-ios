// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home, as Tonalité's (tonality-editor, web/src/routes/+page.svelte): the photos opened lately, as their edits render
// them, and the way to the rest — here the Photos library and Files, where the web editor has its folders. The Glossary
// and Settings are in the header, with Takes and Videos (the video editor). The camera button at the bottom right is the phone's own (Camera.swift;
// docs/ONE-APP.md): the web editor has no camera. Nor a merge: "Merge photos into a panorama" is the phone's own too
// (MergePhotos.swift).

import Capture
import SwiftUI
import UniformTypeIdentifiers

/// The pages Home opens by value, made only when opened.
enum HomePage: Hashable { case videos }

struct HomeView: View {
    let choose: () -> Void
    let open: (String) -> Void
    /// A file chosen in Files: kept as a shared photo is (`EditorModel.receive`).
    let openFile: (URL) -> Void
    @State private var recent = RecentStore.shared
    @State private var glossary = false
    @State private var browsing = false
    @State private var merging = false
    @State private var camera = false
    @AppStorage(CameraMode.key) private var cameraMode = CameraMode.video

    var body: some View {
        NavigationStack {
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
                    if !recent.entries.isEmpty {
                        Text("Recent").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                            .padding(.top, 32).padding(.bottom, 12)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(recent.entries) { entry in
                                Button { open(entry.key) } label: { tile(entry) }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Remove from Recent", systemImage: "minus.circle") { recent.forget(entry.key) }
                                    }
                            }
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 76)
            }
            .overlay(alignment: .bottomTrailing) {
                CameraButton(mode: $cameraMode) { camera = true }
                    .padding(16)
            }
            .fullScreenCover(isPresented: $camera, onDismiss: {
                DevelopQueue.shared.refresh(in: Takes.shared.root)
                Task { await TakesModel.shared.sendIfAllowed() }
            }) {
                CameraCover(mode: $cameraMode) { url in
                    camera = false
                    openFile(url)
                }
            }
            .background(Color.ground)
            .navigationTitle("Tonalité")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: HomePage.self) { _ in VideoEditorView(edit: openFile) }
            .sheet(isPresented: $glossary) { GlossaryView() }
            .sheet(isPresented: $merging) { MergePhotosView(open: openFile) }
            .fileImporter(isPresented: $browsing, allowedContentTypes: [.rawImage, .image]) { result in
                if case .success(let url) = result { openFile(url) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink("Takes") { TakesView() }
                        .accessibilityIdentifier("home.takes")
                }
                ToolbarItem(placement: .topBarLeading) {
                    // Made when opened: the page's model is not for Home to build on each redraw.
                    NavigationLink("Videos", value: HomePage.videos)
                        .accessibilityIdentifier("home.videos")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Glossary") { glossary = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("Settings") { SettingsView() }
                }
            }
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
                    if let url = recent.thumbnailURL(entry.key), let image = thumbnail(url) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .clipped()
            Text(entry.fileName).font(.subheadline).foregroundStyle(Color.fg)
                .lineLimit(1).truncationMode(.middle)
                .padding(8)
        }
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens it")
    }

    /// Read again when a thumbnail changes (`thumbnailVersion`).
    private func thumbnail(_ url: URL) -> UIImage? {
        _ = recent.thumbnailVersion
        return UIImage(contentsOfFile: url.path)
    }
}
