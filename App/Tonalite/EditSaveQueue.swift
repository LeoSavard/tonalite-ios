// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A server photo's save the server could not be reached for is not dropped (docs/SYNC.md, step 2): it is kept here,
// one a photo (the newest replaces the older, each carrying the whole edit), in Application Support as TimelineSync
// keeps its links, and sent again — when the app comes to the front, when the server's event stream connects again
// (TimelineSync hears `ready`), and after a second, two, four… up to a minute, then every minute while the app is in
// front (Server's EditSync.swift has the rule and the schedule, tested on Linux). A retried save is answered as any
// save: `merged`, `forked` or `conflict` go to the editor when the photo is open (EditorModel's `tookRetriedSave`,
// the ConflictSheet for a conflict); a photo not open keeps the server's answer (a fork is on the server, nothing
// lost). A save the server answers no to (a refusal, not a lost connection) is let go: sending it again would not
// change its mind. No web counterpart: the web's save is a page's request, tried again when the page loads.

import Foundation
import Server

@MainActor
@Observable
final class EditSaveQueue {
    static let shared = EditSaveQueue()

    /// What waits, as kept between runs.
    private(set) var pending = PendingEditSaves()
    /// How many photos have a save waiting, for a line in Settings one day.
    var count: Int { pending.count }

    private let client = ServerClient()
    private let file: URL
    /// The app is in front: the timer runs while it is.
    private var active = false
    private var timer: Task<Void, Never>?
    /// One try a photo at a time: the timer's, the stream's and the editor's share it.
    private var attempts: [String: Task<ServerEditState?, Never>] = [:]

    private init() {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        file = support.appendingPathComponent("pending-edit-saves.json")
        pending = (try? JSONDecoder().decode(PendingEditSaves.self, from: Data(contentsOf: file))) ?? PendingEditSaves()
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(pending).write(to: file, options: .atomic)
    }

    /// A save the server couldn't be reached for: kept, in place of an older one of the same photo, to be sent again.
    func keep(_ save: PendingEditSave) {
        pending.put(save)
        persist()
        schedule()
    }

    /// A save of `key` waits.
    func has(_ key: String) -> Bool { pending[key] != nil }

    /// The app came to the front (every save waiting is tried now, and the timer runs) or went behind (it stops).
    func setActive(_ on: Bool) {
        active = on
        if on { retryAll() } else { timer?.cancel(); timer = nil }
    }

    /// Something may let the saves through now (the app in front again, the stream connected): all tried at once.
    func retryAll() {
        timer?.cancel()
        timer = nil
        for key in pending.keys { _ = attempt(key) }
    }

    /// `key`'s save tried now, for the editor before a new save of the same photo: the server's answer once it has
    /// one (the entry is gone then), nil while it still can't be reached, or when nothing waits.
    func retry(_ key: String) async -> ServerEditState? {
        await attempt(key)?.value
    }

    private func attempt(_ key: String) -> Task<ServerEditState?, Never>? {
        if let going = attempts[key] { return going }
        guard let save = pending[key], let (server, token) = YourServer.shared.credentials else { return nil }
        let client = client
        let task = Task<ServerEditState?, Never> { [weak self] in
            defer { self?.attempts[key] = nil }
            do {
                let state = try await client.save(
                    server: server, token: token, key: key, edit: save.edit, base: save.base, checkpoint: save.checkpoint,
                    session: save.session)
                guard let self else { return state }
                self.pending.remove(key)
                self.persist()
                // The photo open: the editor takes the answer in before anyone goes on from it.
                await EditorModel.current?.tookRetriedSave(key: key, state: state)
                self.schedule()
                return state
            } catch ServerError.unreachable {
                guard let self else { return nil }
                self.pending.failed(key)
                self.persist()
                self.schedule()
                return nil
            } catch {
                // The server answered and said no, or isn't Tonalité's: the same save again would get the same.
                guard let self else { return nil }
                self.pending.remove(key)
                self.persist()
                Diagnostics.note("an edit that waited for the server: \(Diagnostics.why(error))")
                EditorModel.current?.retriedSaveRefused(key: key, error: error)
                self.schedule()
                return nil
            }
        }
        attempts[key] = task
        return task
    }

    /// The next try, after the soonest entry's backoff, while the app is in front and something waits.
    private func schedule() {
        timer?.cancel()
        timer = nil
        guard active, let wait = pending.nextTry else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.retryAll()
        }
    }
}
