// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Bringing media onto a timeline (the owner, 2026-12-16): one import menu, "Import from Photos (photos and videos),
// Import from takes, Import from files, Import from server", and a waiting area for what was chosen there, "the user
// can then move the timeline to where they want the clip, then press-hold and drag the content where they want it on
// the timeline". Dropped on the storyline, a clip goes in among its clips; on a lane above it, or above the lanes, it
// lies over the storyline from where it was let go (TimelineTracks.swift finds the place). The web's timeline page
// adds clips from a list (tonality-editor web/src/routes/videos/timelines/[id]/+page.svelte) and has no waiting area.

import Cut
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The timeline's + : where media comes from. What is chosen goes to the waiting area.
struct ImportMenu: View {
    let model: VideoModel
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var browsing = false
    @State private var pickingTakes = false
    @State private var browsingServer = false
    @State private var server = YourServer.shared

    var body: some View {
        Menu {
            Button("Import from Photos", systemImage: "photo.on.rectangle") { choosing = true }
                .accessibilityHint("Photos and videos")
                .accessibilityIdentifier("video.import.photos")
            Button("Import from takes", systemImage: "film.stack") { pickingTakes = true }
                .accessibilityHint("The takes and videos on this iPhone")
                .accessibilityIdentifier("video.import.takes")
            Button("Import from Files", systemImage: "folder") { browsing = true }
                .accessibilityIdentifier("video.import.files")
            if server.hasVideoLibrary {
                Button("Import from your server", systemImage: "server.rack") { browsingServer = true }
                    .accessibilityIdentifier("video.import.server")
            }
            // Titles, the ready-made styles first, then plain text (the owner, 2026-12-16).
            Section("Titles") {
                ForEach(Project.Title.Style.allCases, id: \.self) { style in
                    Button(style.label, systemImage: style == .plain ? "textformat" : "textformat.size") { model.waitTitle(style) }
                        .accessibilityIdentifier("video.title.\(style.rawValue)")
                }
            }
        } label: {
            Image(systemName: "plus").frame(width: Metrics.control, height: Metrics.control)
        }
        .buttonStyle(ControlButtonStyle(tone: .primary))
        .accessibilityLabel("Import")
        .accessibilityHint("What is chosen waits above the timeline, to be dragged onto it")
        .accessibilityIdentifier("video.addVideo")
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .any(of: [.videos, .images]), photoLibrary: .shared())
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            let movies = items.filter { $0.supportedContentTypes.contains { $0.conforms(to: .movie) } }
            let stills = items.filter { item in !movies.contains(item) }
            Task {
                model.wait(await VideoLibrary.shared.bringIn(movies), kind: .video)
                model.wait(await VideoLibrary.shared.bringInPictures(stills), kind: .picture)
            }
        }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.movie, .image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let stills = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
            let movies = urls.filter { !stills.contains($0) }
            Task {
                model.wait(await VideoLibrary.shared.bringIn(movies), kind: .video)
                model.wait(await VideoLibrary.shared.bringInPictures(stills), kind: .picture)
            }
        }
        .sheet(isPresented: $pickingTakes) {
            ClipPicker(inStoryline: model.project.items.map(\.key)) { keys in model.wait(keys, kind: .video) }
        }
        .sheet(isPresented: $browsingServer) {
            ServerVideoBrowser { key in model.wait([key], kind: .video) }
        }
    }
}

/// Above the timeline, while something waits: each piece, held and dragged onto the timeline.
struct WaitingArea: View {
    let model: VideoModel
    @State private var library = VideoLibrary.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Hold one and drag it onto the timeline").font(.caption).foregroundStyle(Color.fg2)
                Spacer()
                Button("Clear") { for w in model.waiting { model.unwait(w.id) } }
                    .font(.caption)
                    .accessibilityLabel("Clear the waiting area")
                    .accessibilityIdentifier("video.waiting.clear")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(model.waiting.enumerated()), id: \.element.id) { n, w in
                        WaitingPiece(model: model, piece: w)
                            .opacity(model.carrying?.id == w.id ? 0.35 : 1)
                            .accessibilityIdentifier("video.waiting.\(n)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// One waiting piece: its picture, name and length; held, it is carried onto the timeline.
struct WaitingPiece: View {
    let model: VideoModel
    let piece: VideoModel.Waiting
    @State private var library = VideoLibrary.shared

    static let height: CGFloat = 44

    var body: some View {
        let clip = piece.kind == .video ? library.clip(piece.key) : nil
        let picture = piece.kind == .picture ? library.pictures[piece.key] : nil
        let name = piece.style?.label ?? clip?.name ?? library.pictureNames[piece.key] ?? (piece.kind == .picture ? "A picture" : "A clip")
        return HStack(spacing: 6) {
            Group {
                if let clip {
                    ClipThumbnail(clip: clip)
                } else if let picture {
                    PictureThumbnail(url: picture)
                } else if piece.kind == .title {
                    Color.black.overlay(Image(systemName: "textformat").font(.title3).foregroundStyle(Color.fg))
                } else {
                    Color.raised
                }
            }
            .frame(width: Self.height * 16 / 9, height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.caption.weight(.medium)).foregroundStyle(Color.fg).lineLimit(1)
                Text(clip.map { VideoModel.time($0.duration) } ?? (piece.kind == .title ? "Title" : "Picture"))
                    .font(.caption2.monospacedDigit()).foregroundStyle(Color.fg2)
            }
            .frame(maxWidth: 110, alignment: .leading)
            Button { model.unwait(piece.id) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold)).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).foregroundStyle(Color.fg2)
            .accessibilityHidden(true)
        }
        .padding(4)
        .background(Color.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.line.opacity(0.6)))
        .contentShape(Rectangle())
        .gesture(
            LongPressGesture(minimumDuration: 0.25)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .onChanged { value in
                    guard case .second(true, let drag) = value else { return }
                    if model.carrying == nil { model.player.pause() }
                    if let drag { model.carrying = .init(id: piece.id, point: drag.location) }
                }
                .onEnded { value in
                    guard case .second(true, _) = value, var c = model.carrying, c.id == piece.id else {
                        model.carrying = nil
                        return
                    }
                    c.ended = true
                    model.carrying = c
                })
        .sensoryFeedback(.selection, trigger: model.carrying?.id == piece.id) { _, now in now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), waiting" + (clip.map { ", \(VideoModel.time($0.duration))" } ?? ""))
        .accessibilityHint("Hold and drag it onto the timeline")
        .accessibilityAction(named: "Put in the storyline at the playhead") {
            let p = model.project
            let at = p.locate(model.time).map { $0.index + ($0.offset > p.items[$0.index].duration / 2 ? 1 : 0) } ?? p.items.count
            model.placeInStoryline(piece.id, at: at)
        }
        .accessibilityAction(named: "Lay over the storyline at the playhead") { model.placeOver(piece.id, at: model.time, lane: 0) }
        .accessibilityAction(named: "Remove from the waiting area") { model.unwait(piece.id) }
    }
}
