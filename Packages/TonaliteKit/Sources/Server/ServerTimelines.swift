// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The person's timelines on the server, with their versions (docs/TIMELINES-ON-SERVER.md, "One timeline on every
// device"; tonality-editor crates/api/src/video/timelines.rs behind library mode's grant): listed, made, read with the
// version they are (`head`, also their ETag), saved from a version (`If-Match`, the editing session in
// `X-Tonality-Session`, a run of saves within minutes one version), merged or kept apart with their conflict where the
// version moved on, `412` where it is gone; their history, a version made current, named; and exported by id. A
// timeline travels as JSON, kept whole, so fields the phone doesn't know come back as they went. Plain Foundation.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the list says of a timeline.
public struct ServerTimelineSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var items: Int
    public var duration: Double
    /// Milliseconds since 1970.
    public var updated: UInt64
    /// The first clip's key, for a picture of it.
    public var first: String?
}

/// A timeline as the server holds it: the document whole, and the version it is.
public struct ServerTimelineState: Equatable, Sendable {
    public var timeline: JSONValue
    public var head: String
    /// A save made from a version since moved past, kept apart (with `conflict`) rather than merged.
    public var forked = false
    /// A save merged with what was saved since: the version made, and the two it joins (theirs, yours).
    public var merged: Merged?
    public var conflict: Conflict?

    public struct Merged: Codable, Equatable, Sendable {
        public var node: String
        public var from: [String]
    }

    /// The settings two saves changed both ways: `name`, `size`, `rate`, `items` (the storyline), `audio` (the sounds
    /// apart), or any other top-level field by its name.
    public struct Conflict: Codable, Equatable, Sendable {
        public var base: String?
        public var theirs: String?
        public var yours: String?
        public var settings: [Setting]

        public struct Setting: Codable, Equatable, Sendable {
            public var path: String
            public var base: JSONValue?
            public var theirs: JSONValue?
            public var yours: JSONValue?
        }
    }
}

/// A timeline's version, as its history lists it.
public struct ServerTimelineVersion: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var parent: String?
    public var merged: [String]?
    public var created: String?
    public var label: String?
    public var name: String?
    public var items: Int?
    public var duration: Double?
}

public enum ServerTimelineSave: Equatable, Sendable {
    case saved(ServerTimelineState)
    /// The version it was made from is gone: the timeline as it stands, to start again from.
    case stale(ServerTimelineState)
}

extension ServerClient {
    public func timelines(server: URL, token: String) async throws -> [ServerTimelineSummary] {
        struct Answer: Decodable { let timelines: [ServerTimelineSummary] }
        let answer: Answer = try await decode(send(libraryRequest(server, "video/timelines", token: token)))
        return answer.timelines
    }

    /// A new, empty timeline named `name`; the server gives its id.
    public func createTimeline(server: URL, token: String, name: String) async throws -> JSONValue {
        var request = libraryRequest(server, "video/timelines", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["name": name])
        return try await decode(send(request))
    }

    /// A timeline, the version it is, the clips it names that the server holds, by key, and the keys it names that the
    /// server hasn't got: `pending`, a device's films of takes filed there, which the server develops itself as an
    /// export of the timeline begins ("Develop before export"); `missing`, the rest (5d1d550).
    public func timeline(server: URL, token: String, id: String) async throws
        -> (state: ServerTimelineState, clips: [String: ServerClip], missing: [String], pending: [String]) {
        struct Answer: Decodable { let timeline: JSONValue, head: String, clips: [String: ServerClip]?, missing: [String]?, pending: [String]? }
        let a: Answer = try await decode(timelineSend(libraryRequest(server, "video/timelines/\(id)", token: token)))
        return (ServerTimelineState(timeline: a.timeline, head: a.head), a.clips ?? [:], a.missing ?? [], a.pending ?? [])
    }

    /// A timeline route answered: a `404` is the timeline gone (deleted on another device), said as such, not as "not
    /// a Tonalité server".
    private func timelineSend(_ request: URLRequest, timeout: TimeInterval = 20) async throws -> Data {
        let (http, data) = try await exchange(request, timeout: timeout)
        try Self.checkTimeline(http, data)
        return data
    }

    static func checkTimeline(_ http: HTTPURLResponse, _ data: Data, gone: String = "Your server doesn’t have that timeline any more.") throws {
        if http.statusCode == 404 {
            let text = String(decoding: data.prefix(500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ServerError.refused(status: 404, message: text.isEmpty || text.hasPrefix("<") || text.hasPrefix("{") ? gone : text)
        }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
    }

    /// Saves `timeline` (its `id` the address's) from version `base`, in editing session `session`.
    public func saveTimeline(server: URL, token: String, id: String, timeline: JSONValue, base: String?, session: String?) async throws -> ServerTimelineSave {
        var request = libraryRequest(server, "video/timelines/\(id)", token: token)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let base { request.setValue("\"\(base)\"", forHTTPHeaderField: "If-Match") }
        if let session { request.setValue(session, forHTTPHeaderField: "X-Tonality-Session") }
        request.httpBody = try JSONEncoder().encode(timeline)
        let (http, data) = try await exchange(request, timeout: 30)
        if http.statusCode == 412 {
            struct Stale: Decodable { let timeline: JSONValue, head: String }
            let s: Stale = try decode(data)
            return .stale(ServerTimelineState(timeline: s.timeline, head: s.head))
        }
        try Self.checkTimeline(http, data)
        return .saved(try Self.state(fromSaved: decode(data)))
    }

    /// A save's answer: the timeline with `head` and what the save did beside its own fields.
    static func state(fromSaved answer: JSONValue) throws -> ServerTimelineState {
        guard case .object(var o) = answer, case .string(let head)? = o["head"] else { throw ServerError.notTonalite }
        func take<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            guard let v = o[key], v != .null, let data = try? JSONEncoder().encode(v) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        let forked = take("forked", Bool.self) ?? false
        let merged = take("merged", ServerTimelineState.Merged.self)
        let conflict = take("conflict", ServerTimelineState.Conflict.self)
        for k in ["head", "forked", "merged", "conflict"] { o[k] = nil }
        return ServerTimelineState(timeline: .object(o), head: head, forked: forked, merged: merged, conflict: conflict)
    }

    public func deleteTimeline(server: URL, token: String, id: String) async throws {
        var request = libraryRequest(server, "video/timelines/\(id)", token: token)
        request.httpMethod = "DELETE"
        _ = try await timelineSend(request)
    }

    /// Its versions, oldest first, and the current one.
    public func timelineHistory(server: URL, token: String, id: String) async throws -> (head: String, versions: [ServerTimelineVersion]) {
        struct Answer: Decodable { let head: String, nodes: [ServerTimelineVersion] }
        let a: Answer = try await decode(send(libraryRequest(server, "video/timelines/\(id)/history", token: token)))
        return (a.head, a.nodes)
    }

    /// Version `node` made current again (nothing removed): answered as a save.
    public func checkoutTimeline(server: URL, token: String, id: String, node: String) async throws -> ServerTimelineState {
        var request = libraryRequest(server, "video/timelines/\(id)/history/checkout", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["node": node])
        return try await Self.state(fromSaved: decode(send(request)))
    }

    /// Version `node` named (nil or empty: unnamed); a named version is never folded away.
    public func labelTimelineVersion(server: URL, token: String, id: String, node: String, label: String?) async throws {
        var request = libraryRequest(server, "video/timelines/\(id)/history/\(node)/label", token: token)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["label": label])
        _ = try await send(request)
    }

    /// The saved timeline exported on the server, in `codec` (nil: the server's own): the job. Its `pending` clips'
    /// takes are developed there first, in the same job (stage `develop`); a `missing` clip refuses it (`404`, the
    /// server's sentence naming them).
    public func exportSavedTimeline(server: URL, token: String, id: String, codec: String? = nil,
                                    edits: [String: ServerClipEdit] = [:]) async throws -> JobStarted {
        struct Body: Encodable { let codec: String?, edits: [String: ServerClipEdit]? }
        var request = libraryRequest(server, "video/timelines/\(id)/export", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(codec: codec, edits: edits.isEmpty ? nil : edits))
        let (http, data) = try await exchange(request, timeout: 60)
        try Self.checkTimeline(http, data, gone: "Your server doesn’t have this timeline, or every clip of it, yet.")
        return try decode(data)
    }
}
