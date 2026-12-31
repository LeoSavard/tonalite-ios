// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The user's own Tonalité server, as a helper (docs/DESIGN.md, "Your own server"; the server's side is tonality-editor's
// docs/DEVICES.md and crates/api/src/devices.rs). Pairing trades a code made in the editor's Settings → Devices for
// a token of this device's own; every later request carries it, under the one prefix a login proxy lets through.
// Plain Foundation, so it builds and tests on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A pairing code and the server it is for: what the editor's QR code holds (`tonalite://pair?server=…&code=…`), or
/// what the person typed.
public struct PairLink: Equatable, Sendable {
    public let server: URL
    public let code: String

    /// From the link the QR code holds.
    public init?(url: URL, allowLoopbackHTTP: Bool = false) {
        guard url.scheme == "tonalite", url.host() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let server = items.first(where: { $0.name == "server" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value
        else { return nil }
        self.init(server: server, code: code, allowLoopbackHTTP: allowLoopbackHTTP)
    }

    /// From what was typed: the server's address (`photos.example.com` is taken as HTTPS) and the code.
    public init?(server: String, code: String, allowLoopbackHTTP: Bool = false) {
        guard let url = PairLink.serverURL(server, allowLoopbackHTTP: allowLoopbackHTTP) else { return nil }
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard code.count == 32, code.allSatisfy(\.isHexDigit) else { return nil }
        self.server = url
        self.code = code
    }

    /// The server's address as requests are made to it: HTTPS only (the server refuses a phone over plain HTTP), no
    /// path, query or credentials. Plain HTTP to this machine only when allowed, for development.
    public static func serverURL(_ text: String, allowLoopbackHTTP: Bool = false) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.contains("://") { text = "https://" + text }
        guard let c = URLComponents(string: text), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty
        else { return nil }
        let loopback = ["127.0.0.1", "localhost", "::1"].contains(host)
        guard c.scheme == "https" || (c.scheme == "http" && loopback && allowLoopbackHTTP) else { return nil }
        var clean = URLComponents()
        clean.scheme = c.scheme
        clean.host = host
        clean.port = c.port
        return clean.url
    }
}

/// What the server says it offers this device: `GET /api/device/capabilities`.
public struct Capabilities: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let grants: [String]
    }
    public struct Limits: Codable, Equatable, Sendable {
        /// Bytes.
        public let upload: Int64
        public let device: Int64
        public let keepDays: Int
    }
    public let server: String
    public let version: String
    /// The server's modules (tonality-editor's docs/MODULES.md): `masks`, `depth`, …
    public let modules: [String]
    public let device: Device
    public let limits: Limits
    /// Whether the server takes footage into its videos folder (`[devices] videos`; tonality-editor's pull request
    /// #38). Missing from a server older than that. From Tonalité NLE's copy of this file (its NLEServer).
    public let footage: Footage?
    /// The video work the server takes (Video.swift). Missing from a server older than tonality-editor's #46.
    public let video: Video?
    /// The event stream (ServerEvents.swift): `null` without module `video-editor`, missing on an older server.
    public let events: Events?
    /// Masks for this device's own photos (DeviceAssets.swift): `{ assets: true }`, `null` without module `masks`,
    /// missing on a server older than tonality-editor's S-8 (2026-12-18).
    public let masks: Masks?

    public struct Masks: Codable, Equatable, Sendable {
        /// The claims, uploads and masks of `/api/device/assets/{key}` are there.
        public let assets: Bool
    }

    /// The server makes masks for a photo this device sends or claims.
    public var masksForOwnPhotos: Bool { masks?.assets == true }

    /// A photo's original and mosaic (ServerMosaic.swift; the server's S-23): missing on a server older than that.
    public let library: LibraryOffer?
    /// Which build of the server runs (its S-17, 2026-12-19): missing on a server older than that.
    public let build: Build?
    /// A panorama's package sent whole and merged there (Panoramas.swift; the server's S-41 and S-45): `null`
    /// without its module `video`, missing on a server older than that.
    public let panoramas: Panoramas?
    /// Where files go there (WhereFilesGo.swift; the server's S-72): missing on a server older than that.
    public let storage: Storage?

    public struct Build: Codable, Equatable, Sendable {
        /// The release version, "0.1.1".
        public let version: String
        /// The commit it was built from: a short hash, `-modified` with changes not committed, `unknown` outside its
        /// installer.
        public let revision: String
        /// The process version the server writes a new edit at (its S-30: 14 from 2026-12-21); absent from a server
        /// older than that, which writes 12 (`processVersionWritten`).
        public let processVersion: Int?

        public init(version: String, revision: String, processVersion: Int? = nil) {
            (self.version, self.revision, self.processVersion) = (version, revision, processVersion)
        }

        /// What the server writes, 12 where it doesn't say. The phone writes `ServerEdit.processVersion` (14) whatever
        /// this is: a server older than the edit opens it read-only (its S-28), which keeps the edit as the phone made
        /// it rather than rendering it as something it isn't; `writesOlderEdits` tells the person to update it.
        public var processVersionWritten: Int { processVersion ?? ServerEdit.unsaidProcessVersion }
    }

    /// The server writes an older process version than the phone: it opens the phone's edits read-only until it is
    /// updated. A server that doesn't say which build it is writes 12.
    public var writesOlderEdits: Bool {
        (build?.processVersionWritten ?? ServerEdit.unsaidProcessVersion) < ServerEdit.processVersion
    }

    /// What the server takes from the camera: `POST /api/device/footage/uploads` and the routes after it (Footage.swift).
    public struct Footage: Codable, Equatable, Sendable {
        /// The server has a videos folder.
        public let videos: Bool
        /// The largest file it takes, in bytes.
        public let limit: Int64?
        /// The size of the pieces a file is sent in, in bytes.
        public let piece: Int64?
        /// The room left for footage (tonality-editor's video-prores-raw e35d8cc, 2026-12-15); missing from an
        /// older server.
        public let space: Space?
        /// The server hands videos brought in from Photos or Files (take `imported`) to the person's Immich rather
        /// than filing them (tonality-editor docs/DEVICES.md, "Footage in Immich"); missing from an older server.
        public let inImmich: Bool?

        /// Bytes. `free`: the disk's room less the server's reserve. `quota`: the server's allowance for every
        /// phone's footage (its administrator sets it in the web's Settings → Devices, over `[devices] videos_quota`
        /// in the configuration file; 0 means none but the disk's).
        /// `used`: what the phones' takes hold there, with uploads still arriving. `left`: what can still be sent,
        /// the lesser of the two.
        public struct Space: Codable, Equatable, Sendable {
            public let free: Int64
            public let quota: Int64
            public let used: Int64
            public let left: Int64

            public init(free: Int64, quota: Int64, used: Int64, left: Int64) {
                self.free = free
                self.quota = quota
                self.used = used
                self.left = left
            }
        }
    }

    public func has(_ module: String) -> Bool { modules.contains(module) }
    /// The server takes footage.
    public var takesFootage: Bool { footage?.videos == true }
    /// Videos brought in go to the person's Immich (`footage.inImmich`): their SHA-1 is checked there first.
    public var footageInImmich: Bool { takesFootage && footage?.inImmich == true }
    /// The room left for footage on the server, in bytes; nil where the server doesn't say.
    public var footageLeft: Int64? { footage?.space?.left }
    /// The server takes a panorama's package and merges it.
    public var mergesPanoramas: Bool { panoramas?.receive == true && panoramas?.merge == true }
    /// Send footage's routes are there for this device: what takes a panorama takes a photo.
    public var takesPhotos: Bool { panoramas?.receive == true && device.grants.contains("library") }
    /// The server takes a panorama this phone merged in place of its frames, whether or not it merges any itself.
    public var takesFinishedPanoramas: Bool { panoramas?.receive == true && panoramas?.finished == true }
}

/// A paired device's token and who it is, as `POST /api/device/pair` answers.
public struct Paired: Codable, Equatable, Sendable {
    public let deviceId: String
    /// Shown once. Kept in the Keychain, never in a file.
    public let token: String

    public init(deviceId: String, token: String) {
        self.deviceId = deviceId
        self.token = token
    }
}

public enum ServerError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The server answered, and said no: its own sentence.
    case refused(status: Int, message: String)
    /// The server couldn't be reached.
    case unreachable(String)
    /// It answered with something that isn't Tonalité's answer.
    case notTonalite

    /// The token is no longer good: the device was removed in Settings → Devices.
    public var unpaired: Bool { if case .refused(401, _) = self { true } else { false } }

    public var description: String {
        switch self {
        case let .refused(_, message): message
        case let .unreachable(why): "Couldn’t reach your server: \(why)"
        case .notTonalite: "That address answered, but not as a Tonalité server with the Devices module."
        }
    }
}

/// Requests to a paired server. Stateless: the app keeps the address and the token.
public struct ServerClient: Sendable {
    public static let prefix = "/api/device/"
    let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Trades a pairing code for this device's token. The code works once, for ten minutes.
    public func pair(_ link: PairLink, name: String) async throws -> Paired {
        var request = URLRequest(url: link.server.appending(path: "api/device/pair"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": link.code, "name": name])
        return try await decode(send(request))
    }

    public func capabilities(server: URL, token: String) async throws -> Capabilities {
        try await decode(send(authorized(server, "capabilities", token: token)))
    }

    /// Unpaired on the phone: removed on the server too.
    public func forget(server: URL, token: String) async throws {
        var request = authorized(server, "self", token: token)
        request.httpMethod = "DELETE"
        _ = try await send(request)
    }

    func authorized(_ server: URL, _ path: String, token: String) -> URLRequest {
        var request = URLRequest(url: server.appending(path: "api/device/" + path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The request made, and the server's answer whatever its status. Fails only when the server can't be reached or
    /// doesn't answer as HTTP.
    func exchange(_ request: URLRequest, timeout: TimeInterval = 20) async throws -> (HTTPURLResponse, Data) {
        var request = request
        request.timeoutInterval = timeout
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ServerError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ServerError.notTonalite }
        return (http, data)
    }

    /// The refusal for an answer that isn't a success: the server's own sentence where it gave one.
    static func refusal(_ http: HTTPURLResponse, _ data: Data) -> ServerError {
        let text = String(decoding: data.prefix(500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let isSentence = !text.isEmpty && !text.hasPrefix("<") && !text.hasPrefix("{")
        if http.statusCode == 404 { return .notTonalite }
        return .refused(status: http.statusCode, message: isSentence ? text : "Your server answered \(http.statusCode).")
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return data
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw ServerError.notTonalite }
    }
}
