// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's side of the server's footage intake (Footage.swift), against a stand-in that keeps the rules of
// tonality-editor's crates/api/src/footage.rs: pieces appended at `Upload-Offset` (else a 409 with where the file
// stands), the whole file checked against its SHA-256 (else a 422), then filed at `<yyyy>/<yyyy-mm-dd>/<take>/<name>`.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Server
import Testing

private let token = "t1"
private let server = URL(string: "https://photos.example.com")!

// MARK: - The stand-in server

/// How many requests the stand-in had been made, each time it is noted.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var noted: [Int] = []
    var counts: [Int] { lock.withLock { noted } }
    func note() {
        let now = FootageServer.lock.withLock { FootageServer.requests.count }
        lock.withLock { noted.append(now) }
    }
}

/// What a queue says for the app's diary.
private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    var lines: [String] { lock.withLock { kept } }
    func note(_ line: String) { lock.withLock { kept.append(line) } }
    /// The lines without their times, which vary.
    var timeless: [String] { lines.map { $0.replacingOccurrences(of: "[0-9]+ s$", with: "N s", options: .regularExpression) } }
}

final class FootageServer: URLProtocol, @unchecked Sendable {
    struct Upload {
        var day: String, take: String, name: String, size: Int, sha256: String, data = Data()
        var path: String { "\(day.prefix(4))/\(day)/\(take)/\(name)" }
    }
    nonisolated(unsafe) static var uploads: [String: Upload] = [:]
    nonisolated(unsafe) static var filed: [String: Data] = [:]
    nonisolated(unsafe) static var piece = 1 << 20
    /// The next n pieces fail as a lost connection would, after the server has taken half of each.
    nonisolated(unsafe) static var dropPieces: Set<Int> = []
    /// The next whole file is damaged on arrival.
    nonisolated(unsafe) static var damageNext = false
    nonisolated(unsafe) static var requests: [String] = []
    nonisolated(unsafe) static var bytesReceived = 0
    /// Footage in Immich: an imported video arrived whole is handed to the person's Immich rather than filed.
    nonisolated(unsafe) static var immichOn = false
    /// What the person's Immich holds, by whole SHA-1: its asset.
    nonisolated(unsafe) static var immichHeld: [String: String] = [:]
    /// Uploads handed to Immich, by id: the file, and whether Immich has it yet (it has once asked about).
    nonisolated(unsafe) static var handed: [String: (data: Data, sent: Bool)] = [:]
    static let lock = NSLock()

    static func session() -> URLSession {
        lock.withLock {
            (uploads, filed, piece, dropPieces, damageNext, requests, bytesReceived) = ([:], [:], 1 << 20, [], false, [], 0)
            (immichOn, immichHeld, handed) = (false, [:], [:])
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FootageServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        let method = request.httpMethod ?? "GET"
        let url = request.url!
        let offset = request.value(forHTTPHeaderField: "Upload-Offset")
        let answer: (Int, [String: String], Data)? = Self.lock.withLock {
            Self.requests.append("\(method) \(url.path)")
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" else { return (401, [:], Data("Unknown device.".utf8)) }
            switch (method, url.path) {
            case ("POST", "/api/device/footage/uploads"):
                return Self.start(body)
            case ("PATCH", let p) where p.hasPrefix("/api/device/footage/uploads/"):
                return Self.append(String(p.dropFirst("/api/device/footage/uploads/".count)), offset, body)
            case ("GET", let p) where p.hasPrefix("/api/device/footage/uploads/"):
                return Self.status(String(p.dropFirst("/api/device/footage/uploads/".count)))
            case ("POST", "/api/device/footage/immich/check"):
                guard Self.immichOn else { return (404, [:], Data("This server doesn't send footage to Immich (Settings → Devices).".utf8)) }
                let sha1 = (try! JSONSerialization.jsonObject(with: body) as! [String: Any])["sha1"] as! [String]
                let results = sha1.map { ["sha1": $0, "asset": Self.immichHeld[$0] as Any? ?? NSNull()] as [String: Any] }
                return Self.json(200, ["results": results])
            case ("GET", "/api/device/footage/take"):
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                let day = q.first { $0.name == "day" }!.value!, take = q.first { $0.name == "take" }!.value!
                let prefix = "\(day.prefix(4))/\(day)/\(take)/"
                let files = Self.filed.filter { $0.key.hasPrefix(prefix) }
                    .map { ["name": String($0.key.dropFirst(prefix.count)), "size": $0.value.count] as [String: Any] }
                return (200, [:], try! JSONSerialization.data(withJSONObject: ["day": day, "take": take, "files": files]))
            default:
                return (404, [:], Data("Not found".utf8))
            }
        }
        guard let (status, headers, data) = answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func json(_ status: Int, _ v: [String: Any]) -> (Int, [String: String], Data) {
        (status, [:], try! JSONSerialization.data(withJSONObject: v))
    }

    private static func standing(_ u: Upload, id: String, extra: [String: Any] = [:]) -> [String: Any] {
        var v: [String: Any] = ["id": id, "offset": u.data.count, "size": u.size, "done": u.data.count == u.size]
        v.merge(extra) { $1 }
        return v
    }

    private static func start(_ body: Data) -> (Int, [String: String], Data) {
        let n = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
        let (take, day, name, sha) = (n["take"] as! String, n["day"] as! String, n["name"] as! String, n["sha256"] as! String)
        let size = (n["size"] as! NSNumber).intValue
        guard FootagePath.isTake(take), FootagePath.isDay(day), FootagePath.isName(name), sha.count == 64 else {
            return (400, [:], Data("Bad take, name, day or SHA-256.".utf8))
        }
        let id = SHA256Hasher.hex(Data("\(day)\n\(take)\n\(name)\n\(sha)".utf8)).prefix(32).description
        var u = Upload(day: day, take: take, name: name, size: size, sha256: sha)
        if let have = filed[u.path] {
            guard have.count == size else { return (409, [:], Data("A different file is already filed under that take and name.".utf8)) }
            u.data = have
            return json(200, standing(u, id: id, extra: ["path": u.path]))
        }
        if let h = handed[id] { return json(200, ["id": id, "offset": size, "size": size, "done": true, "immich": immich(h)]) }
        if let existing = uploads[id] { return json(200, standing(existing, id: id, extra: ["piece": piece])) }
        uploads[id] = u
        return json(201, standing(u, id: id, extra: ["piece": piece]))
    }

    private static func append(_ id: String, _ offset: String?, _ body: Data) -> (Int, [String: String], Data)? {
        guard var u = uploads[id] else { return (404, [:], Data("No such upload.".utf8)) }
        let at = Int(offset ?? "") ?? -1
        if at != u.data.count { return (409, ["Upload-Offset": "\(u.data.count)"], try! JSONSerialization.data(withJSONObject: standing(u, id: id))) }
        let n = requests.filter { $0.hasPrefix("PATCH") }.count
        if dropPieces.contains(n) {
            // Half of it arrived before the connection went.
            u.data.append(body.prefix(body.count / 2))
            bytesReceived += body.count / 2
            uploads[id] = u
            return nil
        }
        u.data.append(body)
        bytesReceived += body.count
        guard u.data.count == u.size else {
            uploads[id] = u
            return json(200, standing(u, id: id))
        }
        uploads[id] = nil
        if damageNext || SHA256Hasher.hex(u.data) != u.sha256 {
            damageNext = false
            return (422, [:], Data("The file did not match its SHA-256 and was thrown away: send it again.".utf8))
        }
        if immichOn, u.take == "imported" || u.take.hasPrefix("imported/") {
            handed[id] = (u.data, false)
            return json(200, standing(u, id: id, extra: ["immich": immich(handed[id]!)]))
        }
        filed[u.path] = u.data
        return json(200, standing(u, id: id, extra: ["path": u.path]))
    }

    /// `GET /api/device/footage/uploads/{id}`: an upload handed to Immich is there once asked about.
    private static func status(_ id: String) -> (Int, [String: String], Data) {
        if var h = handed[id] {
            h.sent = true
            handed[id] = h
            return json(200, ["id": id, "offset": h.data.count, "size": h.data.count, "done": true, "immich": immich(h)])
        }
        guard let u = uploads[id] else { return (404, [:], Data("No such upload.".utf8)) }
        return json(200, standing(u, id: id))
    }

    private static func immich(_ h: (data: Data, sent: Bool)) -> [String: Any] {
        guard h.sent else { return ["state": "sending", "asset": NSNull(), "key": NSNull(), "message": NSNull()] }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("handed-\(UUID().uuidString)")
        try! h.data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return ["state": "sent", "asset": "asset-1", "key": try! ClipKey.of(file: file), "message": NSNull()]
    }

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

// MARK: - A take on disk

private struct TakeOnDisk {
    let root: URL
    let folder: URL
    let movie: Data

    init(movieBytes: Int = 2_621_440 + 123, legacy: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("footage-\(UUID().uuidString)")
        folder = root.appendingPathComponent("run-20261213-101530-camera-30-mosaic/take-01")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var bytes = [UInt8](repeating: 0, count: movieBytes)
        var x: UInt32 = 2463534242
        for i in bytes.indices { x ^= x << 13; x ^= x >> 17; x ^= x << 5; bytes[i] = UInt8(truncatingIfNeeded: x) }
        movie = Data(bytes)
        let layout = legacy ? #"{"version":4}"# : #"{"version":4,"movie":"20261213-101530.mosaic"}"#
        try Data(layout.utf8).write(to: folder.appendingPathComponent("mosaic.json"))
        try movie.write(to: folder.appendingPathComponent(legacy ? "mosaic.mov" : "20261213-101530.mosaic"))
        try Data(#"{"frames":90}"#.utf8).write(to: folder.appendingPathComponent("stats.json"))
        try Data(#"{"fps":30}"#.utf8).write(to: folder.appendingPathComponent("settings.json"))
        try Data("the phone's own develop".utf8).write(to: folder.appendingPathComponent("developed.mov"))
    }

    var state: URL { root.appendingPathComponent("footage-queue.json") }
}

/// A video brought in from Photos or Files, kept as the app keeps it: `Videos/<name>` under its Documents.
private struct ImportedOnDisk {
    let root: URL
    let key: String
    let movie: Data

    init(name: String = "My vidéo.mov", bytes: Int = 2_621_440 + 77, seed: UInt32 = 88172645) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("imported-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Videos"), withIntermediateDirectories: true)
        key = "Videos/\(name)"
        var b = [UInt8](repeating: 0, count: bytes)
        var x = seed
        for i in b.indices { x ^= x << 13; x ^= x >> 17; x ^= x << 5; b[i] = UInt8(truncatingIfNeeded: x) }
        movie = Data(b)
        try movie.write(to: url)
    }

    var url: URL { root.appendingPathComponent(key) }
    var state: URL { root.appendingPathComponent("imported-queue.json") }
}

// MARK: - Tests

@Test func namesTakesAndDaysFollowTheServersRules() {
    #expect(FootagePath.isName("20261213-101530.mosaic"))
    #expect(FootagePath.isName("take-01"))
    #expect(!FootagePath.isName(".incoming"))
    #expect(!FootagePath.isName("a b"))
    #expect(!FootagePath.isName("é"))
    #expect(!FootagePath.isName(String(repeating: "a", count: 101)))
    #expect(FootagePath.isTake("run-20261212-114726-camera-60-mosaic-400/take-01"))
    #expect(!FootagePath.isTake("run/../etc"))
    #expect(!FootagePath.isTake("/abs"))
    #expect(!FootagePath.isTake("a/b/c/d/e"))
    #expect(FootagePath.isDay("2026-12-12"))
    #expect(!FootagePath.isDay("2026-02-30"))
    #expect(!FootagePath.isDay("20261212"))
    #expect(FootagePath.cleaned("run 1 (été)") == "run-1---t--")
    #expect(FootagePath.cleaned("..hidden") == "hidden")
    #expect(FootagePath.defaultPath(day: "2026-12-13", take: "run/take-01", name: "a.mosaic") == "2026/2026-12-13/run/take-01/a.mosaic")
}

@Test func aTakeIsItsFolderItsDayAndTheFilesThatGo() throws {
    let t = try TakeOnDisk(movieBytes: 10)
    let take = try #require(FootageTake(folder: t.folder, root: t.root))
    #expect(take.take == "run-20261213-101530-camera-30-mosaic/take-01")
    #expect(take.day == "2026-12-13")
    // The layout first, then the mosaic, then what the editor needs; never the phone's own develop.
    #expect(take.files == ["mosaic.json", "20261213-101530.mosaic", "stats.json", "settings.json"])

    let legacy = try TakeOnDisk(movieBytes: 10, legacy: true)
    let old = try #require(FootageTake(folder: legacy.folder, root: legacy.root, timeZone: .current))
    #expect(old.files.prefix(2) == ["mosaic.json", "mosaic.mov"])
    #expect(FootagePath.isDay(old.day))

    #expect(FootageTake(folder: t.root, root: t.root) == nil)
}

@Test func sha256AsTheServerWritesIt() throws {
    #expect(SHA256Hasher.hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(SHA256Hasher.hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    var plain = PlainSHA256()
    plain.update(Data("abc".utf8))
    #expect(plain.finish().map { String(format: "%02x", $0) }.joined() == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    // Fed in uneven pieces, across block boundaries, the two agree.
    let t = try TakeOnDisk(movieBytes: 200_003)
    var pieces = PlainSHA256()
    var at = 0
    for n in [1, 63, 64, 65, 1000, 4096] + Array(repeating: 9973, count: 30) where at < t.movie.count {
        pieces.update(t.movie.subdata(in: at..<min(at + n, t.movie.count)))
        at += n
    }
    if at < t.movie.count { pieces.update(t.movie.subdata(in: at..<t.movie.count)) }
    let file = try SHA256Hasher.hex(file: t.folder.appendingPathComponent("20261213-101530.mosaic"))
    #expect(pieces.finish().map { String(format: "%02x", $0) }.joined() == file)
}

@Test func capabilitiesSayWhetherTheServerTakesFootage() throws {
    let with = try JSONDecoder().decode(Capabilities.self, from: Data(#"""
    {"server":"tonality","version":"0.1.3","modules":["devices"],
     "device":{"id":"d1","name":"iPhone","grants":["helper"]},
     "limits":{"upload":536870912,"device":8589934592,"keepDays":7},
     "footage":{"videos":true,"limit":274877906944,"piece":67108864,
                "space":{"free":500000000000,"quota":100000000000,"used":25000000000,"left":75000000000}}}
    """#.utf8))
    #expect(with.takesFootage)
    #expect(with.footage?.limit == 256 << 30 && with.footage?.piece == 64 << 20)
    #expect(with.footageLeft == 75_000_000_000 && with.footage?.space?.quota == 100_000_000_000)
    let without = try JSONDecoder().decode(Capabilities.self, from: Data(#"""
    {"server":"tonality","version":"0.1.3","modules":["devices"],
     "device":{"id":"d1","name":"iPhone","grants":["helper"]},
     "limits":{"upload":536870912,"device":8589934592,"keepDays":7},
     "footage":{"videos":false}}
    """#.utf8))
    #expect(!without.takesFootage && without.footage?.limit == nil && without.footageLeft == nil)
    let older = try JSONDecoder().decode(Capabilities.self, from: Data(#"""
    {"server":"tonality","version":"0.1.2","modules":[],"device":{"id":"d1","name":"iPhone","grants":["helper"]},
     "limits":{"upload":536870912,"device":8589934592,"keepDays":7}}
    """#.utf8))
    #expect(older.footage == nil && !older.takesFootage)
}

@Test func capabilitiesSayWhetherImportedVideosGoToImmich() throws {
    let caps = { (footage: String) in
        try JSONDecoder().decode(Capabilities.self, from: Data(#"""
        {"server":"tonality","version":"0.1.3","modules":["devices","immich","video"],
         "device":{"id":"d1","name":"iPhone","grants":["helper","library"]},
         "limits":{"upload":536870912,"device":8589934592,"keepDays":7},"footage":\#(footage)}
        """#.utf8))
    }
    #expect(try caps(#"{"videos":true,"limit":274877906944,"piece":67108864,"inImmich":true}"#).footageInImmich)
    #expect(try !caps(#"{"videos":true,"limit":274877906944,"piece":67108864,"inImmich":false}"#).footageInImmich)
    #expect(try !caps(#"{"videos":true,"limit":274877906944,"piece":67108864}"#).footageInImmich, "an older server")
    #expect(try !caps(#"{"videos":false}"#).footageInImmich)
}

@Test func anUploadsAnswerSaysWhereItsHandOverToImmichStands() throws {
    let sending = try JSONDecoder().decode(FootageStanding.self, from: Data(#"""
    {"id":"u1","offset":10,"size":10,"done":true,"immich":{"state":"sending","asset":null,"key":null,"message":null}}
    """#.utf8))
    #expect(sending.done && sending.path == nil && sending.immich == ImmichStanding(state: .sending))
    let sent = try JSONDecoder().decode(FootageStanding.self, from: Data(#"""
    {"id":"u1","offset":10,"size":10,"done":true,"immich":{"state":"sent","asset":"a-1","key":"0123456789abcdef0123456789abcdef01234567","message":null}}
    """#.utf8))
    #expect(sent.immich == ImmichStanding(state: .sent, asset: "a-1", key: "0123456789abcdef0123456789abcdef01234567"))
    let failed = try JSONDecoder().decode(FootageStanding.self, from: Data(#"""
    {"id":"u1","offset":10,"size":10,"done":true,"immich":{"state":"failed","asset":null,"key":null,"message":"Immich answered 500"}}
    """#.utf8))
    #expect(failed.immich?.state == .failed && failed.immich?.message == "Immich answered 500")
    let unknown = try JSONDecoder().decode(ImmichStanding.self, from: Data(#"{"state":"queued"}"#.utf8))
    #expect(unknown.state == .sending, "a state this phone doesn't know reads as on its way")
    let filed = try JSONDecoder().decode(FootageStanding.self, from: Data(#"{"id":"u1","offset":10,"size":10,"done":true,"path":"2026/2026-12-14/imported/a.mov"}"#.utf8))
    #expect(filed.immich == nil && filed.path == "2026/2026-12-14/imported/a.mov")
}

@Test func anImportedVideoGoesAsTakeImportedUnderItsDayAndACleanName() {
    #expect(ImportedQueue.name(forKey: "Videos/My vidéo.mov") == "My-vid-o.mov")
    #expect(ImportedQueue.name(forKey: "Videos/IMG_1234.MOV") == "IMG_1234.MOV")
    #expect(ImportedQueue.renamed("IMG_1234.MOV", key: "0123456789abcdef") == "IMG_1234-01234567.MOV")
    let e = ImportedQueue.Entry(key: "Videos/IMG_1234.MOV", day: "2026-12-14", name: "IMG_1234.MOV", size: 1)
    #expect(e.take == FootageTake(take: "imported", day: "2026-12-14", files: ["IMG_1234.MOV"]))
    #expect(FootagePath.isTake(FootageTake.imported))
}

/// The Immich check against canned answers (the stub's, shared with the other requests' suite).
extension Requests {
    @Test func theImmichCheckAsksBySHA1AndReadsWhichAreHeld() async throws {
        let session = Stub.session(200, #"""
        {"results":[{"sha1":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","asset":"asset-9"},{"sha1":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","asset":null}]}
        """#)
        let held = try await ServerClient(session: session).immichHolds(
            server: server, token: token, sha1: ["AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", String(repeating: "b", count: 40)])
        #expect(held == [ImmichHeld(sha1: String(repeating: "a", count: 40), asset: "asset-9"),
                         ImmichHeld(sha1: String(repeating: "b", count: 40), asset: nil)])
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.httpMethod == "POST" && sent.url?.path == "/api/device/footage/immich/check")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        let body = try #require(sent.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: [String]] })
        #expect(body["sha1"] == [String(repeating: "a", count: 40), String(repeating: "b", count: 40)], "lowercase, as Immich keys them")
    }

    @Test func aServerWithoutImmichAnswersNilToTheCheck() async throws {
        let session = Stub.session(404, "This server doesn't send footage to Immich (Settings → Devices).")
        let held = try await ServerClient(session: session).immichHolds(server: server, token: token, sha1: [String(repeating: "a", count: 40)])
        #expect(held == nil)
    }

    @Test func anImmichThatCantBeReachedIsTheChecksRefusal() async throws {
        let session = Stub.session(502, "Immich didn't answer.")
        await #expect(throws: ServerError.refused(status: 502, message: "Immich didn't answer.")) {
            _ = try await ServerClient(session: session).immichHolds(server: server, token: token, sha1: [String(repeating: "a", count: 40)])
        }
    }
}

/// One at a time: the stand-in's state is shared.
@Suite(.serialized) struct Uploads {
    @Test func anImportedVideoWithoutImmichIsFiledInImportedAndChecked() async throws {
        let session = FootageServer.session()
        let v = try ImportedOnDisk()
        let queue = ImportedQueue(root: v.root, stateURL: v.state)
        #expect(await queue.add(key: v.key, day: "2026-12-14"))
        #expect(await !queue.add(key: v.key, day: "2026-12-14"), "queued once")
        #expect(await !queue.add(key: "Videos/gone.mov", day: "2026-12-14"), "not on the phone")
        #expect(await queue.marks()[v.key] == .phone)
        // Without Immich the check isn't asked.
        let said = Said()
        try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: false, diary: { said.note($0) })
        #expect(said.timeless == ["file 1 of 1: \(DiaryWords.size(Int64(v.movie.count))) to go", "file 1 of 1: filed on the server, N s"])
        let e = try #require(await queue.entry(v.key))
        let path = "2026/2026-12-14/imported/My-vid-o.mov"
        #expect(e.held == .filed(path: path) && e.problem == nil)
        #expect(FootageServer.lock.withLock { FootageServer.filed[path] } == v.movie)
        #expect(e.contentKey == (try ClipKey.of(file: v.url)))
        #expect(await queue.serverKey(v.key) == e.contentKey)
        let requests = FootageServer.lock.withLock { FootageServer.requests }
        #expect(!requests.contains { $0.contains("immich") })
        #expect(requests.filter { $0.hasPrefix("PATCH") }.count == 3)
        #expect(await queue.marks()[v.key] == .phoneAndServer)
        // The queue survives the app.
        #expect(await ImportedQueue(root: v.root, stateURL: v.state).entries == [e])
        // Free up space: the phone's copy goes, the server's stays.
        #expect(await queue.freeUpSpace(key: v.key) == Int64(v.movie.count))
        #expect(!FileManager.default.fileExists(atPath: v.url.path))
        #expect(await queue.marks()[v.key] == .server)
        #expect(await queue.entry(v.key)?.freed == true)
        // Nothing more to send.
        try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: false)
        #expect(FootageServer.lock.withLock { FootageServer.requests.count } == requests.count)
        // Another video brought in later under the freed one's name is queued afresh.
        try Data("another video".utf8).write(to: v.url)
        #expect(await queue.add(key: v.key, day: "2026-12-15"))
        #expect(await queue.entry(v.key)?.held == nil)
        #expect(await queue.marks()[v.key] == .phone)
    }

    @Test func anImportedVideoIsNeverFreedBeforeTheServerHasIt() async throws {
        _ = FootageServer.session()
        let v = try ImportedOnDisk(bytes: 1000)
        let queue = ImportedQueue(root: v.root, stateURL: v.state)
        await queue.add(key: v.key, day: "2026-12-14")
        #expect(await queue.freeUpSpace(key: v.key) == 0)
        #expect(FileManager.default.fileExists(atPath: v.url.path))
    }

    @Test func aVideoImmichBackedUpIsFoundBySHA1AndNotSent() async throws {
        let session = FootageServer.session()
        let v = try ImportedOnDisk()
        let sha1 = try SHA1Hasher.hex(file: v.url)
        FootageServer.lock.withLock { (FootageServer.immichOn, FootageServer.immichHeld) = (true, [sha1: "asset-backup"]) }
        let queue = ImportedQueue(root: v.root, stateURL: v.state)
        await queue.add(key: v.key, day: "2026-12-14")
        try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: true)
        let e = try #require(await queue.entry(v.key))
        #expect(e.held == .inImmich(asset: "asset-backup") && e.sha1 == sha1)
        #expect(e.sha256 == nil, "never hashed for a send")
        #expect(await queue.serverKey(v.key) == (try ClipKey.of(file: v.url)), "its key on the server is its content's")
        let requests = FootageServer.lock.withLock { FootageServer.requests }
        #expect(requests == ["POST /api/device/footage/immich/check"], "nothing sent")
        #expect(await queue.marks()[v.key] == .phoneAndServer)
    }

    @Test func aVideoImmichHasntIsSentOnceAndHandedToImmich() async throws {
        let session = FootageServer.session()
        FootageServer.lock.withLock { FootageServer.immichOn = true }
        let v = try ImportedOnDisk()
        let queue = ImportedQueue(root: v.root, stateURL: v.state)
        await queue.add(key: v.key, day: "2026-12-14")
        // Followed for no time: the hand-over is asked about once, and Immich has it by then.
        try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: true, immichWait: .zero)
        let e = try #require(await queue.entry(v.key))
        #expect(e.held == .sentToImmich(asset: "asset-1") && !e.handing && e.problem == nil)
        #expect(e.contentKey == (try ClipKey.of(file: v.url)))
        #expect(FootageServer.lock.withLock { FootageServer.filed.isEmpty }, "the videos folder keeps none")
        let requests = FootageServer.lock.withLock { FootageServer.requests }
        #expect(requests.first == "POST /api/device/footage/immich/check")
        #expect(requests.filter { $0.hasPrefix("PATCH") }.count == 3)
        #expect(requests.last?.hasPrefix("GET /api/device/footage/uploads/") == true)
        #expect(!requests.contains { $0.hasPrefix("GET /api/device/footage/take") }, "Immich's word, not the folder's")
        // Sent again from another queue (this one's state lost): the server says it is in Immich; nothing is sent.
        let again = ImportedQueue(root: v.root, stateURL: v.root.appendingPathComponent("other.json"))
        await again.add(key: v.key, day: "2026-12-14")
        try await again.run(client: ServerClient(session: session), server: server, token: token, inImmich: true, immichWait: .zero)
        #expect(FootageServer.lock.withLock { FootageServer.requests.filter { $0.hasPrefix("PATCH") }.count } == 3)
        #expect(await again.entry(v.key)?.held == .sentToImmich(asset: "asset-1"))
    }

    @Test func aHandOverStillGoingIsAskedAboutOnTheNextRun() async throws {
        let session = FootageServer.session()
        FootageServer.lock.withLock { FootageServer.immichOn = true }
        let v = try ImportedOnDisk(bytes: 5000)
        let queue = ImportedQueue(root: v.root, stateURL: v.state)
        await queue.add(key: v.key, day: "2026-12-14")
        // The stand-in's Immich has it only once asked about: stopped before the first ask, it is still going.
        let task = Task {
            try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: true) { p in
                if p.doing == "handing to Immich" { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        try await task.value
        let going = try #require(await queue.entry(v.key))
        #expect(going.handing && going.held == nil)
        #expect(await queue.marks()[v.key] == .handingToImmich)
        #expect(await queue.freeUpSpace(key: v.key) == 0, "not freed while Immich hasn't it")
        try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: true, immichWait: .zero)
        #expect(await queue.entry(v.key)?.held == .sentToImmich(asset: "asset-1"))
        #expect(FootageServer.lock.withLock { FootageServer.requests.filter { $0.hasPrefix("PATCH") }.count } == 1, "sent once")
    }

    @Test func aNameTakenThatDayGoesUnderOneOfItsOwn() async throws {
        let session = FootageServer.session()
        let other = try ImportedOnDisk(name: "IMG_1.MOV", bytes: 3000, seed: 1)
        let v = try ImportedOnDisk(name: "IMG_1.MOV", bytes: 4000, seed: 2)
        let first = ImportedQueue(root: other.root, stateURL: other.state)
        await first.add(key: other.key, day: "2026-12-14")
        try await first.run(client: ServerClient(session: session), server: server, token: token, inImmich: false)
        let queue = ImportedQueue(root: v.root, stateURL: v.state)
        await queue.add(key: v.key, day: "2026-12-14")
        try await queue.run(client: ServerClient(session: session), server: server, token: token, inImmich: false)
        let e = try #require(await queue.entry(v.key))
        let key = try ClipKey.of(file: v.url)
        #expect(e.renamed && e.name == "IMG_1-\(key.prefix(8)).MOV")
        #expect(e.held == .filed(path: "2026/2026-12-14/imported/\(e.name)"))
        #expect(FootageServer.lock.withLock { FootageServer.filed["2026/2026-12-14/imported/IMG_1.MOV"] } == other.movie)
    }

    @Test func aTakeGoesInPiecesIsFiledByDayAndTakeAndIsChecked() async throws {
        let session = FootageServer.session()
        let t = try TakeOnDisk()
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        #expect(await queue.add(t.folder))
        #expect(await !queue.add(t.folder), "queued once")
        try await queue.run(client: ServerClient(session: session), server: server, token: token)

        let entry = try #require(await queue.entries.first)
        #expect(entry.isOnServer && entry.problem == nil)
        let path = "2026/2026-12-13/run-20261213-101530-camera-30-mosaic/take-01/20261213-101530.mosaic"
        #expect(FootageServer.lock.withLock { FootageServer.filed[path] } == t.movie)
        #expect(entry.files.map(\.filed).contains(path))
        // The layout went first; the movie in three pieces of 1 MiB.
        let requests = FootageServer.lock.withLock { FootageServer.requests }
        #expect(requests.filter { $0.hasPrefix("PATCH") }.count == 3 + 3)
        let marks = await queue.marks(take: entry.take.take, day: entry.take.day)
        #expect(marks["20261213-101530.mosaic"] == .phoneAndServer && marks.count == 4)
        // The queue survives the app: a new one reads the same state.
        #expect(await FootageQueue(root: t.root, stateURL: t.state).entries == [entry])
    }

    @Test func aLostConnectionResumesWhereTheServerStands() async throws {
        let session = FootageServer.session()
        FootageServer.lock.withLock { FootageServer.dropPieces = [3] }  // the movie's second piece
        let t = try TakeOnDisk()
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        let client = ServerClient(session: session)
        try await queue.run(client: client, server: server, token: token)
        let stopped = try #require(await queue.entries.first)
        #expect(!stopped.isOnServer)
        #expect(stopped.problem?.hasPrefix("Couldn’t reach your server") == true)
        let movie = try #require(stopped.files.first { $0.name == "20261213-101530.mosaic" })
        if case .sending(let f) = await queue.marks(take: stopped.take.take, day: stopped.take.day)[movie.name] {
            #expect(f > 0 && f < 1)
        } else {
            Issue.record("the movie is on its way")
        }

        // Later: the server has a piece and a half; the phone is told so (409) and sends only the rest.
        try await queue.run(client: client, server: server, token: token)
        #expect(await queue.entries.first?.isOnServer == true)
        let received = FootageServer.lock.withLock { FootageServer.bytesReceived }
        let all = t.movie.count + ["mosaic.json", "stats.json", "settings.json"].reduce(0) {
            $0 + ((try? Data(contentsOf: t.folder.appendingPathComponent($1)))?.count ?? 0)
        }
        #expect(received == all, "nothing sent twice")
        #expect(FootageServer.lock.withLock { FootageServer.filed.values.contains(t.movie) })
    }

    /// The diary of a send (docs/DESIGN.md, "Report a problem"): how each take went, and no name of one.
    @Test func theDiarySaysHowASendWentWithoutAName() async throws {
        let session = FootageServer.session()
        FootageServer.lock.withLock { FootageServer.dropPieces = [3] }
        let t = try TakeOnDisk()
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        let client = ServerClient(session: session), said = Said()
        try await queue.run(client: client, server: server, token: token, diary: { said.note($0) })
        #expect(said.lines.count == 2)
        #expect(said.lines.first?.hasPrefix("take 1 of 1: 4 file(s), ") == true)
        #expect(said.lines.last?.hasPrefix("take 1 of 1: the server was not reached: ") == true, "\(said.lines)")
        try await queue.run(client: client, server: server, token: token, diary: { said.note($0) })
        #expect(said.timeless.last == "take 1 of 1: on the server, checked, N s", "\(said.lines)")
        // Nothing waits: nothing said.
        let before = said.lines.count
        try await queue.run(client: client, server: server, token: token, diary: { said.note($0) })
        #expect(said.lines.count == before)
        let all = said.lines.joined(separator: "\n")
        for name in ["take-01", "20261213", "mosaic", token, server.host ?? "-"] { #expect(!all.contains(name), "\(name) in \(all)") }
    }

    @Test func aDamagedFileIsSentAgainOnce() async throws {
        let session = FootageServer.session()
        let t = try TakeOnDisk(movieBytes: 5000)
        FootageServer.lock.withLock { FootageServer.damageNext = true }
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        try await queue.run(client: ServerClient(session: session), server: server, token: token)
        let entry = try #require(await queue.entries.first)
        #expect(entry.isOnServer)
        #expect(entry.files.first { $0.name == "mosaic.json" }?.resent == 1)
    }

    @Test func aTakeAlreadyThereSendsNothing() async throws {
        let session = FootageServer.session()
        let t = try TakeOnDisk(movieBytes: 5000)
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        let client = ServerClient(session: session)
        try await queue.run(client: client, server: server, token: token)
        // Another phone's queue, or this one's state lost: the server answers "done" for each file.
        let again = FootageQueue(root: t.root, stateURL: t.root.appendingPathComponent("other.json"))
        await again.add(t.folder)
        let before = FootageServer.lock.withLock { FootageServer.requests.filter { $0.hasPrefix("PATCH") }.count }
        try await again.run(client: client, server: server, token: token)
        let after = FootageServer.lock.withLock { FootageServer.requests.filter { $0.hasPrefix("PATCH") }.count }
        #expect(after == before)
        #expect(await again.entries.first?.isOnServer == true)
    }

    @Test func freeingSpaceKeepsTheDescriptionAndOnlyWhatTheServerHas() async throws {
        let session = FootageServer.session()
        let t = try TakeOnDisk(movieBytes: 5000)
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        let take = try #require(await queue.entries.first).take
        // Not sent yet: nothing is freed.
        #expect(await queue.freeUpSpace(take: take.take, day: take.day) == 0)
        try await queue.run(client: ServerClient(session: session), server: server, token: token)
        let freed = await queue.freeUpSpace(take: take.take, day: take.day)
        let fm = FileManager.default
        #expect(freed == 5000 + 13 + 10, "the movie, stats.json and settings.json")
        #expect(!fm.fileExists(atPath: t.folder.appendingPathComponent("20261213-101530.mosaic").path))
        #expect(fm.fileExists(atPath: t.folder.appendingPathComponent("mosaic.json").path), "the take is still listed")
        #expect(fm.fileExists(atPath: t.folder.appendingPathComponent("developed.mov").path), "never sent, never freed")
        let marks = await queue.marks(take: take.take, day: take.day)
        #expect(marks["20261213-101530.mosaic"] == .server && marks["mosaic.json"] == .phoneAndServer)
        // A second run sends nothing and finds nothing missing.
        try await queue.run(client: ServerClient(session: session), server: server, token: token)
        #expect(await queue.entries.first?.isOnServer == true)
    }

    @Test func aCancelledSendKeepsItsPlace() async throws {
        let session = FootageServer.session()
        let t = try TakeOnDisk()
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        let client = ServerClient(session: session)
        // Cancelled once the movie's first piece is on its way: as the system ends a send in the background.
        let asked = Asked()
        let task = Task {
            try await queue.run(client: client, server: server, token: token) { p in
                if p.doing == "sending", p.sent > 0 {
                    asked.note()
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        try await task.value
        // Nothing more is asked of the server once cancelled (one more request was, on Linux, and crashed there at times).
        #expect(asked.counts == [FootageServer.lock.withLock { FootageServer.requests.count }], "\(asked.counts)")
        let stopped = try #require(await queue.entries.first)
        #expect(!stopped.isOnServer)
        #expect(stopped.problem == nil, "a cancelled send is not a problem")
        try await queue.run(client: client, server: server, token: token)
        #expect(await queue.entries.first?.isOnServer == true)
    }

    @Test func anUnpairedPhoneStops() async throws {
        let session = FootageServer.session()
        let t = try TakeOnDisk(movieBytes: 10)
        let queue = FootageQueue(root: t.root, stateURL: t.state)
        await queue.add(t.folder)
        await #expect(throws: ServerError.self) {
            try await queue.run(client: ServerClient(session: session), server: server, token: "removed")
        }
    }
}

/// A picture laid over a timeline goes as an imported video does, take `imported` (the owner, 2026-12-16).
@Test func aPictureGoesAsAnImport() {
    let picture = ImportedQueue.Entry(key: "Pictures/0123456789abcdef0123456789abcdef01234567.heic", day: "2026-12-16", name: "p.heic", size: 1)
    #expect(picture.take.take == "imported")
}

/// A drive as the library (the app's Storage.swift; the owner, 2026-12-17): the queue looks for a file under each of
/// its roots, the drive's first, as they stand when it looks; a file on the phone is found while a drive is there.
@Test func theQueueFindsAFileOnTheDriveOrThePhone() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("roots-\(UUID().uuidString)")
    let drive = base.appendingPathComponent("drive"), phone = base.appendingPathComponent("phone")
    for r in [drive, phone] { try FileManager.default.createDirectory(at: r.appendingPathComponent("Videos"), withIntermediateDirectories: true) }
    try Data(repeating: 1, count: 10).write(to: phone.appendingPathComponent("Videos/a.mov"))
    try Data(repeating: 2, count: 20).write(to: drive.appendingPathComponent("Videos/b.mov"))
    let state = base.appendingPathComponent("state.json")
    let queue = ImportedQueue(roots: { [drive, phone] }, stateURL: state)
    #expect(await queue.add(key: "Videos/a.mov", day: "2026-12-17"), "the phone's file, while a drive is there")
    #expect(await queue.add(key: "Videos/b.mov", day: "2026-12-17"), "the drive's file")
    #expect(await !queue.add(key: "Videos/c.mov", day: "2026-12-17"), "on neither")
    let sizes = await queue.entries.map(\.size)
    #expect(sizes == [10, 20])
}
