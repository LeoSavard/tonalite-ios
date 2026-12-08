// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photos opened lately, newest first, as Tonalité's Recent (tonality-editor, `GET /api/recent`): each photo's
// library identifier, its file name, when it was opened, and a thumbnail of it as its edit renders it. Kept in
// Application Support beside the edits.

import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class RecentStore {
    static let shared = RecentStore()
    /// As many as Home shows.
    static let limit = 60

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

    private init() {
        directory = try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Recent", isDirectory: true)
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: directory.appendingPathComponent("recent.json")) {
                entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
            }
        }
    }

    func opened(_ key: String, fileName: String) {
        entries.removeAll { $0.key == key }
        entries.insert(Entry(key: key, fileName: fileName, openedAt: Date()), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    /// A photo no longer in the library leaves the list.
    func forget(_ key: String) {
        entries.removeAll { $0.key == key }
        if let url = thumbnailURL(key) { try? FileManager.default.removeItem(at: url) }
        save()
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
    }

    private func save() {
        guard let directory, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: directory.appendingPathComponent("recent.json"), options: .atomic)
    }
}
