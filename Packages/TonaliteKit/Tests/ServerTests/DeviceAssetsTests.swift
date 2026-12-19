// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's photos on its server, for their masks (DeviceAssets.swift), against a stand-in that answers as
// tonality-editor's docs/DEVICES.md says: a claim and its proof where the server has the photo, an upload checked by
// its SHA-1 where it hasn't, then the masks.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Server
import Testing

final class AssetServer: URLProtocol, @unchecked Sendable {
    /// What the server holds, by SHA-1: the file.
    nonisolated(unsafe) static var held: [String: Data] = [:]
    /// What this device has proved or sent.
    nonisolated(unsafe) static var proved: Set<String> = []
    /// Open challenges: nonce → key.
    nonisolated(unsafe) static var challenges: [String: String] = [:]
    nonisolated(unsafe) static var requests: [String] = []
    /// Refined subjects, by key.
    nonisolated(unsafe) static var refined: Set<String> = []
    static let lock = NSLock()
    static let token = "device-token"

    static func session() -> URLSession {
        lock.withLock { (held, proved, challenges, requests, refined) = ([:], [], [:], [], []) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AssetServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        let method = request.httpMethod ?? "GET"
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let name = items.first { $0.name == "name" }?.value, v = items.first { $0.name == "v" }?.value
        let (status, data): (Int, Data) = Self.lock.withLock {
            Self.requests.append("\(method) \(url.path)" + (v.map { "?v=\($0)" } ?? ""))
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.token)" else { return (401, Data("Unknown device.".utf8)) }
            let parts = url.path.split(separator: "/").map(String.init)   // api device assets <key> …
            guard parts.count >= 4, parts[0] == "api", parts[1] == "device", parts[2] == "assets" else { return (404, Data()) }
            let key = parts[3]
            switch (method, Array(parts.dropFirst(4))) {
            case ("POST", ["claim"]):
                guard Self.held[key] != nil else { return (404, Data()) }
                let nonce = SHA256Hasher.hex(Data(UUID().uuidString.utf8))
                Self.challenges[nonce] = key
                return (200, Self.json(["nonce": nonce, "expiresIn": 600, "proved": Self.proved.contains(key)]))
            case ("POST", ["claim", "answer"]):
                let a = try! JSONSerialization.jsonObject(with: body) as! [String: String]
                guard let nonce = a["nonce"], Self.challenges.removeValue(forKey: nonce) == key, let file = Self.held[key] else {
                    return (409, Data("No challenge waits for that nonce.".utf8))
                }
                var h = SHA256Hasher()
                h.update(Data(nonce.utf8))
                h.update(file)
                guard h.hex() == a["answer"] else { return (403, Data("That answer is not the photo's.".utf8)) }
                Self.proved.insert(key)
                return (200, Self.json(["key": key, "uploaded": false, "size": 0, "expiresIn": 604800]))
            case ("PUT", []):
                var h = SHA1Hasher()
                h.update(body)
                guard h.hex() == key, name?.isEmpty == false else { return (422, Data("The file is not the key's.".utf8)) }
                Self.held[key] = body
                Self.proved.insert(key)
                return (201, Self.json(["key": key, "uploaded": true, "size": body.count, "expiresIn": 604800]))
            case ("GET", ["masks"]):
                guard Self.proved.contains(key) else { return (404, Data()) }
                return (200, Self.json(["available": true, "names": ["subject", "depth"], "faces": [], "airlight": NSNull(),
                                        "madeBy": ["subject": "BiRefNet HR-matting", "depth": "Depth Anything 3 Metric-Large"],
                                        "refined": Self.refined.contains(key), "refinable": !Self.refined.contains(key)]))
            case ("POST", ["masks", "refine"]):
                guard Self.proved.contains(key) else { return (404, Data()) }
                Self.refined.insert(key)
                return (200, Self.json(["available": true, "names": ["subject", "depth"], "faces": [], "airlight": NSNull(),
                                        "madeBy": ["subject": "BiRefNet lite, edges by ViTMatte"], "refined": true, "refinable": false]))
            case ("GET", let rest) where rest.count == 2 && rest[0] == "masks":
                guard Self.proved.contains(key) else { return (404, Data()) }
                return (200, Data("png of \(rest[1])".utf8))
            case ("DELETE", []):
                Self.proved.remove(key)
                return (204, Data())
            default:
                return (404, Data())
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func json(_ v: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: v) }

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

@Suite(.serialized) struct DeviceAssetsTests {
    let server = URL(string: "https://tonality.example")!

    func photo(_ bytes: Int = 300_000) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("device-asset-\(UUID().uuidString).dng")
        var data = Data(count: bytes)
        for i in 0..<bytes { data[i] = UInt8((i * 7 + i / 251) & 0xff) }
        try data.write(to: url)
        return url
    }

    @Test func theAnswerIsTheNonceThenTheFile() throws {
        let file = try photo(1000)
        defer { try? FileManager.default.removeItem(at: file) }
        let nonce = String(repeating: "ab", count: 32)
        var h = SHA256Hasher()
        h.update(Data(nonce.utf8))
        h.update(try Data(contentsOf: file))
        #expect(try DeviceAssets.answer(nonce: nonce, file: file) == h.hex())
        #expect(try DeviceAssets.key(of: file) == SHA1Hasher.hex(file: file))
    }

    @Test func aPhotoTheServerLacksIsSentOnceThenClaimed() async throws {
        let client = ServerClient(session: AssetServer.session())
        let file = try photo()
        defer { try? FileManager.default.removeItem(at: file) }
        nonisolated(unsafe) var sent = 0
        let key = try await client.hold(server: server, token: AssetServer.token, file: file, name: "IMG_0001.DNG") { sent += 1 }
        #expect(key == (try DeviceAssets.key(of: file)))
        #expect(sent == 1)
        #expect(AssetServer.lock.withLock { AssetServer.held[key] } == (try Data(contentsOf: file)))
        // Again: the server has it, and this device has proved it holds it: no answer, no upload.
        let before = AssetServer.lock.withLock { AssetServer.requests.count }
        _ = try await client.hold(server: server, token: AssetServer.token, file: file, name: "IMG_0001.DNG") { sent += 1 }
        #expect(sent == 1)
        #expect(AssetServer.lock.withLock { Array(AssetServer.requests[before...]) } == ["POST /api/device/assets/\(key)/claim"])
    }

    @Test func aPhotoTheServerHasIsProvedNotSent() async throws {
        let client = ServerClient(session: AssetServer.session())
        let file = try photo()
        defer { try? FileManager.default.removeItem(at: file) }
        let key = try DeviceAssets.key(of: file)
        // In one of the server's folders already: the device has never proved it.
        AssetServer.lock.withLock { AssetServer.held[key] = try! Data(contentsOf: file) }
        nonisolated(unsafe) var sent = 0
        _ = try await client.hold(server: server, token: AssetServer.token, file: file, name: "IMG_0001.DNG") { sent += 1 }
        #expect(sent == 0)
        #expect(AssetServer.lock.withLock { AssetServer.requests } == [
            "POST /api/device/assets/\(key)/claim", "POST /api/device/assets/\(key)/claim/answer",
        ])
        let set = try await client.deviceMasks(server: server, token: AssetServer.token, key: key)
        #expect(set.available && set.names == ["subject", "depth"] && set.madeBy["subject"] == "BiRefNet HR-matting")
        let png = try await client.deviceMask(server: server, token: AssetServer.token, key: key, name: "subject")
        #expect(png == Data("png of subject".utf8))
    }

    @Test func aWrongAnswerIsRefusedAndNothingIsProved() async throws {
        let client = ServerClient(session: AssetServer.session())
        let file = try photo(), other = try photo(2000)
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: other) }
        let key = try DeviceAssets.key(of: file)
        AssetServer.lock.withLock { AssetServer.held[key] = try! Data(contentsOf: file) }
        let claim = try #require(try await client.claim(server: server, token: AssetServer.token, key: key))
        let wrong = try DeviceAssets.answer(nonce: claim.nonce, file: other)
        await #expect(throws: ServerError.self) {
            try await client.answerClaim(server: server, token: AssetServer.token, key: key, nonce: claim.nonce, answer: wrong)
        }
        await #expect(throws: ServerError.self) { try await client.deviceMasks(server: server, token: AssetServer.token, key: key) }
    }

    @Test func withoutUploadAPhotoTheServerLacksIsNotSent() async throws {
        let client = ServerClient(session: AssetServer.session())
        let file = try photo()
        defer { try? FileManager.default.removeItem(at: file) }
        nonisolated(unsafe) var sent = 0
        await #expect(throws: DeviceAssetMissing.self) {
            try await client.hold(server: server, token: AssetServer.token, file: file, name: "IMG_0001.DNG", upload: false) { sent += 1 }
        }
        #expect(sent == 0 && AssetServer.lock.withLock { AssetServer.held.isEmpty && !AssetServer.requests.contains { $0.hasPrefix("PUT") } })
        // One it has is still proved without an upload.
        let key = try DeviceAssets.key(of: file)
        AssetServer.lock.withLock { AssetServer.held[key] = try! Data(contentsOf: file) }
        _ = try await client.hold(server: server, token: AssetServer.token, file: file, name: "IMG_0001.DNG", upload: false)
    }

    @Test func refinedEdgesAreAskedForUnderTheirOwnAddress() async throws {
        let client = ServerClient(session: AssetServer.session())
        let file = try photo()
        defer { try? FileManager.default.removeItem(at: file) }
        let key = try await client.hold(server: server, token: AssetServer.token, file: file, name: "IMG_0001.DNG")
        let first = try await client.deviceMasks(server: server, token: AssetServer.token, key: key)
        #expect(first.refinable && !first.refined)
        let after = try await client.refineDeviceMasks(server: server, token: AssetServer.token, key: key)
        #expect(after.refined && !after.refinable && after.madeBy["subject"] == "BiRefNet lite, edges by ViTMatte")
        _ = try await client.deviceMask(server: server, token: AssetServer.token, key: key, name: "subject", refined: after.refined)
        _ = try await client.deviceMask(server: server, token: AssetServer.token, key: key, name: "depth", refined: after.refined)
        let asked = AssetServer.lock.withLock { AssetServer.requests.suffix(2) }
        #expect(Array(asked) == ["GET /api/device/assets/\(key)/masks/subject?v=refined", "GET /api/device/assets/\(key)/masks/depth"])
        // Forgotten: its masks are no longer this device's.
        try await client.forgetAsset(server: server, token: AssetServer.token, key: key)
        await #expect(throws: ServerError.self) { try await client.deviceMasks(server: server, token: AssetServer.token, key: key) }
    }

    @Test func aFileThatIsNotItsKeyIsRefused() async throws {
        let client = ServerClient(session: AssetServer.session())
        let file = try photo()
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: ServerError.self) {
            try await client.upload(server: server, token: AssetServer.token, key: String(repeating: "0", count: 40), file: file, name: "IMG_0001.DNG")
        }
        #expect(AssetServer.lock.withLock { AssetServer.held.isEmpty })
    }
}
