// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the app keeps each photo's edit: its history and, between checkpoints, a draft of the change in progress, as
// the web editor keeps one per device. One small JSON file per photo, written whole and atomically, so a crash or the
// system stopping the app loses at most the last half-second.

import Cut
import Develop
import Foundation

public struct PhotoEdit: Codable, Sendable, Equatable {
    public var history: History
    /// The edit in progress since the last checkpoint, and the version it was edited from.
    public var draft: Draft?
    /// The photo's virtual copies (tonality-editor's module `copies`): further entries for the photo, each with an
    /// edit and history of its own, kept under `copyKey`. Only the photo's own edit lists them.
    public var copies: [VirtualCopy] = []

    /// A virtual copy: its id and the name it is listed under.
    public struct VirtualCopy: Codable, Sendable, Equatable, Identifiable, Hashable {
        public var id: String
        public var name: String

        public init(id: String = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased(), name: String) {
            self.id = id
            self.name = name
        }
    }

    /// Where copy `id` of `photo` keeps its edit: the web's `<photo key>~<id>`.
    public static func copyKey(_ photo: String, _ id: String) -> String { "\(photo)~\(id)" }

    enum CodingKeys: String, CodingKey { case history, draft, copies }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        history = try c.decode(History.self, forKey: .history)
        draft = try c.decodeIfPresent(Draft.self, forKey: .draft)
        copies = try c.decodeIfPresent([VirtualCopy].self, forKey: .copies) ?? []
    }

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

    /// For a photo kept on this phone, opened for the first time, whose file asks for a crop (`EditRecipe.starting`):
    /// the crop becomes the history's first version, so that the original stays all of the picture and going back
    /// to it, or the crop tool's Reset, shows the rest. Nothing where the photo has a version or a draft already
    /// (it was opened before: what the person left is kept), or the file asks for no crop.
    public mutating func start(cropped crop: Crop?, session: String?, now: Date = Date()) {
        guard history.nodes.count == 1, history.head == History.original, draft == nil else { return }
        let start = current.starting(cropped: crop)
        guard start != current else { return }
        _ = history.commit(start, base: History.original, checkpoint: false, session: session, now: now)
    }

    /// For a photo opened for the first time that was taken with a look on the camera's screen: the look is the history's
    /// next version, named, so that the photo as it was taken stays before it. False where it changes nothing.
    @discardableResult
    public mutating func start(look: EditRecipe, named label: String, session: String?, now: Date = Date()) -> Bool {
        guard draft == nil, look != current else { return false }
        _ = history.commit(look, base: history.head, checkpoint: false, session: session, now: now)
        history.setLabel(history.head, label)
        return true
    }

    /// For a film's grade, opened on any of its frames: `settings` is the grade as the clip or the timeline's piece has it,
    /// which is what counts (Cut's Grade.swift). Where this history doesn't stand there (it was changed on your server,
    /// taken back by the timeline's Undo, or made elsewhere), the settings become its next version, and what it held
    /// stays before them.
    public mutating func goOn(from settings: EditRecipe, now: Date = Date()) {
        guard !Grade.same(current, settings) else { return }
        if let draft, draft.base == history.head { _ = history.commit(draft.recipe, base: history.head, checkpoint: false, session: nil, now: now) }
        draft = nil
        // One it had before is made current again, rather than written twice.
        if let known = history.nodes.last(where: { Grade.same($0.recipe, settings) }) {
            _ = history.checkout(known.id)
        } else {
            _ = history.commit(settings, base: history.head, checkpoint: false, session: nil, now: now)
        }
    }

    /// For a photo on a server, as its history arrives: the recipe to show. The server's own rule (its
    /// edit-session's `begin`): a photo never edited there (its history still at the original, no geometry) opens
    /// cropped as its file asks. Nothing is saved by opening it: the crop goes to the server with the edit's first
    /// save.
    public func opening(cropped crop: Crop?) -> EditRecipe {
        history.head == History.original && draft == nil ? current.starting(cropped: crop) : current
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
