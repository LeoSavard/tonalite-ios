// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's video routes on the server (Video.swift), against the stub: what is sent, and how the answers read.

import Cut
import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Server
import Testing

enum ClipEditFixture {
    static func make() -> ClipEdit {
        var e = ClipEdit()
        var r = EditRecipe()
        r.exposure = 0.5
        e.grade = r
        return e
    }
}

private let server = URL(string: "https://photos.example.com")!

/// In the Requests suite: the stub's answer is shared, one test at a time.
extension Requests {
    @Test func capabilitiesSayWhatVideoWorkTheServerTakes() throws {
        let with = try JSONDecoder().decode(Capabilities.self, from: Data("""
        {"server":"s","version":"0.2","modules":["masks"],"device":{"id":"d","name":"n","grants":[]},
         "limits":{"upload":1,"device":1,"keepDays":1},"footage":{"videos":true},
         "video":{"render":true,"develop":true,"steady":false,"timelines":true,"formats":false}}
        """.utf8))
        #expect(with.rendersClips && with.developsTakes && !with.steadiesClips)
        #expect(with.video?.codecs == nil && with.preferredCodec == nil)
        let formats = try JSONDecoder().decode(Capabilities.self, from: Data("""
        {"server":"s","version":"0.2","modules":["video-formats"],"device":{"id":"d","name":"n","grants":[]},
         "limits":{"upload":1,"device":1,"keepDays":1},"video":{"render":true,"develop":true,"steady":true,"timelines":true,"formats":true,"codecs":["av1","hevc"]}}
        """.utf8))
        #expect(formats.preferredCodec == "hevc")
        #expect(formats.video?.transform == nil && formats.video?.overlays == nil)
        // The server's answer, 2026-12-16: its export places pictures by their transforms.
        let placing = try JSONDecoder().decode(Capabilities.self, from: Data("""
        {"server":"s","version":"0.3","modules":[],"device":{"id":"d","name":"n","grants":[]},
         "limits":{"upload":1,"device":1,"keepDays":1},"video":{"render":true,"develop":true,"steady":true,"timelines":true,"formats":true,"transform":true}}
        """.utf8))
        #expect(placing.video?.transform == true && placing.video?.overlays == nil)
        let older = try JSONDecoder().decode(Capabilities.self, from: Data("""
        {"server":"s","version":"0.1","modules":[],"device":{"id":"d","name":"n","grants":[]},"limits":{"upload":1,"device":1,"keepDays":1}}
        """.utf8))
        #expect(older.video == nil && !older.rendersClips && !older.developsTakes)
    }

    @Test func aTakesClipsAreAskedByDayAndTake() async throws {
        let session = Stub.session(200, #"{"day":"2026-12-13","take":"run-1/take-01","clips":[{"key":"k1","file":"developed.mp4","seconds":4.2}]}"#)
        let clips = try await ServerClient(session: session).takeClips(server: server, token: "t", day: "2026-12-13", take: "run-1/take-01")
        #expect(clips.clips == [ClipOnServer(key: "k1", file: "developed.mp4")])
        let url = Stub.seen.first?.url?.absoluteString ?? ""
        #expect(url.hasPrefix("https://photos.example.com/api/device/video/clips?"))
        #expect(url.contains("day=2026-12-13") && url.contains("take=run-1/take-01"))
        #expect(Stub.seen.first?.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func aRenderNamesTheFilmAndSendsTheEditTranslated() async throws {
        let session = Stub.session(202, #"{"jobId":"j1","file":"developed-graded.mp4"}"#)
        let started = try await ServerClient(session: session).renderClip(server: server, token: "t", day: "2026-12-13", take: "run-1/take-01",
                                                                           file: "developed.mp4", edit: ServerClipEdit(ClipEditFixture.make()))
        #expect(started == JobStarted(jobId: "j1", file: "developed-graded.mp4"))
        let sent: Data = Stub.seen.first?.httpBody ?? Data()
        let body = try JSONDecoder().decode(JSONValue.self, from: sent)
        #expect(body["file"] == .string("developed.mp4") && body["day"] == .string("2026-12-13"))
        #expect(body["codec"] == nil, "the server's own codec when none is asked for")
        #expect(body["edit"]?["grade"]?["exposure"]?["ev"] == .number(0.5))
        #expect(body["edit"]?["grade"]?["processVersion"] == .number(14))
        #expect(Stub.seen.first?.url?.path == "/api/device/video/clips/render")
    }

    @Test func aDevelopNamesTheSize() async throws {
        let session = Stub.session(202, #"{"jobId":"j2","file":"developed-half.mp4"}"#)
        let started = try await ServerClient(session: session).developTake(server: server, token: "t", day: "2026-12-13", take: "run-1/take-01", size: .half, force: true, codec: "hevc")
        #expect(started.jobId == "j2")
        let sent: Data = Stub.seen.first?.httpBody ?? Data()
        let body = try JSONDecoder().decode(JSONValue.self, from: sent)
        #expect(body["size"] == .string("half") && body["force"] == .bool(true) && body["codec"] == .string("hevc"))
        #expect(Stub.seen.first?.url?.path == "/api/device/video/takes/develop")
    }

    @Test func aJobIsPolledAndItsFileFetchedWithTheToken() async throws {
        let session = Stub.session(200, #"{"jobId":"j1","state":"running","stage":"render","done":0.4}"#)
        let job = try await ServerClient(session: session).job(server: server, token: "t", id: "j1")
        #expect(job.state == .running && job.done == 0.4 && job.stage == "render")
        let done = try JSONDecoder().decode(Job.self, from: Data(#"{"jobId":"j1","state":"done","done":1.0,"file":"developed.mp4","bytes":1234,"key":"k1"}"#.utf8))
        #expect(done.state == .done && done.bytes == 1234 && done.key == "k1")
        let failed = try JSONDecoder().decode(Job.self, from: Data(#"{"jobId":"j1","state":"failed","error":"ffmpeg stopped"}"#.utf8))
        #expect(failed.state == .failed && failed.error == "ffmpeg stopped")
        let request = ServerClient(session: session).jobFileRequest(server: server, token: "t", id: "j1")
        #expect(request.url?.path == "/api/device/video/jobs/j1/file")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func aRendersRefusalIsTheServersSentence() async {
        let session = Stub.session(422, "This server can't steady a clip yet (module video-steady).")
        do {
            _ = try await ServerClient(session: session).renderClip(server: server, token: "t", day: "d", take: "t", file: "f", edit: ServerClipEdit(ClipEdit()))
            Issue.record("should refuse")
        } catch {
            #expect("\(error)" == "This server can't steady a clip yet (module video-steady).")
        }
    }

    @Test func aSteadyingGoesWithTheEditFieldForField() throws {
        var e = ClipEdit()
        e.steady = Steadying(times: [0, 0.5], dx: [0.01, -0.02], dy: [0, 0.01], zoom: 1.05)
        let json = String(decoding: try JSONEncoder().encode(ServerClipEdit(e)), as: UTF8.self)
        #expect(json.contains(#""steady":{"#) && json.contains(#""times":[0,0.5]"#) && json.contains(#""zoom":1.05"#))
        #expect(!json.contains("homographies"))
    }

    @Test func aSteadiedClipIsNotOfferedUntilTheServerSteadies() throws {
        var e = ClipEdit()
        e.steady = Steadying(times: [0], dx: [0], dy: [0], zoom: 1)
        let caps = try JSONDecoder().decode(Capabilities.self, from: Data("""
        {"server":"s","version":"0.2","modules":[],"device":{"id":"d","name":"n","grants":[]},"limits":{"upload":1,"device":1,"keepDays":1},
         "video":{"render":true,"develop":true,"steady":false,"timelines":false,"formats":false}}
        """.utf8))
        #expect(ServerClipEdit.notYet(e, on: caps) != nil)
        #expect(ServerClipEdit.notYet(ClipEdit(), on: caps) == nil)
    }
}
