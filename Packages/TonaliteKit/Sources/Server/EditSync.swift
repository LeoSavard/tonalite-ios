// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A server photo's edit kept in step with the server (docs/SYNC.md; the server's S-42, answered by P-45): what the
// phone does with an `edit` event for the photo it has open, and the saves it could not deliver, kept to be sent
// again. Plain Swift, so the rules test on Linux; the app (EditorModel.swift, EditSaveQueue.swift) does the
// fetching, saving and persisting around them.

import Foundation

/// What an `edit` event asks of the open photo.
public enum EditRefresh: Equatable, Sendable {
    /// The server's head moved and nothing here is unsaved: read the edit again and show it, the view kept.
    case reload
    /// The server's head moved while this phone has changes unsaved or a save on its way: nothing now; the next save's
    /// three-way merge puts both sides together.
    case behind
    /// Another photo's, a virtual copy's, or the head this phone already holds (its own save's answer): nothing.
    case ignore

    /// The decision for an event naming `eventKey` with `eventHead`, when the photo open is `openKey` (nil for none,
    /// or one not on the server) at `heldHead`, `dirty` while the recipe differs from the head's, `saving` while a
    /// save or another write of this phone's is on its way to the server. A copy's key (`<key>~<copy>`) is not the
    /// photo's: the phone edits no server copies, and a copy's head is its own.
    public static func decide(eventKey: String, eventHead: String, openKey: String?, heldHead: String?, dirty: Bool, saving: Bool) -> EditRefresh {
        guard let openKey, let heldHead, eventKey == openKey else { return .ignore }
        if eventHead == heldHead { return .ignore }
        return dirty || saving ? .behind : .reload
    }
}

/// A save the server could not be reached for, kept to be sent again as it was asked: the body of `PUT …/edit`
/// (docs/SERVER-OFFLOAD.md: a retry is idempotent on the server) and the photo's key. Nothing of the photo but its
/// key and the edit.
public struct PendingEditSave: Codable, Equatable, Sendable {
    public var key: String
    public var edit: ServerEdit
    public var base: String
    public var checkpoint: Bool
    public var session: String?
    /// Times it was tried and the server not reached.
    public var failures: Int
    /// When it was first kept, seconds since 1970.
    public var since: Double

    public init(key: String, edit: ServerEdit, base: String, checkpoint: Bool, session: String?, failures: Int = 1, since: Double = Date().timeIntervalSince1970) {
        (self.key, self.edit, self.base, self.checkpoint, self.session, self.failures, self.since) = (key, edit, base, checkpoint, session, failures, since)
    }
}

/// The saves waiting to be sent again, oldest first, one a photo: a newer save of the same photo replaces the older,
/// since each carries the whole edit. Codable, to be kept as one JSON file between runs.
public struct PendingEditSaves: Codable, Equatable, Sendable {
    public private(set) var entries: [PendingEditSave]

    public init(entries: [PendingEditSave] = []) { self.entries = entries }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var keys: [String] { entries.map(\.key) }

    public subscript(key: String) -> PendingEditSave? { entries.first { $0.key == key } }

    /// Keeps `save`, in place of an older one for the same photo (whose count of failures it inherits, so the backoff
    /// goes on rather than starting over).
    public mutating func put(_ save: PendingEditSave) {
        var save = save
        if let i = entries.firstIndex(where: { $0.key == save.key }) {
            save.failures = max(save.failures, entries[i].failures)
            save.since = entries[i].since
            entries[i] = save
        } else {
            entries.append(save)
        }
    }

    /// The save of `key` is done with (delivered, or answered by the server): gone.
    @discardableResult
    public mutating func remove(_ key: String) -> PendingEditSave? {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return nil }
        return entries.remove(at: i)
    }

    /// The server was not reached for `key`'s save, once more.
    public mutating func failed(_ key: String) {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return }
        entries[i].failures += 1
    }

    /// How long to wait before trying again after `failures` tries: a second, two, four… up to a minute, then every
    /// minute (while the app is in front; coming to the front and the stream reconnecting try at once).
    public static func backoff(after failures: Int) -> Duration {
        let step = min(max(failures, 1) - 1, 6)
        return .seconds(min(1 << step, 60))
    }

    /// The wait before the next try of what is kept: the shortest of the entries' backoffs; nil with nothing kept.
    public var nextTry: Duration? {
        entries.map { Self.backoff(after: $0.failures) }.min()
    }
}
