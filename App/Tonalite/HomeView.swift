// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home (the owner, 2026-12-13: "start with a video or photo choice, then videos and photos each have a recents
// section"): two zones, Photos and Videos, each with a word on what developing means there, each opening its page
// (PhotosPage.swift, VideosPage.swift). Tonalité's own Home (tonality-editor, web/src/routes/+page.svelte) is the
// Photos page: the photos opened lately and the ways in. The Glossary and Settings stay here; the camera button at the
// bottom right is the phone's own (Camera.swift; docs/ONE-APP.md), opening the camera in the mode last used. Where
// Home has got to is kept while a photo is open in the editor (`HomeNavigation`), so that coming back returns there.

import Capture
import Combine
import Cut
import SwiftUI

/// The pages Home opens, by value: made only when opened, and kept in `HomeNavigation.path`.
enum HomePage: Hashable {
    case photos, videos, takes
    /// A card or a folder sent to the person's own server (SendPage.swift).
    case send
    /// A timeline, by its project's id.
    case timeline(String)
    /// A clip's own edit, by its key.
    case clip(String)
    /// A take's own page: its files, its films and where each is (TakesView.swift), by its id.
    case take(String)
}

/// Where Home has got to, kept while the photo editor is open (Home is gone meanwhile); and the camera, opened from
/// any of its pages.
@MainActor
@Observable
final class HomeNavigation {
    static let shared = HomeNavigation()
    var path: [HomePage] = []
    var camera = false
    /// The photo open in the editor was opened from the camera, where Back returns (the owner, 2026-12-25: "pressing back
    /// brings me to the main screen instead of the camera").
    var backToCamera = false
}

struct HomeView: View {
    let choose: () -> Void
    let open: (String) -> Void
    /// A file chosen in Files: kept as a shared photo is (`EditorModel.receive`).
    let openFile: (URL) -> Void
    /// Opens a film's frame for its grade (GradeDesk.swift).
    let grade: (GradeFrame) -> Void
    /// A photo on the server: its key and file name.
    let openServer: (String, String) -> Void
    @State private var navigation = HomeNavigation.shared
    @State private var library = VideoLibrary.shared
    @State private var glossary = false
    @AppStorage(CameraMode.key) private var cameraMode = CameraMode.video
    /// What Merge photos was asked for, and where that leads.
    @State private var merge = MergeAsked()

    var body: some View {
        NavigationStack(path: $navigation.path) {
            ScrollViewReader { slide in ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    zone(.photos, title: "Photos", systemImage: "photo",
                         text: "Edit RAWs and photos, or merge several into one. The original is never lost.")
                    zone(.videos, title: "Videos", systemImage: "film",
                         text: "Develop the camera's takes into films, grade and cut them, and export the timeline.")
                    NavigationLink(value: HomePage.send) {
                        ToolRow(title: "Send to server", text: "A camera’s card, or any folder.", systemImage: "sdcard", mark: "chevron.right")
                    }
                    .buttonStyle(.plain)
                    .identified("home.send")
                    // What needs no photo open first (the owner, 2026-12-30: "add a "standalone tools" sub header and add the merge";
                    // 2026-12-31: under Send to server).
                    Text("Standalone tools").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 8)
                    MergeTool(asked: $merge) { withAnimation { slide.scrollTo("end", anchor: .bottom) } }
                    // Room under the last row for the camera button.
                    Color.clear.frame(height: 64).id("end")
                }
                .padding(16)
            } }
            .overlay(alignment: .bottomTrailing) {
                CameraButton(mode: $cameraMode) { navigation.camera = true }
                    .padding(16)
            }
            .background(Color.ground)
            .navigationTitle("Tonalité")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: HomePage.self) { page in destination(page) }
            .mergingScreen()
            .sheet(isPresented: $glossary) { GlossaryView() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Glossary", systemImage: "book") { glossary = true }
                        .tint(Color.fg)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                        .tint(Color.fg)
                }
            }
        }
        .mergeTool($merge, open: openFile)
        .fullScreenCover(isPresented: $navigation.camera, onDismiss: {
            DevelopQueue.shared.refresh(in: Takes.shared.root, also: Takes.shared.others)
            Task { await TakesModel.shared.sendIfAllowed() }
            Task { await library.rescan() }
        }) {
            CameraCover(mode: $cameraMode, edit: { url in
                navigation.camera = false
                openFile(url)
                navigation.backToCamera = true
            })
        }
    }

    @ViewBuilder
    private func destination(_ page: HomePage) -> some View {
        switch page {
        case .photos:
            PhotosPage(choose: choose, open: open, openFile: openFile, openServer: openServer)
        case .videos:
            VideosPage()
        case .takes:
            TakesView()
        case .send:
            SendPage()
        case .timeline(let id):
            if let project = library.project(id) {
                VideoEditorView(project: project, edit: grade)
                    .onAppear { VideoRecents.shared.opened(VideoRecents.timeline(id)) }
            } else {
                gone("This timeline isn’t here: it may have been deleted.", page: page)
            }
        case .clip(let key):
            ClipEditorView(key: key, edit: grade)
                .onAppear { VideoRecents.shared.opened(VideoRecents.clip(key)) }
        case .take(let id):
            TakePage(id: id)
                .onAppear { VideoRecents.shared.opened(VideoRecents.take(id)) }
        }
    }

    /// What happened in a sentence, and a way on (the web's 7d4905d).
    private func gone(_ what: String, page: HomePage) -> some View {
        VStack(spacing: 12) {
            Text(what).foregroundStyle(Color.fg2)
                .multilineTextAlignment(.center)
            Button("Back to Videos") {
                let path = HomeNavigation.shared.path
                HomeNavigation.shared.path = Array(path.prefix { $0 != page })
            }
            .buttonStyle(ControlButtonStyle())
            .identified("gone.back")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ground)
    }

    private func zone(_ page: HomePage, title: String, systemImage: String, text: String) -> some View {
        NavigationLink(value: page) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(Color.fg)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title3.weight(.semibold)).foregroundStyle(Color.fg)
                    Text(text).font(.subheadline).foregroundStyle(Color.fg2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if page == .videos { TakesToDevelop() } else if page == .photos { PhotosToMerge() }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Color.fg2)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .identified("home.\(title.lowercased())")
    }
}

/// How many photos wait to be merged, under Photos, as the takes to develop are under Videos (the owner, 2027-01-02: "The photos menu
/// does not show merges that have not yet been done on the home page"). Nothing where there are none.
private struct PhotosToMerge: View {
    @State private var library = ShotLibrary.shared
    @State private var queue = MergeQueue.shared
    @State private var navigation = HomeNavigation.shared

    var body: some View {
        let left = library.toMerge.count, merging = queue.waiting.count + (queue.current == nil ? 0 : 1)
        VStack(spacing: 0) {
            if left > 0 {
                Text(left == 1 ? "1 photo to merge" : "\(left) photos to merge").font(.footnote).foregroundStyle(Color.warning)
                    .identified("home.toMerge")
            } else if merging > 0 {
                Text(merging == 1 ? "Merging 1 photo" : "Merging \(merging) photos").font(.footnote).foregroundStyle(Color.fg2)
                    .identified("home.merging")
            }
        }
        .task(id: "\(queue.ended) \(navigation.camera)") { await library.refresh() }
    }
}

/// How many takes are recorded and not developed yet, under Videos: the step that is left (the owner, 2026-12-26: "it's not
/// obvious that the process takes two steps"). Nothing where there are none.
private struct TakesToDevelop: View {
    @State private var count = 0

    var body: some View {
        // Not a Group: with nothing in it, it would never appear, and never count.
        VStack(spacing: 0) {
            if count > 0 {
                Text(count == 1 ? "1 take to develop" : "\(count) takes to develop").font(.footnote).foregroundStyle(Color.warning)
                    .identified("home.toDevelop")
            }
        }
        // The count alone: a develop says how far it is each second.
        .onReceive(DevelopQueue.shared.$takes.map(\.count).removeDuplicates()) { count = $0 }
        .task { DevelopQueue.shared.refresh(in: Takes.shared.root, also: Takes.shared.others) }
    }
}

/// A page's own camera button, at its bottom right: the camera in the page's mode (its mode can still be changed in
/// the camera).
struct SectionCameraButton: View {
    let mode: CameraMode
    @AppStorage(CameraMode.key) private var cameraMode = CameraMode.video

    var body: some View {
        Button {
            cameraMode = mode
            HomeNavigation.shared.camera = true
        } label: {
            Image(systemName: mode.systemImage)
                .font(.title2.weight(.medium))
                .foregroundStyle(Color.ground)
                .frame(width: 60, height: 60)
                .background(Color.fg, in: Circle())
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Camera, \(mode.label.lowercased())")
        .accessibilityHint("Opens the camera in \(mode.label.lowercased()) mode")
        .identified("\(mode == .photo ? "photos" : "videos").camera")
        .padding(16)
    }
}
