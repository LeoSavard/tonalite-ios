// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Library mode for video (tonality-editor, docs/DEVICES.md "Library mode"; docs/VIDEO.md): the server's clips, browsed
// and edited from the phone on their proxies. The web's own client is web/src/lib/modules/video/video.ts (the clip,
// its tags, the page of clips, the proxy's state, `previewTurns`), over crates/api/src/video.rs and tonality-video's
// `edit.rs`; here the same routes under `/api/device/library/video/` and the `library` grant. The edit stays the
// server's: read with the clip, translated to the phone's `ClipEdit` field by field, and written back over what the
// server sent, so what the phone has no place for is kept. Plain Foundation, tested on Linux.

import Cut
import Develop
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension Capabilities {
    /// The server has clips to browse (module `video`), and lets this device into its library.
    public var hasVideoLibrary: Bool { video != nil && device.grants.contains(libraryGrant) }
}

/// One clip of the server's library, as probed there (tonality-video's `Clip`).
public struct ServerClip: Codable, Equatable, Sendable, Identifiable {
    /// What the clip is, in words (the server's `Tags`): shown, and filtered by.
    public struct Tags: Codable, Equatable, Sendable {
        public var make: String?
        public var model: String?
        public var orientation: String?
        public var resolution: String?
        public var rate: String?
        public var length: String?
        public var colour: String?
        public var year: String?

        public init() {}
    }

    public var key: String
    /// The path inside its root.
    public var rel: String
    public var root: Int
    public var name: String
    public var size: Int64
    /// Seconds.
    public var duration: Double
    /// The stored picture, before any turn.
    public var width: Int
    public var height: Int
    public var codec: String
    /// `hlg`, `pq`, `sdr`, `apple-log`, `apple-log-2`, `pro-res-raw`, `unknown`.
    public var colour: String
    /// Quarter turns clockwise that stand the stored picture upright (from its rotation flag).
    public var upright: Int
    public var hasAudio: Bool
    public var created: String?
    public var camera: String?
    public var tags: Tags

    public var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, rel, root, name, size, duration, width, height, codec, colour, upright, hasAudio, created, camera, tags
    }

    public init(key: String, name: String, duration: Double, width: Int = 0, height: Int = 0, upright: Int = 0) {
        (self.key, self.name, self.duration, self.width, self.height, self.upright) = (key, name, duration, width, height, upright)
        (rel, root, size, codec, colour, hasAudio, tags) = (name, 0, 0, "", "unknown", false, Tags())
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decode(String.self, forKey: .name)
        rel = try c.decodeIfPresent(String.self, forKey: .rel) ?? name
        root = try c.decodeIfPresent(Int.self, forKey: .root) ?? 0
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? ""
        colour = try c.decodeIfPresent(String.self, forKey: .colour) ?? "unknown"
        upright = ((try c.decodeIfPresent(Int.self, forKey: .upright) ?? 0) % 4 + 4) % 4
        hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
        created = try c.decodeIfPresent(String.self, forKey: .created)
        camera = try c.decodeIfPresent(String.self, forKey: .camera)
        tags = try c.decodeIfPresent(Tags.self, forKey: .tags) ?? Tags()
    }

    /// A line under its name: how long, its size and rate, its colour ("0:12 · 4K · 30 fps · HLG").
    public var details: String {
        let s = Int(duration.rounded())
        let time = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        return ([time] + [tags.resolution, tags.rate, tags.colour].compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: " · ")
    }
}

/// A scan of the server's films under way: films looked at, of how many (the server's `Scanning`; `null` when none).
public struct ServerScanning: Codable, Equatable, Sendable {
    public var done: Int
    public var total: Int

    public init(done: Int, total: Int) { (self.done, self.total) = (done, total) }
}

/// `GET …/video/library`: how much the server knows of its films, and its folders of footage by name.
public struct ServerVideoLibrary: Decodable, Equatable, Sendable {
    /// The server reads every film of its folders in the background; else only those of the folders opened.
    public var scan: Bool
    public var known: Int
    /// How far a scan under way has gone; nil when none runs.
    public var progress: ServerScanning?
    public var scanning: Bool { progress != nil }
    public var folders: [ServerFolderRoot]

    enum CodingKeys: String, CodingKey { case scan, known, scanning, folders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scan = try c.decodeIfPresent(Bool.self, forKey: .scan) ?? false
        known = try c.decodeIfPresent(Int.self, forKey: .known) ?? 0
        progress = try c.decodeIfPresent(ServerScanning.self, forKey: .scanning)
        folders = try c.decodeIfPresent([ServerFolderRoot].self, forKey: .folders) ?? []
    }
}

/// One level of a folder of footage (`GET …/video/folders/{root}/list`).
public struct ServerVideoListing: Codable, Equatable, Sendable {
    public struct Folder: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        /// A phone's take.
        public var take: Bool
        public var id: String { name }
    }

    public struct Film: Codable, Equatable, Sendable, Identifiable {
        public var name: String
        public var size: Int64
        /// Its clip, once the server has looked at the film.
        public var clip: ServerClip?
        /// Looked at, and not a film the server can read.
        public var unreadable: Bool
        public var id: String { name }
    }

    public var folders: [Folder]
    public var films: [Film]
    /// Films not yet looked at: the server reads them now; ask again.
    public var pending: Int
    public var truncated: Bool
}

/// A page of the clips the server knows, the latest first (`GET …/video/clips`).
public struct ServerClipPage: Decodable, Equatable, Sendable {
    /// One value of a tag, and how many clips have it: `["Apple", 12]` on the wire.
    public struct Facet: Decodable, Equatable, Sendable {
        public var value: String
        public var count: Int

        public init(value: String, count: Int) { (self.value, self.count) = (value, count) }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            value = try c.decode(String.self)
            count = try c.decode(Int.self)
        }
    }

    public var clips: [ServerClip]
    /// How many clips answer the search, of which `clips` is a page.
    public var total: Int
    public var facets: [String: [Facet]]
    public var known: Int
    /// How far a scan under way has gone; nil when none runs.
    public var progress: ServerScanning?
    public var scanning: Bool { progress != nil }

    enum CodingKeys: String, CodingKey { case clips, total, facets, known, scanning }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clips = try c.decode([ServerClip].self, forKey: .clips)
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? clips.count
        facets = try c.decodeIfPresent([String: [Facet]].self, forKey: .facets) ?? [:]
        known = try c.decodeIfPresent(Int.self, forKey: .known) ?? 0
        progress = try c.decodeIfPresent(ServerScanning.self, forKey: .scanning)
    }
}

/// Where a clip's proxy stands (`POST …/proxy`; the worker's `Proxy`, and Immich's encode answered `ready` at once).
public struct ServerProxyState: Decodable, Equatable, Sendable {
    public enum State: String, Sendable { case queued, making, ready, failed, none }

    public var state: State
    /// 0…1 while it is made.
    public var progress: Double?
    /// Why it failed, or why the clip can have none (ProRes RAW, a colour the server doesn't know).
    public var why: String?
    /// The stream is already upright (Immich's encode): only the edit's own turns are left to make. The server's
    /// own proxy is as stored.
    public var upright: Bool

    enum CodingKeys: String, CodingKey { case state, progress, error, reason, upright }

    public init(state: State, progress: Double? = nil, why: String? = nil, upright: Bool = false) {
        (self.state, self.progress, self.why, self.upright) = (state, progress, why, upright)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let s = State(rawValue: try c.decode(String.self, forKey: .state)) else {
            throw DecodingError.dataCorruptedError(forKey: .state, in: c, debugDescription: "a proxy state the phone doesn't know")
        }
        state = s
        progress = try c.decodeIfPresent(Double.self, forKey: .progress)
        why = try c.decodeIfPresent(String.self, forKey: .error) ?? c.decodeIfPresent(String.self, forKey: .reason)
        upright = try c.decodeIfPresent(Bool.self, forKey: .upright) ?? false
    }
}

/// A clip as `GET …/video/clips/{key}` answers: what it is, the person's edit of it, and the grade as it stands (a
/// still's edit, where the grade is made on one).
public struct ServerClipState: Decodable, Equatable, Sendable {
    public var clip: ServerClip
    public var edit: ServerClipDocument
    public var grade: ServerEdit?

    enum CodingKeys: String, CodingKey { case clip, edit, grade }

    public init(clip: ServerClip, edit: ServerClipDocument, grade: ServerEdit?) {
        (self.clip, self.edit, self.grade) = (clip, edit, grade)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clip = try c.decode(ServerClip.self, forKey: .clip)
        edit = try c.decodeIfPresent(ServerClipDocument.self, forKey: .edit) ?? ServerClipDocument()
        let g = try c.decodeIfPresent(JSONValue.self, forKey: .grade)
        grade = g?.object.map { ServerEdit(tree: $0) }
    }
}

/// A clip's edit as the server holds it (tonality-video's `ClipEdit`), whole: every field, the phone's or not. The
/// phone reads its own `ClipEdit` out of it (`clipEdit`) and writes one back over it (`applying`), so what it has no
/// place for stays as the server has it (`kept` names it).
///
/// | The server's | The phone's `ClipEdit` | How |
/// |---|---|---|
/// | `volumeDb`, `muted` | `volumeDB`, `muted` | The same |
/// | `steady` | `steady` | The same shifts; turned where the proxy is upright and the stored picture isn't. One by the phone's motion is kept and not shown on such a proxy; `budget` and `moved` are kept while the steadying is the server's |
/// | `grade` | `grade` | `ServerEdit` ↔ `EditRecipe`, written over the server's so its other fields are kept |
/// | `still` | `gradeFrom` = `server:<key>` | The server's still, a photo there, whose edit is the grade: shown, and left alone until the clip is graded here, when its settings are written as `grade` and the still let go (the owner, 2026-12-26: the settings, not the frame) |
/// | `grade` without a still | `gradeFrom` = `server-grade:` | The server's own grade, shown, untouched until the clip is graded here |
/// | `gradeFrom` (seconds) | — | Kept |
/// | `inS`, `outS` | — (a storyline item's) | Kept, named |
/// | `turns` | — | Kept, named; shown (`shownTurns`) |
public struct ServerClipDocument: Codable, Equatable, Sendable {
    public var tree: [String: JSONValue]

    /// `ClipEdit.gradeFrom` for a grade made on the server's still: this, then the still's asset key.
    public static let stillPrefix = "server:"
    /// `ClipEdit.gradeFrom` for a grade the server holds as settings, not made here.
    public static let ownGrade = "server-grade:"

    public init(tree: [String: JSONValue] = [:]) { self.tree = tree }

    public init(from decoder: Decoder) throws {
        tree = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(tree)
    }

    /// What a save sends (the server's S-75): not `steadyBudget`, its own (the web's Most enlargement), which it keeps where
    /// a save leaves it out and would take an older one back from here; nor `clamped`, an answer's word about a save.
    var sent: ServerClipDocument {
        var t = tree
        (t["steadyBudget"], t["clamped"]) = (nil, nil)
        return ServerClipDocument(tree: t)
    }

    private func present(_ key: String) -> JSONValue? { tree[key].flatMap { $0.isNull ? nil : $0 } }

    /// The server's still the grade is made on: a photo's asset key there.
    public var still: String? { present("still")?.string }
    /// The grade as the edit itself holds it (not a still's).
    public var grade: ServerEdit? { present("grade")?.object.map { ServerEdit(tree: $0) } }
    /// The edit's own quarter turns clockwise, 0…3.
    public var turns: Int { ((Int(present("turns")?.number ?? 0) % 4) + 4) % 4 }
    public var inS: Double { present("inS")?.number ?? 0 }
    public var outS: Double? { present("outS")?.number }

    /// The steadying as the server holds it, in the stored picture.
    public var steady: Steadying? {
        guard let s = present("steady"), let data = try? JSONEncoder().encode(s) else { return nil }
        return try? JSONDecoder().decode(Steadying.self, from: data)
    }

    /// Quarter turns clockwise the proxy is shown with: an upright one (Immich's) the edit's own, the server's own
    /// proxy those that stand the stored picture upright too (the web's `previewTurns`).
    public func shownTurns(clip: ServerClip, proxyUpright: Bool) -> Int {
        (proxyUpright ? turns : clip.upright + turns) % 4
    }

    /// Quarter turns clockwise between the stored picture, which a steadying is measured in, and the proxy's.
    public static func proxyTurns(clip: ServerClip, proxyUpright: Bool) -> Int { proxyUpright ? clip.upright % 4 : 0 }

    /// The phone's edit of the clip. `resolved` is the grade as `GET …/clips/{key}` gives it beside the edit;
    /// `localStill` the phone's own `gradeFrom` (the history of a grade made here), when the grade is still the one the
    /// phone last saw; `proxyTurns` as `proxyTurns(clip:proxyUpright:)`.
    public func clipEdit(resolved: ServerEdit?, localStill: String? = nil, proxyTurns: Int = 0) -> ClipEdit {
        var e = ClipEdit()
        e.volumeDB = present("volumeDb")?.number ?? 0
        e.muted = present("muted")?.bool ?? false
        e.steady = steady.flatMap { $0.turned(clockwise: proxyTurns) }
        if let still {
            e.gradeFrom = Self.stillPrefix + still
        } else if grade != nil {
            e.gradeFrom = localStill ?? Self.ownGrade
        } else {
            e.gradeFrom = localStill
        }
        e.grade = shownGrade(resolved: resolved)
        return e
    }

    /// This edit with the phone's written over it: the level and mute; the steadying where the phone changed it;
    /// the grade where it is the phone's to write (made here, or cleared). Everything else as the server sent it.
    /// `resolved` as `clipEdit`'s: what a grade made here is written over where the server's is a still's edit, so the
    /// fields the phone doesn't know stay.
    public func applying(_ edit: ClipEdit, resolved: ServerEdit? = nil, proxyTurns: Int = 0) -> ServerClipDocument {
        var t = tree
        t["volumeDb"] = .number(edit.volumeDB)
        t["muted"] = .bool(edit.muted)
        // The steadying: left alone while it is the one read (its `budget` and `moved` with it, and one by motion
        // the proxy couldn't show); else the phone's, whole.
        if edit.steady != steady.flatMap({ $0.turned(clockwise: proxyTurns) }) {
            if let mine = edit.steady?.turned(clockwise: (4 - proxyTurns % 4) % 4),
               let data = try? JSONEncoder().encode(mine), let v = try? JSONDecoder().decode(JSONValue.self, from: data) {
                t["steady"] = v
            } else if edit.steady == nil, steady?.turned(clockwise: proxyTurns) != nil {
                t["steady"] = nil
            }
        }
        return ServerClipDocument(tree: t).applyingGrade(edit, resolved: resolved)
    }

    /// This edit with the phone's grade alone written over it: all that follows a clip of the phone's own to the server's
    /// copy of it (the owner, 2026-12-26: "These settings should follow the clip between the phone and the server").
    public func applyingGrade(_ edit: ClipEdit, resolved: ServerEdit? = nil) -> ServerClipDocument {
        var t = tree
        switch edit.gradeFrom {
        case nil:
            (t["grade"], t["gradeFrom"], t["still"]) = (nil, nil, nil)
        case let from? where from.hasPrefix(Self.stillPrefix) || from == Self.ownGrade:
            break
        default:
            let base = still == nil ? grade : resolved ?? grade
            t["still"] = nil
            if let recipe = edit.grade {
                t["grade"] = .object(ServerEdit(recipe, over: base).tree)
            } else {
                (t["grade"], t["gradeFrom"]) = (nil, nil)
            }
        }
        return ServerClipDocument(tree: t)
    }

    /// The grade as the clip shows it: the still's edit where it is made on one (`resolved`), else the edit's own; nil
    /// where that changes nothing.
    public func shownGrade(resolved: ServerEdit?) -> EditRecipe? {
        let g = (still == nil ? grade : resolved ?? grade).map { Grade.of($0.recipe) }
        return Grade.isNone(g) ? nil : g
    }

    /// What the server's edit holds that the phone's clip editor has no control for, each as a sentence: kept as it
    /// is on every save. `resolved` as `clipEdit`'s, for what of the grade the phone can't render.
    public func kept(resolved: ServerEdit? = nil, proxyTurns: Int = 0) -> [String] {
        var out: [String] = []
        if inS > 0 || outS != nil {
            out.append("Its in and out points on your server (\(Self.seconds(inS)) to \(outS.map(Self.seconds) ?? "its end")): the whole clip plays here.")
        }
        if turns != 0 {
            out.append("Its turn on your server (\(turns == 2 ? "a half turn" : turns == 1 ? "a quarter turn clockwise" : "a quarter turn anticlockwise")): shown, and changed there.")
        }
        if let s = steady, s.turned(clockwise: proxyTurns) == nil {
            out.append("Its steadying by the phone’s motion: rendered on your server, not shown on this preview.")
        }
        let missing = ((still != nil ? resolved : nil) ?? grade)?.missing(raw: false) ?? []
        if !missing.isEmpty {
            out.append("Parts of its grade this iPhone can’t show: \(missing.joined(separator: ", ")).")
        }
        let known: Set<String> = ["inS", "outS", "turns", "volumeDb", "muted", "grade", "gradeFrom", "still", "steady"]
        let unknown = tree.keys.filter { !known.contains($0) && tree[$0]?.isNull == false }.sorted()
        if !unknown.isEmpty {
            out.append("Settings newer than this app: \(unknown.joined(separator: ", ")).")
        }
        return out
    }

    private static func seconds(_ s: Double) -> String { String(format: "%.1f s", s) }
}

extension Steadying {
    /// This steadying as it applies to the same picture turned `quarters` quarter turns clockwise: each shift turned
    /// with it (a shift to the right becomes one downwards), shares of the turned frame's sides. Nil for one by the
    /// phone's motion on a picture turned at all: its homographies are of the film as stored.
    public func turned(clockwise quarters: Int) -> Steadying? {
        let q = ((quarters % 4) + 4) % 4
        if q == 0 { return self }
        if homographies != nil { return nil }
        var out = self
        for _ in 0..<q {
            let (x, y) = (out.dx, out.dy)
            out.dx = y.map { -$0 }
            out.dy = x
        }
        return out
    }
}

extension ServerError {
    /// A refusal of a library route as a sentence for the person: `403` is the device without the `library` grant,
    /// and says where to turn it on.
    public var librarySentence: String {
        switch self {
        case .refused(403, _):
            "Your server doesn’t let this iPhone into its library. Turn Library on for it in the server’s Settings → Devices."
        case .refused(401, _):
            "Your server no longer knows this iPhone: pair it again in Settings → Your server."
        default: description
        }
    }

    /// Any error of a library call, as a sentence.
    public static func librarySentence(_ error: Error) -> String {
        (error as? ServerError)?.librarySentence ?? "\(error)"
    }
}

extension ServerClient {
    /// A video route of the library answered: a missing route or clip is said as such (a `404` elsewhere reads as
    /// "not a Tonalité server").
    private func video(_ request: URLRequest, timeout: TimeInterval = 20) async throws -> Data {
        let (http, data) = try await exchange(request, timeout: timeout)
        if http.statusCode == 404 {
            throw ServerError.refused(status: 404, message: "Your server doesn’t have that: the clip or folder is gone, or the server has no videos.")
        }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return data
    }

    public func videoLibrary(server: URL, token: String) async throws -> ServerVideoLibrary {
        try await decode(video(libraryRequest(server, "video/library", token: token)))
    }

    public func videoList(server: URL, token: String, root: Int, dir: String) async throws -> ServerVideoListing {
        try await decode(video(libraryRequest(server, "video/folders/\(root)/list", token: token, query: ["dir": dir])))
    }

    /// A page of the clips, the latest first: those whose name or tags hold `search`, with each tag in `tags`
    /// (`make`, `model`, `orientation`, `resolution`, `rate`, `length`, `colour`, `year`).
    public func clips(server: URL, token: String, offset: Int = 0, limit: Int = 60, search: String = "", tags: [String: String] = [:]) async throws -> ServerClipPage {
        var query = tags.filter { !$0.value.isEmpty }
        query["offset"] = String(offset)
        query["limit"] = String(limit)
        if !search.isEmpty { query["q"] = search }
        return try await decode(video(libraryRequest(server, "video/clips", token: token, query: query)))
    }

    public func clip(server: URL, token: String, key: String) async throws -> ServerClipState {
        try await decode(video(libraryRequest(server, "video/clips/\(key)", token: token)))
    }

    /// Keeps the clip's edit; answered with what the server kept (made sane: the level in range, a steadying whole).
    public func saveClip(server: URL, token: String, key: String, edit: ServerClipDocument) async throws -> ServerClipDocument {
        var request = libraryRequest(server, "video/clips/\(key)/edit", token: token)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(edit.sent)
        return try await decode(video(request, timeout: 60))
    }

    /// The clip's poster through its edit: JPEG, or Immich's thumbnail (WebP or JPEG) for a clip not edited.
    public func poster(server: URL, token: String, key: String, longEdge: Int = 480) async throws -> Data {
        try await video(libraryRequest(server, "video/clips/\(key)/poster", token: token, query: ["longEdge": String(longEdge)]), timeout: 60)
    }

    /// Where the clip's proxy stands; the first ask starts it. Ask again while it is `queued` or `making`.
    public func askProxy(server: URL, token: String, key: String) async throws -> ServerProxyState {
        var request = libraryRequest(server, "video/clips/\(key)/proxy", token: token)
        request.httpMethod = "POST"
        return try await decode(video(request, timeout: 60))
    }

    /// The request that fetches a ready proxy, for a download: served by ranges, with the bearer header.
    public func proxyFileRequest(server: URL, token: String, key: String) -> URLRequest {
        libraryRequest(server, "video/clips/\(key)/proxy.mp4", token: token)
    }
}
