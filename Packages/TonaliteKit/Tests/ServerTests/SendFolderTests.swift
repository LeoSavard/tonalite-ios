// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A folder sent to the server (Server's SendFolder.swift): what is listed of a card, the server's plan of one as its contract has
// it (contract/server/push-plan-card.json) and as the page says it, and the files sent to a stand-in server: in the order they
// go, checked by their SHA-256, resumed where they stood, through a lost connection, a plan forgotten and a file refused, and
// stopped where the card is pulled out.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import Server

private let server = URL(string: "https://photos.example.com")!

/// A made-up card in a folder of its own: two photos and one's sidecar, a clip, a hidden file and a hidden folder.
private func card() throws -> URL {
    let top = FileManager.default.temporaryDirectory.appendingPathComponent("card-\(UUID().uuidString)", isDirectory: true)
    func put(_ path: String, _ bytes: Int, _ seed: UInt8) throws {
        let url = top.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_000_000)], ofItemAtPath: url.path)
    }
    try put("DCIM/100NIKON/DSC_0001.NEF", 1_300_000, 1)
    try put("DCIM/100NIKON/DSC_0001.XMP", 200, 2)
    try put("DCIM/100NIKON/DSC_0002.NEF", 40_000, 3)
    try put("DCIM/100NIKON/.DSC_0001.NEF", 40, 4)
    try put("PRIVATE/M4ROOT/CLIP/C0001.MP4", 50_000, 5)
    try put(".Trashes/DSC_0009.NEF", 10, 6)
    return top
}

@Test func aCardIsListedByItsPaths() throws {
    let top = try card()
    defer { try? FileManager.default.removeItem(at: top) }
    let files = try SendFolder.files(in: top, named: "NIKON D850", timeZone: TimeZone(secondsFromGMT: 0)!)
    #expect(files.map(\.listed.path) == ["NIKON D850/DCIM/100NIKON/.DSC_0001.NEF", "NIKON D850/DCIM/100NIKON/DSC_0001.NEF",
                                         "NIKON D850/DCIM/100NIKON/DSC_0001.XMP", "NIKON D850/DCIM/100NIKON/DSC_0002.NEF",
                                         "NIKON D850/PRIVATE/M4ROOT/CLIP/C0001.MP4"],
            "a hidden folder is not entered; a hidden file is listed, for the server to leave out")
    #expect(files[1].listed == PushFile(path: "NIKON D850/DCIM/100NIKON/DSC_0001.NEF", size: 1_300_000, modified: 1_796_000_000_000, day: "2026-11-30"))
    #expect(throws: (any Error).self) { try SendFolder.files(in: top.appendingPathComponent("nothing"), named: "x") }
}

@Test func theServersPlanOfACardIsSaid() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../contract/server/push-plan-card.json")
    guard let data = try? Data(contentsOf: url) else { return }
    let plan = FolderPlan(try JSONDecoder().decode(PushPlan.self, from: data))
    #expect(plan.toSend.map(\.name) == ["DSC_0001.NEF", "DSC_0002.JPG", "C0001.MP4", "DSC_0001.XMP", "C0001M01.XML"], "the sidecars after what they go with")
    #expect(plan.summary == "2 photos, 1 video to send")
    #expect(plan.others == "1 your server can’t read · 3 left out")
    #expect(plan.bytes == 4096 + 2048 + 8192 + 200 + 300)
    #expect(plan.places.map(\.label) == ["Editing › 2026/2026-12-01", "Videos › 2026/2026-12-01", "Left out", "Not sent"])
    #expect(plan.places.map(\.files.count) == [3, 2, 3, 1])
}

@Test func thePhonesExportsAreOfferedAndNotTicked() throws {
    let json = """
        {"plan":"p","piece":1048576,"space":{"free":5,"left":5,"quota":0,"used":0},"files":[
          {"path":"Drive/Exports/a.mov","name":"a.mov","size":10,"kind":"export","state":"send","ticked":false,"to":"videos","folder":"Videos","dest":"2026/a.mov"},
          {"path":"Drive/Exports/a.xmp","name":"a.xmp","size":1,"kind":"sidecar","state":"send","ticked":false,"of":"Drive/Exports/a.mov"},
          {"path":"Drive/Takes/r/take-01/mosaic.json","name":"mosaic.json","size":3,"kind":"take","state":"send","ticked":true,"day":"2026-12-20","take":"r/take-01"},
          {"path":"Drive/Takes/r/take-01/mosaic.mov","name":"mosaic.mov","size":4,"kind":"take","state":"send","ticked":true,"day":"2026-12-20","take":"r/take-01"},
          {"path":"Drive/Shots/pano-1/panorama.json","name":"panorama.json","size":2,"kind":"panorama","package":"pano-1","state":"send","ticked":true,"to":"panoramas"},
          {"path":"Drive/Shots/pano-1/001-main.dng","name":"001-main.dng","size":5,"kind":"panorama","package":"pano-1","state":"send","ticked":true,"to":"panoramas"}]}
        """
    var plan = FolderPlan(try JSONDecoder().decode(PushPlan.self, from: Data(json.utf8)))
    #expect(plan.offersExports == 1 && plan.plan.space?.free == 5)
    #expect(plan.summary == "1 take, 1 panorama to send")
    #expect(plan.toSend.map(\.name) == ["mosaic.json", "mosaic.mov", "001-main.dng", "panorama.json"], "a panorama's record last: it makes the package whole")
    plan.exports = true
    #expect(plan.summary == "1 video, 1 take, 1 panorama to send")
    #expect(plan.toSend.map(\.name) == ["a.mov", "mosaic.json", "mosaic.mov", "001-main.dng", "a.xmp", "panorama.json"])
}

// MARK: - Sending, to a stand-in server

private final class FolderServer: URLProtocol, @unchecked Sendable {
    struct Upload { let path: String, size: Int, sha: String?; var data = Data() }
    nonisolated(unsafe) static var plans: [String: [[String: Any]]] = [:]
    nonisolated(unsafe) static var uploads: [String: Upload] = [:]
    nonisolated(unsafe) static var filed: [String: Data] = [:]
    nonisolated(unsafe) static var arrived: [String] = []
    nonisolated(unsafe) static var planned = 0
    /// Once each: the plans forgotten, the connection lost at a piece, a piece damaged, the plan's refusal of a name.
    nonisolated(unsafe) static var forget = false
    nonisolated(unsafe) static var drop = 0
    nonisolated(unsafe) static var damage = false
    nonisolated(unsafe) static var full = ""
    /// Told as a file is filed, under the lock.
    nonisolated(unsafe) static var onFiled: ((String) -> Void)?
    static let lock = NSLock()

    static func session() -> URLSession {
        lock.withLock {
            (plans, uploads, filed, arrived, planned) = ([:], [:], [:], [], 0)
            (forget, drop, damage, full, onFiled) = (false, 0, false, "", nil)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FolderServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        let url = request.url!, offset = Int(request.value(forHTTPHeaderField: "Upload-Offset") ?? "")
        let answer = Self.lock.withLock { Self.answer(request.httpMethod ?? "", url.path, offset, body) }
        guard let (status, data) = answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16)
        while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { out.append(contentsOf: buffer[0..<n]) }
        return out
    }

    private static func json(_ v: [String: Any]) -> (Int, Data) { (200, try! JSONSerialization.data(withJSONObject: v)) }

    private static func answer(_ method: String, _ path: String, _ offset: Int?, _ body: Data) -> (Int, Data)? {
        let uploadsPath = "/api/device/push/uploads"
        if method == "PATCH", path.hasPrefix(uploadsPath + "/") {
            let id = String(path.dropFirst(uploadsPath.count + 1))
            guard var u = uploads[id] else { return (404, Data()) }
            if drop > 0 { drop -= 1; return nil }
            guard offset == u.data.count else { return (409, try! JSONSerialization.data(withJSONObject: ["id": id, "offset": u.data.count, "size": u.size, "done": false])) }
            u.data.append(body)
            uploads[id] = u
            guard u.data.count == u.size else { return json(["id": id, "offset": u.data.count, "size": u.size, "done": false]) }
            uploads[id] = nil
            if damage || SHA256Hasher.hex(u.data) != u.sha {
                damage = false
                return (422, Data("It arrived damaged: send it again.".utf8))
            }
            filed[u.path] = u.data
            arrived.append((u.path as NSString).lastPathComponent)
            onFiled?(u.path)
            return json(["id": id, "offset": u.size, "size": u.size, "done": true, "path": "2026/" + (u.path as NSString).lastPathComponent])
        }
        let n = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        if path == "/api/device/push/plan" {
            planned += 1
            let id = "plan-\(planned)"
            plans[id] = (n["files"] as! [[String: Any]]).map { f in
                let path = f["path"] as! String, name = (path as NSString).lastPathComponent
                var out: [String: Any] = ["path": path, "name": name, "size": f["size"]!, "ticked": true, "state": filed[path] == nil ? "send" : "here"]
                switch (name as NSString).pathExtension {
                case "NEF": out["kind"] = "photo"
                case "MP4": out["kind"] = "video"
                default: (out["kind"], out["of"]) = ("sidecar", (path as NSString).deletingPathExtension + ".NEF")
                }
                if name.hasPrefix(".") { (out["kind"], out["state"], out["of"]) = ("skipped", "skipped", nil) }
                return out
            }
            return json(["plan": id, "piece": 1 << 20, "files": plans[id]!])
        }
        guard path == uploadsPath, let of = n["path"] as? String else { return (404, Data()) }
        if forget { (forget, plans) = (false, [:]) }
        guard let file = plans[n["plan"] as? String ?? ""]?.first(where: { $0["path"] as? String == of }) else { return (404, Data("That plan is no longer here: make it again.".utf8)) }
        if (of as NSString).lastPathComponent == full { return (507, Data("There isn't room for \(full).".utf8)) }
        let id = "u" + SHA256Hasher.hex(Data(of.utf8)).prefix(8)
        let u = uploads[id] ?? Upload(path: of, size: (file["size"] as! NSNumber).intValue, sha: n["sha256"] as? String)
        uploads[id] = u
        return json(["id": id, "offset": u.data.count, "size": u.size, "done": false])
    }
}

/// What a run of events came to.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [FolderSendEvent] = []
    func hear(_ e: FolderSendEvent) { lock.withLock { all.append(e) } }
    var sent: Set<String> { Set(lock.withLock { all }.compactMap { if case .sent(let p, _) = $0 { p } else { nil } }) }
    var failed: [String: String] { Dictionary(lock.withLock { all }.compactMap { if case .failed(let p, let why) = $0 { (p, why) } else { nil } }, uniquingKeysWith: { a, _ in a }) }
    func furthest(_ name: String) -> Int64 { lock.withLock { all }.compactMap { if case .at(let p, let n) = $0, p.hasSuffix(name) { n } else { nil } }.max() ?? 0 }
}

@Suite(.serialized) struct SendingAFolder {
    private func planned(_ top: URL, _ client: ServerClient) async throws -> (files: [FolderFile], plan: FolderPlan) {
        let files = try SendFolder.files(in: top, named: "CARD")
        return (files, FolderPlan(try await client.planPush(server: server, token: "t", files: files.map(\.listed))))
    }

    @Test func whatIsWantedArrivesWholeThroughALostConnectionAForgottenPlanAndADamagedPiece() async throws {
        let top = try card()
        defer { try? FileManager.default.removeItem(at: top) }
        let client = ServerClient(session: FolderServer.session()), heard = Heard()
        let (files, plan) = try await planned(top, client)
        FolderServer.lock.withLock { (FolderServer.forget, FolderServer.drop, FolderServer.damage) = (true, 2, true) }
        try await client.sendFolder(plan, files: files, folder: top, server: server, token: "t", patience: [.milliseconds(1), .milliseconds(1), .milliseconds(1)]) { heard.hear($0) }
        #expect(heard.failed.isEmpty, "\(heard.failed)")
        #expect(heard.sent.count == 4 && FolderServer.filed.count == 4, "everything but the hidden file")
        for f in files where heard.sent.contains(f.listed.path) { #expect(try FolderServer.filed[f.listed.path] == Data(contentsOf: f.url)) }
        #expect(FolderServer.arrived.last == "DSC_0001.XMP", "the sidecar after what it goes with: \(FolderServer.arrived)")
        #expect(FolderServer.planned == 2, "the plan made again once, for the three files going at once")
        // Sent again: everything is there.
        let again = try await planned(top, client).plan
        #expect(again.summary == "Nothing to send" && again.here == 4)
    }

    @Test func aFileRefusedIsSaidAndTheOthersGoOn() async throws {
        let top = try card()
        defer { try? FileManager.default.removeItem(at: top) }
        let client = ServerClient(session: FolderServer.session()), heard = Heard()
        let (files, plan) = try await planned(top, client)
        FolderServer.lock.withLock { FolderServer.full = "DSC_0002.NEF" }
        try await client.sendFolder(plan, files: files, folder: top, server: server, token: "t") { heard.hear($0) }
        #expect(heard.failed == ["CARD/DCIM/100NIKON/DSC_0002.NEF": "There isn't room for DSC_0002.NEF."])
        #expect(heard.sent.count == 3)
    }

    @Test func aConnectionLostForGoodStopsItAndTheNextRunGoesOnFromThere() async throws {
        let top = try card()
        defer { try? FileManager.default.removeItem(at: top) }
        let client = ServerClient(session: FolderServer.session()), first = Heard(), second = Heard()
        let (files, plan) = try await planned(top, client)
        // Two pieces of the large photo, then nothing: lost once the clip and the small photo have gone.
        FolderServer.lock.withLock {
            FolderServer.onFiled = { _ in if FolderServer.filed.count == 2 { FolderServer.drop = 1000 } }
        }
        await #expect(throws: FolderSendError.self) {
            try await client.sendFolder(plan, files: files, folder: top, server: server, token: "t", patience: [.milliseconds(1)]) { first.hear($0) }
        }
        let there = FolderServer.lock.withLock { () -> Int in
            (FolderServer.drop, FolderServer.onFiled) = (0, nil)
            return FolderServer.uploads.values.reduce(0) { $0 + $1.data.count }
        }
        #expect(first.sent.count <= 2)
        try await client.sendFolder(plan, files: files, done: first.sent, folder: top, server: server, token: "t") { second.hear($0) }
        #expect(second.sent.count + first.sent.count == 4 && FolderServer.filed.count == 4)
        #expect(second.sent.isDisjoint(with: first.sent), "what was sent goes once")
        #expect(there == 0 || second.furthest("DSC_0001.NEF") == 1_300_000, "what had arrived of it is kept")
    }

    @Test func aCardPulledOutStopsItAll() async throws {
        let top = try card()
        let client = ServerClient(session: FolderServer.session())
        let (files, plan) = try await planned(top, client)
        try FileManager.default.removeItem(at: top)
        await #expect(throws: FolderSendError.gone) {
            try await client.sendFolder(plan, files: files, folder: top, server: server, token: "t") { _ in }
        }
        #expect(FolderServer.filed.isEmpty)
    }
}

@Test(.timeLimit(.minutes(10))) func aReadNobodyWaitsForStops() async throws {
    let began = DispatchSemaphore(value: 0)
    let reading = Task {
        try await SlowRead.run { stopped -> Int in
            began.signal()
            // Until it is told, however long a busy machine takes to tell it.
            while !stopped() { Thread.sleep(forTimeInterval: 0.002) }
            throw CancellationError()
        }
    }
    await withCheckedContinuation { go in DispatchQueue(label: "wait").async { began.wait(); go.resume() } }
    reading.cancel()
    await #expect(throws: CancellationError.self) { try await reading.value }
}
