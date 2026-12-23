// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home → Videos (the owner, 2026-12-13): Takes, where the camera's takes are developed into films; the timelines,
// the latest first, each opening the editor (VideoEditor.swift), new or deleted here; and the clips, the latest first,
// each opening its own edit (ClipEditor.swift): the takes' films and videos brought in from Photos or Files. The
// camera in video mode at the bottom right. Tonalité NLE's web editor keeps its projects and footage on the server;
// these are the phone's. From your server (ServerVideos.swift, library mode) opens one of the server's clips on its
// preview: it joins the clips here, its edit kept there. A video brought in is sent to your server, and freed from the
// phone once there, from its card's menu (ImportedFootage.swift).

import Cut
import Server
import SwiftUI

struct VideosPage: View {
    @State private var library = VideoLibrary.shared
    @State private var navigation = HomeNavigation.shared
    @State private var naming = false
    @State private var newName = "New timeline"
    @State private var deleting: Project?
    @State private var server = YourServer.shared
    @State private var browsingServer = false
    @State private var imported = ImportedFootage.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Develop your takes: the camera keeps each take as it was recorded, and Takes develops it into a film. Then cut films and other videos into a timeline, and edit each clip on its own: its grade, sound and steadying apply wherever it is used.")
                    .font(.subheadline).foregroundStyle(Color.fg2)
                HStack(spacing: 8) {
                    NavigationLink(value: HomePage.takes) { buttonLabel("Takes", systemImage: "film.stack", filled: true) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.takes")
                    Button { newName = "New timeline"; naming = true } label: {
                        buttonLabel("New timeline", systemImage: "plus.rectangle.on.rectangle", filled: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("videos.newTimeline")
                }
                .padding(.top, 16)
                // Your server's clips, when it lets this phone in (ServerVideos.swift: library mode).
                if server.hasVideoLibrary {
                    Button { browsingServer = true } label: {
                        buttonLabel("From your server", systemImage: "externaldrive", filled: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Your server’s videos, to open and edit on their previews")
                    .accessibilityIdentifier("videos.server")
                    .padding(.top, 8)
                } else if server.videoLibraryNeedsGrant {
                    Text("Your server has videos to edit from here: turn Library on for this iPhone in the server’s Settings → Devices.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                        .padding(.top, 8)
                        .accessibilityIdentifier("videos.server.grant")
                }
                timelines
                clips
            }
            .padding(16)
            .padding(.bottom, 76)
        }
        .overlay(alignment: .bottomTrailing) { SectionCameraButton(mode: .video) }
        .background(Color.ground)
        .navigationTitle("Videos")
        .navigationBarTitleDisplayMode(.inline)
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
        .sheet(isPresented: $browsingServer) {
            ServerVideoBrowser { key in navigation.path.append(.clip(key)) }
        }
        .task {
            await library.load()
            await TimelineSync.shared.syncAll()
        }
    }

    private func buttonLabel(_ title: String, systemImage: String, filled: Bool) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(filled ? Color.ground : Color.fg)
            .background(filled ? Color.fg : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
            .padding(.top, 32).padding(.bottom, 12)
    }

    // MARK: Timelines

    private var timelines: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Timelines")
            if library.projects.isEmpty {
                Text("No timeline yet: New timeline makes one.").font(.footnote).foregroundStyle(Color.fg2)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(Array(library.projects.enumerated()), id: \.element.id) { i, p in
                            NavigationLink(value: HomePage.timeline(p.id)) { timelineCard(p) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Delete the timeline", systemImage: "trash", role: .destructive) { deleting = p }
                                }
                                .accessibilityIdentifier("videos.timeline.\(i)")
                                .accessibilityAction(named: "Delete the timeline") { deleting = p }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func timelineCard(_ p: Project) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let first = p.items.first.flatMap({ library.clip($0.key) }) {
                    ClipThumbnail(clip: first)
                } else {
                    Color.raised.aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { Image(systemName: "film").foregroundStyle(Color.fg2) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                Text(p.items.isEmpty ? "Empty" : "\(p.items.count) clip\(p.items.count == 1 ? "" : "s") · \(VideoModel.time(p.duration))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
            }
            .padding(8)
        }
        .frame(width: 200)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the timeline")
    }

    // MARK: Clips

    private var clips: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("Clips")
                Spacer()
                AddVideoMenu(fromClips: nil) { _ in }
                    .padding(.top, 32).padding(.bottom, 12)
            }
            if library.importing > 0 {
                HStack { ProgressView(); Text("Bringing in \(library.importing)").font(.footnote).foregroundStyle(Color.fg2) }
                    .padding(.bottom, 8)
            }
            if library.footage.isEmpty {
                Text(library.scanning ? "Looking for clips…" : "No clips yet: record a take with the camera and develop it in Takes, or bring a video in from Photos or Files.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(Array(library.footage.enumerated()), id: \.element.id) { i, clip in
                            NavigationLink(value: HomePage.clip(clip.key)) { clipCard(clip) }
                                .buttonStyle(.plain)
                                // A sound alone has no clip page (no picture to grade or cut): it is used from a timeline.
                                .disabled(clip.soundOnly)
                                .contextMenu { importedMenu(clip) }
                                .accessibilityIdentifier("videos.clip.\(i)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    /// A video brought in: sent to your server, or its space freed once there (ImportedFootage.swift).
    @ViewBuilder
    private func importedMenu(_ clip: Footage) -> some View {
        if clip.imported, server.credentials != nil {
            if imported.canFree(clip.key) {
                Button("Free up space", systemImage: "externaldrive.badge.checkmark") {
                    Task { await imported.freeUpSpace(clip.key) }
                }
            } else if !imported.onServer(clip.key) {
                Button(imported.standing(clip.key) == .phone ? "Send it to your server" : imported.line(for: clip.key),
                       systemImage: "arrow.up.circle") {
                    Task { await imported.send([clip.key], asked: true) }
                }
                .disabled(imported.standing(clip.key) != .phone || imported.sending)
            }
        }
    }

    private func clipCard(_ clip: Footage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ClipThumbnail(clip: clip)
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.name).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                let e = library.edit(clip.key)
                Text((clip.onServer ? "Your server · " : "") + VideoModel.time(clip.duration)
                     + (e.isEmpty ? "" : " · " + ClipEditorView.summary(e).lowercased()))
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2).lineLimit(1)
            }
            .padding(8)
        }
        .frame(width: 160)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the clip's own edit")
    }
}
