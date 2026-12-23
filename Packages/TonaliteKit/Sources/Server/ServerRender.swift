// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a server photo's edit needs to render on the phone (tonality-editor docs/DEVICES.md, "What an edit needs to
// render"; its S-18, answering the phone's P-15, the owner's ask of 2026-12-19): `GET …/library/assets/{key}/render`,
// for the edit as saved. The lens pass as DNG opcodes over the photo's frame, which the phone renders as it renders a
// DNG's own (Develop's `DNGOpcodes`); the LUT and stock files the edit names, by their routes; the camera profile the
// file carries, by its route (`cameraProfile(server:token:route:)`; Develop's `CameraProfile`); a colour stock, its
// model and profile by its routes (`filmStock(server:token:route:profile:)`; Develop's `SlideStock`); and the server's own list of what the edit uses (`needs`), so that what the phone
// doesn't know holds the edit back rather than showing it as something it isn't.

import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ServerRender: Codable, Equatable, Sendable {
    public let assetKey: String
    public let etag: String
    public let needs: [Need]
    /// The lens pass at the edit's strengths; nil where the edit has none.
    public let lens: RenderLens?
    /// The same at full strength, for a correction turned on or a strength moved: what the phone's profile is.
    public let lensProfile: RenderLens?
    /// `{ id: "file", name, route }` where the saved edit renders with the profile the file carries.
    public let cameraProfile: Route?
    public let filmStock: Route?
    public let lut: RenderLut?
    public let monochromeStock: Route?
    /// Where the file carries its own tone map (Apple's ProRAW): whether the edit has it on, as the server resolves it
    /// (its S-25: the edit's `cameraToneMap`, else on from process version 13); nil for every other file and from a
    /// server older than that. The map is in the proxy: `false` means the proxy asked without it.
    public let cameraToneMap: Bool?

    /// One entry of `tonality_color::needs`: a module (`luts`, `film`, `masks`, `depth`), a LUT, a stock.
    public struct Need: Codable, Equatable, Sendable {
        public let kind: String
        public let name: String?
        public let id: String?
    }

    /// A file the edit names, by its routes on the server.
    public struct Route: Codable, Equatable, Sendable {
        public let id: String?
        public let name: String?
        public let file: String?
        public let route: String?
        public let profile: String?
    }

    public struct RenderLut: Codable, Equatable, Sendable {
        public let id: String
        public let name: String?
        public let file: String
        public let amount: Double?
        public let space: String?
    }

    /// The lens pass as DNG opcodes (DNG 1.7 §7) over `frame`, the meta's frame (the proxy's orientation).
    public struct RenderLens: Codable, Equatable, Sendable {
        public let profile: String
        public let label: String
        public let source: String?
        public let center: [Double]
        public let frame: [Int]
        public let warpRectilinear: Warp?
        public let fixVignetteRadial: Vignette?
        public let zoom: Double?

        public struct Warp: Codable, Equatable, Sendable {
            /// One plane, or red, green, blue: `[kr0, kr1, kr2, kr3, kt0, kt1]`, radius 1 the farthest corner.
            public let planes: [[Double]]
            public let maxError: Double?
        }

        public struct Vignette: Codable, Equatable, Sendable {
            public let k: [Double]
            public let maxError: Double?
        }

        /// The phone's profile for it, read as a DNG's opcodes are; nil where it does nothing.
        public var lensProfile: LensProfile? {
            guard center.count == 2, frame.count == 2, frame[0] > 0, frame[1] > 0 else { return nil }
            let c = SIMD2(center[0], center[1])
            let warp = warpRectilinear.map { [DNGOpcodes.Opcode.warpRectilinear(planes: $0.planes, center: c)] } ?? []
            let vignette = fixVignetteRadial.map { [DNGOpcodes.Opcode.fixVignetteRadial(k: $0.k, center: c)] } ?? []
            guard var p = DNGOpcodes.profile(list2: vignette, list3: warp, size: SIMD2(frame[0], frame[1])) else { return nil }
            p.id = profile
            p.label = label
            return p
        }
    }

    /// The modules the phone renders when the server names them: LUTs and black-and-white stocks from their files,
    /// the models' masks and depth from the server's masks.
    public static let knownModules: Set<String> = ["luts", "film", "masks", "depth"]

    /// What the server says the edit uses that this phone doesn't know: an older phone than the server holds such an
    /// edit back (its words for each).
    public var unknownNeeds: [String] {
        needs.compactMap { n in
            switch n.kind {
            case "module": return Self.knownModules.contains(n.name ?? "") ? nil : (n.name ?? "a module")
            case "lut", "stock": return nil
            default: return n.name ?? n.kind
            }
        }
    }
}

extension ServerClient {
    /// What the photo's saved edit needs to render; nil from a server older than its S-18 (`404`).
    public func render(server: URL, token: String, key: String) async throws -> ServerRender? {
        let (http, data) = try await exchange(libraryRequest(server, "assets/\(key)/render", token: token))
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// The camera profile a photo's file carries, by the route `render` names for it (`cameraProfile.route`,
    /// `/api/device/library/assets/{key}/camera-profile`): its forward matrices, HueSatMaps and LookTable as the
    /// server renders with them. Nil where the file carries none (`404`): an edit that asks for the file's profile
    /// then renders with the camera's matrices, on the server as here.
    public func cameraProfile(server: URL, token: String, route: String) async throws -> CameraProfile? {
        guard route.hasPrefix(Self.prefix) else { throw ServerError.notTonalite }
        let (http, data) = try await exchange(authorized(server, String(route.dropFirst(Self.prefix.count)), token: token), timeout: 60)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// The same by the photo's key, for an edit `render` didn't describe (a version in the history that asks for the
    /// profile where the saved one doesn't).
    public func cameraProfile(server: URL, token: String, key: String) async throws -> CameraProfile? {
        try await cameraProfile(server: server, token: token, route: Self.prefix + Self.library + "assets/\(key)/camera-profile")
    }

    /// A colour stock as the server renders it, by the routes `render` names for it (`filmStock.route`, `…/stocks/{id}`,
    /// whose `slide` is the model the server's packer takes; `filmStock.profile`, `…/stocks/{id}/profile`, its
    /// profile's table): what the phone renders the stock with (Develop's `SlideStock`). Nil where the server's
    /// answer has no `slide`: its install can't profile the stock (it lacks the two standards a profile is measured
    /// through), and it renders such an edit with the film's per-channel curves, as the phone then does. A stock the
    /// server doesn't have, or a profile that doesn't read, is an error.
    public func filmStock(server: URL, token: String, route: String, profile: String? = nil,
                          cache: ProfileCache? = .standard) async throws -> SlideStock? {
        guard route.hasPrefix(Self.prefix) else { throw ServerError.notTonalite }
        let (http, data) = try await exchange(authorized(server, String(route.dropFirst(Self.prefix.count)), token: token), timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        struct Answer: Decodable { let slide: SlideModel? }
        let answer: Answer = try decode(data)
        guard let model = answer.slide else { return nil }
        let profileRoute = profile ?? route + "/profile"
        guard profileRoute.hasPrefix(Self.prefix) else { throw ServerError.notTonalite }
        // Kept between openings and asked for again only when it changed: the server's ETag (its S-21), `304` to a
        // matching `If-None-Match`. The table is about 4.4 MB.
        var request = authorized(server, String(profileRoute.dropFirst(Self.prefix.count)), token: token)
        let cacheKey = server.absoluteString + profileRoute
        let kept = cache?.read(cacheKey)
        if let kept { request.setValue(kept.etag, forHTTPHeaderField: "If-None-Match") }
        let (ph, answered) = try await exchange(request, timeout: 120)
        let bytes: Data
        if ph.statusCode == 304, let kept {
            bytes = kept.data
        } else {
            guard (200..<300).contains(ph.statusCode) else { throw Self.refusal(ph, answered) }
            bytes = answered
            if let etag = ph.value(forHTTPHeaderField: "ETag") { cache?.write(cacheKey, etag: etag, data: bytes) }
        }
        guard let p = SlideProfile(bytes: bytes), let stock = SlideStock(model: model, profile: p) else {
            throw ServerError.refused(status: 0, message: "The stock’s profile from your server couldn’t be read.")
        }
        return stock
    }

    /// The same by the stock's id, for an edit `render` didn't describe (a version that names another stock).
    /// (Kept profiles: `ProfileCache`.)
    public func filmStock(server: URL, token: String, id: String) async throws -> SlideStock? {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id
        return try await filmStock(server: server, token: token, route: Self.prefix + Self.library + "stocks/\(escaped)")
    }

    /// The install's stocks, of both kinds (`GET /api/device/library/stocks`, the browser's `/api/stocks`; the web's
    /// `list` in `modules/film/stocks.ts`): what the Colour stock section offers, those whose `kind` is `colour`.
    public func stocks(server: URL, token: String) async throws -> [StockInfo] {
        try await decode(send(libraryRequest(server, "stocks", token: token)))
    }

    /// A stock's file exactly as it was imported (`…/stocks/{id}/file`): the web's Export the file.
    public func stockFile(server: URL, token: String, id: String) async throws -> Data {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id
        return try await file(server: server, token: token, route: Self.prefix + Self.library + "stocks/\(escaped)/file")
    }

    /// A file the server names by its route (`/api/device/library/…`): a LUT's `.cube`, a stock's file.
    public func file(server: URL, token: String, route: String) async throws -> Data {
        guard route.hasPrefix(Self.prefix) else { throw ServerError.notTonalite }
        let (http, data) = try await exchange(authorized(server, String(route.dropFirst(Self.prefix.count)), token: token), timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return data
    }
}


/// Colour stocks' profiles kept on the phone between openings, each with the ETag the server gave it (its S-21): a
/// file each in the caches folder, which the system may empty; then the profile is fetched again.
public struct ProfileCache: Sendable {
    let directory: URL?

    public init(directory: URL?) { self.directory = directory }

    public static let standard = ProfileCache(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("stock-profiles", isDirectory: true))

    private func file(_ key: String) -> URL? {
        var h = SHA256Hasher()
        h.update(Data(key.utf8))
        return directory?.appendingPathComponent(String(h.hex().prefix(32)))
    }

    func read(_ key: String) -> (etag: String, data: Data)? {
        guard let f = file(key), let tag = try? String(contentsOf: f.appendingPathExtension("etag"), encoding: .utf8),
              let data = try? Data(contentsOf: f.appendingPathExtension("bin")) else { return nil }
        return (tag, data)
    }

    func write(_ key: String, etag: String, data: Data) {
        guard let directory, let f = file(key) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: f.appendingPathExtension("bin"), options: .atomic)
        try? Data(etag.utf8).write(to: f.appendingPathExtension("etag"), options: .atomic)
    }
}
