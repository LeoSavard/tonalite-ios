// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the app keeps each photo's edit: its history and, between checkpoints, a draft of the change in progress, as
// the web editor keeps one per device. One small JSON file per photo, written whole and atomically, so a crash or the
// system stopping the app loses at most the last half-second.

import Develop
import Foundation

public struct PhotoEdit: Codable, Sendable, Equatable {
    public var history: History
    /// The edit in progress since the last checkpoint, and the version it was edited from.
    public var draft: Draft?

    public struct Draft: Codable, Sendable, Equatable {
        public var recipe: EditRecipe
        public var base: String
        public var saved: Date

        public init(recipe: EditRecipe, base: String, saved: Date) {
            self.recipe = recipe
            self.base = base
            self.saved = saved
        }
    }

    public init(history: History, draft: Draft? = nil) {
        self.history = history
        self.draft = draft
    }

    /// What the editor shows on opening: the draft when it continues the current version, else the version.
    public var current: EditRecipe {
        if let draft, draft.base == history.head { return draft.recipe }
        return history.headNode.recipe
    }
}

public struct EditStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The app's own store, in Application Support (backed up, never shown to the person as files).
    public static func standard() throws -> EditStore {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return EditStore(directory: base.appendingPathComponent("Edits", isDirectory: true))
    }

    /// A photo's file: its library identifier, made safe for a file name ("ABC/L0/001" → "ABC_L0_001").
    public func url(for photo: String) -> URL {
        let safe = photo.map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : "_" }.joined()
        return directory.appendingPathComponent(safe + ".json")
    }

    public func load(_ photo: String) throws -> PhotoEdit? {
        let url = url(for: photo)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PhotoEdit.self, from: Data(contentsOf: url))
    }

    public func save(_ edit: PhotoEdit, for photo: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(edit).write(to: url(for: photo), options: .atomic)
    }

    public func remove(_ photo: String) throws {
        let url = url(for: photo)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
