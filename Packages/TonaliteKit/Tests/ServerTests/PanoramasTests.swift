// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's side of the server's panoramas (Panoramas.swift): the server's own examples read as the phone reads
// them (`contract/server/panorama.json`, `panorama-ways.json`, `panorama-finished.json`,
// `capabilities-panoramas.json`, `push-plan-panorama.json`), what the phone sends held to `contract/phone/` (run with TONALITE_CONTRACT_WRITE=1 to
// write them again after a change that is meant, and say so in docs/PEER.md), and a package sent to a stand-in that
// keeps the rules of tonality-editor's crates/api/src/push.rs and panoramas.rs: a plan, each file in pieces at
// `Upload-Offset`, the package whole once the files its record names are there, a way merged when asked.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Server
import Testing

private let token = "t1"
private let server = URL(string: "https://photos.example.com")!

/// The repository's `contract` folder, from this file's place in it.
private let contract = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract", isDirectory: true)

/// One of the server's examples, what it marks `"<varies>"` given a value of its kind; nil before it is copied.
private func servers(_ name: String) throws -> Data? {
    let url = contract.appendingPathComponent("server/\(name)")
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let text = try String(contentsOf: url, encoding: .utf8)
    return Data(text.replacingOccurrences(of: "\"free\": \"<varies>\"", with: "\"free\": 1")
        .replacingOccurrences(of: "\"left\": \"<varies>\"", with: "\"left\": 1").utf8)
}

/// What the phone sends is the file in `contract/phone/`, or is written there.
private func phones(_ name: String, is now: Data) throws {
    let url = contract.appendingPathComponent("phone/\(name)")
    let text = String(decoding: now, as: UTF8.self) + "\n"
    if ProcessInfo.processInfo.environment["TONALITE_CONTRACT_WRITE"] == "1" {
        try text.write(to: url, atomically: true, encoding: .utf8)
        return
    }
    let kept = try String(contentsOf: url, encoding: .utf8)
    #expect(kept == text, """
        what the phone sends changed (\(name)): if meant, run this test with TONALITE_CONTRACT_WRITE=1, commit the \
        file and add a line to docs/PEER.md
        """)
}

// MARK: - The server's examples

@Test func aPackageWaitingToBeMergedIsRead() throws {
    guard let data = try servers("panorama.json") else { return }
    let p = try JSONDecoder().decode(PanoramaPackage.self, from: data)
    #expect(p.id == "pano-20261220-101010" && p.state == .ready && p.merge == .later)
    #expect(p.missing.isEmpty && p.result == nil && !p.underWay)
    #expect(p.frames == 2, "two directions; a burst's kept frames are not counted")
    // Whole and not merged: the first way is on offer, the others not yet.
    #expect(p.ways.map(\.way) == [.phone])
    #expect(p.standing(.phone)?.state == .offered && p.standing(.phone)?.canBeAsked == true)
    #expect(p.standing(.larger) == nil)
}

@Test func aPackageMergedWithItsWaysIsRead() throws {
    guard let data = try servers("panorama-ways.json") else { return }
    let p = try JSONDecoder().decode(PanoramaPackage.self, from: data)
    #expect(p.state == .merged && p.memoryFree == 8_000_000_000)
    #expect(p.ways.map(\.way) == [.phone, .larger, .server, .cylinder])
    // Shown with the server's own, and the same on a cylinder, before the larger: the better picture first.
    #expect(p.shownWays.map(\.way) == [.phone, .server, .cylinder, .larger])
    let first = try #require(p.standing(.phone)), larger = try #require(p.standing(.larger))
    let own = try #require(p.standing(.server))
    // The first and the larger are made: each a photo of its own, opened by its key.
    #expect(first.state == .merged && first.result == p.result && first.width == 4000 && first.height == 2000)
    #expect(larger.state == .merged && larger.width == 6000)
    #expect(larger.result?.key != nil && larger.result?.key != first.result?.key)
    #expect(larger.result?.path.hasSuffix("merged_\(p.id)_larger.dng") == true)
    // The server's own is on offer, with what it needs; it may not fit, and can be asked for all the same.
    #expect(own.state == .offered && own.canBeAsked && own.needs == 12_000_000_000 && own.fits == false)
    #expect(own.width == nil, "its size is not known until it has solved")
    // The same on a cylinder: less memory than the server's own, which is what it is for, and room for it.
    let cylinder = try #require(p.standing(.cylinder))
    #expect(cylinder.state == .offered && cylinder.canBeAsked && cylinder.needs == 7_000_000_000 && cylinder.fits == true)
}

/// One this phone sent merged: its picture is the first merge, the frames said to be missing, and no further way
/// on offer until they are there.
@Test func aPanoramaSentFinishedIsRead() throws {
    guard let data = try servers("panorama-finished.json") else { return }
    let p = try JSONDecoder().decode(PanoramaPackage.self, from: data)
    #expect(p.state == .merged && p.finished && p.missing.isEmpty && !p.underWay)
    #expect(p.unsent == ["motion.csv", "001-main.dng", "002-main.dng"], "a burst's kept frames are not asked for")
    #expect(p.ways.map(\.way) == [.phone] && p.standing(.phone)?.state == .merged)
    #expect(p.result?.key != nil && p.result?.path.hasSuffix("merged_\(p.id).dng") == true)
    #expect(p.frames == 0, "no frame of it is there")
    // Any other package says neither.
    guard let other = try servers("panorama-ways.json") else { return }
    let whole = try JSONDecoder().decode(PanoramaPackage.self, from: other)
    #expect(!whole.finished && whole.unsent.isEmpty)
}

@Test func theCapabilitiesSayWhichWaysTheServerMerges() throws {
    if let data = try servers("capabilities-panoramas.json") {
        let offer = try JSONDecoder().decode(Capabilities.Panoramas.self, from: data)
        #expect(offer.receive && offer.merge && offer.known == [.phone, .larger, .server, .cylinder])
        #expect(offer.finished == true)
    }
    func known(_ json: String) throws -> [PanoramaWay] {
        try JSONDecoder().decode(Capabilities.Panoramas.self, from: Data(json.utf8)).known
    }
    // A server before its S-45 names no way: it merges the first. One that merges none offers none. A way this
    // phone doesn't know is not offered.
    #expect(try known(#"{"receive":true,"merge":true}"#) == [.phone])
    // One before its S-59 doesn't say it takes a finished panorama: it waits for every file.
    #expect(try JSONDecoder().decode(Capabilities.Panoramas.self, from: Data(#"{"receive":true,"merge":true}"#.utf8)).finished == nil)
    #expect(try known(#"{"receive":true,"merge":false,"ways":[]}"#) == [])
    #expect(try known(#"{"receive":true,"merge":true,"ways":["phone","finer","server"]}"#) == [.phone, .server])
}

@Test func aWayThisPhoneDoesntKnowIsLeftOutOfAPackage() throws {
    let json = """
        {"id":"pano-1","state":"merged","progress":1,"ways":[
          {"way":"phone","state":"merged","result":{"path":"a/merged_pano-1.dng","key":"k"}},
          {"way":"finer","state":"offered","needs":1},
          {"way":"server","state":"resting"},
          {"way":"larger","state":"merging","progress":0.4,"stage":"Drawing"}]}
        """
    let p = try JSONDecoder().decode(PanoramaPackage.self, from: Data(json.utf8))
    #expect(p.ways.map(\.way) == [.phone, .larger], "an unknown way and an unknown state are left out, not fatal")
    #expect(p.underWay && p.merge == .arrival && p.files.isEmpty)
    // A package as a server before its S-45 answers it: no ways at all.
    let old = try JSONDecoder().decode(PanoramaPackage.self, from: Data(#"{"id":"pano-1","state":"queued","progress":0}"#.utf8))
    #expect(old.ways.isEmpty && old.underWay)
}

@Test func theServersPlanForAPackageIsRead() throws {
    guard let data = try servers("push-plan-panorama.json") else { return }
    let plan = try JSONDecoder().decode(PushPlan.self, from: data)
    #expect(plan.piece == 64 << 20 && !plan.plan.isEmpty)
    #expect(plan.files.allSatisfy { $0.kind == "panorama" && $0.state == .send && $0.package == "pano-20261220-101010" })
    #expect(plan.files.contains { $0.name == "panorama.json" })
}

// MARK: - The words

@Test func theWaysAreSaidAsTheWebSaysThem() {
    #expect(PanoramaWay.allCases.map(\.title) == ["As this phone merges it", "The same picture, larger", "Your server’s own merge",
                                                  "Your server’s own merge, on a cylinder"])
    #expect(PanoramaWords.count(12828) == "12,828" && PanoramaWords.count(999) == "999" && PanoramaWords.count(1_000_000) == "1,000,000")
    #expect(PanoramaWords.bytes(4_900_000_000) == "4.9 GB" && PanoramaWords.bytes(14_050_000_000) == "14 GB")
    #expect(PanoramaWords.bytes(310_000_000) == "310 MB")
    let larger = PanoramaWayStanding(way: .larger, state: .offered, width: 15987, height: 12507, times: 1.155,
                                     needs: 4_900_000_000, fits: true)
    #expect(PanoramaWords.about(larger) ==
        "The same merge drawn from the frames at their own size: 15,987 × 12,507, 1.16 times the size. It takes about 4.9 GB of memory on your server.")
    let own = PanoramaWayStanding(way: .server, state: .offered, needs: 14_000_000_000, fits: true)
    let said = PanoramaWords.about(own, memoryFree: 124_000_000_000)
    #expect(said.hasSuffix("It takes several times the memory and the time: about 14 GB of memory; 124 GB is free now."))
    #expect(said.hasPrefix("The same frames matched again by your server, its seams cut around what moved and blended across: another picture, to compare with this phone’s."),
            "the web's sentence (Panoramas.svelte), but for whose phone and whose server")
    let made = PanoramaWayStanding(way: .larger, state: .merged, result: PanoramaFiled(path: "a", key: "k"),
                                   width: 16384, height: 10425, times: 1.067)
    #expect(PanoramaWords.about(made) == "16,384 × 10,425 · 1.07 times the size")
    #expect(PanoramaWords.about(PanoramaWayStanding(way: .phone, state: .merged, width: 4000, height: 2000)) == "4,000 × 2,000")
    #expect(PanoramaWords.standing(PanoramaWayStanding(way: .server, state: .queued)) == "Waiting its turn")
    #expect(PanoramaWords.standing(PanoramaWayStanding(way: .server, state: .merging, progress: 0.297, stage: "Blending")) == "Blending · 29 %")
    let flat = PanoramaWayStanding(way: .cylinder, state: .offered, needs: 17_900_000_000, fits: true)
    #expect(PanoramaWords.about(flat, memoryFree: 124_000_000_000) ==
        "Your server’s own merge on a cylinder: it takes less memory and its picture is a smaller file, but lines other than verticals bow toward the picture’s edges, where the merge above keeps them straight. It takes about 18 GB of memory; 124 GB is free now.",
            "the web's sentence (Panoramas.svelte), but for whose phone and whose server")
    #expect(PanoramaWords.about(PanoramaWayStanding(way: .cylinder, state: .merged, width: 20864, height: 12160)) == "20,864 × 12,160")
    #expect(PanoramaWords.ask(flat) == "Make it")
    #expect(PanoramaWords.ask(own) == "Make it")
    #expect(PanoramaWords.ask(PanoramaWayStanding(way: .server, state: .failed, error: "…")) == "Try again")
    #expect(PanoramaWords.ask(PanoramaWayStanding(way: .phone, state: .offered)) == "Merge it")
}

@Test func whatGoesOfAPanoramaIsSaid() {
    #expect(PanoramaWords.frames(1) == "1 frame" && PanoramaWords.frames(12) == "12 frames")
    #expect(PanoramaWords.here(frames: 12, merged: false, there: false, finished: true) == "12 frames · not merged on this phone yet")
    #expect(PanoramaWords.here(frames: 12, merged: false, there: true, finished: true) ==
        "12 frames · not merged on this phone yet · on your server")
    #expect(PanoramaWords.here(frames: 12, merged: true, there: false, finished: true) ==
        "12 frames · merged on this phone: the merged picture is sent, not its frames")
    #expect(PanoramaWords.here(frames: 1, merged: true, there: false, finished: false) ==
        "1 frame · merged on this phone: its frames are sent, and your server draws the same picture from them")
    #expect(PanoramaWords.send(166_000_000) == "Send to your server · 166 MB" && PanoramaWords.send(0) == "Send to your server")
    #expect(PanoramaWords.sendFrames(544_000_000) == "Send its frames · 544 MB")
    #expect(PanoramaWords.whyFrames(1.2217) ==
        "This phone drew it smaller than its frames allow, for its memory. With them, your server can draw it 1.22 times the size.")
}

// MARK: - What the phone sends

@Test func whatThePhoneSendsIsTheContracts() throws {
    let files = [
        PushFile(path: "Shots/pano-20261220-101010/001-main.dng", size: 12, modified: 1_796_000_000_000, day: "2026-12-20"),
        PushFile(path: "Shots/pano-20261220-101010/merge.json", size: 40, modified: 1_796_000_001_000, day: "2026-12-20"),
        PushFile(path: "Shots/pano-20261220-101010/panorama.json", size: 3867, modified: 1_796_000_000_500, day: "2026-12-20"),
    ]
    try phones("push-plan-panorama.json", is: ServerClient.planBody(files: files, panoramaMerge: .arrival))
    try phones("panorama-merge-way.json", is: ServerClient.wayBody(.larger))
}

@Test func theRecordGoesLast() {
    let names = ["panorama.json", "motion.csv", "001-main.dng", "001-main-b01.dng", "002-main.dng", "merge.json"]
    #expect(ServerClient.sendingOrder(names) == ["motion.csv", "001-main.dng", "001-main-b01.dng", "002-main.dng", "merge.json", "panorama.json"])
    #expect(ServerClient.sendingOrder(["a.dng"]) == ["a.dng"])
}

// MARK: - The stand-in server

final class PanoramaServer: URLProtocol, @unchecked Sendable {
    struct Upload {
        var path: String, size: Int, data = Data()
    }
    nonisolated(unsafe) static var plans: [String: [[String: Any]]] = [:]
    nonisolated(unsafe) static var uploads: [String: Upload] = [:]
    /// The files filed, by package then name.
    nonisolated(unsafe) static var filed: [String: [String: Data]] = [:]
    /// The order the files arrived whole in.
    nonisolated(unsafe) static var arrived: [String] = []
    /// What the package held when its record arrived.
    nonisolated(unsafe) static var hadWhenWhole: [String] = []
    /// Each package's ways, as asked for.
    nonisolated(unsafe) static var asked: [String: [String: String]] = [:]
    nonisolated(unsafe) static var requests: [String] = []
    nonisolated(unsafe) static var piece = 1 << 20
    /// What a merge of the made-up package needs (`packageFolder`).
    static let frames = ["motion.csv", "001-main.dng", "002-main.dng"]
    /// The plan is forgotten once, as after a restart.
    nonisolated(unsafe) static var forgetPlan = false
    static let lock = NSLock()

    static func session() -> URLSession {
        lock.withLock {
            (plans, uploads, filed, arrived, hadWhenWhole, asked, requests) = ([:], [:], [:], [], [], [:], [])
            (piece, forgetPlan) = (1 << 20, false)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PanoramaServer.self]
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
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let (status, data): (Int, Data) = Self.lock.withLock {
            Self.requests.append("\(method) \(url.path)\(url.query.map { "?\($0)" } ?? "")")
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" else { return (401, Data("Unknown device.".utf8)) }
            let panoramas = "/api/device/library/panoramas/"
            switch (method, url.path) {
            case ("POST", "/api/device/push/plan"):
                return Self.plan(body)
            case ("POST", "/api/device/push/uploads"):
                return Self.start(body)
            case ("PATCH", let p) where p.hasPrefix("/api/device/push/uploads/"):
                return Self.append(String(p.dropFirst("/api/device/push/uploads/".count)), offset, body)
            case ("GET", "/api/device/library/panoramas"):
                return Self.json(200, ["panoramas": Self.filed.keys.sorted().reversed().map { Self.package($0, offers: false) }])
            case ("POST", let p) where p.hasPrefix(panoramas) && p.hasSuffix("/merge"):
                return Self.merge(String(p.dropFirst(panoramas.count).dropLast("/merge".count)), body)
            case ("DELETE", let p) where p.hasPrefix(panoramas) && p.hasSuffix("/merge"):
                let id = String(p.dropFirst(panoramas.count).dropLast("/merge".count))
                guard let way = query.first(where: { $0.name == "way" })?.value, Self.asked[id]?[way] == "merging" else {
                    return (409, Data("It isn't being merged.".utf8))
                }
                Self.asked[id]?[way] = "cancelled"
                return Self.json(200, Self.package(id, offers: true))
            case ("GET", let p) where p.hasPrefix(panoramas):
                let id = String(p.dropFirst(panoramas.count))
                guard Self.filed[id] != nil else { return (404, Data("No such panorama.".utf8)) }
                return Self.json(200, Self.package(id, offers: true))
            default:
                return (404, Data("Not found".utf8))
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func json(_ status: Int, _ v: [String: Any]) -> (Int, Data) {
        (status, try! JSONSerialization.data(withJSONObject: v))
    }

    /// `Shots/<package>/<name>`: its package and its name.
    private static func parts(_ path: String) -> (package: String, name: String) {
        let p = path.split(separator: "/").map(String.init)
        return (p[p.count - 2], p[p.count - 1])
    }

    private static func plan(_ body: Data) -> (Int, Data) {
        let n = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
        let files = (n["files"] as! [[String: Any]]).map { f -> [String: Any] in
            let path = f["path"] as! String, size = (f["size"] as! NSNumber).intValue
            let (package, name) = parts(path)
            var out: [String: Any] = ["path": path, "size": size, "name": name, "kind": "panorama", "package": package,
                                      "merge": n["panoramaMerge"] as? String ?? "arrival", "to": "panoramas"]
            if !package.hasPrefix("pano-") {
                (out["kind"], out["to"], out["package"]) = ("photo", "photos", nil)
                out["state"] = filed[package]?[name]?.count == size ? "here" : name.hasSuffix(".dng") ? "send" : "unreadable"
                if !name.hasSuffix(".dng") { out["why"] = "\(name) isn't a file this server reads." }
            } else if let here = filed[package]?[name] {
                out["state"] = here.count == size ? "here" : "refused"
                if here.count != size { out["why"] = "A different \(name) is already in this panorama here: it is never replaced." }
            } else if name.contains(" ") {
                out["state"] = "refused"
                out["why"] = "\(name) has a name this server can't keep in a panorama (letters, digits, '.', '_' and '-')."
            } else {
                out["state"] = "send"
            }
            return out
        }
        let id = "plan-\(plans.count + 1)"
        plans[id] = files
        return json(200, ["plan": id, "files": files, "piece": piece, "bytes": 0, "counts": ["panoramas": 1]])
    }

    private static func start(_ body: Data) -> (Int, Data) {
        let n = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
        let plan = n["plan"] as! String, path = n["path"] as! String
        if forgetPlan {
            forgetPlan = false
            plans[plan] = nil
        }
        guard let files = plans[plan] else { return (404, Data("That plan is no longer here: make it again.".utf8)) }
        guard let file = files.first(where: { $0["path"] as? String == path }) else { return (404, Data("That file isn't in the plan.".utf8)) }
        let size = file["size"] as! Int
        if file["state"] as? String == "here" { return json(200, ["offset": size, "size": size, "done": true, "here": true]) }
        guard file["state"] as? String == "send" else { return (422, Data((file["why"] as? String ?? "Not sent.").utf8)) }
        let id = "up-" + path.replacingOccurrences(of: "/", with: "_")
        let had = uploads[id]?.data ?? Data()
        uploads[id] = Upload(path: path, size: size, data: had)
        return json(had.isEmpty ? 201 : 200, ["id": id, "offset": had.count, "size": size, "done": false, "piece": piece])
    }

    private static func append(_ id: String, _ offset: String?, _ body: Data) -> (Int, Data) {
        guard var u = uploads[id] else { return (404, Data("No such upload.".utf8)) }
        let standing = { (u: Upload) -> [String: Any] in ["id": id, "offset": u.data.count, "size": u.size, "done": u.data.count == u.size] }
        guard Int(offset ?? "") == u.data.count else { return json(409, standing(u)) }
        u.data.append(body)
        guard u.data.count == u.size else {
            uploads[id] = u
            return json(200, standing(u))
        }
        uploads[id] = nil
        let (package, name) = parts(u.path)
        if name == "panorama.json" { hadWhenWhole = (filed[package] ?? [:]).keys.sorted() }
        filed[package, default: [:]][name] = u.data
        arrived.append(name)
        var answer = standing(u)
        answer["to"] = "panoramas"
        answer["path"] = "\(package)/\(name)"
        answer["panorama"] = Self.package(package, offers: false)
        return json(200, answer)
    }

    /// The package as the routes answer it: whole once its record is here (the stand-in's record names no file), its
    /// first merge made as it becomes whole; the further ways on offer in a single package's answer.
    private static func package(_ id: String, offers: Bool) -> [String: Any] {
        let files = filed[id] ?? [:]
        let whole = files["panorama.json"] != nil
        // Sent finished: the frames it was made from are said until they are there.
        let finished = files["merged_\(id).dng"] != nil
        let unsent = finished ? frames.filter { files[$0] == nil } : []
        var out: [String: Any] = [
            "id": id, "merge": "arrival", "day": "2026-12-20", "progress": whole ? 1 : 0,
            "state": whole ? "merged" : "receiving", "missing": whole ? [] : ["panorama.json"],
            "files": files.keys.sorted().map { ["name": $0, "size": files[$0]!.count] },
        ]
        guard whole else {
            out["ways"] = [[String: Any]]()
            return out
        }
        let first: [String: Any] = ["path": "2026/2026-12-20/merged_\(id).dng", "key": "key-phone"]
        out["result"] = first
        if finished { out["finished"] = true }
        if !unsent.isEmpty { out["unsent"] = unsent }
        var ways: [[String: Any]] = [["way": "phone", "state": "merged", "width": 4000, "height": 2000, "result": first]]
        for (way, offer) in [("larger", ["width": 6000, "height": 3000, "times": 1.5, "needs": 2_000_000_000, "fits": true] as [String: Any]),
                             ("server", ["needs": 9_000_000_000, "fits": false])] {
            // The larger is on offer only where this phone's merge decided.
            if way == "larger", files["merge.json"] == nil { continue }
            if !unsent.isEmpty { continue }
            switch asked[id]?[way] {
            case "merging": ways.append(["way": way, "state": "merging", "progress": 0.3, "stage": "Blending"])
            case "merged":
                ways.append(["way": way, "state": "merged", "width": 6000, "height": 3000,
                             "result": ["path": "2026/2026-12-20/merged_\(id)_\(way).dng", "key": "key-\(way)"]])
            case let other:
                guard offers || other != nil else { continue }
                var w = offer
                w["way"] = way
                w["state"] = other ?? "offered"
                ways.append(w)
            }
        }
        out["ways"] = ways
        if offers { out["memoryFree"] = 8_000_000_000 }
        return out
    }

    private static func merge(_ id: String, _ body: Data) -> (Int, Data) {
        guard let files = filed[id] else { return (404, Data("No such panorama.".utf8)) }
        let way = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["way"] as? String ?? "phone"
        guard files["panorama.json"] != nil else { return (409, Data("It isn't all here yet: 1 of its files are still to come.".utf8)) }
        if way != "phone", files["merged_\(id).dng"] != nil, frames.contains(where: { files[$0] == nil }) {
            return (409, Data("The phone sent the picture it made, not its frames: send them from the phone first.".utf8))
        }
        switch way {
        case "phone": return (409, Data("It is merged already.".utf8))
        case "larger" where files["merge.json"] == nil:
            return (409, Data("There is no larger picture to make of it: the phone's is as large as its frames, or as this server's memory allows now, or the phone decided nothing of it.".utf8))
        case "larger", "server":
            if asked[id]?[way] == "merged" { return (409, Data("It is merged that way already.".utf8)) }
            asked[id, default: [:]][way] = way == "larger" ? "merged" : "merging"
            return json(202, package(id, offers: true))
        default: return (422, Data("The way to merge it is one of phone, larger, server.".utf8))
        }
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

/// A package's folder as the phone keeps one: two frames, the motion, what its merge decided, its record.
private func packageFolder(_ name: String = "pano-20261220-101010", decided: Bool = true) throws -> (URL, [String]) {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("panoramas-\(UUID().uuidString)").appendingPathComponent(name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var names = ["panorama.json", "motion.csv", "001-main.dng", "002-main.dng"]
    if decided { names.append("merge.json") }
    for (i, n) in names.enumerated() {
        // The frames longer than a piece, so that each goes in several.
        let size = n.hasSuffix(".dng") ? (3 << 20) + 17 * i : 100 + i
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i) }).write(to: folder.appendingPathComponent(n))
    }
    return (folder, names)
}

@Suite(.serialized) struct SendingAPackage {
    /// A package goes whole, each file in pieces, its record last so that what the merge decided is there when the
    /// package becomes whole; the answer is the package as the server then has it. Sent again, nothing goes twice.
    @Test func aPackageIsSentWithItsRecordLast() async throws {
        let client = ServerClient(session: PanoramaServer.session())
        let (folder, names) = try packageFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        var progress: [PanoramaSendProgress] = []
        let p = try await client.sendPanorama(folder: folder, names: names, server: server, token: token) { progress.append($0) }
        #expect(p.id == "pano-20261220-101010" && p.state == .merged)
        let (arrived, had, filed, requests) = PanoramaServer.lock.withLock {
            (PanoramaServer.arrived, PanoramaServer.hadWhenWhole, PanoramaServer.filed[p.id] ?? [:], PanoramaServer.requests)
        }
        #expect(arrived.last == "panorama.json" && arrived.count == names.count)
        #expect(had == ["001-main.dng", "002-main.dng", "merge.json", "motion.csv"], "everything else was there when the record arrived")
        for n in names {
            #expect(filed[n] == (try Data(contentsOf: folder.appendingPathComponent(n))), "\(n) arrived as it is")
        }
        // A frame of over three megabytes went in four pieces of one.
        #expect(requests.filter { $0.hasPrefix("PATCH") && $0.contains("001-main.dng") }.count == 4)
        #expect(requests.first == "POST /api/device/push/plan")
        let total = try #require(progress.last).total
        #expect(progress.last?.sent == total && total == Int64(filed.values.reduce(0) { $0 + $1.count }))
        #expect(zip(progress, progress.dropFirst()).allSatisfy { $0.sent <= $1.sent }, "what has arrived only grows")

        // Again: every file is there, none is sent, and the package is asked for.
        let before = requests.count
        let again = try await client.sendPanorama(folder: folder, names: names, server: server, token: token)
        let after = PanoramaServer.lock.withLock { Array(PanoramaServer.requests.dropFirst(before)) }
        #expect(again.id == p.id)
        #expect(after == ["POST /api/device/push/plan", "GET /api/device/library/panoramas/\(p.id)"])
    }

    /// A shot that is no panorama: its picture goes as a photo of the phone's library, in pieces, and no panorama is asked for;
    /// sent again nothing goes; what the server does not read is said in its words.
    @Test func aShotIsSentAsAPhoto() async throws {
        let client = ServerClient(session: PanoramaServer.session())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)").appendingPathComponent("low-light-20261230-191539")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let name = "merged_low-light-20261230-191539.dng", data = Data((0..<(2 << 20) + 5).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        try data.write(to: folder.appendingPathComponent(name))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("shot.json"))
        var progress: [PanoramaSendProgress] = []
        try await client.sendShot(folder: folder, names: [name], server: server, token: token) { progress.append($0) }
        let (filed, requests) = PanoramaServer.lock.withLock { (PanoramaServer.filed["low-light-20261230-191539"] ?? [:], PanoramaServer.requests) }
        #expect(filed == [name: data] && progress.last?.share == 1)
        #expect(requests.filter { $0.hasPrefix("PATCH") }.count == 3 && !requests.contains { $0.contains("library/panoramas") })
        try await client.sendShot(folder: folder, names: [name], server: server, token: token)
        #expect(PanoramaServer.lock.withLock { Array(PanoramaServer.requests.dropFirst(requests.count)) } == ["POST /api/device/push/plan"])
        await #expect(throws: PanoramaSendError.refused(file: "shot.json", why: "shot.json isn't a file this server reads.")) {
            try await client.sendShot(folder: folder, names: ["shot.json"], server: server, token: token)
        }
        await #expect(throws: PanoramaSendError.missing("gone.dng")) {
            try await client.sendShot(folder: folder, names: ["gone.dng"], server: server, token: token)
        }
    }

    /// A plan the server forgot (it restarted) is made again and the sending goes on; a file the server refuses
    /// stops it with the server's sentence; a file gone from the phone is said.
    @Test func aPlanForgottenIsMadeAgainAndARefusalIsSaid() async throws {
        let client = ServerClient(session: PanoramaServer.session())
        let (folder, names) = try packageFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        PanoramaServer.lock.withLock { PanoramaServer.forgetPlan = true }
        let p = try await client.sendPanorama(folder: folder, names: names, server: server, token: token)
        #expect(p.state == .merged)
        let plans = PanoramaServer.lock.withLock { PanoramaServer.requests.filter { $0 == "POST /api/device/push/plan" }.count }
        #expect(plans == 2)

        try Data("x".utf8).write(to: folder.appendingPathComponent("a note.txt"))
        await #expect(throws: PanoramaSendError.refused(file: "a note.txt", why: "a note.txt has a name this server can't keep in a panorama (letters, digits, '.', '_' and '-').")) {
            _ = try await client.sendPanorama(folder: folder, names: names + ["a note.txt"], server: server, token: token)
        }
        await #expect(throws: PanoramaSendError.missing("003-main.dng")) {
            _ = try await client.sendPanorama(folder: folder, names: names + ["003-main.dng"], server: server, token: token)
        }
    }

    /// Once the first merge is filed the two further ways are on offer, each with what it needs; one asked for is
    /// another photo with its own key; one under way is stopped by its name; what the server won't do it says.
    @Test func aFurtherWayIsAskedForAndStopped() async throws {
        let client = ServerClient(session: PanoramaServer.session())
        let (folder, names) = try packageFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let sent = try await client.sendPanorama(folder: folder, names: names, server: server, token: token)
        let p = try await client.panorama(server: server, token: token, id: sent.id)
        #expect(p.ways.map(\.way) == [.phone, .larger, .server] && p.memoryFree == 8_000_000_000)
        #expect(p.standing(.larger)?.state == .offered && p.standing(.larger)?.times == 1.5)
        #expect(p.standing(.server)?.fits == false)

        let larger = try await client.mergePanorama(server: server, token: token, id: p.id, way: .larger)
        #expect(larger.standing(.larger)?.state == .merged && larger.standing(.larger)?.result?.key == "key-larger")
        #expect(larger.result?.key == "key-phone", "the first is as it was")
        await #expect(throws: ServerError.refused(status: 409, message: "It is merged that way already.")) {
            _ = try await client.mergePanorama(server: server, token: token, id: p.id, way: .larger)
        }

        let own = try await client.mergePanorama(server: server, token: token, id: p.id, way: .server)
        #expect(own.standing(.server)?.underWay == true && own.underWay)
        #expect(PanoramaWords.standing(try #require(own.standing(.server))) == "Blending · 30 %")
        let stopped = try await client.stopPanoramaMerge(server: server, token: token, id: p.id, way: .server)
        #expect(stopped.standing(.server)?.state == .cancelled && stopped.standing(.server)?.canBeAsked == true)
        let asked = PanoramaServer.lock.withLock { PanoramaServer.requests.suffix(1) }
        #expect(asked == ["DELETE /api/device/library/panoramas/\(p.id)/merge?way=server"])

        // The list has what was made of each, the offers left to a single package's answer.
        let all = try await client.panoramas(server: server, token: token)
        #expect(all.map(\.id) == [p.id] && all[0].standing(.larger)?.state == .merged && all[0].memoryFree == nil)
        await #expect(throws: ServerError.refused(status: 404, message: "No such panorama.")) {
            _ = try await client.panorama(server: server, token: token, id: "pano-nothing")
        }
    }

    /// One this phone merged goes finished: the picture, what its merge decided, then the record, and no frame. It is
    /// the first merge there; the further ways wait for the frames, which go after by themselves.
    @Test func aPanoramaMergedHereIsSentFinishedAndItsFramesAfter() async throws {
        let client = ServerClient(session: PanoramaServer.session())
        let (folder, names) = try packageFolder("pano-20261220-171717")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let picture = "merged_pano-20261220-171717.dng"
        try Data((0..<(5 << 19)).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: folder.appendingPathComponent(picture))
        let sent = try await client.sendPanorama(folder: folder, names: [picture, "merge.json", "panorama.json"], server: server, token: token)
        #expect(PanoramaServer.lock.withLock { PanoramaServer.arrived } == [picture, "merge.json", "panorama.json"])
        #expect(sent.state == .merged && sent.finished && sent.unsent == PanoramaServer.frames)
        let p = try await client.panorama(server: server, token: token, id: sent.id)
        #expect(p.ways.map(\.way) == [.phone], "nothing further is on offer without the frames")
        await #expect(throws: ServerError.refused(status: 409, message: "The phone sent the picture it made, not its frames: send them from the phone first.")) {
            _ = try await client.mergePanorama(server: server, token: token, id: p.id, way: .larger)
        }

        // Its frames after: what is there already does not go again.
        let whole = try await client.sendPanorama(folder: folder, names: names, server: server, token: token)
        #expect(PanoramaServer.lock.withLock { Array(PanoramaServer.arrived.dropFirst(3)) } == PanoramaServer.frames)
        #expect(whole.finished && whole.unsent.isEmpty && whole.result?.key == sent.result?.key)
        let ways = try await client.panorama(server: server, token: token, id: p.id).ways
        #expect(ways.map(\.way) == [.phone, .larger, .server])
    }

    /// A package this phone has not merged has no larger picture to ask for: it is not on offer, and asked for all
    /// the same, the server's sentence says why.
    @Test func withoutWhatTheMergeDecidedThereIsNoLarger() async throws {
        let client = ServerClient(session: PanoramaServer.session())
        let (folder, names) = try packageFolder("pano-20261220-121212", decided: false)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let p = try await client.sendPanorama(folder: folder, names: names, server: server, token: token)
        let one = try await client.panorama(server: server, token: token, id: p.id)
        #expect(one.ways.map(\.way) == [.phone, .server])
        do {
            _ = try await client.mergePanorama(server: server, token: token, id: p.id, way: .larger)
            Issue.record("a larger picture was made of nothing decided")
        } catch let ServerError.refused(status, message) {
            #expect(status == 409 && message.hasPrefix("There is no larger picture to make of it"))
        }
    }
}
