// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Server
import Testing

private let code = "0123456789abcdef0123456789abcdef"

@Test func theQRCodesLinkIsAServerAndACode() throws {
    let url = try #require(URL(string: "tonalite://pair?server=https%3A%2F%2Fphotos.example.com&code=\(code)"))
    let link = try #require(PairLink(url: url))
    #expect(link.server.absoluteString == "https://photos.example.com")
    #expect(link.code == code)
    #expect(PairLink(url: URL(string: "tonalite://other?server=x&code=\(code)")!) == nil)
    #expect(PairLink(url: URL(string: "https://pair?server=photos.example.com&code=\(code)")!) == nil)
}

@Test func onlyHTTPSServers() {
    #expect(PairLink.serverURL("photos.example.com")?.absoluteString == "https://photos.example.com")
    #expect(PairLink.serverURL(" https://photos.example.com:8443/ ")?.absoluteString == "https://photos.example.com:8443")
    #expect(PairLink.serverURL("http://photos.example.com") == nil)
    #expect(PairLink.serverURL("https://photos.example.com/editor") == nil)
    #expect(PairLink.serverURL("https://me:secret@photos.example.com") == nil)
    // Plain HTTP to this machine, for development only.
    #expect(PairLink.serverURL("http://127.0.0.1:8091") == nil)
    #expect(PairLink.serverURL("http://127.0.0.1:8091", allowLoopbackHTTP: true)?.absoluteString == "http://127.0.0.1:8091")
    #expect(PairLink.serverURL("http://192.168.1.2:8091", allowLoopbackHTTP: true) == nil)
}

@Test func aCodeIs128BitsInHex() {
    #expect(PairLink(server: "photos.example.com", code: " \(code.uppercased())\n")?.code == code)
    #expect(PairLink(server: "photos.example.com", code: "123") == nil)
    #expect(PairLink(server: "photos.example.com", code: String(repeating: "z", count: 32)) == nil)
}

/// Answers every request with what `Stub.answer` says, and keeps the requests.
final class Stub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (Int, String) = (200, "{}")
    nonisolated(unsafe) static var seen: [URLRequest] = []
    static let lock = NSLock()

    static func session(_ status: Int, _ body: String) -> URLSession {
        lock.withLock {
            answer = (status, body)
            seen = []
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            request.httpBody = data
        }
        let (status, body) = Stub.lock.withLock {
            Stub.seen.append(request)
            return Stub.answer
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// One suite, one at a time: the stub's answer is shared.
@Suite(.serialized) struct Requests {
    let link = PairLink(server: "photos.example.com", code: code)!

    @Test func pairingSendsTheCodeAndTheName() async throws {
        let session = Stub.session(200, #"{"deviceId":"d1","token":"t1"}"#)
        let paired = try await ServerClient(session: session).pair(link, name: "Léo’s iPhone")
        #expect(paired == Paired(deviceId: "d1", token: "t1"))
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.url?.absoluteString == "https://photos.example.com/api/device/pair")
        #expect(sent.httpMethod == "POST")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(sent.httpBody))
        #expect(body == ["code": code, "name": "Léo’s iPhone"])
    }

    @Test func aRefusalIsTheServersSentence() async {
        let session = Stub.session(401, "That pairing code doesn't work: it was used, or it is more than ten minutes old.")
        await #expect(throws: ServerError.refused(status: 401, message: "That pairing code doesn't work: it was used, or it is more than ten minutes old.")) {
            try await ServerClient(session: session).pair(link, name: "iPhone")
        }
    }

    @Test func anotherSiteIsNotTonalite() async {
        let session = Stub.session(404, "<html>Not found</html>")
        await #expect(throws: ServerError.notTonalite) {
            try await ServerClient(session: session).pair(link, name: "iPhone")
        }
        let page = Stub.session(200, "<html>Sign in</html>")
        await #expect(throws: ServerError.notTonalite) {
            try await ServerClient(session: page).pair(link, name: "iPhone")
        }
    }

    @Test func capabilitiesCarryTheToken() async throws {
        let session = Stub.session(200, #"""
        {"server":"tonality","version":"0.1.2","modules":["masks","devices"],
         "device":{"id":"d1","name":"iPhone","grants":["helper"]},
         "limits":{"upload":536870912,"device":8589934592,"keepDays":7}}
        """#)
        let caps = try await ServerClient(session: session).capabilities(server: link.server, token: "t1")
        #expect(caps.has("masks") && !caps.has("depth"))
        #expect(caps.limits.upload == 512 << 20)
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.url?.absoluteString == "https://photos.example.com/api/device/capabilities")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer t1")
    }

    @Test func aRemovedDeviceIsUnpaired() async {
        let session = Stub.session(401, "This device isn't paired with this server, or was removed.")
        do {
            _ = try await ServerClient(session: session).capabilities(server: link.server, token: "t1")
            Issue.record("no error")
        } catch let error as ServerError {
            #expect(error.unpaired)
        } catch {
            Issue.record("\(error)")
        }
    }

    @Test func forgettingDeletesSelf() async throws {
        let session = Stub.session(204, "")
        try await ServerClient(session: session).forget(server: link.server, token: "t1")
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.httpMethod == "DELETE")
        #expect(sent.url?.path == "/api/device/self")
    }
}
