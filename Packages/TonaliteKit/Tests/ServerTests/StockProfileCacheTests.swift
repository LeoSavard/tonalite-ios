// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A colour stock's profile kept between openings (ServerRender.swift's `ProfileCache`; the server's S-21): asked
// again with its ETag, a `304` reads the kept copy; a changed profile replaces it.

import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Server
import Testing

final class StockServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var profile = Data()
    nonisolated(unsafe) static var model = Data()
    nonisolated(unsafe) static var asked: [String?] = []
    static let lock = NSLock()

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StockServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let (status, headers, body): (Int, [String: String], Data) = Self.lock.withLock {
            if url.path.hasSuffix("/profile") {
                let etag = "\"\(SHA256Hasher.hex(Self.profile).prefix(16))-\(Self.profile.count)\""
                let sent = request.value(forHTTPHeaderField: "If-None-Match")
                Self.asked.append(sent)
                return sent == etag ? (304, ["ETag": etag], Data()) : (200, ["ETag": etag], Self.profile)
            }
            return (200, [:], Self.model)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct StockProfileCacheTests {
    @Test func aKeptProfileIsReadWhenTheServerSaysItIsTheSame() async throws {
        let side = 2
        let model = SlideModel(id: "test-slide", name: "Test", sensitivity: Array(repeating: Array(repeating: 1, count: Spectral.samples), count: 3),
                               iso: 100, offsets: [0.5, 0.5, 0.5], scale: 0.25, side: side)
        func profile(_ v: Float) -> Data {
            SlideProfile(offsets: [0.5, 0.5, 0.5], scale: 0.25, side: side, response: Array(repeating: v, count: side * side * side * 4)).bytes
        }
        StockServer.lock.withLock {
            StockServer.model = try! JSONEncoder().encode(["slide": model])
            StockServer.profile = profile(0.1)
            StockServer.asked = []
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stock-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ProfileCache(directory: dir)
        let client = ServerClient(session: StockServer.session())
        let server = URL(string: "https://tonality.example")!
        let route = ServerClient.prefix + "library/stocks/test-slide"
        let first = try #require(try await client.filmStock(server: server, token: "t", route: route, cache: cache))
        let second = try #require(try await client.filmStock(server: server, token: "t", route: route, cache: cache))
        // Changed on the server: fetched whole again.
        StockServer.lock.withLock { StockServer.profile = profile(0.3) }
        let third = try #require(try await client.filmStock(server: server, token: "t", route: route, cache: cache))
        let asked = StockServer.lock.withLock { StockServer.asked }
        #expect(asked.count == 3 && asked[0] == nil && asked[1] != nil && asked[2] == asked[1])
        #expect(first.response == second.response, "the kept copy, after a 304")
        #expect(third.response != first.response && third.response.allSatisfy { $0 == 0.3 }, "the changed profile")
    }
}
