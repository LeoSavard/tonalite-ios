// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's own photos on its server, for their masks (tonality-editor's docs/DEVICES.md, "Order", step 2: claims,
// uploads and masks). No web file translates to this: it is the device's side of the server's `/api/device/assets`.
//
// A photo is known by the SHA-1 of its original file, the 40-hex key the server gives every asset. The phone first
// claims it: a server that already has the file (in one of its folders, or sent earlier by any device) asks for
// proof, SHA-256 of a nonce and then the file, and nothing is uploaded; only a server without it is sent the file
// (the owner, 2026-12-18: "only if it was not found did we upload the image"). Then the masks, as the server's editor
// makes them, each a greyscale PNG over the whole upright picture.
//
// Nothing here runs by itself: the app calls it when the person asks for their server's masks (docs/DESIGN.md, "Your
// own server").

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A photo of this device's, as the server holds it.
public struct DeviceAsset: Codable, Equatable, Sendable {
    public let key: String
    /// Sent by this device (not found on the server by a claim).
    public let uploaded: Bool
    /// Bytes kept for it on the server (0 for a claimed photo).
    public let size: Int64
    /// Seconds until the server forgets it without another use.
    public let expiresIn: Int
}

/// The server's challenge for a photo it already has.
public struct DeviceClaim: Codable, Equatable, Sendable {
    public let nonce: String
    public let expiresIn: Int
    /// This device has proved it holds the photo already, and that proof hasn't expired: no answer is needed.
    public let proved: Bool
}

/// The server hasn't the photo, and this call wasn't to send it (`ServerClient.hold(upload: false)`): a version that
/// reads the server's masks again, a batch export. The person sends it again by asking.
public struct DeviceAssetMissing: Error, Equatable, Sendable, CustomStringConvertible {
    public init() {}
    public var description: String { "Your server no longer has this photo: it forgets a phone's photos a week after their last use." }
}

public enum DeviceAssets {
    /// The key the server knows the file by: its whole SHA-1.
    public static func key(of file: URL) throws -> String { try SHA1Hasher.hex(file: file) }

    /// The answer to a claim's `nonce`: SHA-256 of the nonce's characters (UTF-8) and then the whole file, in lowercase
    /// hex (DEVICES.md, "Proving it has the photo").
    public static func answer(nonce: String, file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var h = SHA256Hasher()
        h.update(Data(nonce.utf8))
        while true {
            let chunk = try handle.read(upToCount: 8 << 20) ?? Data()
            if chunk.isEmpty { break }
            h.update(chunk)
        }
        return h.hex()
    }
}

extension ServerClient {
    /// "I have this photo": the server's challenge, or nil where it doesn't have the photo (then it is uploaded).
    public func claim(server: URL, token: String, key: String) async throws -> DeviceClaim? {
        var request = authorized(server, "assets/\(key)/claim", token: token)
        request.httpMethod = "POST"
        let (http, data) = try await exchange(request)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// The challenge answered. A wrong answer is refused (403); a challenge spent or expired, 409.
    public func answerClaim(server: URL, token: String, key: String, nonce: String, answer: String) async throws -> DeviceAsset {
        var request = authorized(server, "assets/\(key)/claim/answer", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["nonce": nonce, "answer": answer])
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// The original sent whole, from its file. The server checks its SHA-1 against `key` and keeps nothing if it differs.
    public func upload(server: URL, token: String, key: String, file: URL, name: String) async throws -> DeviceAsset {
        var request = authorized(server, "assets/\(key)", token: token)
        if let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "name", value: name)]
            request.url = parts.url
        }
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        // A RAW of 100 MB over a slow network.
        request.timeoutInterval = 900
        let data: Data, response: URLResponse
        do {
            #if canImport(FoundationNetworking)
            // Where FoundationNetworking stands in (Linux, where only the tests run), an upload from a file reaches a
            // `URLProtocol` (the tests' stand-in server) with no body at all: the file is sent as the request's own.
            var whole = request
            whole.httpBody = try Data(contentsOf: file)
            (data, response) = try await session.data(for: whole)
            #else
            (data, response) = try await session.upload(for: request, fromFile: file)
            #endif
        } catch {
            throw ServerError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ServerError.notTonalite }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// Makes sure the server holds the photo at `file` for this device: claimed and proved where the server has it,
    /// else uploaded. `sending` is told before an upload starts (the person sees the photo leave). With `upload` false
    /// a photo the server hasn't is not sent: `DeviceAssetMissing` (the person asked once; asking again sends it).
    /// Returns the key.
    @discardableResult
    public func hold(server: URL, token: String, file: URL, name: String, key known: String? = nil, upload: Bool = true,
                     sending: @Sendable () -> Void = {}) async throws -> String {
        let key = try known ?? DeviceAssets.key(of: file)
        if let claim = try await claim(server: server, token: token, key: key) {
            if claim.proved { return key }
            let answer = try DeviceAssets.answer(nonce: claim.nonce, file: file)
            _ = try await answerClaim(server: server, token: token, key: key, nonce: claim.nonce, answer: answer)
            return key
        }
        guard upload else { throw DeviceAssetMissing() }
        sending()
        _ = try await self.upload(server: server, token: token, key: key, file: file, name: name)
        return key
    }

    /// The photo's masks, made on first asking (the models can take a while: two minutes). `refine` asks for the
    /// subject's edge refined where the server can.
    public func deviceMasks(server: URL, token: String, key: String, refine: Bool = false) async throws -> ServerMaskSet {
        var request = authorized(server, "assets/\(key)/masks", token: token)
        if refine, let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "refine", value: "1")]
            request.url = parts.url
        }
        let (http, data) = try await exchange(request, timeout: 120)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// One of them, as a greyscale PNG at its model's own size, over the whole upright picture. `refined`: the set says
    /// the subject's edge was refined, so the subject is asked for under its own address, as the web does (masks are
    /// cached by address).
    public func deviceMask(server: URL, token: String, key: String, name: String, refined: Bool = false) async throws -> Data {
        let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        var request = authorized(server, "assets/\(key)/masks/\(path)", token: token)
        if refined, name == "subject", let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "v", value: "refined")]
            request.url = parts.url
        }
        let (http, data) = try await exchange(request, timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return data
    }

    /// "Refine edges" (where the set says `refinable`): the subject's edge refined by the server's matting model, and
    /// the mask set as it then is. The models can take a while: two minutes.
    public func refineDeviceMasks(server: URL, token: String, key: String) async throws -> ServerMaskSet {
        var request = authorized(server, "assets/\(key)/masks/refine", token: token)
        request.httpMethod = "POST"
        let (http, data) = try await exchange(request, timeout: 120)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// The server forgets the photo now rather than in a week.
    public func forgetAsset(server: URL, token: String, key: String) async throws {
        var request = authorized(server, "assets/\(key)", token: token)
        request.httpMethod = "DELETE"
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) || http.statusCode == 404 else { throw Self.refusal(http, data) }
    }
}
