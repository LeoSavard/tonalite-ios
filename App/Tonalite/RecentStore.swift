// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photos opened lately, newest first, as Tonalité's Recent (tonality-editor, `GET /api/recent`): each photo's
// library identifier, its file name, when it was opened, and a thumbnail of it as its edit renders it. Kept in
// Application Support beside the edits. A photo shared from another app is listed under its `shared:` key, and its
// file is kept while it is listed, for the most recent few (ReceivedFiles).

import CoreGraphics
import Decode
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

extension Date {
    /// "3 mins ago", as Recent says it; within the last minute (or a clock's moment ahead), "just now".
    var ago: String {
        timeIntervalSinceNow > -60 ? "just now" : formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
    }
}

@MainActor @Observable
final class RecentStore {
    static let shared = RecentStore()
    /// As many as Home shows.
    static let limit = 60
    /// Shared photos kept, at most: a RAW can be 100 MB. The oldest leave Recent and their files go; their edits stay,
    /// and the photo shared again continues its edit.
    static let sharedLimit = 12

    struct Entry: Codable, Identifiable, Equatable {
        var key: String
        var fileName: String
        var openedAt: Date
        var id: String { key }
    }

    private(set) var entries: [Entry] = []
    /// Bumped when a thumbnail changes, so Home reads it again.
    private(set) var thumbnailVersion = 0

    private let directory: URL?
    /// Where photos shared from another app are kept.
    let sharedDirectory: URL?

    private init() {
        var support = try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        #if DEBUG
        // A stand-in library (Storage.swift) has a Recent of its own, in it: the simulator's own list is left alone.
        if StandInLibrary.on { support = Storage.documents.appendingPathComponent(".support", isDirectory: true) }
        #endif
        directory = support?.appendingPathComponent("Recent", isDirectory: true)
        sharedDirectory = support?.appendingPathComponent("Shared", isDirectory: true)
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: directory.appendingPathComponent("recent.json")) {
                entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
            }
        }
        #if DEBUG
        // It begins with the photos of the library's "Recent photos" folder, each as though shared from another app.
        if StandInLibrary.on, entries.isEmpty, let sharedDirectory {
            let folder = Storage.documents.appendingPathComponent("Recent photos", isDirectory: true)
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
                guard let kept = try? ReceivedFiles.receive(folder.appendingPathComponent(name), into: sharedDirectory) else { continue }
                entries.append(Entry(key: kept.key, fileName: kept.fileName, openedAt: Date()))
            }
        }
        #endif
    }

    func opened(_ key: String, fileName: String) {
        entries.removeAll { $0.key == key }
        entries.insert(Entry(key: key, fileName: fileName, openedAt: Date()), at: 0)
        if entries.count > Self.limit {
            for gone in entries[Self.limit...] { removeThumbnail(gone.key) }
            entries.removeLast(entries.count - Self.limit)
        }
        keepShared()
        save()
    }

    /// A photo no longer in the library leaves the list (and a shared photo's file goes).
    func forget(_ key: String) {
        entries.removeAll { $0.key == key }
        removeThumbnail(key)
        keepShared()
        save()
    }

    /// The most recent shared photos keep their files; older ones leave the list.
    private func keepShared() {
        guard let sharedDirectory else { return }
        let shared = entries.filter { $0.key.hasPrefix(ReceivedFiles.keyPrefix) }
        for old in shared.dropFirst(Self.sharedLimit) {
            entries.removeAll { $0.key == old.key }
            removeThumbnail(old.key)
        }
        ReceivedFiles.prune(in: sharedDirectory, keeping: Set(shared.prefix(Self.sharedLimit).map(\.key)))
    }

    private func removeThumbnail(_ key: String) {
        if let url = thumbnailURL(key) { try? FileManager.default.removeItem(at: url) }
    }

    func thumbnailURL(_ key: String) -> URL? {
        let safe = key.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return directory?.appendingPathComponent(safe + ".jpg")
    }

    func keepThumbnail(_ image: CGImage, for key: String) {
        guard let url = thumbnailURL(key),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        if CGImageDestinationFinalize(destination) { thumbnailVersion += 1 }
        // One of the camera's shots: the library shows it as it is now too (ShotPreviews.swift).
        ShotPreviews.shared.edited(image, key: key)
    }

    private func save() {
        guard let directory, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: directory.appendingPathComponent("recent.json"), options: .atomic)
    }
}
