// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Merge photos on Home (the owner, 2026-12-30: "Pressing merge does not leave the page, it gives the user the choice of the 4
// merge modes, with each of the three modes requiring the camera adding a "take the photos" option"): a menu over the page,
// the four kinds, and under each where its photos come from. Taken here, a panorama and an HDR photo are the photo
// camera's own (PhotoCamera.swift), which merges them behind it, and a printed photo is its guide's (PrintCamera.swift); a focus
// stack has no camera of its own (the owner, 2026-12-17: no focus brackets on the phone). Photos chosen in Photos or in
// Files are chosen over Home too, and only then does the merge's own sheet open, with them in it (MergePhotos.swift).

import PhotosUI
import Still
import SwiftUI
import UniformTypeIdentifiers

extension MergeKind {
    /// The app's camera takes its photos.
    var isTaken: Bool { self != .focusStack }

    var systemImage: String {
        switch self {
        case .panorama: "pano"
        case .hdr: "camera.aperture"
        case .focusStack: "square.3.layers.3d"
        case .print: "photo.artframe"
        }
    }
}

/// What the menu asked for, held by Home, which shows what comes of it.
struct MergeAsked {
    var kind = MergeKind.panorama
    var fromPhotos = false
    var fromFiles = false
    var picked: [PhotosPickerItem] = []
    /// Photos chosen: the merge's sheet, with them.
    var chosen: MergeChosen?
    /// The print's camera.
    var takingPrint = false
}

/// The photos a merge starts with.
struct MergeChosen: Identifiable {
    let id = UUID()
    let kind: MergeKind
    var items: [PhotosPickerItem] = []
    var files: [URL] = []
}

struct MergeTool: View {
    @Binding var asked: MergeAsked

    var body: some View {
        Menu {
            ForEach(MergeKind.allCases) { kind in
                Menu(kind.title, systemImage: kind.systemImage) {
                    if kind.isTaken {
                        Button("Take the photos", systemImage: "camera") { take(kind) }
                    }
                    Button("From Photos", systemImage: "photo.on.rectangle") {
                        asked.kind = kind
                        asked.fromPhotos = true
                    }
                    Button("From Files", systemImage: "folder") {
                        asked.kind = kind
                        asked.fromFiles = true
                    }
                }
            }
        } label: {
            ToolRow(title: "Merge photos", text: "Panorama, HDR, focus stack or printed photo.", systemImage: "rectangle.split.3x1", mark: "chevron.up.chevron.down")
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .identified("home.merge")
    }

    private func take(_ kind: MergeKind) {
        let kept = UserDefaults.standard
        switch kind {
        case .print:
            asked.takingPrint = true
            return
        case .panorama:
            kept.set(true, forKey: PanoramaOptions.onKey)
        case .hdr:
            kept.set(false, forKey: PanoramaOptions.onKey)
            kept.set(Shot.Series.bracket.rawValue, forKey: PhotoOptions.seriesKey)
            // A shutter held by hand for long takes no bracket (PhotoCamera's `seriesChosen`).
            PhotoSession.shared.seconds = nil
        case .focusStack:
            return
        }
        kept.set(CameraMode.photo.rawValue, forKey: CameraMode.key)
        HomeNavigation.shared.camera = true
    }
}

extension View {
    /// What the menu leads to, over the page it is on.
    func mergeTool(_ asked: Binding<MergeAsked>, open: @escaping (URL) -> Void) -> some View {
        photosPicker(isPresented: asked.fromPhotos, selection: asked.picked, matching: .images, photoLibrary: .shared())
            .onChange(of: asked.wrappedValue.picked) { _, items in
                guard !items.isEmpty else { return }
                asked.wrappedValue.picked = []
                asked.wrappedValue.chosen = MergeChosen(kind: asked.wrappedValue.kind, items: items)
            }
            .fileImporter(isPresented: asked.fromFiles, allowedContentTypes: [.rawImage, .image], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result, !urls.isEmpty { asked.wrappedValue.chosen = MergeChosen(kind: asked.wrappedValue.kind, files: urls) }
            }
            .sheet(item: asked.chosen) { MergePhotosView(open: open, start: $0) }
            .fullScreenCover(isPresented: asked.takingPrint) {
                PrintCameraView(glare: true) { url in
                    asked.wrappedValue.takingPrint = false
                    // The cover gone first, then the editor.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { open(url) }
                }
            }
    }
}

/// A tool's row on Home: smaller than a zone, which opens a whole part of the app.
struct ToolRow: View {
    let title: String
    let text: String
    let systemImage: String
    /// What a tap does: opens a page, or a menu here.
    let mark: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage).font(.title3).foregroundStyle(Color.fg).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Color.fg)
                Text(text).font(.footnote).foregroundStyle(Color.fg2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: mark).font(.footnote.weight(.semibold)).foregroundStyle(Color.fg2)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
