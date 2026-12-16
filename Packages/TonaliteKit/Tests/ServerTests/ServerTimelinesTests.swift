// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The person's timelines on the server (ServerTimelines.swift), against the stub: what each call sends, and how a
// save's answers read (saved, merged, kept apart with its conflict, stale).

import Foundation
@testable import Server
import Testing

private let server = URL(string: "https://photos.example.com")!

extension Requests {
    @Test func aTimelineIsSavedFromItsVersionInItsSession() async throws {
        let session = Stub.session(200, #"{"id":"p1","name":"Walk","items":[],"head":"v2","merged":{"node":"v2","from":["v1b","v1a"]}}"#)
        let sent: JSONValue = .object(["id": .string("p1"), "name": .string("Walk"), "items": .array([]), "from": .string("kept")])
        let answer = try await ServerClient(session: session).saveTimeline(server: server, token: "t", id: "p1", timeline: sent, base: "v1a", session: "s1")
        guard case .saved(let state) = answer else { Issue.record("not saved"); return }
        #expect(state.head == "v2" && state.merged == .init(node: "v2", from: ["v1b", "v1a"]) && !state.forked)
        guard case .object(let o) = state.timeline else { Issue.record("no timeline"); return }
        #expect(o["head"] == nil && o["merged"] == nil && o["name"] == .string("Walk"))
        let request = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://photos.example.com/api/device/library/video/timelines/p1")
        #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v1a\"")
        #expect(request.value(forHTTPHeaderField: "X-Tonality-Session") == "s1")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
        #expect(body == sent, "the timeline didn't go as it was, unknown fields and all")
    }

    @Test func aSaveKeptApartBringsItsConflict() async throws {
        let session = Stub.session(200, """
        {"id":"p1","name":"Walk","head":"v3","forked":true,"conflict":{"base":"v1","theirs":"v2","yours":"v3",
         "settings":[{"path":"items","base":[],"theirs":[{"key":"a"}],"yours":[{"key":"b"}]},{"path":"name","base":"W","theirs":"Walk","yours":null}]}}
        """)
        guard case .saved(let state) = try await ServerClient(session: session).saveTimeline(
            server: server, token: "t", id: "p1", timeline: .object([:]), base: "v1", session: nil) else { Issue.record("not saved"); return }
        #expect(state.forked && state.conflict?.settings.map(\.path) == ["items", "name"])
        #expect(state.conflict?.settings[1].yours == .null || state.conflict?.settings[1].yours == nil)
    }

    @Test func aSaveFromAVersionGoneIsStale() async throws {
        let session = Stub.session(412, #"{"timeline":{"id":"p1","name":"Walk"},"head":"v9"}"#)
        let answer = try await ServerClient(session: session).saveTimeline(server: server, token: "t", id: "p1", timeline: .object([:]), base: "v0", session: nil)
        guard case .stale(let state) = answer else { Issue.record("not stale"); return }
        #expect(state.head == "v9")
    }

    @Test func timelinesAreListedReadAndExportedById() async throws {
        let list = Stub.session(200, #"{"timelines":[{"id":"p1","name":"Walk","width":3840,"height":2160,"fps":60,"items":2,"duration":12.5,"updated":7,"first":"aa"}]}"#)
        let all = try await ServerClient(session: list).timelines(server: server, token: "t")
        #expect(all.first?.items == 2 && all.first?.first == "aa")

        let one = Stub.session(200, #"{"timeline":{"id":"p1","name":"Walk","items":[]},"head":"v2","clips":{},"missing":["bb"],"pending":["cc"]}"#)
        let read = try await ServerClient(session: one).timeline(server: server, token: "t", id: "p1")
        #expect(read.state.head == "v2" && read.clips.isEmpty && read.missing == ["bb"] && read.pending == ["cc"])

        let export = Stub.session(202, #"{"jobId":"j1","file":"Walk.mov"}"#)
        let job = try await ServerClient(session: export).exportSavedTimeline(server: server, token: "t", id: "p1", codec: "hevc")
        #expect(job.jobId == "j1")
        let request = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(request.url?.absoluteString == "https://photos.example.com/api/device/library/video/timelines/p1/export")

        let history = Stub.session(200, #"{"head":"v2","nodes":[{"id":"v1","parent":null,"merged":null,"created":"2026-12-16T10:00:00Z","label":null,"name":"Walk","items":1,"duration":4},{"id":"v2","parent":"v1","merged":null,"created":"2026-12-16T10:01:00Z","label":"Cut 1"}]}"#)
        let h = try await ServerClient(session: history).timelineHistory(server: server, token: "t", id: "p1")
        #expect(h.head == "v2" && h.versions.map(\.id) == ["v1", "v2"] && h.versions[1].label == "Cut 1")
    }

    @Test func aTimelineGoneIsSaidAsSuch() async throws {
        let gone = Stub.session(404, "")
        await #expect(throws: ServerError.refused(status: 404, message: "Your server doesn’t have that timeline any more.")) {
            _ = try await ServerClient(session: gone).timeline(server: server, token: "t", id: "p1")
        }
        let missing = Stub.session(404, "Not on this server yet: IMG_1.MOV")
        await #expect(throws: ServerError.refused(status: 404, message: "Not on this server yet: IMG_1.MOV")) {
            _ = try await ServerClient(session: missing).exportSavedTimeline(server: server, token: "t", id: "p1")
        }
    }
}
