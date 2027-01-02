// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama's package sent to the server, and what the server makes of it: the phone's side of tonality-editor's
// panoramas (its docs/DEVICES.md, "Panoramas" and "Three ways"; crates/api/src/panoramas.rs and push.rs; its notes
// S-41 and S-45). The web's own is web/src/lib/modules/push/push.ts and Panoramas.svelte, whose types and words
// these are.
//
// The package goes through Send footage's device routes (`push/plan`, then each file in pieces), its record
// `panorama.json` last: the server takes a package for whole once every file its first merge needs is there, and what
// this phone's merge decided (`merge.json`) is not one of them. One this phone merged goes finished where the server
// takes that (`panoramas.finished`, its S-59; the owner, 2026-12-24: "I would send the finished panorama and its seam
// map instead of the original files"): the picture, `merge.json` and the record, and the server files the picture as
// it is. Else its frames go, and the server merges it first as this phone merges it (drawn as `merge.json` decided:
// the same picture). Either is a photo of its library, the master the phone then edits. After that, and once the
// frames are there (`unsent` names those that aren't), the person may ask for two more from the same frames (the owner, 2026-12-23: "Offer a
// choice to the user after they received their render from the server to either have the same, but higher
// resolution, or the server's better render, at the cost of compute that not everyone can afford"): `larger`, this
// phone's merge drawn at the frames' own size, and `server`, the server's own merge, flat wherever this phone's
// is; and, where the server offers it, `cylinder`: its own merge on a cylinder, for less memory (its S-53). Each
// is another photo beside the first, with its own key.
// Plain Foundation, so it builds and tests on Linux.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - What the server says of a package

/// A way the server merges a package (its `tonality_merge::ways::Way`).
public enum PanoramaWay: String, Codable, Sendable, CaseIterable {
    /// The picture this phone made, or would make: the first merge.
    case phone
    /// The same picture, from the frames at their own size.
    case larger
    /// The server's own merge of the same frames: flat, its straight lines straight, wherever this phone's merge is
    /// (the owner, 2026-12-23: "I did choose flat as the default").
    case server
    /// The server's own merge on a cylinder, where `server` draws a wide capture flat: less memory and a smaller
    /// file, lines other than verticals bowing (its S-53; the owner, 2026-12-23: "I would once again give the
    /// option to the user"). The server offers it only where it would be another picture than `server`. In place
    /// of `straight`, which its S-51 had for the same choice the other way round and no build was released with.
    case cylinder

    /// Where it comes on the screen, the web's order (its `shownWays`): the first merge, then the server's own and
    /// the same on a cylinder, then the first drawn larger. The owner, 2026-12-23, of those that can
    /// be asked for: the server's own is the better picture. The server lists them as its `Way::ALL` does, `larger`
    /// before `server`.
    public var shownOrder: Int {
        switch self {
        case .phone: 0
        case .server: 1
        case .cylinder: 2
        case .larger: 3
        }
    }

    /// Its name on the screen, the web's (Panoramas.svelte) but for whose phone it is.
    public var title: String {
        switch self {
        case .phone: "As this phone merges it"
        case .larger: "The same picture, larger"
        case .server: "Your server’s own merge"
        case .cylinder: "Your server’s own merge, on a cylinder"
        }
    }
}

/// When a package is merged on the server: as soon as it is whole, or when asked.
public enum PanoramaMergeWhen: String, Codable, Sendable {
    case arrival, later
}

/// A merge filed in the server's photo folder: where, and the photo's key, by which library mode opens it
/// (`ServerClient.original`, `history`); nil where the server filed it and couldn't read it.
public struct PanoramaFiled: Codable, Equatable, Sendable {
    public let path: String
    public let key: String?

    public init(path: String, key: String?) {
        self.path = path
        self.key = key
    }
}

/// One way of a package, as the server's answer has it (`ways`): where its merge stands, or `offered` with what it
/// would be (`width`, `height`, `times` this phone's) and the memory it `needs`, in bytes, and whether that `fits`
/// what the server has free.
public struct PanoramaWayStanding: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// It can be asked for now.
        case offered
        case queued, merging
        /// Filed: `result`.
        case merged
        /// It failed (`error`), or was given up; either can be asked for again.
        case failed, cancelled
    }

    public let way: PanoramaWay
    public let state: State
    public let progress: Double?
    public let stage: String?
    public let error: String?
    public let result: PanoramaFiled?
    public let width: Int?
    public let height: Int?
    public let times: Double?
    public let needs: Int64?
    public let fits: Bool?

    public var id: PanoramaWay { way }
    /// Queued or merging: it can be stopped.
    public var underWay: Bool { state == .queued || state == .merging }
    /// It can be asked for: on offer, or failed or given up before.
    public var canBeAsked: Bool { state == .offered || state == .failed || state == .cancelled }

    public init(way: PanoramaWay, state: State, progress: Double? = nil, stage: String? = nil, error: String? = nil,
                result: PanoramaFiled? = nil, width: Int? = nil, height: Int? = nil, times: Double? = nil,
                needs: Int64? = nil, fits: Bool? = nil) {
        (self.way, self.state, self.progress, self.stage, self.error) = (way, state, progress, stage, error)
        (self.result, self.width, self.height, self.times, self.needs, self.fits) = (result, width, height, times, needs, fits)
    }
}

/// A panorama's package on the server (`GET /api/device/library/panoramas/{id}`; its `panoramas::view`).
public struct PanoramaPackage: Decodable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Files of it are still to come (`missing`).
        case receiving
        /// Whole, not merged.
        case ready
        case queued, merging
        /// Its first merge is filed (`result`).
        case merged
        case failed, cancelled
    }

    public struct File: Codable, Equatable, Sendable {
        public let name: String
        public let size: Int64
    }

    /// The package's folder name, `pano-…`.
    public let id: String
    public let merge: PanoramaMergeWhen
    /// Where the package stands, and its first merge.
    public let state: State
    public let day: String
    public let missing: [String]
    public let files: [File]
    public let progress: Double
    public let stage: String?
    public let error: String?
    /// The first merge, filed.
    public let result: PanoramaFiled?
    /// Every merge of it asked for, and, in a single package's answer, the ways on offer. Empty from a server older
    /// than its S-45, and while files are still to come. A way this phone doesn't know is left out.
    public let ways: [PanoramaWayStanding]
    /// The memory the server has free now, in bytes, where it says.
    public let memoryFree: Int64?
    /// This phone's own merge came with it, and is its first merge (its S-59).
    public let finished: Bool
    /// The files a merge there would need that were not sent: while there are any, no further way is on offer.
    public let unsent: [String]

    enum CodingKeys: String, CodingKey {
        case id, merge, state, day, missing, files, progress, stage, error, result, ways, memoryFree, finished, unsent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        merge = try c.decodeIfPresent(PanoramaMergeWhen.self, forKey: .merge) ?? .arrival
        state = try c.decode(State.self, forKey: .state)
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        missing = try c.decodeIfPresent([String].self, forKey: .missing) ?? []
        files = try c.decodeIfPresent([File].self, forKey: .files) ?? []
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        stage = try c.decodeIfPresent(String.self, forKey: .stage)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        result = try c.decodeIfPresent(PanoramaFiled.self, forKey: .result)
        ways = (try c.decodeIfPresent([Known<PanoramaWayStanding>].self, forKey: .ways) ?? []).compactMap(\.value)
        memoryFree = try c.decodeIfPresent(Int64.self, forKey: .memoryFree)
        finished = try c.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        unsent = try c.decodeIfPresent([String].self, forKey: .unsent) ?? []
    }

    /// The way `way` as the server says it, if it does.
    public func standing(_ way: PanoramaWay) -> PanoramaWayStanding? { ways.first { $0.way == way } }
    /// The ways in the order the screen shows them (`PanoramaWay.shownOrder`).
    public var shownWays: [PanoramaWayStanding] { ways.sorted { $0.way.shownOrder < $1.way.shownOrder } }
    /// A merge of it is queued or merging, any way: worth asking about again in a moment.
    public var underWay: Bool { state == .queued || state == .merging || ways.contains(where: \.underWay) }
    /// The frames it holds: a direction's is `001-main.dng`; its burst's kept frames, `001-main-b01.dng`, are not
    /// counted.
    public var frames: Int {
        files.count { f in
            let parts = f.name.split(separator: "-")
            return parts.count == 2 && f.name.lowercased().hasSuffix(".dng") && parts[0].allSatisfy(\.isNumber)
        }
    }
}

/// A value read if it reads, else nothing: one entry of a list a newer server may have added a kind to.
private struct Known<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension Capabilities {
    /// What the server does with a panorama's package (`panoramas`; its S-41 and S-45).
    public struct Panoramas: Codable, Equatable, Sendable {
        /// A package is taken through `push/plan` and `push/uploads`.
        public let receive: Bool
        /// Its worker merges it.
        public let merge: Bool
        /// The ways it can, by name; missing on a server older than its S-45, which merges the first way alone.
        public let ways: [String]?
        /// This phone's own merge is taken in place of the frames, and a burst's kept frames are not waited for (its
        /// S-59); missing on a server before that, which waits for every file the record names.
        public let finished: Bool?

        public init(receive: Bool, merge: Bool, ways: [String]? = nil, finished: Bool? = nil) {
            (self.receive, self.merge, self.ways, self.finished) = (receive, merge, ways, finished)
        }

        /// The ways this phone knows among the server's: the first where it merges and names none.
        public var known: [PanoramaWay] {
            guard merge else { return [] }
            guard let ways else { return [.phone] }
            return ways.compactMap(PanoramaWay.init(rawValue:))
        }
    }
}

// MARK: - The words

/// What the screen says of a package's ways: the web's sentences (Panoramas.svelte), kept here so that they are the
/// same wherever the app says them, and tested.
public enum PanoramaWords {
    /// "12,828": a count as the web writes it.
    public static func count(_ n: Int) -> String {
        var digits = String(abs(n)), out = ""
        while digits.count > 3 {
            out = "," + digits.suffix(3) + out
            digits = String(digits.dropLast(3))
        }
        return (n < 0 ? "-" : "") + digits + out
    }

    /// "12,828 × 8,260", or nothing where the size isn't known.
    public static func size(_ w: PanoramaWayStanding) -> String {
        guard let width = w.width, let height = w.height, width > 0, height > 0 else { return "" }
        return "\(count(width)) × \(count(height))"
    }

    /// Bytes as a person reads them, as the web's `size`: "4.9 GB", "14 GB", "310 MB".
    public static func bytes(_ n: Int64) -> String {
        let v = Double(n)
        if v < 1e6 { return "\(max(1, Int((v / 1e3).rounded()))) KB" }
        if v < 1e9 { return String(format: v < 1e7 ? "%.1f MB" : "%.0f MB", v / 1e6) }
        return String(format: v < 1e10 ? "%.1f GB" : "%.0f GB", v / 1e9)
    }

    /// "1 frame", "12 frames".
    public static func frames(_ n: Int) -> String { "\(count(n)) \(n == 1 ? "frame" : "frames")" }

    /// A panorama on this phone: its frames, whether it is merged here, `there` where the server has it already, and
    /// what goes of one merged here: its picture, `finished` where the server takes it, else its frames.
    public static func here(frames n: Int, merged: Bool, there: Bool, finished: Bool) -> String {
        guard merged else { return "\(frames(n)) · not merged on this phone yet" + (there ? " · on your server" : "") }
        return "\(frames(n)) · merged on this phone: \(finished ? "the merged picture is sent, not its frames" : "its frames are sent, and your server draws the same picture from them")"
    }

    /// The button that sends one, with what goes: "Send to your server · 166 MB".
    public static func send(_ bytes: Int64) -> String { bytes > 0 ? "Send to your server · \(self.bytes(bytes))" : "Send to your server" }

    /// Of one the server has finished that this phone drew smaller than its frames allow: the button that sends them,
    /// and why, `times` larger a side.
    public static func sendFrames(_ bytes: Int64) -> String { bytes > 0 ? "Send its frames · \(self.bytes(bytes))" : "Send its frames" }
    public static func whyFrames(_ times: Double) -> String {
        "This phone drew it smaller than its frames allow, for its memory. With them, your server can draw it "
            + String(format: "%.2f times the size.", times)
    }

    /// What a way is, or would be, in a sentence. `memoryFree`: the package's, said with what the server's own
    /// merge needs.
    public static func about(_ w: PanoramaWayStanding, memoryFree: Int64? = nil) -> String {
        let made = w.state == .merged
        let memory = w.needs.map { "about \(bytes($0)) of memory" }
        let times = w.times.map { String(format: "%.2f times the size", $0) }
        switch w.way {
        case .phone:
            return made ? size(w) : [size(w), memory.map { "\($0) to merge" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case .larger:
            if made { return [size(w), times ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }
            var s = "The same merge drawn from the frames at their own size"
            if !size(w).isEmpty { s += ": \(size(w))" }
            if let times { s += ", \(times)" }
            s += "."
            if let memory { s += " It takes \(memory) on your server." }
            return s
        case .server:
            if made { return size(w) }
            var s = "The same frames matched again by your server, its seams cut around what moved and blended "
                + "across: another picture, to compare with this phone’s. "
                + "It takes several times the memory and the time"
            if let memory {
                s += ": \(memory)"
                if let memoryFree { s += "; \(bytes(memoryFree)) is free now" }
            }
            return s + "."
        case .cylinder:
            if made { return size(w) }
            var s = "Your server’s own merge on a cylinder: it takes less memory and its picture is a smaller file, "
                + "but lines other than verticals bow toward the picture’s edges, where the merge above keeps them "
                + "straight"
            if let memory {
                s += ". It takes \(memory)"
                if let memoryFree { s += "; \(bytes(memoryFree)) is free now" }
            }
            return s + "."
        }
    }

    /// Said under a way whose memory may not be free: a caution, the server deciding when it is asked.
    public static let mayNotFit = "Your server may not have the memory for it now. It says so before it starts, and nothing is lost."

    /// Where a way's merge is, while it is under way: "Waiting its turn", "Blending · 40 %".
    public static func standing(_ w: PanoramaWayStanding) -> String {
        if w.state == .queued { return "Waiting its turn" }
        return "\(w.stage ?? "Merging") · \(Int(((w.progress ?? 0) * 100).rounded(.down))) %"
    }

    /// The button that asks for a way.
    public static func ask(_ w: PanoramaWayStanding) -> String {
        w.state == .failed ? "Try again" : w.way == .phone ? "Merge it" : "Make it"
    }
}

// MARK: - Sending a package

/// One file of what is sent: its path inside it (a folder above the package first: `Shots/pano-…/001-main.dng`),
/// its size, when it was last changed (milliseconds since 1970) and that day here (`yyyy-mm-dd`).
public struct PushFile: Equatable, Sendable {
    public let path: String
    public let size: Int64
    public let modified: Int64
    public let day: String

    public init(path: String, size: Int64, modified: Int64, day: String) {
        (self.path, self.size, self.modified, self.day) = (path, size, modified, day)
    }
}

/// The server's plan for what is sent (`POST /api/device/push/plan`): what each file is and whether it is to be
/// sent, is there already, or is refused and why.
public struct PushPlan: Decodable, Equatable, Sendable {
    public struct File: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Sendable {
            case send, here, refused, unreadable, skipped
        }

        public let path: String
        public let size: Int64
        public let name: String
        public let kind: String
        public let state: State
        public let package: String?
        public let why: String?
        // A folder's plan (SendFolder.swift) reads these too.
        /// To be sent unless the person says otherwise; false, offered.
        public let ticked: Bool?
        /// `photos`, `videos`, `immich` or `panoramas`, the folder by the name the server gives it, and the file's place in it.
        public let to: String?
        public let folder: String?
        public let dest: String?
        /// The photo or clip a sidecar goes with.
        public let of: String?
        public let day: String?
        public let take: String?
    }

    /// The room the videos folder has, in bytes.
    public struct Space: Decodable, Equatable, Sendable {
        public let free: Int64
    }

    /// Names the plan for its uploads; it is kept a day, and until the server restarts.
    public let plan: String
    public let files: [File]
    /// The size of the pieces a file is sent in, in bytes.
    public let piece: Int64
    public let space: Space?

    enum CodingKeys: String, CodingKey { case plan, files, piece, space }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan = try c.decode(String.self, forKey: .plan)
        files = try c.decode([File].self, forKey: .files)
        piece = try c.decode(Int64.self, forKey: .piece)
        // Said beside the plan, and never a reason to fail it.
        space = (try? c.decodeIfPresent(Space.self, forKey: .space)) ?? nil
    }
}

/// Where an upload of a plan stands, as each request about it answers. The last piece of a panorama's file answers
/// `panorama`, its package as it then stands.
public struct PushStanding: Decodable, Equatable, Sendable {
    /// Missing for a file that is there already (`here`).
    public let id: String?
    public let offset: Int64
    public let size: Int64
    public let done: Bool
    public let here: Bool?
    /// Where it was filed, relative to its folder, once done.
    public let path: String?
    public let panorama: PanoramaPackage?
}

public enum PanoramaSendError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The server will not take a file of the package: its own sentence.
    case refused(file: String, why: String)
    /// A file the package names isn't in its folder.
    case missing(String)
    /// The plan went (the server restarted, or a day passed) more than once while sending.
    case planGone

    public var description: String {
        switch self {
        case let .refused(file, why): "\(file): \(why)"
        case let .missing(file): "\(file) is no longer on this phone."
        case .planGone: "Your server lost track of what was being sent. Send it again: what arrived is kept."
        }
    }
}

/// What happens while a package goes: which file, how much of the whole has arrived.
public struct PanoramaSendProgress: Equatable, Sendable {
    public let file: String
    /// Bytes of the whole package the server has, and the whole.
    public let sent: Int64
    public let total: Int64

    public init(file: String, sent: Int64, total: Int64) {
        (self.file, self.sent, self.total) = (file, sent, total)
    }

    /// The share that has arrived, 0 to 1.
    public var share: Double { total > 0 ? min(1, Double(sent) / Double(total)) : 0 }
}

extension ServerClient {
    static let recordName = "panorama.json"

    /// The order a package's files go in: as given, its record last. The server takes a package for whole (and
    /// merges it, on arrival) once every file its record names is there; what this phone's merge decided is not one
    /// of them, and must be there first, or the server decides for itself instead of drawing what was decided.
    public static func sendingOrder(_ names: [String]) -> [String] {
        names.filter { $0 != recordName } + names.filter { $0 == recordName }
    }

    /// The files of a package as the plan lists them: `Shots/<package>/<name>`, with each file's size, time and day.
    public static func pushFiles(folder: URL, names: [String], timeZone: TimeZone = .current) throws -> [PushFile] {
        let package = folder.lastPathComponent
        // The day in the package's name, which a move to a drive does not change; else its files'.
        let taken = package.firstMatch(of: /(?:^|\D)(\d{8})-\d{6}(?!\d)/).flatMap { FootagePath.day(stamp: $0.output.1) }
        return try names.map { name in
            let url = folder.appendingPathComponent(name)
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (a[.size] as? NSNumber)?.int64Value else { throw PanoramaSendError.missing(name) }
            let changed = (a[.modificationDate] as? Date) ?? Date()
            return PushFile(path: "Shots/\(package)/\(name)", size: size,
                            modified: Int64((changed.timeIntervalSince1970 * 1000).rounded()),
                            day: taken ?? FootagePath.day(of: changed, timeZone: timeZone))
        }
    }

    /// `POST /api/device/push/plan`: what the server would do with these files.
    public func planPush(server: URL, token: String, files: [PushFile], panoramaMerge: PanoramaMergeWhen = .arrival) async throws -> PushPlan {
        var request = authorized(server, "push/plan", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.planBody(files: files, panoramaMerge: panoramaMerge)
        return try decode(await send(request))
    }

    /// The plan's request, as the phone sends it (`contract/phone/push-plan-panorama.json`).
    static func planBody(files: [PushFile], panoramaMerge: PanoramaMergeWhen) throws -> Data {
        let listed: [[String: Any]] = files.map { ["path": $0.path, "size": $0.size, "modified": $0.modified, "day": $0.day] }
        return try JSONSerialization.data(withJSONObject: ["files": listed, "panoramaMerge": panoramaMerge.rawValue],
                                          options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    }

    /// `POST /api/device/push/uploads`: a file of the plan about to be sent; how much of it is there already. Nil
    /// when the plan is no longer there (the server's `404`): it is made again. `sha256`: what the server checks the whole
    /// file against before it files it. `merge`: when a panorama's package is merged, where that is not the plan's own.
    func startPush(server: URL, token: String, plan: String, path: String, sha256: String? = nil,
                   merge: PanoramaMergeWhen? = nil) async throws -> PushStanding? {
        var request = authorized(server, "push/uploads", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["plan": plan, "path": path]
        body["sha256"] = sha256
        body["panoramaMerge"] = merge?.rawValue
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (http, data) = try await exchange(request)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// One piece at `offset`: `PATCH /api/device/push/uploads/{id}`. The answer is where the file stands: further on,
    /// or where the server says it is when the offset was wrong (its `409`). Nil when the upload is no longer there.
    func sendPushPiece(server: URL, token: String, id: String, offset: Int64, data piece: Data) async throws -> PushStanding? {
        var request = authorized(server, "push/uploads/\(id)", token: token)
        request.httpMethod = "PATCH"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(offset), forHTTPHeaderField: "Upload-Offset")
        request.httpBody = piece
        let (http, data) = try await exchange(request, timeout: 300)
        if http.statusCode == 404 { return nil }
        if http.statusCode == 409, let s = try? JSONDecoder().decode(PushStanding.self, from: data) { return s }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// Sends the package in `folder` (named `pano-…`), the files `names` of it (Still's `Panorama.finished(in:)`,
    /// `frames(in:)` or, for a server before its S-59, `files(in:)`), to be merged `when`: planned, then each file in pieces from
    /// where the server has it, the record last. What is there already is not sent again, so sending again carries
    /// on. Answers the package as the server then has it. `progress` is told on the caller's isolation.
    public func sendPanorama(folder: URL, names: [String], merge when: PanoramaMergeWhen = .arrival,
                             server: URL, token: String, isolation: isolated (any Actor)? = #isolation,
                             _ progress: (PanoramaSendProgress) -> Void = { _ in }) async throws -> PanoramaPackage {
        let package = folder.lastPathComponent
        if let last = try await push(folder: folder, order: Self.sendingOrder(names), merge: when, server: server, token: token, progress), last.id == package { return last }
        return try await panorama(server: server, token: token, id: package)
    }

    /// Sends photos taken with the app, the files `names` of the shot in `folder` (`low-light-…`, `burst-…`, `shot-…`), to be filed
    /// among the server's photos by the day they were taken, as Send footage files a photo (docs/VIDEO.md there: `Shots/<shot>/<name>` is a
    /// photo of the phone's library). In pieces, from where the server has each; what is there already is not sent again, and
    /// nothing there is replaced.
    public func sendShot(folder: URL, names: [String], server: URL, token: String, isolation: isolated (any Actor)? = #isolation,
                         _ progress: (PanoramaSendProgress) -> Void = { _ in }) async throws {
        _ = try await push(folder: folder, order: names, merge: .later, server: server, token: token, progress)
    }

    /// The files `order` of `folder`, one after the other, each planned by the server first. The last panorama's package a file
    /// of it answered.
    private func push(folder: URL, order: [String], merge when: PanoramaMergeWhen, server: URL, token: String, isolation: isolated (any Actor)? = #isolation,
                      _ progress: (PanoramaSendProgress) -> Void) async throws -> PanoramaPackage? {
        let files = try Self.pushFiles(folder: folder, names: order)
        let total = files.reduce(0) { $0 + $1.size }
        var plan = try await planPush(server: server, token: token, files: files, panoramaMerge: when)
        var replanned = 0
        var arrived: Int64 = 0
        var last: PanoramaPackage?
        for (name, file) in zip(order, files) {
            guard let planned = plan.files.first(where: { $0.path == file.path }) else {
                throw PanoramaSendError.refused(file: name, why: "Your server left it out of its plan.")
            }
            switch planned.state {
            case .here:
                arrived += file.size
                progress(PanoramaSendProgress(file: name, sent: arrived, total: total))
                continue
            case .refused, .unreadable, .skipped:
                throw PanoramaSendError.refused(file: name, why: planned.why ?? "Your server will not take it.")
            case .send:
                break
            }
            var standing: PushStanding?
            while standing?.done != true {
                try Task.checkCancellation()
                if standing == nil {
                    standing = try await startPush(server: server, token: token, plan: plan.plan, path: file.path)
                    if standing == nil {
                        // The plan went: made again, once, and this file started from what the server has.
                        guard replanned < 2 else { throw PanoramaSendError.planGone }
                        replanned += 1
                        plan = try await planPush(server: server, token: token, files: files, panoramaMerge: when)
                        continue
                    }
                }
                guard let at = standing, !at.done, let id = at.id else { break }
                progress(PanoramaSendProgress(file: name, sent: arrived + at.offset, total: total))
                let data = try Self.read(folder.appendingPathComponent(name), at: at.offset, count: max(1 << 20, Int(plan.piece)))
                guard !data.isEmpty else { throw PanoramaSendError.missing(name) }
                // An upload the server no longer has is started again, from what it kept.
                standing = try await sendPushPiece(server: server, token: token, id: id, offset: at.offset, data: data)
            }
            arrived += file.size
            progress(PanoramaSendProgress(file: name, sent: arrived, total: total))
            if let p = standing?.panorama { last = p }
        }
        return last
    }

    // MARK: Following it

    /// A panorama route's answer: the server's sentence where it refuses, a `404` its own too ("No such panorama.").
    private func panoramaAnswer(_ request: URLRequest) async throws -> Data {
        let (http, data) = try await exchange(request)
        guard (200..<300).contains(http.statusCode) else {
            let text = String(decoding: data.prefix(500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let sentence = !text.isEmpty && !text.hasPrefix("<") && !text.hasPrefix("{")
            throw ServerError.refused(status: http.statusCode, message: sentence ? text : "Your server answered \(http.statusCode).")
        }
        return data
    }

    /// `GET /api/device/library/panoramas`: the packages this phone or its person sent, newest first; of each, the
    /// ways asked for so far (the ways on offer are in a single package's answer).
    public func panoramas(server: URL, token: String) async throws -> [PanoramaPackage] {
        struct Answer: Decodable { let panoramas: [PanoramaPackage] }
        let answer: Answer = try decode(await panoramaAnswer(libraryRequest(server, "panoramas", token: token)))
        return answer.panoramas
    }

    /// `GET /api/device/library/panoramas/{id}`: one package, with the ways on offer and what each needs.
    public func panorama(server: URL, token: String, id: String) async throws -> PanoramaPackage {
        try decode(await panoramaAnswer(libraryRequest(server, "panoramas/\(id)", token: token)))
    }

    /// The body that asks for a way (`contract/phone/panorama-merge-way.json`).
    static func wayBody(_ way: PanoramaWay) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["way": way.rawValue], options: [.sortedKeys, .prettyPrinted])
    }

    /// `POST /api/device/library/panoramas/{id}/merge { way }`: merge it now (`phone`, the first merge), or make
    /// another picture of it once the first is filed. The package, that way queued. The server's sentence where it
    /// can't (`ServerError.refused`): files still to come, merged that way already, nothing larger to make.
    public func mergePanorama(server: URL, token: String, id: String, way: PanoramaWay) async throws -> PanoramaPackage {
        var request = libraryRequest(server, "panoramas/\(id)/merge", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.wayBody(way)
        return try decode(await panoramaAnswer(request))
    }

    /// `DELETE /api/device/library/panoramas/{id}/merge?way=`: one way's merge given up. The package.
    public func stopPanoramaMerge(server: URL, token: String, id: String, way: PanoramaWay) async throws -> PanoramaPackage {
        var request = libraryRequest(server, "panoramas/\(id)/merge", token: token, query: ["way": way.rawValue])
        request.httpMethod = "DELETE"
        return try decode(await panoramaAnswer(request))
    }
}
