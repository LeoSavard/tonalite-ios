// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode for video (LibraryVideo.swift) against the stub and canned answers, shaped as tonality-editor's
// crates/api/src/video.rs gives them: what is asked, how the answers read, and the clip's edit translated both ways
// with what the phone has no place for kept.

import Cut
import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Server
import Testing

private let server = URL(string: "https://photos.example.com")!

private let clipJSON = """
{"key":"0123abcd","rel":"2026/trip/IMG_0042.MOV","root":1,"name":"IMG_0042.MOV","size":123456789,"duration":72.4,
 "width":3840,"height":2160,"fpsNum":30,"fpsDen":1,"codec":"hevc","codecTag":"hvc1","bits":10,"fullRange":false,
 "colour":"apple-log","rotation":-90,"upright":1,"hasAudio":true,"timecode":null,"created":"2026-11-02T10:00:00Z",
 "camera":"iPhone 17 Pro","make":"Apple","probed":2,
 "tags":{"make":"Apple","model":"iPhone 17 Pro","orientation":"portrait","resolution":"4K","rate":"30 fps",
         "length":"1 – 5 min","colour":"Apple Log","year":"2026"}}
"""

private func document(_ json: String) throws -> ServerClipDocument {
    try JSONDecoder().decode(ServerClipDocument.self, from: Data(json.utf8))
}

extension Requests {
    @Test func theVideoLibraryNeedsTheGrantAndTheModule() throws {
        func caps(grants: String, video: String) throws -> Capabilities {
            try JSONDecoder().decode(Capabilities.self, from: Data("""
            {"server":"s","version":"0.2","modules":[],"device":{"id":"d","name":"n","grants":[\(grants)]},
             "limits":{"upload":1,"device":1,"keepDays":1}\(video)}
            """.utf8))
        }
        let video = #","video":{"render":true,"develop":true,"steady":true,"timelines":true,"formats":true}"#
        #expect(try caps(grants: #""library""#, video: video).hasVideoLibrary)
        #expect(try !caps(grants: "", video: video).hasVideoLibrary)
        #expect(try !caps(grants: #""library""#, video: "").hasVideoLibrary)
        #expect(try !caps(grants: #""library""#, video: #","video":null"#).hasVideoLibrary)
    }

    @Test func aPageOfClipsIsAskedWithItsSearchAndRead() async throws {
        let session = Stub.session(200, """
        {"clips":[\(clipJSON)],"total":41,"facets":{"make":[["Apple",30],["SONY",11]]},"known":412,"scanning":{"done":3,"total":10}}
        """)
        let page = try await ServerClient(session: session).clips(server: server, token: "t", offset: 60, limit: 30, search: "trip", tags: ["make": "Apple", "year": ""])
        #expect(page.total == 41 && page.known == 412 && page.scanning && page.progress == ServerScanning(done: 3, total: 10))
        #expect(page.facets["make"] == [.init(value: "Apple", count: 30), .init(value: "SONY", count: 11)])
        let clip = try #require(page.clips.first)
        #expect(clip.key == "0123abcd" && clip.upright == 1 && clip.colour == "apple-log" && clip.hasAudio)
        #expect(clip.details == "1:12 · 4K · 30 fps · Apple Log")
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.url?.path == "/api/device/library/video/clips")
        let query = sent.url?.query ?? ""
        #expect(query.contains("offset=60") && query.contains("limit=30") && query.contains("q=trip") && query.contains("make=Apple"))
        #expect(!query.contains("year"))
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func theLibraryAndAFolderRead() async throws {
        var session = Stub.session(200, #"{"scan":true,"known":12,"scanning":null,"folders":[{"index":0,"name":"Films"},{"index":1,"name":"From the phone"}]}"#)
        let library = try await ServerClient(session: session).videoLibrary(server: server, token: "t")
        #expect(library.folders.map(\.name) == ["Films", "From the phone"] && library.known == 12)
        #expect(Stub.lock.withLock { Stub.seen.first }?.url?.path == "/api/device/library/video/library")

        session = Stub.session(200, """
        {"folders":[{"name":"take-01","take":true}],
         "films":[{"name":"IMG_0042.MOV","size":9,"clip":\(clipJSON),"unreadable":false},
                  {"name":"new.mov","size":5,"clip":null,"unreadable":false},
                  {"name":"broken.mov","size":1,"clip":null,"unreadable":true}],
         "pending":1,"truncated":false}
        """)
        let listing = try await ServerClient(session: session).videoList(server: server, token: "t", root: 1, dir: "2026/trip")
        #expect(listing.folders.first?.take == true && listing.pending == 1)
        #expect(listing.films.map { $0.clip?.key } == ["0123abcd", nil, nil] && listing.films[2].unreadable)
        let url = Stub.lock.withLock { Stub.seen.first }?.url
        #expect(url?.path == "/api/device/library/video/folders/1/list" && url?.query == "dir=2026/trip")
    }

    @Test func aProxyIsAskedByPostAndItsStatesRead() async throws {
        let session = Stub.session(200, #"{"state":"ready","upright":true}"#)
        let ready = try await ServerClient(session: session).askProxy(server: server, token: "t", key: "0123abcd")
        #expect(ready == ServerProxyState(state: .ready, upright: true))
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.httpMethod == "POST" && sent.url?.path == "/api/device/library/video/clips/0123abcd/proxy")

        func read(_ json: String) throws -> ServerProxyState { try JSONDecoder().decode(ServerProxyState.self, from: Data(json.utf8)) }
        #expect(try read(#"{"state":"queued"}"#) == ServerProxyState(state: .queued))
        #expect(try read(#"{"state":"making","progress":0.4}"#) == ServerProxyState(state: .making, progress: 0.4))
        #expect(try read(#"{"state":"ready"}"#).upright == false, "the server's own proxy is as stored")
        #expect(try read(#"{"state":"failed","error":"ffmpeg stopped"}"#).why == "ffmpeg stopped")
        #expect(try read(#"{"state":"none","reason":"ProRes RAW has no preview yet"}"#) == ServerProxyState(state: .none, why: "ProRes RAW has no preview yet"))

        let file = ServerClient().proxyFileRequest(server: server, token: "t", key: "0123abcd")
        #expect(file.url?.path == "/api/device/library/video/clips/0123abcd/proxy.mp4")
        #expect(file.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func aClipComesWithItsEditAndItsGrade() async throws {
        let session = Stub.session(200, """
        {"clip":\(clipJSON),
         "edit":{"inS":0.0,"outS":null,"turns":0,"volumeDb":-6.0,"muted":false,"grade":null,"gradeFrom":3.5,"still":"aa11","steady":null},
         "grade":{"processVersion":12,"exposure":{"ev":0.5}}}
        """)
        let state = try await ServerClient(session: session).clip(server: server, token: "t", key: "0123abcd")
        #expect(state.clip.name == "IMG_0042.MOV" && state.edit.still == "aa11")
        let edit = state.edit.clipEdit(resolved: state.grade)
        #expect(edit.volumeDB == -6 && edit.gradeFrom == "server:aa11" && edit.grade?.exposure == 0.5)
        #expect(Stub.lock.withLock { Stub.seen.first }?.url?.path == "/api/device/library/video/clips/0123abcd")
    }

    @Test func aSaveIsAPutOfTheWholeEdit() async throws {
        let session = Stub.session(200, #"{"inS":2.0,"outS":null,"turns":1,"volumeDb":3.0,"muted":true,"grade":null,"gradeFrom":null,"still":null,"steady":null}"#)
        var mine = ClipEdit()
        mine.volumeDB = 3
        mine.muted = true
        let before = try document(#"{"inS":2.0,"turns":1,"volumeDb":0.0,"muted":false}"#)
        let kept = try await ServerClient(session: session).saveClip(server: server, token: "t", key: "0123abcd", edit: before.applying(mine))
        #expect(kept.turns == 1 && kept.inS == 2)
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.httpMethod == "PUT" && sent.url?.path == "/api/device/library/video/clips/0123abcd/edit")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(sent.httpBody))
        #expect(body["volumeDb"] == .number(3) && body["muted"] == .bool(true))
        #expect(body["inS"] == .number(2) && body["turns"] == .number(1), "what the phone has no control for goes back as it came")
    }

    @Test func aRefusalOfTheLibrarySaysWhereToTurnItOn() async {
        let session = Stub.session(403, "This device may not use the library.")
        do {
            _ = try await ServerClient(session: session).clips(server: server, token: "t")
            Issue.record("a 403 is an error")
        } catch {
            let sentence = ServerError.librarySentence(error)
            #expect(sentence.contains("Settings → Devices") && sentence.contains("Library"))
        }
        let gone = Stub.session(404, "")
        do {
            _ = try await ServerClient(session: gone).clip(server: server, token: "t", key: "ffff")
            Issue.record("a 404 is an error")
        } catch {
            #expect(ServerError.librarySentence(error).hasPrefix("Your server doesn’t have that"))
        }
    }
}

@Suite struct ClipDocuments {
    @Test func whatThePhoneCannotHoldIsKeptAndNamed() throws {
        let doc = try document("""
        {"inS":1.5,"outS":9.0,"turns":3,"volumeDb":0.0,"muted":false,"gradeFrom":2.0,"lookAhead":{"a":1},
         "grade":{"processVersion":12,"exposure":{"ev":1.0},"cameraProfile":{"id":"x"}},"still":null,"steady":null}
        """)
        let edit = doc.clipEdit(resolved: nil)
        #expect(edit.gradeFrom == ServerClipDocument.ownGrade && edit.grade?.exposure == 1)
        var mine = edit
        mine.volumeDB = -12
        let out = doc.applying(mine)
        #expect(out.tree["volumeDb"] == .number(-12))
        for key in ["inS", "outS", "turns", "gradeFrom", "lookAhead", "grade"] {
            #expect(out.tree[key] == doc.tree[key], "\(key) is the server's, untouched")
        }
        let kept = doc.kept()
        #expect(kept.count == 4)
        #expect(kept[0].contains("1.5 s to 9.0 s") && kept[1].contains("anticlockwise"))
        #expect(kept[2].contains("Camera profile") && kept[3].contains("lookAhead"))
        #expect(try document(#"{"volumeDb":-3.0}"#).kept().isEmpty)
    }

    @Test func aGradeOnAStillOfThePhonesIsWrittenOverTheServers() throws {
        let doc = try document(#"{"grade":{"processVersion":12,"exposure":{"ev":1.0},"cameraProfile":{"id":"x"}},"gradeFrom":2.0}"#)
        var mine = doc.clipEdit(resolved: nil, localStill: "shared/still.heic")
        #expect(mine.gradeFrom == "shared/still.heic")
        mine.grade?.exposure = 0.25
        let out = doc.applying(mine)
        #expect(out.grade?.tree["exposure"]?["ev"] == .number(0.25))
        #expect(out.grade?.tree["cameraProfile"] == doc.grade?.tree["cameraProfile"], "the grade's other fields are kept")
        #expect(out.tree["gradeFrom"] == .number(2))
        // The still's edit back to nothing: no grade.
        mine.grade = nil
        #expect(doc.applying(mine).tree["grade"] == nil && doc.applying(mine).tree["gradeFrom"] == nil)
    }

    @Test func aServersStillIsNeverWrittenAndClearingTakesItAway() throws {
        let doc = try document(#"{"still":"aa11","gradeFrom":3.5,"grade":null,"volumeDb":0.0}"#)
        let resolved = ServerEdit(tree: ["processVersion": .number(12), "exposure": .object(["ev": .number(0.5)])])
        var mine = doc.clipEdit(resolved: resolved)
        mine.muted = true
        let out = doc.applying(mine)
        #expect(out.still == "aa11" && out.tree["grade"] == doc.tree["grade"] && out.tree["gradeFrom"] == .number(3.5))
        mine.grade = nil
        mine.gradeFrom = nil
        let cleared = doc.applying(mine)
        #expect(cleared.still == nil && cleared.tree["grade"] == nil && cleared.tree["gradeFrom"] == nil)
    }

    /// The owner, 2026-12-26: the settings follow the clip, not the frame. A clip graded on your server's still, then here:
    /// what is written is that still's grade with the change, and the still is let go.
    @Test func aGradeMadeHereTakesOverAServersStill() throws {
        let doc = try document(#"{"still":"aa11","gradeFrom":3.5,"grade":null,"volumeDb":-2.0,"turns":1}"#)
        let resolved = ServerEdit(tree: ["processVersion": .number(12), "exposure": .object(["ev": .number(0.5)]), "cameraProfile": .object(["id": .string("x")])])
        var mine = doc.clipEdit(resolved: resolved)
        #expect(mine.gradeFrom == "server:aa11" && mine.grade?.exposure == 0.5)
        mine.gradeFrom = "grade:1"
        mine.grade?.contrast = 20
        mine.volumeDB = 6
        let out = doc.applyingGrade(mine, resolved: resolved)
        #expect(out.still == nil && out.grade?.tree["cameraProfile"] == .object(["id": .string("x")]))
        #expect(Grade.same(out.clipEdit(resolved: nil).grade, mine.grade))
        #expect(out.tree["volumeDb"] == .number(-2) && out.turns == 1, "more than the grade was written")
        #expect(doc.applying(mine, resolved: resolved).tree["volumeDb"] == .number(6))
        // Taken back to nothing here, it is nothing there.
        mine.grade = nil
        #expect(doc.applyingGrade(mine, resolved: resolved).shownGrade(resolved: resolved) == nil)
        #expect(doc.shownGrade(resolved: resolved)?.exposure == 0.5)
    }

    @Test func aSteadyingIsLeftAloneUntilThePhoneMeasuresItsOwn() throws {
        let doc = try document(#"{"steady":{"times":[0.0,0.5],"dx":[0.01,-0.02],"dy":[0.0,0.03],"zoom":1.06,"budget":0.1,"moved":[0.0,0.0,0.01,0.02]}}"#)
        let mine = doc.clipEdit(resolved: nil)
        #expect(mine.steady?.dx == [0.01, -0.02] && mine.steady?.zoom == 1.06)
        #expect(doc.applying(mine).tree["steady"] == doc.tree["steady"], "its budget and what was measured stay")
        var again = mine
        again.steady = Steadying(times: [0, 1], dx: [0, 0.01], dy: [0, 0], zoom: 1.02)
        let out = doc.applying(again)
        #expect(out.steady == again.steady && out.tree["steady"]?["moved"] == nil && out.tree["steady"]?["budget"] == nil)
        var off = mine
        off.steady = nil
        #expect(doc.applying(off).tree["steady"] == nil)
    }

    @Test func aSteadyingTurnsWithAnUprightProxy() throws {
        let stored = Steadying(times: [0, 1], dx: [0.02, 0], dy: [0, -0.01], zoom: 1.04)
        // A quarter turn clockwise: right becomes down, down becomes left.
        let turned = try #require(stored.turned(clockwise: 1))
        #expect(turned.dx == [0, 0.01] && turned.dy == [0.02, 0])
        #expect(turned.turned(clockwise: 3) == stored && stored.turned(clockwise: 4) == stored)
        #expect(stored.turned(clockwise: 2)?.dx == [-0.02, 0])

        let clip = ServerClip(key: "k", name: "a.mov", duration: 2, upright: 1)
        #expect(ServerClipDocument.proxyTurns(clip: clip, proxyUpright: true) == 1)
        #expect(ServerClipDocument.proxyTurns(clip: clip, proxyUpright: false) == 0)
        let doc = try document(#"{"turns":1,"steady":{"times":[0.0,1.0],"dx":[0.02,0.0],"dy":[0.0,-0.01],"zoom":1.04}}"#)
        #expect(doc.shownTurns(clip: clip, proxyUpright: true) == 1 && doc.shownTurns(clip: clip, proxyUpright: false) == 2)
        let mine = doc.clipEdit(resolved: nil, proxyTurns: 1)
        #expect(mine.steady == turned)
        #expect(doc.applying(mine, proxyTurns: 1).tree["steady"] == doc.tree["steady"])
        // Measured on the upright proxy: sent in the stored picture.
        var measured = mine
        measured.steady = Steadying(times: [0, 1], dx: [0, 0.01], dy: [0.03, 0], zoom: 1.06)
        #expect(doc.applying(measured, proxyTurns: 1).steady == Steadying(times: [0, 1], dx: [0.03, 0], dy: [0, -0.01], zoom: 1.06))

        // One by the phone's motion can't be shown on a turned proxy: kept, and named.
        let byMotion = try document(#"{"steady":{"times":[0.0],"dx":[0.0],"dy":[0.0],"zoom":1.0,"homographies":[1,0,0,0,1,0,0,0,1],"size":[1920,1080]}}"#)
        let shown = byMotion.clipEdit(resolved: nil, proxyTurns: 1)
        #expect(shown.steady == nil)
        #expect(byMotion.applying(shown, proxyTurns: 1).tree["steady"] == byMotion.tree["steady"])
        #expect(byMotion.kept(proxyTurns: 1).count == 1 && byMotion.kept(proxyTurns: 0).isEmpty)
    }
}
