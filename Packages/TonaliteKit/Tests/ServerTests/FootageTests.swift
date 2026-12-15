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
    static let lock = NSLock()

    static func session() -> URLSession {
        lock.withLock {
            (uploads, filed, piece, dropPieces, damageNext, requests, bytesReceived) = ([:], [:], 1 << 20, [], false, [], 0)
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
        filed[u.path] = u.data
        return json(200, standing(u, id: id, extra: ["path": u.path]))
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

/// One at a time: the stand-in's state is shared.
@Suite(.serialized) struct Uploads {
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
        let task = Task {
            try await queue.run(client: client, server: server, token: token) { p in
                if p.doing == "sending", p.sent > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        try await task.value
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
