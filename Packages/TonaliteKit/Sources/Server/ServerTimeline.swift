// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A phone timeline in the server's terms, for its export (docs/TIMELINES-ON-SERVER.md, "Export on your server";
// tonality-editor `POST /api/device/video/timelines/export` and crates/video/src/timeline.rs): each clip named by the
// server's key, each piece's own grade as the server's `EditParams` (`ServerEdit`, as a clip's render sends it), an old
// `grade_from` left out (a still only the phone had), every other field as the phone writes it (the sounds apart
// with their keys mapped too). Plain Foundation.

import Cut
import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ServerTimeline {
    public enum Problem: Error, Equatable, CustomStringConvertible {
        /// A clip of the timeline with no key on the server.
        case noKey(String)

        public var description: String {
            switch self {
            case .noKey(let k): "the clip \(k) isn't on your server"
            }
        }
    }

    /// `project` with each clip's key swapped by `keys` (the phone's key to the server's), its items' grades
    /// translated and their `grade_from` dropped.
    public static func project(_ p: Project, keys: [String: String]) throws -> JSONValue {
        guard case .object(var top) = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(p)) else {
            return .null
        }
        if case .array(let items) = top["items"] {
            top["items"] = .array(try items.enumerated().map { i, v in
                guard case .object(var o) = v else { return v }
                let key = p.items[i].key
                guard let server = keys[key] else { throw Problem.noKey(key) }
                o["key"] = .string(server)
                o["grade_from"] = nil
                o["grade"] = p.items[i].grade.map { .object(ServerEdit($0).tree) }
                return .object(o)
            })
        }
        if case .array(let sounds) = top["audio"] {
            top["audio"] = .array(try sounds.enumerated().map { j, v in
                guard case .object(var o) = v else { return v }
                let key = p.sounds[j].key
                guard let server = keys[key] else { throw Problem.noKey(key) }
                o["key"] = .string(server)
                return .object(o)
            })
        }
        // An overlay's video by the server's key where it has one, else the phone's, for the server to list as missing;
        // a picture by its content key, which every device and the server share.
        if case .array(let overlays) = top["overlays"] {
            top["overlays"] = .array(overlays.enumerated().map { k, v in
                guard case .object(var o) = v, p.overlays.indices.contains(k) else { return v }
                let key = p.overlays[k].key
                o["key"] = .string(p.overlays[k].kind == .video ? keys[key] ?? key : key)
                o["grade"] = p.overlays[k].grade.map { .object(ServerEdit($0).tree) }
                return .object(o)
            })
        }
        return .object(top)
    }
}

extension ServerTimeline {
    /// A timeline as the server holds it, as the phone keeps it: each clip's key turned into the phone's by `local`
    /// (given the server's key and where the clip came from), each item's grade from the server's `EditParams`, `id`
    /// the phone's; each item's and sound's own id as the server gives it. A picture's key is its content's, the same
    /// on every device, and a title has none: both stay as they are, in the storyline and over it. Fields the phone's
    /// `Project` doesn't know are left to the server's copy.
    public static func local(_ timeline: JSONValue, id: String, local: (String, Project.Source?) -> String) throws -> Project {
        guard case .object(var top) = timeline else { throw ServerError.notTonalite }
        var grades: [Int: EditRecipe] = [:], laneGrades: [Int: EditRecipe] = [:]
        func source(_ o: [String: JSONValue]) -> Project.Source? {
            guard let v = o["from"], let data = try? JSONEncoder().encode(v) else { return nil }
            return try? JSONDecoder().decode(Project.Source.self, from: data)
        }
        if case .array(let items) = top["items"] {
            top["items"] = .array(items.enumerated().map { i, v in
                guard case .object(var o) = v, case .string(let key)? = o["key"] else { return v }
                if o["kind"] != .string("picture") { o["key"] = .string(local(key, source(o))) }
                if case .object(let tree)? = o["grade"] { grades[i] = Grade.of(ServerEdit(tree: tree).recipe) }
                o["grade"] = nil
                return .object(o)
            })
        }
        if case .array(let sounds) = top["audio"] {
            top["audio"] = .array(sounds.map { v in
                guard case .object(var o) = v, case .string(let key)? = o["key"] else { return v }
                o["key"] = .string(local(key, source(o)))
                return .object(o)
            })
        }
        if case .array(let overlays) = top["overlays"] {
            top["overlays"] = .array(overlays.enumerated().map { k, v in
                guard case .object(var o) = v, case .string(let key)? = o["key"],
                      o["kind"] != .string("picture"), o["kind"] != .string("title") else { return v }
                o["key"] = .string(local(key, source(o)))
                if case .object(let tree)? = o["grade"] { laneGrades[k] = Grade.of(ServerEdit(tree: tree).recipe) }
                o["grade"] = nil
                return .object(o)
            })
        }
        top["id"] = .string(id)
        var p = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(JSONValue.object(top)))
        for (i, g) in grades where p.items.indices.contains(i) { p.items[i].grade = g }
        for (k, g) in laneGrades where p.overlays.indices.contains(k) { p.overlays[k].grade = g }
        return p
    }

    /// The phone's timeline as the server should keep it: `project` in the server's terms (`project(_:keys:)`) with
    /// the server's own `id`, over `previous` (the server's last copy), whose top-level fields the phone doesn't
    /// know are kept as they were, and so are those of each item and sound, found by its id (another device's own).
    public static func shared(_ p: Project, id: String, keys: [String: String], over previous: JSONValue?) throws -> JSONValue {
        guard case .object(var top) = try project(p, keys: keys) else { return .null }
        top["id"] = .string(id)
        if case .object(let before)? = previous {
            for (k, v) in before where top[k] == nil && !["head", "forked", "merged", "conflict", "clamped"].contains(k) { top[k] = v }
            for (list, known) in [("items", itemFields), ("audio", soundFields), ("overlays", overlayFields)] {
                guard case .array(let now)? = top[list], case .array(let then)? = before[list] else { continue }
                var old: [String: [String: JSONValue]] = [:]
                for case .object(let o) in then { if case .string(let i)? = o["id"] { old[i] = o } }
                top[list] = .array(now.map { v in
                    guard case .object(var o) = v, case .string(let i)? = o["id"], let was = old[i] else { return v }
                    for (k, w) in was where o[k] == nil && !known.contains(k) { o[k] = w }
                    if let grade = p.grade(of: i), case .object(let tree)? = was["grade"] { o["grade"] = .object(Self.grade(grade, over: tree)) }
                    return .object(o)
                })
            }
        }
        return .object(top)
    }

    /// A piece's grade as it goes back to the server that holds it as `tree`: as it was, to the letter, where it draws the same
    /// (the server counts one written at another process version as changed: its S-73); else the phone's written over it, so
    /// that what the phone doesn't know of it stays.
    static func grade(_ grade: EditRecipe, over tree: [String: JSONValue]) -> [String: JSONValue] {
        let was = ServerEdit(tree: tree)
        if Grade.same(grade, was.recipe) { return tree }
        // Cleared here, all of it goes.
        if Grade.isNone(grade) { return ServerEdit(grade).tree }
        return ServerEdit(grade, over: was).tree
    }

    /// The fields of an item, a sound and an overlay the phone writes, or leaves out to say "none": never taken from the
    /// server's last copy.
    static let itemFields: Set<String> = ["id", "kind", "key", "in_s", "out_s", "grade", "grade_from", "sound_apart", "from", "transform",
                                          "speed", "fade_in", "fade_out", "gain_db", "muted"]
    static let soundFields: Set<String> = ["id", "key", "in_s", "out_s", "at_s", "from", "speed", "fade_in", "fade_out", "owner", "gain_db", "muted"]
    static let overlayFields: Set<String> = ["id", "kind", "key", "in_s", "out_s", "at_s", "lane", "transform", "opacity", "from",
                                             "title", "fade_in", "fade_out", "speed", "sound_apart", "gain_db", "muted", "grade"]
}

extension ServerClient {
    /// A timeline exported on the server (`POST video/timelines/export`): `project` as `ServerTimeline.project` makes
    /// it, `edits` each clip's own edit by the server's key, `codec` as a render's. The job.
    public func exportTimeline(server: URL, token: String, project: JSONValue, edits: [String: ServerClipEdit], codec: String? = nil) async throws -> JobStarted {
        struct Body: Encodable { let project: JSONValue, edits: [String: ServerClipEdit], codec: String? }
        var request = authorized(server, "video/timelines/export", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(project: project, edits: edits, codec: codec))
        let (http, data) = try await exchange(request, timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }
}
