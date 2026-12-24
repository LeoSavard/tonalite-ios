// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library of what this phone's camera took (the owner, 2026-12-24: "There is no library with the images that have
// been taken recently […] have the library underneath with a small chin with the details of the image, especially if it
// has not been merged yet"): on the Photos page under Recent, a tile a shot, panorama, bracket or burst of the Shots
// folder (Storage.swift), newest first; under its picture what it is, and whether it still waits to be merged, with
// Merge there (MergeQueue.swift). No web counterpart: its folders are the server's.

import ImageIO
import Still
import SwiftUI

@MainActor
@Observable
final class ShotLibrary {
    static let shared = ShotLibrary()

    struct Item: Identifiable, Equatable, Sendable {
        let folder: URL
        let kind: ShotMerge.Kind
        /// The merge, once there is one, else the frame that stands for the shot.
        let picture: URL
        let merged: Bool
        let title: String
        let details: String
        let taken: Date
        var id: String { folder.path }
        var mergeable: Bool { kind != .single && !merged }
    }

    private(set) var items: [Item] = []
    private(set) var read = false

    func refresh() async {
        let folders = Storage.shared.folders("Shots")
        items = await Task.detached(priority: .userInitiated) { Self.list(folders) }.value
        read = true
    }

    nonisolated private static func list(_ roots: [URL]) -> [Item] {
        roots.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.creationDateKey])) ?? [] }
            .compactMap(item)
            .sorted { $0.taken > $1.taken }
    }

    nonisolated private static func item(_ folder: URL) -> Item? {
        let taken = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        let when = taken.formatted(date: .abbreviated, time: .shortened)
        func there(_ name: String) -> URL? {
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        let whole = there(Shot.mergedName(in: folder))
        if let p = try? Panorama.read(folder), let first = p.frames.first {
            let n = p.frames.count
            guard let picture = whole ?? there(first.file) else { return nil }
            return Item(folder: folder, kind: n > 1 ? .panorama : .single, picture: picture, merged: whole != nil,
                        title: n > 1 ? "Panorama" : "Photo", details: "\(n) frame\(n == 1 ? "" : "s"), \(lens(p.lens)) · \(when)", taken: taken)
        }
        if let s = try? Shot.read(folder), let main = s.cameras.first(where: { $0.name == "main" }) ?? s.cameras.first {
            let last = PhotoModel.LastShot(folder: folder, shot: s)
            // Three cameras' merge is named after its main frame (Stitch's Merge.shot).
            let base = main.file.replacingOccurrences(of: "-\(main.name).dng", with: "")
            let made = whole ?? there(base + "-merged.dng")
            guard let picture = made ?? there(last.edit.lastPathComponent) else { return nil }
            let (title, what): (String, String) = switch last.kind {
            case .bracket: ("HDR", "\(s.frames?.count ?? s.cameras.count) exposures")
            case .burst: ("Burst", "\(s.frames?.count ?? s.cameras.count) frames")
            case .cameras: ("Three cameras", "\(s.cameras.count) frames")
            case .panorama, .single: ("Photo", lens(main.name))
            }
            return Item(folder: folder, kind: last.kind, picture: picture, merged: made != nil, title: title,
                        details: what + (s.depth == nil ? "" : ", depth") + " · " + when, taken: taken)
        }
        // Photos taken before, merged into one (MergePhotos.swift): the merge alone.
        if let merge = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .first(where: { $0.lastPathComponent.hasPrefix("merged_") && $0.pathExtension == "dng" }) {
            return Item(folder: folder, kind: .single, picture: merge, merged: true, title: "Merged photos", details: when, taken: taken)
        }
        return nil
    }

    nonisolated private static func lens(_ name: String) -> String {
        switch name {
        case "ultraWide": "ultra wide"
        case "telephoto": "telephoto"
        default: "main camera"
        }
    }
}

/// The library's tiles, two across.
struct ShotLibraryGrid: View {
    let open: (URL) -> Void
    @State private var library = ShotLibrary.shared
    @State private var queue = MergeQueue.shared
    @State private var navigation = HomeNavigation.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Library").font(.subheadline.weight(.medium)).foregroundStyle(Color.fg2)
                .accessibilityAddTraits(.isHeader)
            if library.read, library.items.isEmpty {
                Text("What you take with Tonalité’s camera shows here.").font(.footnote).foregroundStyle(Color.fg2)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(library.items) { item in
                    ShotTile(item: item, waiting: queue.has(item.folder), share: queue.share(item.folder),
                             failed: queue.failures[item.folder.lastPathComponent], open: { open(item.picture) },
                             merge: { queue.add(item.folder, kind: item.kind) })
                }
            }
        }
        .task(id: "\(queue.ended) \(navigation.camera)") { await library.refresh() }
    }
}

private struct ShotTile: View {
    let item: ShotLibrary.Item
    let waiting: Bool
    let share: Double?
    let failed: String?
    let open: () -> Void
    let merge: () -> Void
    @State private var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.raised
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .overlay {
                            if let image {
                                Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .clipped()
                        .contentShape(Rectangle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.subheadline).foregroundStyle(Color.fg)
                        Text(item.details).font(.caption).foregroundStyle(Color.fg2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(8)
                }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("library.shot")
            if item.mergeable {
                HStack(spacing: 8) {
                    if waiting {
                        ProgressView(value: share ?? 0).tint(Color.fg)
                        Text(share == nil ? "Waiting" : "Merging").font(.caption).foregroundStyle(Color.fg2)
                    } else {
                        Text(failed ?? "Not merged yet").font(.caption).foregroundStyle(Color.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Merge", action: merge)
                            .controlButton(.quiet)
                            .accessibilityLabel("Merge this \(item.title.lowercased())")
                            .accessibilityIdentifier("library.merge")
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .task(id: item.picture) {
            let url = item.picture
            image = await Task.detached(priority: .utility) { Self.preview(url) }.value
        }
    }

    /// The preview inside the DNG: a panorama's own picture may be half a gigabyte.
    nonisolated private static func preview(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 480,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
