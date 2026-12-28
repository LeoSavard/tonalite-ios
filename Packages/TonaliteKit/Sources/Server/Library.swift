// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode (tonality-editor, docs/DEVICES.md, "Library mode"): the server's photos, browsed and edited from the
// phone. The server's folders and recent list (web/src/lib/folders.ts, the web's Home), a photo's metadata and proxy
// (web/src/lib/proxy.ts), and its edit and history (web/src/lib/history.ts) — the same routes the web editor uses,
// under the device prefix and the `library` grant. The phone develops the proxy itself (Decode's `ProxyDecode`) and
// saves into the photo's own history on the server; the server keeps the sidecar.

import ColorScience
import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The grant a device needs for library mode, as `Capabilities.device.grants` lists it.
public let libraryGrant = "library"

/// One of the server's configured roots a person may browse.
public struct ServerFolderRoot: Codable, Hashable, Sendable, Identifiable {
    public let index: Int
    public let name: String
    public var id: Int { index }
}

/// One folder of a root: its subfolders, and the photos in it.
public struct ServerListing: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable, Identifiable {
        public let name: String
        public let size: Int64
        /// Unix seconds.
        public let modified: Int64
        /// A sidecar sits beside it: it has been edited, here or elsewhere.
        public let edited: Bool
        public var id: String { name }
    }

    public let root: String
    /// The folder listed, relative to the root, `/`-separated; empty for the root itself.
    public let dir: String
    public let folders: [String]
    public let files: [File]
    public let truncated: Bool
}

/// A photo opened lately on the server, by whoever paired this device.
public struct ServerRecent: Codable, Equatable, Sendable, Identifiable {
    public let assetKey: String
    public let fileName: String
    public let openedAt: String
    /// When its version now was saved, and by whom, on a server that says so; nil for a photo never edited.
    public let lastEdit: LastEdit?
    public var id: String { assetKey }

    public struct LastEdit: Codable, Equatable, Sendable {
        public struct Editor: Codable, Equatable, Sendable {
            /// `device` or `web`.
            public let kind: String
            public let name: String?
            /// This device.
            public let isSelf: Bool?
            enum CodingKeys: String, CodingKey { case kind, name, isSelf = "self" }
        }
        public let at: String
        /// Nil for a version saved before the server kept it.
        public let by: Editor?
    }

    public init(assetKey: String, fileName: String, openedAt: String, lastEdit: LastEdit? = nil) {
        (self.assetKey, self.fileName, self.openedAt, self.lastEdit) = (assetKey, fileName, openedAt, lastEdit)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        (assetKey, fileName) = (try c.decode(String.self, forKey: .assetKey), try c.decode(String.self, forKey: .fileName))
        openedAt = try c.decode(String.self, forKey: .openedAt)
        // One in a form this phone does not know leaves the photo listed without it.
        lastEdit = (try? c.decodeIfPresent(LastEdit.self, forKey: .lastEdit)) ?? nil
    }
}

/// What the server knows of a photo (the worker's `Meta`): the parts the phone develops with.
public struct ServerPhotoMeta: Codable, Equatable, Sendable {
    public struct Info: Codable, Equatable, Sendable {
        public var make: String?
        public var model: String?
        public var lens: String?
        /// Oriented, in pixels.
        public var width: Int
        public var height: Int
        public var focalLengthMm: Double?
        public var color: CameraColor
        /// `raw` or `developed`; metadata cached before the field existed is RAW.
        public var sourceKind: String?
        /// A developed file's own space: `srgb`, `display-p3`, `adobe-rgb`, `rec2100-pq`.
        public var sourceSpace: String?
        /// The name of the camera profile the file carries (the server's `color.profile.name`, a DCP's
        /// `ProfileName`), if it carries one: what White balance's Profile offers beside the camera matrix (the web's
        /// `fileProfile`, WhiteBalanceSection.svelte). Only the name is kept; the profile itself comes by its route
        /// (`ServerClient.cameraProfile`).
        public var fileProfile: String?
        /// The crop the file asks an editor to start with, as shares of the upright picture (the server's
        /// `RawInfo::user_crop`, its S-52: a DNG's DefaultUserCrop, which a merged panorama's file says where its
        /// picture is whole). A photo never edited opens cropped to it (`PhotoEdit.opening`). Nil where the file
        /// asks for none, and from a server before its S-52.
        public var userCrop: Crop?

        public var isRAW: Bool { (sourceKind ?? "raw") != "developed" }

        enum CodingKeys: String, CodingKey {
            case make, model, lens, width, height, focalLengthMm, color, sourceKind, sourceSpace, fileProfile, userCrop
        }

        /// The profile's name as the server nests it, without the tables beside it.
        private struct Colour: Decodable {
            struct Profile: Decodable { let name: String? }
            let profile: Profile?
        }

        public init(
            make: String? = nil, model: String? = nil, lens: String? = nil, width: Int, height: Int,
            focalLengthMm: Double? = nil, color: CameraColor, sourceKind: String? = nil, sourceSpace: String? = nil,
            fileProfile: String? = nil, userCrop: Crop? = nil
        ) {
            (self.make, self.model, self.lens, self.width, self.height) = (make, model, lens, width, height)
            (self.focalLengthMm, self.color, self.sourceKind, self.sourceSpace) = (focalLengthMm, color, sourceKind, sourceSpace)
            (self.fileProfile, self.userCrop) = (fileProfile, userCrop)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            make = try c.decodeIfPresent(String.self, forKey: .make)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            lens = try c.decodeIfPresent(String.self, forKey: .lens)
            width = try c.decode(Int.self, forKey: .width)
            height = try c.decode(Int.self, forKey: .height)
            focalLengthMm = try c.decodeIfPresent(Double.self, forKey: .focalLengthMm)
            color = try c.decode(CameraColor.self, forKey: .color)
            sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind)
            sourceSpace = try c.decodeIfPresent(String.self, forKey: .sourceSpace)
            // Kept by the phone under its own key; from the server, inside `color`.
            let nested = (try? c.decodeIfPresent(Colour.self, forKey: .color))?.profile?.name
            fileProfile = try c.decodeIfPresent(String.self, forKey: .fileProfile) ?? nested.flatMap { $0.isEmpty ? nil : $0 }
            userCrop = try c.decodeIfPresent(Crop.self, forKey: .userCrop)
        }
    }

    public var assetKey: String
    public var fileName: String
    public var processVersion: Int
    public var info: Info
}

/// A proxy as the server sends it: linear camera-native RGB, half floats, rows top first, the alpha the clipped
/// fraction of the pixel. `ProxyDecode` makes the phone's working image of it.
public struct ServerProxy: Equatable, Sendable {
    public static let contentType = "application/x-tonality-rgba16f"

    public let width: Int
    public let height: Int
    public let processVersion: Int?
    /// `width × height × 4` half floats.
    public let pixels: Data

    public init(width: Int, height: Int, processVersion: Int?, pixels: Data) {
        self.width = width
        self.height = height
        self.processVersion = processVersion
        self.pixels = pixels
    }

    /// The proxy of a response, checked against its headers; nil when they don't describe one.
    public static func parse(_ http: HTTPURLResponse, _ data: Data) -> ServerProxy? {
        guard let type = http.value(forHTTPHeaderField: "Content-Type"), type.hasPrefix(contentType),
              let w = http.value(forHTTPHeaderField: "X-Width").flatMap({ Int($0) }),
              let h = http.value(forHTTPHeaderField: "X-Height").flatMap({ Int($0) }),
              w > 0, h > 0, data.count == w * h * 8
        else { return nil }
        let version = http.value(forHTTPHeaderField: "X-Process-Version").flatMap { Int($0) }
        return ServerProxy(width: w, height: h, processVersion: version, pixels: data)
    }
}

/// A photo's edit as the server holds it (`GET …/edit`, and what a save answers). A save on a base that was no
/// longer the head is merged by the server, three-way against the common ancestor, field by field (the owner's
/// rule, docs/SYNC.md): the answer then carries `merged` (settings touched on one side only, merged on their own)
/// or `conflict` (the same setting set two ways: the person's to resolve).
public struct ServerEditState: Codable, Equatable, Sendable {
    /// A clean merge: `node` is the merge node, now the head (its id; the server sends the id, or the node), and
    /// `from` the two it joins (theirs, then yours).
    public struct Merged: Codable, Equatable, Sendable {
        public var node: String
        public var from: [String]

        enum CodingKeys: String, CodingKey { case node, from }

        public init(node: String, from: [String]) {
            self.node = node
            self.from = from
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let id = try? c.decode(String.self, forKey: .node) {
                node = id
            } else {
                node = try c.decode(ServerHistory.Node.self, forKey: .node).id
            }
            from = try c.decodeIfPresent([String].self, forKey: .from) ?? []
        }
    }

    /// Settings both sides set to different values. `head`, `etag` and `edit` are yours — the fork you are on —
    /// until a `PUT` with `base: theirs` and `resolves: yours` settles it.
    public struct Conflict: Codable, Equatable, Sendable {
        public struct Setting: Codable, Equatable, Sendable, Identifiable {
            /// The server's dotted path (`tone.exposure`).
            public var path: String
            /// Nil where that side has the setting at its default or absent.
            public var base: JSONValue?
            public var theirs: JSONValue?
            public var yours: JSONValue?
            public var id: String { path }

            public init(path: String, base: JSONValue?, theirs: JSONValue?, yours: JSONValue?) {
                self.path = path
                self.base = base
                self.theirs = theirs
                self.yours = yours
            }

            enum CodingKeys: String, CodingKey { case path, base, theirs, yours }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                path = try c.decode(String.self, forKey: .path)
                func side(_ k: CodingKeys) throws -> JSONValue? {
                    let v = try c.decodeIfPresent(JSONValue.self, forKey: k)
                    return v?.isNull == true ? nil : v
                }
                base = try side(.base)
                theirs = try side(.theirs)
                yours = try side(.yours)
            }
        }

        /// The common ancestor.
        public var base: String
        /// The server's head.
        public var theirs: String
        /// The node your save made.
        public var yours: String
        public var settings: [Setting]
    }

    public var edit: ServerEdit
    public var etag: String
    /// The history node the edit is.
    public var head: String
    public var readOnly: Bool
    public var writable: Bool
    /// The save went on a base that was no longer the head and could not be merged: it is a branch, nothing lost.
    public var forked: Bool
    public var merged: Merged?
    public var conflict: Conflict?
    /// The fields of a save that were outside their sliders' ranges and were kept to them (its S-75, EditRanges.swift), by
    /// path (`masks[0].exposure`); `edit` holds what was kept. Empty where none was.
    public var clamped: [String]

    enum CodingKeys: String, CodingKey { case edit, etag, head, readOnly, writable, forked, merged, conflict, clamped }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        edit = try c.decodeIfPresent(ServerEdit.self, forKey: .edit) ?? ServerEdit()
        etag = try c.decodeIfPresent(String.self, forKey: .etag) ?? ""
        head = try c.decodeIfPresent(String.self, forKey: .head) ?? ""
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        writable = try c.decodeIfPresent(Bool.self, forKey: .writable) ?? !readOnly
        forked = try c.decodeIfPresent(Bool.self, forKey: .forked) ?? false
        merged = try c.decodeIfPresent(Merged.self, forKey: .merged)
        conflict = try c.decodeIfPresent(Conflict.self, forKey: .conflict)
        clamped = try c.decodeIfPresent([String].self, forKey: .clamped) ?? []
    }
}

extension ServerEdit {
    /// The value at a dotted path (`tone.exposure`), nil where absent.
    public func value(at path: String) -> JSONValue? {
        var v: JSONValue? = .object(tree)
        for part in path.split(separator: ".") {
            v = v?[String(part)]
            if v == nil { return nil }
        }
        return v
    }

    /// The edit with `value` at a dotted path, objects made on the way; nil removes the setting (its default).
    public func setting(_ path: String, to value: JSONValue?) -> ServerEdit {
        let parts = path.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return self }
        func set(_ object: [String: JSONValue], _ i: Int) -> [String: JSONValue] {
            var o = object
            let key = parts[i]
            if i == parts.count - 1 {
                if let value { o[key] = value } else { o[key] = nil }
            } else {
                let inner = set(o[key]?.object ?? [:], i + 1)
                o[key] = inner.isEmpty && value == nil ? nil : .object(inner)
            }
            return o
        }
        return ServerEdit(tree: set(tree, 0))
    }

    /// The conflict resolved: theirs, with each setting in `yours` taken from your side instead.
    public static func resolved(theirs: ServerEdit, conflict: ServerEditState.Conflict, yours: Set<String>) -> ServerEdit {
        var edit = theirs
        for setting in conflict.settings where yours.contains(setting.path) {
            edit = edit.setting(setting.path, to: setting.yours)
        }
        return edit
    }
}

/// A photo's history on the server: every version, oldest first, each with its full edit.
public struct ServerHistory: Codable, Equatable, Sendable {
    public struct Node: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var parent: String?
        public var etag: String
        /// RFC 3339.
        public var created: String
        /// `original`, `imported`, `save` or `auto`.
        public var kind: String
        public var label: String?
        public var session: String?
        public var edit: ServerEdit
        /// Exports were made from this version (the server's `exports` entries): it is never squashed.
        public var exported: Bool

        enum CodingKeys: String, CodingKey { case id, parent, etag, created, kind, label, session, edit, exports }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            parent = try c.decodeIfPresent(String.self, forKey: .parent)
            etag = try c.decodeIfPresent(String.self, forKey: .etag) ?? ""
            created = try c.decodeIfPresent(String.self, forKey: .created) ?? ""
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "save"
            label = try c.decodeIfPresent(String.self, forKey: .label)
            session = try c.decodeIfPresent(String.self, forKey: .session)
            edit = try c.decodeIfPresent(ServerEdit.self, forKey: .edit) ?? ServerEdit()
            exported = !((try? c.decodeIfPresent([JSONValue].self, forKey: .exports)) ?? []).isEmpty
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(parent, forKey: .parent)
            try c.encode(etag, forKey: .etag)
            try c.encode(created, forKey: .created)
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(label, forKey: .label)
            try c.encodeIfPresent(session, forKey: .session)
            try c.encode(edit, forKey: .edit)
        }
    }

    public var head: String
    /// The photo's own current version, which a virtual copy's `head` is not.
    public var photoHead: String?
    public var nodes: [Node]
}

/// What a save sends: the edit, the version it was made from, whether it is a checkpoint (folds into the one
/// before it from the same session) and the session.
struct ServerSave: Encodable {
    var edit: ServerEdit
    var base: String
    var checkpoint: Bool
    var session: String?
    /// Resolving a conflict: the node of yours this save settles, saved on top of theirs (`base`).
    var resolves: String?
}

/// A photo's masks from the server's models (`GET /api/device/library/assets/{key}/masks`, the web's
/// `/api/assets/{key}/masks`, tonality-editor crates/api/src/masks.rs `list`): which there are, which model made each,
/// and the faces. Each mask is a greyscale PNG in the proxy's frame (the whole upright picture, before any crop) at its
/// own model's size, so it is read by its own width and height and sampled in fractions of the frame.
public struct ServerMaskSet: Codable, Equatable, Sendable {
    public struct Face: Codable, Equatable, Sendable {
        public var score: Double
        /// x, y, width, height, in the proxy's frame.
        public var bounds: [Double]
        /// Right eye, left eye, nose tip, right and left mouth corners.
        public var landmarks: [[Double]]
        /// The person's own mask this face is (`person-1`…), where the server made one (its S-26: the add-on
        /// `segment-sam21`); none for a face without, or from an older server.
        public var person: String?
    }

    /// False where the server has no models: the phone makes its own then.
    public var available: Bool
    public var names: [String]
    public var faces: [Face]
    public var airlight: [Double]?
    /// Mask name → the model's id.
    public var madeBy: [String: String]
    public var refined: Bool
    public var refinable: Bool

    enum CodingKeys: String, CodingKey { case available, names, faces, airlight, madeBy, refined, refinable }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        faces = try c.decodeIfPresent([Face].self, forKey: .faces) ?? []
        airlight = try c.decodeIfPresent([Double].self, forKey: .airlight)
        madeBy = try c.decodeIfPresent([String: String].self, forKey: .madeBy) ?? [:]
        refined = try c.decodeIfPresent(Bool.self, forKey: .refined) ?? false
        refinable = try c.decodeIfPresent(Bool.self, forKey: .refinable) ?? false
    }
}

extension ServerClient {
    static let library = "library/"

    func libraryRequest(_ server: URL, _ path: String, token: String, query: [String: String] = [:]) -> URLRequest {
        var request = authorized(server, Self.library + path, token: token)
        if !query.isEmpty, let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.url = parts.url
        }
        return request
    }

    // MARK: Browsing

    public func folders(server: URL, token: String) async throws -> [ServerFolderRoot] {
        try await decode(send(libraryRequest(server, "folders", token: token)))
    }

    public func list(server: URL, token: String, root: Int, dir: String) async throws -> ServerListing {
        try await decode(send(libraryRequest(server, "folders/\(root)/list", token: token, query: ["dir": dir])))
    }

    /// Opens a photo found by browsing: its key, under which everything else about it is asked.
    public func open(server: URL, token: String, root: Int, path: String) async throws -> String {
        var request = libraryRequest(server, "folders/\(root)/open", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["path": path])
        let answer: [String: String] = try await decode(send(request))
        guard let key = answer["key"] else { throw ServerError.notTonalite }
        return key
    }

    public func recent(server: URL, token: String) async throws -> [ServerRecent] {
        try await decode(send(libraryRequest(server, "recent", token: token)))
    }

    /// Takes photos off the person's Recent on the server (its S-16): the files and edits stay. Answers Recent as it
    /// then is.
    public func removeFromRecent(server: URL, token: String, keys: [String]) async throws -> [ServerRecent] {
        var request = libraryRequest(server, "recent/remove", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["keys": keys])
        return try await decode(send(request))
    }

    // MARK: A photo

    public func meta(server: URL, token: String, key: String) async throws -> ServerPhotoMeta {
        try await decode(send(libraryRequest(server, "assets/\(key)/meta", token: token)))
    }

    /// The proxy, its long edge at most `longEdge` pixels. A big answer: given a minute.
    /// `cameraToneMap: false`: without the tone map the file carries (the server's S-25), for an edit that has it off;
    /// asked only of a server that said so in `…/render` (`ServerRender.cameraToneMap`), an older one not knowing it.
    public func proxy(server: URL, token: String, key: String, longEdge: Int, cameraToneMap: Bool = true) async throws -> ServerProxy {
        var query = ["long_edge": String(longEdge)]
        if !cameraToneMap { query["camera_tone_map"] = "false" }
        let request = libraryRequest(server, "assets/\(key)/proxy", token: token, query: query)
        let (http, data) = try await exchange(request, timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        guard let proxy = ServerProxy.parse(http, data) else { throw ServerError.notTonalite }
        return proxy
    }

    /// The photo as its edit renders it, small: JPEG.
    public func thumbnail(server: URL, token: String, key: String) async throws -> Data {
        try await send(libraryRequest(server, "assets/\(key)/thumb", token: token))
    }

    public func edit(server: URL, token: String, key: String) async throws -> ServerEditState {
        try await decode(send(libraryRequest(server, "assets/\(key)/edit", token: token)))
    }

    public func history(server: URL, token: String, key: String) async throws -> ServerHistory {
        try await decode(send(libraryRequest(server, "assets/\(key)/history", token: token)))
    }

    /// The photo's masks from the server's models, made on first asking: that can take the models a while, so it is
    /// given two minutes.
    public func masks(server: URL, token: String, key: String) async throws -> ServerMaskSet {
        let (http, data) = try await exchange(libraryRequest(server, "assets/\(key)/masks", token: token), timeout: 120)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// One of them, as a greyscale PNG at its model's size; the refined subject under its own address (`refined`).
    public func mask(server: URL, token: String, key: String, name: String, refined: Bool = false) async throws -> Data {
        let path = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let query = refined && name == "subject" ? ["v": "refined"] : [:]
        let (http, data) = try await exchange(libraryRequest(server, "assets/\(key)/masks/\(path)", token: token, query: query), timeout: 60)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return data
    }

    /// "Refine edges" for a photo on your server: the subject's edge refined, the mask set as it then is.
    public func refineMasks(server: URL, token: String, key: String) async throws -> ServerMaskSet {
        var request = libraryRequest(server, "assets/\(key)/masks/refine", token: token)
        request.httpMethod = "POST"
        let (http, data) = try await exchange(request, timeout: 120)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    // MARK: The photo's versions, on the server (the browser's `/api/assets/{key}/history/…`, asked of the server for
    // devices, docs/PEER.md P-16). Each answers nothing the phone reads: it reads the edit and the history again.

    /// Makes a version (or `original`) the current edit on the server: edits from it then make a branch there, rather
    /// than being merged into the latest as a save from another device would be.
    public func checkoutVersion(server: URL, token: String, key: String, node: String) async throws {
        var request = libraryRequest(server, "assets/\(key)/history/checkout", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["node": node])
        try await expectOK(request)
    }

    /// Names a version, or clears its name with nil.
    public func labelVersion(server: URL, token: String, key: String, node: String, label: String?) async throws {
        let path = node.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? node
        var request = libraryRequest(server, "assets/\(key)/history/\(path)/label", token: token)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["label": label as Any? ?? NSNull()])
        try await expectOK(request)
    }

    /// Deletes every version after `node`, on every branch, and makes it current. Final.
    public func deleteVersions(server: URL, token: String, key: String, after node: String) async throws {
        let path = node.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? node
        var request = libraryRequest(server, "assets/\(key)/history/\(path)/after", token: token)
        request.httpMethod = "DELETE"
        try await expectOK(request)
    }

    private func expectOK(_ request: URLRequest) async throws {
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
    }

    /// Saves `edit` as a version after `base`. A base that is no longer the head forks (`forked` in the answer)
    /// rather than failing; a `checkpoint` folds into the checkpoint before it from the same `session`.
    public func save(
        server: URL, token: String, key: String, edit: ServerEdit, base: String, checkpoint: Bool, session: String?,
        resolves: String? = nil
    ) async throws -> ServerEditState {
        var request = libraryRequest(server, "assets/\(key)/edit", token: token)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            ServerSave(edit: edit, base: base, checkpoint: checkpoint, session: session, resolves: resolves))
        return try await decode(send(request))
    }
}
