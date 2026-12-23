// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The person's event stream (tonality-editor docs/DEVICES.md, "The event stream"; crates/api/src/events.rs; the web
// listens in web/src/lib/modules/video/timeline.ts, `listen`, with an `EventSource`): `GET /api/device/library/events`,
// Server-Sent Events telling this device, as it happens, that one of the person's timelines changed (here, on another
// device, or in a browser), or that a photo's history was written to (`edit`, the server's S-43: a save, a merge, a
// fork, a version made current, named or cut after, a virtual copy made, renamed or removed). An `EventSource` of
// plain Foundation: the stream read as bytes, its lines parsed as the
// HTML standard says (`id`, `event`, `data`, a blank line ending an event, a line from `:` a comment, as the server's
// `: keep-alive`), resumed from the last id heard (`Last-Event-ID`, which the server prefers to `?since`). Plain
// Foundation; the parser tests on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension Capabilities {
    /// The event stream, as `/api/device/capabilities` names it (`events`): `null` on a server without module
    /// `video-editor`, missing on one older than the stream.
    public struct Events: Codable, Equatable, Sendable {
        /// Its path, from the server's root (`/api/device/library/events`).
        public let path: String?
        /// The kinds of event it sends (`timeline`; `edit` from the server's S-43).
        public let kinds: [String]?
        /// It picks up from the last id heard.
        public let resume: Bool?

        public init(path: String? = nil, kinds: [String]? = nil, resume: Bool? = nil) {
            (self.path, self.kinds, self.resume) = (path, kinds, resume)
        }

        enum CodingKeys: String, CodingKey { case path, kinds, resume }

        /// Read leniently: a field of another shape is left out rather than failing the capabilities.
        public init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            path = (try? c?.decodeIfPresent(String.self, forKey: .path)) ?? nil
            kinds = (try? c?.decodeIfPresent([String].self, forKey: .kinds)) ?? nil
            resume = (try? c?.decodeIfPresent(Bool.self, forKey: .resume)) ?? nil
        }
    }
}

/// One event of a stream, as it came: its id (the last one heard, as the standard keeps it), its kind and its data.
public struct ServerSentEvent: Equatable, Sendable {
    /// The last id the stream gave, this event's or an earlier one's; nil before any.
    public var id: String?
    /// `event:`, `message` where the event has none.
    public var event: String
    /// Its `data:` lines, joined by line feeds.
    public var data: String

    public init(id: String?, event: String, data: String) { (self.id, self.event, self.data) = (id, event, data) }
}

/// Server-Sent Events read line by line (the HTML standard's "Interpreting an event stream"): fed bytes or text as they
/// come, it gives each event when the blank line after it arrives. Comments (`: keep-alive`) and unknown fields are
/// skipped; an event without data is none, but its id still counts.
public struct ServerSentEventParser: Sendable {
    /// The last id heard, kept from event to event (`id:` with nothing after it clears it).
    public private(set) var lastID: String?
    private var event = ""
    private var data: [String] = []
    private var line: [UInt8] = []
    private var afterCR = false
    private var started = false

    public init(lastID: String? = nil) { self.lastID = lastID }

    /// The events `bytes` complete.
    public mutating func feed<S: Sequence>(_ bytes: S) -> [ServerSentEvent] where S.Element == UInt8 {
        var out: [ServerSentEvent] = []
        for b in bytes { if let e = feed(b) { out.append(e) } }
        return out
    }

    public mutating func feed(_ text: String) -> [ServerSentEvent] { feed(Array(text.utf8)) }

    /// The event `byte` completes, if any. A line ends at CR, LF or CR LF.
    public mutating func feed(_ byte: UInt8) -> ServerSentEvent? {
        if afterCR {
            afterCR = false
            if byte == 0x0A { return nil }
        }
        switch byte {
        case 0x0D:
            afterCR = true
            return endLine()
        case 0x0A:
            return endLine()
        default:
            line.append(byte)
            return nil
        }
    }

    private mutating func endLine() -> ServerSentEvent? {
        defer { line = [] }
        // A byte order mark before the first line is skipped.
        if !started {
            started = true
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        let text = String(decoding: line, as: UTF8.self)
        if text.isEmpty { return dispatch() }
        if text.hasPrefix(":") { return nil }
        let field: Substring, value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            var v = text[text.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            (field, value) = (Substring(text), "")
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        case "id": if !value.contains("\u{0}") { lastID = value.isEmpty ? nil : String(value) }
        default: break  // `retry` and anything else: the client keeps its own pace
        }
        return nil
    }

    private mutating func dispatch() -> ServerSentEvent? {
        defer { (event, data) = ("", []) }
        guard !data.isEmpty else { return nil }
        return ServerSentEvent(id: lastID, event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"))
    }
}

/// What the library's stream says.
public enum LibraryEvent: Equatable, Sendable {
    /// First, on a stream begun without `since`: its id is where it starts.
    case ready
    /// One of the person's timelines has a new head, or was deleted.
    case timeline(TimelineChange)
    /// A photo's history was written to: its head after the write (the server's S-43).
    case edit(EditChange)
    /// What came after `since` can't be told (`restarted`, `too-old`, `unknown`): fetch everything again.
    case reset(reason: String)
    /// A kind this app doesn't know (photos may join): skipped.
    case other(String)

    /// The event `e` says, its data read; an event whose data doesn't read is `other`.
    public init(_ e: ServerSentEvent) {
        let data = Data(e.data.utf8)
        switch e.event {
        case "ready": self = .ready
        case "timeline":
            if let change = try? JSONDecoder().decode(TimelineChange.self, from: data) { self = .timeline(change) } else { self = .other(e.event) }
        case "edit":
            if let change = try? JSONDecoder().decode(EditChange.self, from: data) { self = .edit(change) } else { self = .other(e.event) }
        case "reset":
            struct Reset: Decodable { let reason: String? }
            self = .reset(reason: (try? JSONDecoder().decode(Reset.self, from: data))?.reason ?? "unknown")
        default: self = .other(e.event)
        }
    }
}

/// A timeline's new head, as the stream says it: `head` and `updated` as `GET` and a save answer them, so a device
/// tells its own save (both what it holds) from another's. Compare both: one editing session's saves within minutes
/// amend one version, `head` staying while `updated` moves.
public struct TimelineChange: Codable, Equatable, Sendable {
    /// The server's id of the timeline.
    public var id: String
    public var head: String
    /// The timeline's own `updated`, milliseconds since 1970.
    public var updated: UInt64
    public var deleted: Bool
    /// When the event was made, milliseconds since 1970.
    public var at: UInt64?

    public init(id: String, head: String, updated: UInt64, deleted: Bool = false, at: UInt64? = nil) {
        (self.id, self.head, self.updated, self.deleted, self.at) = (id, head, updated, deleted, at)
    }

    enum CodingKeys: String, CodingKey { case id, head, updated, deleted, at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        head = try c.decode(String.self, forKey: .head)
        // Milliseconds, whether the server writes them as integers or not.
        updated = UInt64(max(0, try c.decode(Double.self, forKey: .updated)))
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        at = try c.decodeIfPresent(Double.self, forKey: .at).map { UInt64(max(0, $0)) }
    }
}

/// A photo's history written to, as the stream says it (the server's S-43): `key` as the route named it (the photo's
/// key, or `<photo key>~<copy id>` for a save to a virtual copy), `head` that entry's head after the write and `etag`
/// its edit's, as `GET …/assets/{key}/edit` answers them. A device tells its own save from another's by the head: its
/// save's answer carried the same.
public struct EditChange: Codable, Equatable, Sendable {
    public var key: String
    public var head: String
    public var etag: String
    /// When the event was made, milliseconds since 1970.
    public var at: UInt64?

    public init(key: String, head: String, etag: String, at: UInt64? = nil) {
        (self.key, self.head, self.etag, self.at) = (key, head, etag, at)
    }

    enum CodingKeys: String, CodingKey { case key, head, etag, at }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        head = try c.decode(String.self, forKey: .head)
        etag = try c.decodeIfPresent(String.self, forKey: .etag) ?? ""
        at = try c.decodeIfPresent(Double.self, forKey: .at).map { UInt64(max(0, $0)) }
    }

    /// The photo's own key, without a virtual copy's suffix.
    public var photoKey: String { key.split(separator: "~", maxSplits: 1).first.map(String.init) ?? key }
}

extension ServerClient {
    /// The stream's path when the server's capabilities don't name one.
    public static let libraryEventsPath = "/api/device/library/events"

    /// The request for the library's stream at `path` (from the server's root), picking up after `since`.
    public func libraryEventsRequest(server: URL, token: String, path: String? = nil, since: String? = nil) -> URLRequest {
        var p = path ?? Self.libraryEventsPath
        if p.hasPrefix("/") { p.removeFirst() }
        var url = server.appending(path: p)
        if let since, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "since", value: since)]
            url = parts.url ?? url
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let since { request.setValue(since, forHTTPHeaderField: "Last-Event-ID") }
        // Open as long as the server keeps it; a keep-alive comes every 25 seconds, so a minute of silence is a
        // stream gone.
        request.timeoutInterval = 60
        return request
    }

    /// The library's events as they come, until the server ends the stream (then it finishes) or it fails: `401`
    /// unpaired, `403` without the library grant, `404` a server without the stream. Each event carries the last
    /// id heard, to pick up from. Ending the iteration closes the connection.
    public func libraryEvents(server: URL, token: String, path: String? = nil, since: String? = nil) -> AsyncThrowingStream<ServerSentEvent, Error> {
        let request = libraryEventsRequest(server: server, token: token, path: path, since: since)
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                #if canImport(FoundationNetworking)
                // swift-corelibs-foundation has no byte stream: the app never runs there, only the parser is tested.
                _ = (request, session)
                continuation.finish(throwing: ServerError.unreachable("no event stream on this platform"))
                #else
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw ServerError.notTonalite }
                    guard http.statusCode == 200 else {
                        var body = Data()
                        for try await b in bytes.prefix(500) { body.append(b) }
                        if http.statusCode == 404 { throw ServerError.refused(status: 404, message: "Your server has no event stream.") }
                        throw Self.refusal(http, body)
                    }
                    var parser = ServerSentEventParser(lastID: since)
                    for try await b in bytes {
                        if let e = parser.feed(b) { continuation.yield(e) }
                    }
                    continuation.finish()
                } catch let error as ServerError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? CancellationError() : ServerError.unreachable(error.localizedDescription))
                }
                #endif
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
