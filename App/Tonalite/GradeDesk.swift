// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film graded in the photo editor (the owner, 2026-12-26: "it pulls the frame under the play head from the video and
// opens the editor. However, if the video has been graded prior, it still opens a new photo with an empty editor history.
// […] rather than save the frame that's been edited, just save the settings that made the grade and apply them to the clip
// and any later frame that's used for grading"). What is graded is a clip in the library or a piece of a timeline (Cut's
// Grade.swift), and its settings are the grade. The frame is only something to look at while grading: any of them, kept
// for as long as the editor is open. The editor's history belongs to the grade, not to the frame, so it goes on from one
// to the next: a clip's by its key, a piece's by its id, in the store the photos' edits are in (`EditStore`).
//
// The library's grade follows its clip to your server and back (`ClipGrades`, below; "These settings should follow the
// clip between the phone and the server"); a timeline's goes with the timeline (TimelineSync.swift).

import AVFoundation
import CoreImage
import CryptoKit
import Cut
import Develop
import Foundation
import History
import Server

/// What is graded.
enum GradeTarget: Codable, Equatable {
    /// A clip in the library, by its key.
    case clip(String)
    /// A piece of a timeline: a storyline clip or a lane's, by its own id.
    case piece(timeline: String, id: String)

    static let prefix = "grade-"

    /// The key its history has in the photo editor's store.
    var history: String {
        switch self {
        case .clip(let key): Self.prefix + SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        case .piece(_, let id): Self.prefix + id
        }
    }
}

/// A frame to grade on: its picture, whose edit is the grade `history`, and the name it goes by in the editor.
struct GradeFrame {
    let picture: URL
    let history: String
    let name: String
}

@MainActor
final class GradeDesk {
    static let shared = GradeDesk()

    /// What is in the editor, or was when the app was last closed (`close` takes its settings then).
    private(set) var target: GradeTarget? {
        didSet { try? JSONEncoder().encode(target).write(to: kept, options: .atomic) }
    }
    /// The timeline whose piece is graded, as it was left: its playhead, what was chosen and its Undo are there when the
    /// editor closes.
    var timeline: VideoModel?

    private let library = VideoLibrary.shared
    private let store = try? EditStore.standard()
    private var kept: URL { Storage.documents.appendingPathComponent("Clips/grading.json") }
    private let frames = URL.cachesDirectory.appendingPathComponent("Grade frames", isDirectory: true)

    private init() {
        let url = Storage.documents.appendingPathComponent("Clips/grading.json")
        target = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(GradeTarget?.self, from: $0) } ?? nil
    }

    // MARK: The grade as it is

    /// The grade `target` shows, and the clip it is of; nil where it is gone.
    private func now(_ target: GradeTarget) -> (key: String, grade: EditRecipe?)? {
        switch target {
        case .clip(let key):
            return library.clip(key) == nil ? nil : (key, Grade.drawn(piece: nil, clip: library.edit(key).grade))
        case .piece(let timeline, let id):
            guard let p = library.project(timeline), let key = p.film(of: id) else { return nil }
            return (key, Grade.drawn(piece: p.grade(of: id), clip: library.edit(key).grade))
        }
    }

    // MARK: Opening and closing

    /// The frame `seconds` into the clip of `target` given to `editor` (the photo editor), which goes on with its grade;
    /// or why there is no frame to show.
    func open(_ target: GradeTarget, at seconds: Double, in editor: (GradeFrame) -> Void) async -> String? {
        close()
        guard let store, let (key, grade) = now(target), let url = library.clips[key] else { return "This clip’s film isn’t on this iPhone." }
        do {
            let picture = try await frame(of: url, at: seconds, turns: library.turns[key] ?? 0)
            var edit = (try? store.load(target.history)) ?? before(target) ?? PhotoEdit(history: History(current: grade ?? EditRecipe()))
            // The settings are what counts, wherever they were last changed.
            edit.goOn(from: grade ?? EditRecipe())
            try store.save(edit, for: target.history)
            // The two together: `close`, asked in between, would take it for one the editor has let go.
            self.target = target
            editor(GradeFrame(picture: picture, history: target.history, name: library.clip(key)?.name ?? "A clip"))
            return nil
        } catch {
            return "The frame could not be read: \(error.localizedDescription)"
        }
    }

    /// The editor closed (or the app, with it open): what it left is the grade.
    func close() {
        guard let target else { return }
        // Still open there: its settings are taken once it closes.
        guard EditorModel.current?.grading != target.history else { return }
        self.target = nil
        try? FileManager.default.removeItem(at: frames)
        // In the sliders' ranges, as the server keeps it once it is there: an older grade may not be.
        guard let made = (try? store?.load(target.history)?.current)?.inRange, let (key, was) = now(target), !Grade.same(made, was) else { return }
        let none = Grade.isNone(made)
        switch target {
        case .clip:
            var e = library.edit(key)
            (e.grade, e.gradeFrom) = none ? (nil, nil) : (Grade.of(made), target.history)
            library.setEdit(key, e)
        case .piece(let timeline, let id):
            guard var p = library.project(timeline) else { return }
            // As it came: said, where the clip has a grade it would otherwise be drawn with.
            p.setGrade(none && Grade.isNone(library.edit(key).grade) ? nil : made, of: id)
            library.save(p)
        }
    }

    /// A clip graded before 2026-12-26: the history of the still it was graded on.
    private func before(_ target: GradeTarget) -> PhotoEdit? {
        guard case .clip(let key) = target, let from = library.edit(key).gradeFrom, !from.hasPrefix("server"), from != target.history else { return nil }
        return (try? store?.load(from)) ?? nil
    }

    /// The film's frame, ungraded, as a 10-bit HLG picture, turned as the clip is shown (the grade's crop is of the
    /// turned picture).
    private func frame(of url: URL, at seconds: Double, turns: Int) async throws -> URL {
        try? FileManager.default.removeItem(at: frames)
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        let to = frames.appendingPathComponent(UUID().uuidString + ".heic")
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.dynamicRangePolicy = .matchSource
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (frame, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        var picture = CIImage(cgImage: frame)
        switch ((turns % 4) + 4) % 4 {
        case 1: picture = picture.oriented(.right)
        case 2: picture = picture.oriented(.down)
        case 3: picture = picture.oriented(.left)
        default: break
        }
        guard let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG) else { throw CocoaError(.fileWriteUnknown) }
        try CIContext().writeHEIF10Representation(of: picture, to: to, colorSpace: hlg)
        return to
    }

    // MARK: Histories

    /// The pieces new in `after` begin with the history of the grade they came with: a cut's second half with the
    /// first's, one moved onto a lane or back with its own, one put on the timeline with its clip's.
    func inherit(from before: Project?, to after: Project) {
        guard let store else { return }
        func pieces(_ p: Project) -> [(id: String, key: String, grade: EditRecipe?)] {
            p.items.filter { $0.kind == .video }.map { ($0.id, $0.key, $0.grade) } + p.overlays.filter { $0.kind == .video }.map { ($0.id, $0.key, $0.grade) }
        }
        let old = before.map(pieces) ?? []
        let known = Set(old.map(\.id))
        for piece in pieces(after) where !known.contains(piece.id) && !Grade.isNone(piece.grade) {
            let to = GradeTarget.piece(timeline: after.id, id: piece.id).history
            guard ((try? store.load(to)) ?? nil) == nil else { continue }
            let from = old.filter { $0.key == piece.key && Grade.same($0.grade, piece.grade) }.map { GradeTarget.piece(timeline: after.id, id: $0.id).history }
                + [GradeTarget.clip(piece.key).history]
            guard let history = from.lazy.compactMap({ (try? store.load($0)) ?? nil }).first(where: { Grade.same($0.current, piece.grade) }) else { continue }
            try? store.save(history, for: to)
        }
    }

    /// The histories of a clip or a timeline deleted here go with it.
    func forget(_ targets: [GradeTarget]) {
        for t in targets { try? store?.remove(t.history) }
    }
}

/// The library's grades and your server's: a clip of the phone's own that your server has too (a take sent there, a video
/// handed over) has one grade in both libraries. The settings alone go; each side keeps its own history of them, and what
/// comes from the other is its next version. A clip opened from your server is ServerClips' (ServerVideos.swift), and a
/// timeline's pieces go with the timeline.
@MainActor
final class ClipGrades {
    static let shared = ClipGrades()

    private struct Seen: Codable {
        /// The grade both had when last they met; nil is none.
        var grade: EditRecipe?
        /// Graded here since, and not there yet.
        var unsent = false
    }
    private var seen: [String: Seen] = [:]
    private var waiting: [String: Task<Void, Never>] = [:]
    private let client = ServerClient()
    private let library = VideoLibrary.shared
    private let file: URL

    private init() {
        file = Storage.documents.appendingPathComponent("Clips/server-grades.json")
        seen = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
    }

    private func keep() { try? JSONEncoder().encode(seen).write(to: file, options: .atomic) }

    /// Your server has this clip of the phone's, as far as the phone knows without asking.
    private func isThere(_ key: String) -> Bool {
        guard !ServerClips.isServer(key), let url = library.clips[key] else { return false }
        if let take = TimelineOnServer.take(of: url) { return TakesModel.shared.onServer(take) }
        return ImportedFootage.shared.onServer(key)
    }

    /// Graded here (`VideoLibrary.setEdit`): sent in a moment, or when next the server is there.
    func changed(_ key: String) {
        guard !ServerClips.isServer(key) else { return }
        seen[key, default: Seen()].unsent = true
        keep()
        waiting[key]?.cancel()
        waiting[key] = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await meet(key)
        }
    }

    /// Every grade not sent yet, and those made before grades were.
    func meetAll() async {
        guard YourServer.shared.hasVideoLibrary else { return }
        for (key, edit) in library.edits where seen[key]?.unsent == true || seen[key] == nil && !Grade.isNone(edit.grade) { await meet(key) }
    }

    /// The clip's grade here and there made one: a change made here goes there, one made there comes here.
    func meet(_ key: String) async {
        guard YourServer.shared.hasVideoLibrary, let (server, token) = YourServer.shared.credentials, isThere(key),
              let there = await TimelineSync.shared.serverKey(key),
              let state = try? await client.clip(server: server, token: token, key: there) else { return }
        var mine = library.edit(key)
        let theirs = state.edit.shownGrade(resolved: state.grade)
        if Grade.same(theirs, mine.grade) {
            seen[key] = Seen(grade: mine.grade)
            return keep()
        }
        // Never met before: with both graded, the server's shows, and the phone's stays in the clip's history here.
        let sends = seen[key].map { $0.unsent } ?? Grade.isNone(theirs)
        if sends {
            // A grade that came from there and was changed there since is not the phone's to write.
            guard mine.gradeFrom.map({ !$0.hasPrefix("server") }) ?? true else { return }
            await TimelineSync.shared.sendWaiting(using: key)
            guard (try? await client.saveClip(server: server, token: token, key: there, edit: state.edit.applyingGrade(mine, resolved: state.grade))) != nil else { return }
            // Graded again while this was on its way: that one follows.
            guard Grade.same(library.edit(key).grade, mine.grade) else { return }
        } else {
            (mine.grade, mine.gradeFrom) = (theirs, theirs == nil ? nil : ServerClipDocument.ownGrade)
            library.adopt(key, mine)
        }
        seen[key] = Seen(grade: mine.grade)
        keep()
    }
}
