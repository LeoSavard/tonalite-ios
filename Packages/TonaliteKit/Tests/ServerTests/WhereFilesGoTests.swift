// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the server files what it is sent (WhereFilesGo.swift), asked of a stand-in that answers as tonality-editor's
// docs/DEVICES.md says: by day, an ETag of the answer's own, `304` to it while nothing changed.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Server
import Testing

private final class StorageServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var folder = "Videos"
    nonisolated(unsafe) static var status = 200
    /// Each request: its day, and the ETag it asked with.
    nonisolated(unsafe) static var asked: [(day: String?, etag: String?, status: Int)] = []
    static let lock = NSLock()

    static func session() -> URLSession {
        lock.withLock { (folder, status, asked) = ("Videos", 200, []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StorageServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let day = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "day" }?.value
        let sent = request.value(forHTTPHeaderField: "If-None-Match")
        let known = url.path == "/api/device/storage" && request.value(forHTTPHeaderField: "Authorization") == "Bearer device-token"
        let (status, etag, body): (Int, String, String) = Self.lock.withLock {
            let etag = "\"\(Self.folder)-\(day ?? "today")\""
            let status = !known ? 404 : Self.status != 200 ? Self.status : sent == etag ? 304 : 200
            Self.asked.append((day, sent, status))
            let example = "\(Self.folder) › \(day ?? "2026-12-27")/run-1/take-01/mosaic.mov"
            // A template, a path, and a kind this phone has never heard of, as a later server may send.
            return (status, etag, """
            {"revision": 3, "day": "\(day ?? "2026-12-27")", "kinds": [
              {"kind": "takes", "label": "The phone's takes", "folder": "\(Self.folder)", "template": "{{y}}/{{filename}}",
               "monthLocale": "en", "path": "x", "example": "\(example)", "immich": false},
              {"kind": "imports", "label": "The phone's films and pictures", "folder": "Your Immich library", "template": null,
               "monthLocale": null, "path": null, "example": "Your Immich library, filed by Immich's storage template", "immich": true},
              {"kind": "scans", "label": "Scans", "folder": "Library", "example": "Library › a.tif"}]}
            """)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                              headerFields: ["ETag": etag, "Cache-Control": "no-cache"])!, cacheStoragePolicy: .notAllowed)
        if status == 200 { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct WhereFilesGoTests {
    private let server = URL(string: "https://photos.example.com")!

    @Test func theServersWordsAreKeptAsTheyCome() async throws {
        let client = ServerClient(session: StorageServer.session())
        let answer = try await client.whereFilesGo(server: server, token: "device-token", day: "2026-12-20")
        #expect(answer.day == "2026-12-20" && answer.kinds.map(\.kind) == ["takes", "imports", "scans"])
        #expect(answer.kind(WhereFilesGo.takes)?.example == "Videos › 2026-12-20/run-1/take-01/mosaic.mov")
        #expect(answer.kind(WhereFilesGo.imports)?.example == "Your Immich library, filed by Immich's storage template")
        #expect(answer.kind(WhereFilesGo.photos) == nil, "a kind the server doesn't take")
    }

    @Test func anAnswerUnchangedIsNotSentAgain() async throws {
        let client = ServerClient(session: StorageServer.session())
        let first = try await client.whereFilesGo(server: server, token: "device-token")
        let again = try await client.whereFilesGo(server: server, token: "device-token", kept: first)
        #expect(again == first)
        StorageServer.lock.withLock { StorageServer.folder = "Films" }
        let changed = try await client.whereFilesGo(server: server, token: "device-token", kept: again)
        #expect(changed.kind(WhereFilesGo.takes)?.folder == "Films")
        let asked = StorageServer.lock.withLock { StorageServer.asked }
        #expect(asked.map(\.status) == [200, 304, 200] && asked.map(\.day) == [nil, nil, nil])
        #expect(asked.map(\.etag) == [nil, "\"Videos-today\"", "\"Videos-today\""])
    }

    @Test func aRefusalIsOne() async {
        let client = ServerClient(session: StorageServer.session())
        StorageServer.lock.withLock { StorageServer.status = 500 }
        await #expect(throws: ServerError.self) { try await client.whereFilesGo(server: server, token: "device-token") }
    }

    /// In the capabilities: missing from an older server, and never a reason to fail them.
    @Test func theCapabilitiesSayIt() throws {
        func read(_ storage: String) throws -> Capabilities {
            try JSONDecoder().decode(Capabilities.self, from: Data("""
            {"server": "s", "version": "1", "modules": [], "device": {"id": "a", "name": "b", "grants": []},
             "limits": {"upload": 1, "device": 1, "keepDays": 7}\(storage)}
            """.utf8))
        }
        #expect(try read("").storage == nil)
        #expect(try read(#", "storage": {"path": "/api/device/storage", "revision": 3}"#).storage?.revision == 3)
        #expect(try read(#", "storage": {"path": "/api/device/storage", "revision": "three"}"#).storage == .init())
    }
}
