// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home → Videos, laid out as Photos is (the owner, 2026-12-26: "The video library should take inspiration from the photo
// library, its confusing to look for movies in takes instead of recents"): the ways in, From Photos and From Files, and
// your server (ServerVideos.swift, library mode), whose clip opened on its preview joins the library here, its edit kept
// there; Recent; the timelines, the latest first, each opening the editor (VideoEditor.swift), new or deleted here; and
// the Library, every movie on the phone, takes not developed yet among them (VideoTiles.swift). The camera in video mode
// at the bottom right. Tonalité NLE's web editor keeps its projects and footage on the server; these are the phone's. A
// video brought in is sent to your server, and freed from the phone once there, from its tile's menu
// (ImportedFootage.swift).

import Cut
import PhotosUI
import Server
import SwiftUI

struct VideosPage: View {
    @State private var library = VideoLibrary.shared
    @State private var takes = TakesModel.shared
    @State private var navigation = HomeNavigation.shared
    @State private var naming = false
    @State private var newName = "New timeline"
    @State private var deleting: Project?
    @State private var server = YourServer.shared
    @State private var browsingServer = false
    @State private var imported = ImportedFootage.shared
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var browsing = false

    var body: some View {
        let items = VideoItem.library(library.footage, takes.takes)
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Hint("Open a video to edit it, or develop a take into a film.",
                         more: "The camera keeps each take as it was recorded, and Develop makes it a film. A clip’s own grade, sound and steadying apply wherever it is used.",
                         font: .subheadline)
                        .padding(.bottom, 8)
                    HStack(spacing: 8) {
                        WideButton("From Photos", systemImage: "photo.on.rectangle") { choosing = true }
                            .identified("video.add.photos")
                        WideButton("From Files", systemImage: "folder") { browsing = true }
                            .identified("video.add.files")
                    }
                    // Your server's clips, when it lets this phone in (ServerVideos.swift: library mode).
                    if server.hasVideoLibrary {
                        WideButton("Your server", systemImage: "externaldrive") { browsingServer = true }
                            .accessibilityHint("Your server’s videos, to open and edit on their previews")
                            .identified("videos.server")
                    } else if server.videoLibraryNeedsGrant {
                        Text("To edit your server’s videos here, turn on Library in the server’s Settings → Devices.")
                            .font(.footnote).foregroundStyle(Color.fg2)
                            .identified("videos.server.grant")
                    }
                }
                VideoRecentRow(items: items)
                timelines
                VideoLibraryGrid(items: items)
            }
            .padding(16)
            .padding(.bottom, 76)
        }
        .overlay(alignment: .bottomTrailing) { SectionCameraButton(mode: .video) }
        .background(Color.ground)
        .navigationTitle("Videos")
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .videos, photoLibrary: .shared())
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { open(await library.bringIn(items)) }
        }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { open(await library.bringIn(urls)) } }
        }
        .alert("Name of the new timeline", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") {
                if let p = library.create(newName) { navigation.path.append(.timeline(p.id)) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete the timeline", role: .destructive) {
                if let id = deleting?.id { library.delete(id) }
                deleting = nil
            }
        } message: {
            Text("Its clips and exports stay.")
        }
        .alert("Can’t do that", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(library.problem ?? "") }
        .alert("Your server", isPresented: Binding(get: { imported.notice != nil }, set: { if !$0 { imported.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(imported.notice ?? "") }
        .alert("Takes", isPresented: Binding(get: { takes.notice != nil && navigation.path.last == .videos }, set: { if !$0 { takes.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(takes.notice ?? "") }
        .sheet(isPresented: $browsingServer) {
            ServerVideoBrowser { key in navigation.path.append(.clip(key)) }
        }
        .task {
            await takes.refresh()
            await library.load()
            await TimelineSync.shared.syncAll()
            await ClipGrades.shared.meetAll()
        }
        // Recorded with the camera over the page.
        .onChange(of: navigation.camera) { _, open in if !open { Task { await takes.refresh() } } }
        // Recorded, developed here or on your server, or deleted: the films are read again.
        .onChange(of: takes.takes) { Task { await library.rescan() } }
    }

    /// One video brought in opens, as a photo chosen does; several wait at the top of Recent.
    private func open(_ keys: [String]) {
        if keys.count == 1, navigation.path.last == .videos { navigation.path.append(.clip(keys[0])) }
    }

    // MARK: Timelines

    private var timelines: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Timelines").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("New timeline") { newName = "New timeline"; naming = true }
                    .controlButton(.quiet)
                    .identified("videos.newTimeline")
            }
            if library.projects.isEmpty {
                Text("A timeline cuts films and videos together.").font(.footnote).foregroundStyle(Color.fg2)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(library.projects.enumerated()), id: \.element.id) { i, p in
                            NavigationLink(value: HomePage.timeline(p.id)) { timelineCard(p) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Delete the timeline", systemImage: "trash", role: .destructive) { deleting = p }
                                }
                                .identified("videos.timeline.\(i)")
                                .accessibilityAction(named: "Delete the timeline") { deleting = p }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
            }
        }
    }

    private func timelineCard(_ p: Project) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TimelinePicture(project: p)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                Text(p.items.isEmpty ? "Empty" : "\(p.items.count) clip\(p.items.count == 1 ? "" : "s") · \(VideoModel.time(p.duration))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2).lineLimit(1)
            }
            .padding(8)
        }
        .frame(width: 164)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the timeline")
    }
}
