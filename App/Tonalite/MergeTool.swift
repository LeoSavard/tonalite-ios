// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Merge photos on Home (the owner, 2026-12-30: "Pressing merge does not leave the page, it gives the user the choice of the 4
// merge modes, with each of the three modes requiring the camera adding a "take the photos" option"; 2026-12-31: "for the
// options to unfold underneath rather than to be a bubble"): the four kinds unfold under the row, in its card, and under
// each where its photos come from. Taken here, a panorama and an HDR photo are the photo camera's own (PhotoCamera.swift),
// which merges them behind it, and a printed photo is its guide's (PrintCamera.swift); a focus stack has no camera of its own
// (the owner, 2026-12-17: no focus brackets on the phone). Photos chosen in Photos or in Files are chosen over Home too, and
// only then does the merge's own sheet open, with them in it (MergePhotos.swift).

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

/// What was asked for there, held by Home, which shows what comes of it.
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

/// The row, and what unfolds under it in its own card: the four kinds, and under the one tapped where its photos come from.
struct MergeTool: View {
    @Binding var asked: MergeAsked
    @State private var open = false
    @State private var kind: MergeKind?
    /// Told each time something unfolds: Home slides so that it is seen.
    let unfolded: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { fold { open.toggle() } } label: {
                ToolRow(title: "Merge photos", text: "Panorama, HDR, focus stack or printed photo.", systemImage: "rectangle.split.3x1",
                        mark: "chevron.right", turned: open)
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Open" : "Folded")
            .identified("home.merge")
            if open {
                ForEach(MergeKind.allCases) { one in
                    Divider().overlay(Color.line).padding(.leading, 62)
                    row(one.title, systemImage: one.systemImage, inset: 0, turned: kind == one, id: "home.merge.\(one.rawValue)") {
                        fold { kind = kind == one ? nil : one }
                    }
                    .accessibilityValue(kind == one ? "Open" : "Folded")
                    if kind == one { sources(one) }
                }
            }
        }
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }

    @ViewBuilder private func sources(_ kind: MergeKind) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if kind.isTaken {
                row("Take the photos", systemImage: "camera", inset: 32, id: "home.merge.\(kind.rawValue).take") { take(kind) }
            }
            row("From Photos", systemImage: "photo.on.rectangle", inset: 32, id: "home.merge.\(kind.rawValue).photos") {
                asked.kind = kind
                asked.fromPhotos = true
            }
            row("From Files", systemImage: "folder", inset: 32, id: "home.merge.\(kind.rawValue).files") {
                asked.kind = kind
                asked.fromFiles = true
            }
        }
        .padding(.bottom, 6)
    }

    /// `turned`: whether what is under it shows; nil, nothing is.
    private func row(_ title: String, systemImage: String, inset: CGFloat, turned: Bool? = nil, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage).font(.body).foregroundStyle(inset > 0 ? Color.fg2 : Color.fg).frame(width: 32)
                Text(title).font(.subheadline.weight(inset > 0 ? .regular : .medium)).foregroundStyle(Color.fg)
                Spacer(minLength: 0)
                if let turned { Fold(turned: turned) }
            }
            .padding(.leading, 16 + inset).padding(.trailing, 16)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .identified(id)
    }

    private func fold(_ change: @escaping () -> Void) {
        withAnimation(.easeOut(duration: 0.2)) { change() } completion: {
            // Once it has its height: asked sooner, Home slid by the height it had.
            if open { unfolded() }
        }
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
    /// What the row leads to, over the page it is on.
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

/// The mark of a row that opens: to the right, or down at what it has unfolded.
private struct Fold: View {
    var mark = "chevron.right"
    let turned: Bool

    var body: some View {
        Image(systemName: mark).font(.footnote.weight(.semibold)).foregroundStyle(Color.fg2)
            .rotationEffect(.degrees(turned ? 90 : 0))
    }
}

/// A tool's row on Home: smaller than a zone, which opens a whole part of the app.
struct ToolRow: View {
    let title: String
    let text: String
    let systemImage: String
    let mark: String
    /// What is under it shows: the mark points down at it.
    var turned = false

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
            Fold(mark: mark, turned: turned)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
