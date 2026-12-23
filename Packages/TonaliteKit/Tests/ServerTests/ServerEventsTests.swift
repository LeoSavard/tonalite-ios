// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library's event stream (ServerEvents.swift; tonality-editor docs/DEVICES.md, "The event stream"): the lines of
// Server-Sent Events parsed as the standard says, on canned text as the server writes it; what each event says; the
// request that picks up from the last id.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Server
import Testing

private let server = URL(string: "https://photos.example.com")!

@Test func theStreamsLinesBecomeEventsAndItsCommentsAreSkipped() throws {
    var parser = ServerSentEventParser()
    let canned = """
    id: 3f2a-1
    event: ready
    data: {}

    : keep-alive

    id: 3f2a-7
    event: timeline
    data: {"id":"p1","head":"v2","updated":1765900000123,"deleted":false,"at":1765900000200}


    """
    let events = parser.feed(canned)
    try #require(events.count == 2)
    #expect(events[0] == ServerSentEvent(id: "3f2a-1", event: "ready", data: "{}"))
    #expect(events[1].id == "3f2a-7" && events[1].event == "timeline")
    #expect(LibraryEvent(events[0]) == .ready)
    #expect(LibraryEvent(events[1]) == .timeline(TimelineChange(id: "p1", head: "v2", updated: 1765900000123, deleted: false, at: 1765900000200)))
    #expect(parser.lastID == "3f2a-7")
}

@Test func anEventArrivesWhateverPiecesItComesInAndLineEndsItHas() throws {
    var parser = ServerSentEventParser(lastID: "e-1")
    let text = "event: reset\r\ndata: {\"reason\":\r\ndata:\"too-old\"}\r\n\r\nevent:photo\rdata: x\r\rdata: no kind\n\n"
    var out: [ServerSentEvent] = []
    // A byte at a time, as a network might cut it, CR LF split across two reads too.
    for b in text.utf8 { if let e = parser.feed(b) { out.append(e) } }
    try #require(out.count == 3)
    #expect(out[0].data == "{\"reason\":\n\"too-old\"}" && out[0].id == "e-1", "an event without its own id carries the last one heard")
    #expect(LibraryEvent(ServerSentEvent(id: nil, event: "reset", data: #"{"reason":"too-old"}"#)) == .reset(reason: "too-old"))
    #expect(out[1].event == "photo" && LibraryEvent(out[1]) == .other("photo"), "a kind this app doesn't know is skipped")
    #expect(out[2].event == "message" && out[2].data == "no kind")
}

@Test func anEventWithoutDataIsNoneButItsIdCounts() {
    var parser = ServerSentEventParser()
    #expect(parser.feed("id: 9\nevent: timeline\n\n").isEmpty)
    #expect(parser.lastID == "9")
    #expect(parser.feed("data: a\nid\n\n").first?.id == nil, "an empty id clears it")
    let deleted = LibraryEvent(ServerSentEvent(id: nil, event: "timeline", data: #"{"id":"p1","head":"v3","updated":5,"deleted":true,"at":6}"#))
    #expect(deleted == .timeline(TimelineChange(id: "p1", head: "v3", updated: 5, deleted: true, at: 6)))
    #expect(LibraryEvent(ServerSentEvent(id: nil, event: "timeline", data: "not json")) == .other("timeline"))
}

@Test func anEditEventNamesThePhotoAndItsHead() {
    let saved = LibraryEvent(ServerSentEvent(id: nil, event: "edit", data: #"{"key":"abc","head":"n7","etag":"e7","at":1765900000200}"#))
    #expect(saved == .edit(EditChange(key: "abc", head: "n7", etag: "e7", at: 1765900000200)))
    // A save to a virtual copy names the copy; the photo's own key is in front of the `~`.
    guard case .edit(let copy) = LibraryEvent(ServerSentEvent(id: nil, event: "edit", data: #"{"key":"abc~c1","head":"n8"}"#)) else {
        Issue.record("not an edit event"); return
    }
    #expect(copy.key == "abc~c1" && copy.photoKey == "abc" && copy.etag == "" && copy.at == nil)
    #expect(LibraryEvent(ServerSentEvent(id: nil, event: "edit", data: #"{"head":"n7"}"#)) == .other("edit"), "an edit without its key is skipped")
}

@Test func theStreamIsAskedWithItsTokenFromTheLastIdHeard() {
    let client = ServerClient()
    let first = client.libraryEventsRequest(server: server, token: "t1")
    #expect(first.url?.absoluteString == "https://photos.example.com/api/device/library/events")
    #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer t1" && first.value(forHTTPHeaderField: "Last-Event-ID") == nil)
    let again = client.libraryEventsRequest(server: server, token: "t1", path: "/api/device/library/events", since: "3f2a-7")
    #expect(again.url?.absoluteString == "https://photos.example.com/api/device/library/events?since=3f2a-7")
    #expect(again.value(forHTTPHeaderField: "Last-Event-ID") == "3f2a-7" && again.value(forHTTPHeaderField: "Accept") == "text/event-stream")
}

@Test func theCapabilitiesNameTheStream() throws {
    let base = #""server":"tonality","version":"1","modules":[],"device":{"id":"d","name":"i","grants":["library"]},"limits":{"upload":1,"device":1,"keepDays":1}"#
    let with = try JSONDecoder().decode(Capabilities.self, from: Data(("{" + base + #","events":{"path":"/api/device/library/events","kinds":["timeline"],"resume":true}}"#).utf8))
    #expect(with.events == Capabilities.Events(path: "/api/device/library/events", kinds: ["timeline"], resume: true))
    let none = try JSONDecoder().decode(Capabilities.self, from: Data(("{" + base + #","events":null}"#).utf8))
    let older = try JSONDecoder().decode(Capabilities.self, from: Data(("{" + base + "}").utf8))
    #expect(none.events == nil && older.events == nil)
    let odd = try JSONDecoder().decode(Capabilities.self, from: Data(("{" + base + #","events":{"path":"/e","resume":"yes"}}"#).utf8))
    #expect(odd.events?.path == "/e" && odd.events?.resume == nil, "a field of another shape failed the capabilities")
}

#if !canImport(FoundationNetworking)
extension Requests {
    @Test func theStreamYieldsItsEventsAndEnds() async throws {
        let session = Stub.session(200, "id: e-1\nevent: ready\ndata: {}\n\n: keep-alive\n\nid: e-2\nevent: timeline\ndata: {\"id\":\"p1\",\"head\":\"v2\",\"updated\":7,\"deleted\":false,\"at\":8}\n\n")
        var heard: [ServerSentEvent] = []
        for try await e in ServerClient(session: session).libraryEvents(server: server, token: "t1", since: "e-0") { heard.append(e) }
        #expect(heard.map(\.id) == ["e-1", "e-2"] && heard.map(\.event) == ["ready", "timeline"])
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.value(forHTTPHeaderField: "Last-Event-ID") == "e-0" && sent.value(forHTTPHeaderField: "Authorization") == "Bearer t1")
    }

    @Test func aStreamRefusedSaysWhy() async throws {
        let session = Stub.session(403, "This device has no library grant.")
        await #expect(throws: ServerError.refused(status: 403, message: "This device has no library grant.")) {
            for try await _ in ServerClient(session: session).libraryEvents(server: server, token: "t1") {}
        }
    }
}
#endif
