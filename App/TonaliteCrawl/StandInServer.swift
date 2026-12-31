// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A stand-in Tonalité server for the crawl (docs/CRAWL.md, "The stand-in server"): plain HTTP on this machine's
// loopback, which a debug build may pair with. It answers what the app asks of a server in library mode
// (tonality-editor, docs/DEVICES.md, "Library mode's routes"): pairing and capabilities with the `library` grant,
// one root with one folder, a recent photo, its metadata, a made-up proxy and thumbnail, its edit and history, and
// saves — a conflict when the test asks for one (`conflictNext`), the connection dropped unanswered when it asks for
// that (`failSaves`, a server out of reach); the event stream (`GET /api/device/library/events`, the server's S-43),
// which says `edit` after every write to a photo's history, and which a test may write to as another device would
// (`editElsewhere`); and masks for the phone's own photos (DEVICES.md,
// "Order", step 2): claims and their proof, uploads checked by their SHA-1, a subject and a sky; and, when a test
// asks (`panoramas`), a panorama's package taken and merged (DEVICES.md, "Panoramas" and "Three ways"; the server's
// S-41 and S-45): the plan, each file in pieces, the packages it holds, and each way of one asked for, followed and
// given up. Nothing is a real photo; the shapes are the
// server's, so the app's screens are walked as they would be against one.

import Compression
import CryptoKit
import Foundation
import ImageIO
import Network
import UIKit

final class StandInServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "stand-in server")
    private let lock = NSLock()
    /// The base URL once listening.
    private(set) var base: URL?

    // The server's state, under `lock`.
    private var codes: Set<String> = []
    private var devices: [String: (name: String, token: String)] = [:]
    private var recent: [(key: String, name: String)] = [("a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", "IMG_0001.JPG")]
    private var histories: [String: [[String: Any]]] = [:]
    private var heads: [String: String] = [:]
    /// The next save answers a conflict on the exposure, as the server does when the same setting was set two ways.
    var conflictNext = false
    /// The NEF's edit has a Saturation past its slider's end, as one saved before the server kept them to it (its S-75)
    /// may, and a save is kept to it, its answer saying so. `saturationsSent`: what each save came with.
    var clamps = false
    private(set) var saturationsSent: [Double] = []
    /// It takes the phone's takes, and says where files go (the server's S-72): the folder its videos are filed in, by
    /// name. Nil, a server older than that, without a videos folder. `footageAsked`: the days it was asked about.
    var footageFolder: String?
    private(set) var footageAsked: [String] = []
    /// The phone's photos the server holds, by SHA-1; which device has proved or sent each; open challenges.
    private var held: [String: Data] = [:]
    private var proved: Set<String> = []
    private var challenges: [String: String] = [:]
    /// Photos whose subject's edge was refined ("Refine edges").
    private var refined: Set<String> = []
    /// The mask set names two people, each with a mask of their own (`person-1`, `person-2`), the first with a face,
    /// as the server's add-on `segment-sam21` makes them (its S-26; `contract/server/device-masks.json`).
    var people = false
    /// Answers `…/render` (the server's S-18): the NEF's lens profile, as the server's example has it, and its LUT's
    /// file. Off, the stand-in is a server older than that.
    var renders = false
    /// The NEF is a RAW whose file carries a camera profile, its edit renders with it (`cameraProfile: "file"`), and
    /// `…/render` names the profile's route. `profileFailures`: how many askings of it fail first, as a server in
    /// trouble would.
    var profiles = false
    var profileFailures = 0
    /// The NEF is a RAW whose edit's film names a colour stock (`film.stock`), and `…/render` names the stock's routes,
    /// which answer its model (`slide`) and profile. `slideFailures`: how many askings of the stock fail first.
    var slides = false
    var slideFailures = 0
    /// The two choices made on the phone (White balance's Profile, Colour film look's stock): the NEF is a RAW whose
    /// file carries a camera profile (its meta names it) and whose edit has colour film with neither a stock nor the
    /// file's profile; the server lists its stocks (`…/stocks`), and answers the stock's and the profile's routes.
    var choices = false
    private var profilesOn: Bool { profiles || choices }
    private var slidesOn: Bool { slides || choices }
    /// The stocks as `…/stocks` lists them: a black-and-white one, which the colour section leaves out, and the slide.
    nonisolated(unsafe) static let stockList: [[String: Any]] = [
        ["id": "stand-in-mono", "name": "Stand-in mono", "maker": "Stand-in", "kind": "black-and-white",
         "sheet": ["title": "none", "date": "2026-12"]],
        ["id": slideID, "name": "Stand-in slide", "maker": "Stand-in", "kind": "colour",
         "sheet": ["title": "Stand-in datasheet", "publication": "S-1", "date": "2026-12"]],
    ]
    static let slideID = "stand-in-slide"
    /// A stock's file as `…/stocks/{id}/file` answers it: one of the engine's test stocks under the stand-in's id and
    /// name (Import a stock file… → From the server).
    static func stockFile(_ fixture: String, id: String, name: String) -> Data {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = repo.appendingPathComponent("Packages/TonaliteKit/Tests/DevelopTests/Fixtures/\(fixture)")
        guard let data = try? Data(contentsOf: url),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Data() }
        object["id"] = id
        object["name"] = name
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
    /// The stand-in stock as `…/stocks/{id}` answers (`slide::SlideModel` as its `slide`): a Gaussian sensitivity per
    /// layer, ISO 100, a response table 9 on a side.
    nonisolated(unsafe) static let slideStock: [String: Any] = [
        "id": slideID, "name": "Stand-in slide", "maker": "Stand-in", "kind": "colour", "sheet": ["title": "none"],
        "model": NSNull(),
        "slide": [
            "id": slideID, "name": "Stand-in slide",
            "sensitivity": slideSensitivity,
            "iso": 100, "offsets": [1.19, 1.2, 1.18], "scale": 1 / 4.8, "side": 9,
        ] as [String: Any],
    ]
    static let slideSensitivity: [[Double]] = [640.0, 545, 450].map { (c: Double) -> [Double] in
        (0..<36).map { (i: Int) -> Double in
            let x: Double = (380 + 10 * Double(i) - c) / 35
            return exp(-x * x)
        }
    }
    /// Its profile as `…/stocks/{id}/profile` answers (`SlideProfile::to_bytes`): a slide that darkens each channel
    /// along its own layer's log H, warmer than neutral, so that a screenshot shows it was applied.
    static let slideProfile: Data = {
        var out = Data()
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        let side = 9
        for v: UInt32 in [0x4C53_4353, 1, UInt32(side), 0] { put(v) }
        for v: Float in [1.19, 1.2, 1.18, Float(1 / 4.8)] { put(v.bitPattern) }
        func density(_ x: Double) -> Double { 0.1 + 3.2 / (1 + exp((x - 0.52) / 0.06)) }
        for z in 0..<side { for y in 0..<side { for x in 0..<side {
            let n = Double(side - 1)
            let d: [Double] = [density(Double(x) / n), density(Double(y) / n), density(Double(z) / n)]
            let warm: [Double] = [0.0, 0.1, 0.35]
            for k in 0..<3 {
                let l: Double = -(d[k] + warm[k]) * log2(10.0)
                put(Float(l).bitPattern)
            }
            put(Float(0).bitPattern)
        } } }
        return out
    }()
    /// The stand-in camera profile, as `…/camera-profile` answers (`tonality_color::dcp::Profile`): sRGB's primaries
    /// under D50 as its forward matrix, and a HueSatMap that turns saturated colours 40° and deepens them, so that a
    /// screenshot shows it was applied.
    nonisolated(unsafe) static let cameraProfile: [String: Any] = [
        "name": "Stand-in",
        "forward": [[6504, [[0.4360747, 0.3850649, 0.1430804], [0.2225045, 0.7168786, 0.0606169], [0.0139322, 0.0971045, 0.7141733]]] as [Any]],
        "hueSat": [[6504, ["dims": [6, 2, 1], "data": (0..<6).flatMap { _ in [0, 1, 1, 40, 1.2, 1] as [Double] }, "srgb": false] as [String: Any]] as [Any]],
        "look": NSNull(),
    ]
    /// The stand-in LUT the NEF's edit names when `renders`: a 2-point cube, its id the server's (SHA-256's first 16).
    /// A comment of its own for each stand-in server, so a simulator that kept an earlier test's LUT still has to fetch
    /// this one: one for the whole run (a static) was fetched by the first test of the crawl that rendered, and the
    /// ones after found it kept.
    let lutFile = Data("TITLE \"Stand-in look\"\n# \(UUID().uuidString)\nLUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n0.9 0.9 0.8\n".utf8)
    var lutID: String { SHA256.hash(data: lutFile).map { String(format: "%02x", $0) }.joined().prefix(16).description }
    /// The NEF's lens profile at full strength, as opcodes (contract/server/device-render.json).
    nonisolated(unsafe) static let nefLens: [String: Any] = ["center": [0.5, 0.5], "fixVignetteRadial": ["k": [0.2511673423731902, -0.2437849597746682, 0.29179705027414926, -0.12651849653492542, 0.13128477733513147], "maxError": 0.000392849776132298], "frame": [5584, 3728], "label": "lensfun: Nikon AF-S Nikkor 85mm f/1.8G 179", "profile": "lensfun:Nikon/Nikon AF-S Nikkor 85mm f/1.8G 179", "source": "lensfun", "strength": ["distortion": 100.0, "lateralCa": 100.0, "vignetting": 100.0], "warpRectilinear": ["maxError": 1.9175323999906675e-05, "planes": [[0.9964433634151176, 0.004000925210424603, 0.0006574125789333147, -0.0010450351082013786, 0.0, 0.0], [0.9964652889032932, 0.004025433052967193, 0.0006578170080120252, -0.001045159251893849, 0.0, 0.0], [0.9963871661102152, 0.004025760071770851, 0.000657775697073339, -0.0010450799731803796, 0.0, 0.0]]], "zoom": 0.9977402844351672]
    /// A NEF the stand-in sends as its mosaic and original (the server's S-23), listed in the folder beside the
    /// others; nil, the stand-in is a server older than that (no `library` in its capabilities).
    var mosaic: Mosaic?
    /// A developed photo (a JPEG or HEIC) the stand-in has no mosaic for (`…/mosaic` answers 422, as the server's for
    /// a file LibRaw can't unpack) but sends as its original, listed in the folder beside the others: the loupe's
    /// file for a server photo without a mosaic (ServerPhotoCrawl's loupe tests).
    var plain: URL?

    /// What the stand-in answers for the photo's `…/mosaic`, `…/mosaic/data` and `…/original`. Made the only way this
    /// side may make it (docs/CLEAN-ROOM.md): the server's description's shape (contract/server/device-mosaic.json)
    /// filled with the phone's own unpack of the file (`raw-unpack <nef> samples.mosaic > unpack.json`, which
    /// dev/crawl runs on the NEF it is given): nothing of LibRaw's behaviour is invented.
    struct Mosaic {
        let name: String
        let original: URL
        let width: Int, height: Int
        let description: [String: Any]
        /// The samples as a zlib stream (RFC 1950), as the server deflates them.
        let stream: Data
        let etag: String
        let color: [String: Any]

        /// From a folder dev/crawl made: `unpack.json`, `samples.mosaic` (MosaicFile.swift's layout: a 108-byte
        /// header, then the samples) and `original.txt`, the NEF's path.
        init(folder: URL, key: (String) -> String) throws {
            let unpack = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("unpack.json"))) as? [String: Any] ?? [:]
            let path = try String(contentsOf: folder.appendingPathComponent("original.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            original = URL(fileURLWithPath: path)
            name = original.lastPathComponent
            let file = try Data(contentsOf: folder.appendingPathComponent("samples.mosaic"))
            let samples = file.dropFirst(108)
            width = unpack["width"] as? Int ?? 0
            height = unpack["height"] as? Int ?? 0
            guard width > 0, height > 0, samples.count == width * height * 2 else {
                throw NSError(domain: "stand-in", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(samples.count) bytes for \(width) × \(height)"])
            }
            stream = Self.zlib(Data(samples))
            // A new ETag each run: the app's cache, kept between runs on the simulator, doesn't answer for this one.
            etag = "\"m1-\(Insecure.MD5.hash(data: samples).map { String(format: "%02x", $0) }.joined())-\(UUID().uuidString.prefix(8))\""
            let k = key(name)
            let period = unpack["period"] as? Int ?? 2
            let small = unpack["pattern"] as? [[Int]] ?? []
            let pattern = (0..<6).map { y in (0..<6).map { x in small.isEmpty ? 0 : small[y % period][x % period] } }
            let wb = unpack["asShotMul"] as? [Double] ?? [1, 1, 1]
            color = ["asShotMul": wb, "baselineExposure": NSNull(), "calibrations": unpack["calibrations"] ?? []]
            let crop = unpack["crop"] as? [Int] ?? []
            description = [
                "assetKey": k, "libraw": "stand-in",
                "samples": [
                    "route": "/api/device/library/assets/\(k)/mosaic/data", "width": width, "height": height,
                    "format": "u16le", "length": samples.count, "encoding": "deflate", "bytes": stream.count,
                    "etag": etag, "asUnpacked": true,
                ] as [String: Any],
                "ingest": [
                    "black": unpack["black"] ?? [], "white": unpack["white"] ?? 0, "pattern": pattern, "period": period,
                    "crop": crop.count == 4 ? crop : NSNull(), "flip": unpack["flip"] ?? 0, "wb": wb,
                    "clip": unpack["clip"] ?? 0.985, "color": color,
                ] as [String: Any],
                "readings": [:] as [String: Any],
            ]
        }

        static func zlib(_ data: Data) -> Data {
            var out = Data([0x78, 0x9C])
            var deflated = [UInt8](repeating: 0, count: data.count + 4096)
            let n = data.withUnsafeBytes { src in
                compression_encode_buffer(&deflated, deflated.count, src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
            out.append(contentsOf: deflated.prefix(n))
            var (a, b): (UInt32, UInt32) = (1, 0)
            data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var i = 0
                while i < bytes.count {
                    let end = min(i + 5552, bytes.count)
                    while i < end { a &+= UInt32(bytes[i]); b &+= a; i += 1 }
                    a %= 65521; b %= 65521
                }
            }
            let v = b << 16 | a
            out.append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
            return out
        }
    }

    /// Saves the server had to merge, made from a version no longer the head.
    private(set) var mergedSaves = 0
    /// Every request's method and path, in order.
    private(set) var requests: [String] = []
    /// How many `PUT …/edit` to drop the connection of, unanswered, as a server out of reach would (the phone's save
    /// kept and sent again, EditSaveQueue.swift); how many were.
    var failSaves = 0
    private(set) var droppedSaves = 0
    /// The event streams open (`GET /api/device/library/events`), to push to; the last event's number.
    private var streams: [NWConnection] = []
    private var eventSeq = 0
    private var keepAlive: DispatchSourceTimer?

    static let width = 512, height = 384

    // MARK: Listening

    func start() throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port?.rawValue else { throw NSError(domain: "stand-in", code: 1) }
        let url = URL(string: "http://127.0.0.1:\(port)")!
        base = url
        return url
    }

    func stop() {
        listener?.cancel()
        listener = nil
        keepAlive?.cancel()
        keepAlive = nil
        lock.withLock { streams.forEach { $0.cancel() }; streams = [] }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        let buffer = Received()
        @Sendable func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
                guard let self else { return }
                if let data { buffer.data.append(data) }
                if let request = Self.request(from: buffer.data) {
                    // The event stream stays open; events are pushed to it as they happen.
                    if request.method == "GET", request.path.hasPrefix("/api/device/library/events") {
                        self.stream(connection, request)
                        return
                    }
                    // A server out of reach: the connection goes without an answer.
                    if request.method == "PUT", request.path.hasSuffix("/edit"), self.dropSave() {
                        connection.cancel()
                        return
                    }
                    // A save takes its time, as a server's over the network does: a second save asked meanwhile
                    // must name the version the first one made (the owner's merged saves, 2026-12-19).
                    if request.method == "PUT", request.path.hasSuffix("/edit") { Thread.sleep(forTimeInterval: 1.5) }
                    let response = self.answer(request)
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                } else if done || error != nil {
                    connection.cancel()
                } else {
                    read()
                }
            }
        }
        read()
    }

    private func dropSave() -> Bool {
        lock.withLock {
            guard failSaves > 0 else { return false }
            failSaves -= 1
            droppedSaves += 1
            return true
        }
    }

    // MARK: The event stream (the server's S-43; TimelineSync.swift listens)

    /// `GET /api/device/library/events`: the stream's head, `ready` with its id, then each event as it is pushed; a
    /// keep-alive comment every 25 seconds, as the server's.
    private func stream(_ connection: NWConnection, _ r: Request) {
        let bearer = r.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        let known = lock.withLock { devices.contains { $0.value.token == bearer } }
        guard known else {
            connection.send(content: text(401, "Unauthorized"), completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        lock.lock()
        requests.append("GET /api/device/library/events")
        eventSeq += 1
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
            + "id: s-\(eventSeq)\nevent: ready\ndata: {}\n\n"
        streams.append(connection)
        if keepAlive == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 25, repeating: 25)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let open = self.lock.withLock { self.streams }
                for c in open { c.send(content: Data(": keep-alive\n\n".utf8), completion: .contentProcessed { _ in }) }
            }
            timer.resume()
            keepAlive = timer
        }
        lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.lock.withLock { self?.streams.removeAll { $0 === connection } }
            default: break
            }
        }
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    }

    /// An `edit` event for `key`'s head, to every stream open: `{key, head, etag, at}` as the server sends it after a
    /// write to a photo's history (contract/server/event-edit.json). Called under `lock`.
    private func pushEdit(_ key: String) {
        let h = head(key)
        let etag = node(key, h)?["etag"] as? String ?? ""
        let payload: [String: Any] = ["key": key, "head": h, "etag": etag, "at": Int(Date().timeIntervalSince1970 * 1000)]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        eventSeq += 1
        let frame = Data("id: s-\(eventSeq)\nevent: edit\ndata: ".utf8) + data + Data("\n\n".utf8)
        for c in streams { c.send(content: frame, completion: .contentProcessed { _ in }) }
    }

    /// Another device's save of `key` (the browser's, say): the head's edit with its exposure at `exposureEV`, as a
    /// new version, and its `edit` event to the streams open. The new head's id.
    @discardableResult
    func editElsewhere(_ key: String, exposureEV: Double) -> String {
        lock.lock()
        defer { lock.unlock() }
        var edit = node(key, head(key))?["edit"] as? [String: Any] ?? [:]
        edit["exposure"] = ["ev": exposureEV]
        let id = commit(key, edit: edit, parent: head(key), kind: "save", session: "web")
        pushEdit(key)
        return id
    }

    /// How many event streams the phone has open.
    var streamsOpen: Int { lock.withLock { streams.count } }
    /// How many requests have come, and the ones from the `n`th on.
    var requestCount: Int { lock.withLock { requests.count } }
    func requests(from n: Int) -> [String] { lock.withLock { Array(requests.dropFirst(n)) } }

    /// What a connection has sent so far. Unchecked Sendable: the connection calls back on the server's queue, and the
    /// next receive is asked for only from the last one's callback, so one callback at a time ever touches it.
    private final class Received: @unchecked Sendable {
        var data = Data()
    }

    struct Request {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var body: Data
    }

    /// A whole request once its headers and `Content-Length` of body have arrived.
    private static func request(from data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1)
        var query: [String: String] = [:]
        if parts.count == 2 {
            for item in parts[1].split(separator: "&") {
                let kv = item.split(separator: "=", maxSplits: 1)
                query[String(kv[0])] = kv.count == 2 ? String(kv[1]).removingPercentEncoding ?? String(kv[1]) : ""
            }
        }
        return Request(method: String(first[0]), path: String(parts[0]), query: query, headers: headers, body: Data(body.prefix(length)))
    }

    // MARK: Answering

    private func response(_ status: Int, _ body: Data, type: String = "application/json", extra: [String: String] = [:]) -> Data {
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : status == 204 ? "No Content" : "Nope")\r\n"
        head += "Content-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }

    private func json(_ status: Int = 200, _ object: Any) -> Data {
        response(status, (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    private func text(_ status: Int, _ message: String) -> Data {
        response(status, Data(message.utf8), type: "text/plain")
    }

    private func answer(_ r: Request) -> Data {
        lock.lock()
        defer { lock.unlock() }
        requests.append("\(r.method) \(r.path)")
        let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
        switch (r.method, r.path) {
        case ("POST", "/api/devices/pairings"):
            let code = Self.hex(32)
            codes.insert(code)
            return json(200, ["code": code, "server": base?.absoluteString ?? "", "link": "", "qr": "", "expiresIn": 600])
        case ("GET", "/api/devices"):
            return json(200, devices.map { ["id": $0.key, "name": $0.value.name, "grants": ["helper", "library"]] })
        case ("POST", "/api/device/pair"):
            guard let code = body["code"] as? String, codes.remove(code) != nil else {
                return text(403, "That code has been used or has expired. Make a new one in Settings → Devices.")
            }
            let id = Self.hex(16), token = Self.hex(48)
            devices[id] = (body["name"] as? String ?? "phone", token)
            return json(200, ["deviceId": id, "token": token])
        case ("POST", "/stand-in/conflict"):
            conflictNext = true
            return response(204, Data())
        default:
            break
        }
        guard r.path.hasPrefix("/api/device/") else { return text(404, "Not here.") }
        let bearer = r.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        guard let device = devices.first(where: { $0.value.token == bearer }) else { return text(401, "Unauthorized") }
        switch (r.method, r.path) {
        case ("GET", "/api/device/capabilities"):
            var offers: [String: Any] = [
                "server": "stand-in", "version": "0", "modules": ["devices", "video"],
                "device": ["id": device.key, "name": device.value.name, "grants": ["helper", "library"]],
                "limits": ["upload": 2_000_000_000, "device": 20_000_000_000, "keepDays": 7],
                "footage": ["videos": footageFolder != nil],
                "masks": ["assets": true],
                "build": ["version": "0.0.0", "revision": "standin"],
                "library": mosaic == nil && plain == nil ? NSNull() : ["originals": true, "mosaic": true] as Any,
                // A panorama's package taken and merged (the server's S-41 and S-45): null from a server before them.
                "panoramas": panoramaOffer,
                // The event stream, with photo edits on it (the server's S-43; contract/server/capabilities.json).
                "events": ["path": "/api/device/library/events", "kinds": ["timeline", "edit"], "resume": true],
            ]
            if let folder = footageFolder {
                offers["storage"] = ["path": "/api/device/storage", "revision": folder.count]
                // It exports timelines: one with a video it hasn't got offers to send it.
                offers["video"] = ["render": false, "develop": false, "steady": false, "timelines": true, "formats": false]
            }
            return json(200, offers)
        case ("GET", "/api/device/storage"):
            guard let folder = footageFolder else { return text(404, "Not here.") }
            let day = r.query["day"] ?? "2026-12-27"
            footageAsked.append(r.query["day"] ?? "today")
            let etag = "\"\(folder)-\(day)\""
            if r.headers["if-none-match"] == etag { return response(304, Data(), extra: ["ETag": etag]) }
            // contract/server/device-storage.json, this server's folder and day in it; its imports go to Immich.
            func kind(_ kind: String, _ label: String, _ folder: String, _ path: String?) -> [String: Any] {
                ["kind": kind, "label": label, "folder": folder, "path": path as Any? ?? NSNull(), "immich": path == nil,
                 "example": path.map { "\(folder) › \($0)" } ?? "\(folder), filed by Immich's storage template"]
            }
            let body = try? JSONSerialization.data(withJSONObject: ["revision": folder.count, "day": day, "kinds": [
                kind("photos", "Photos", "Editing", "2026/\(day)/IMG_0001.DNG"),
                kind("clips", "A camera's clips", folder, "2026/\(day)/C0001.MP4"),
                kind("takes", "The phone's takes", folder, "2026/\(day)/run-20261226-101500-camera/take-01/mosaic.mov"),
                kind("imports", "The phone's films and pictures", "Your Immich library", nil),
            ]] as [String: Any])
            return response(200, body ?? Data(), extra: ["ETag": etag])
        case ("DELETE", "/api/device/self"):
            devices[device.key] = nil
            return response(204, Data())
        case ("GET", "/api/device/library/folders"):
            return json(200, [["index": 2, "name": "Editing folder"]])
        case ("GET", "/api/device/library/folders/2/list"):
            let dir = r.query["dir"] ?? ""
            if dir.isEmpty {
                return json(200, ["root": "Editing folder", "dir": "", "folders": ["2026"], "files": [], "truncated": false])
            }
            return json(200, [
                "root": "Editing folder", "dir": dir, "folders": [],
                "files": [
                    ["name": "IMG_0001.JPG", "size": 4_100_000, "modified": 1_765_700_000, "edited": true],
                    ["name": "DSC_0096.NEF", "size": 41_000_000, "modified": 1_765_600_000, "edited": false],
                ] + (mosaic.map { [["name": $0.name, "size": 43_000_000, "modified": 1_765_600_000, "edited": false]] } ?? [])
                  + // A photo of the folder's own name (the simulator's samples have one) is listed once.
                    (plain.map { $0.lastPathComponent == "IMG_0001.JPG" ? [] : [["name": $0.lastPathComponent, "size": 5_000_000, "modified": 1_765_600_000, "edited": false]] } ?? []),
                "truncated": false,
            ])
        case ("POST", "/api/device/library/folders/2/open"):
            let path = body["path"] as? String ?? ""
            let name = String(path.split(separator: "/").last ?? "")
            let key = Self.key(for: name)
            recent.removeAll { $0.key == key }
            recent.insert((key, name), at: 0)
            return json(200, ["key": key])
        case ("POST", "/api/device/library/recent/remove"):
            let keys = Set(body["keys"] as? [String] ?? [])
            recent.removeAll { keys.contains($0.key) }
            return json(200, recent.map { ["assetKey": $0.key, "fileName": $0.name, "openedAt": "2026-12-15T12:00:00Z"] })
        case ("GET", "/api/device/library/stocks") where slidesOn:
            return json(200, Self.stockList)
        case ("GET", "/api/device/library/stocks/\(Self.slideID)") where slidesOn:
            if slideFailures > 0 {
                slideFailures -= 1
                return text(500, "The stock couldn't be read.")
            }
            return json(200, Self.slideStock)
        case ("GET", "/api/device/library/stocks/stand-in-mono/file") where slidesOn:
            return response(200, Self.stockFile("synthetic-stock.json", id: "stand-in-mono", name: "Stand-in mono"))
        case ("GET", "/api/device/library/stocks/\(Self.slideID)/file") where slidesOn:
            return response(200, Self.stockFile("synthetic-colour-stock.json", id: Self.slideID, name: "Stand-in slide"))
        case ("GET", "/api/device/library/stocks/\(Self.slideID)/profile") where slidesOn:
            return response(200, Self.slideProfile, type: "application/octet-stream")
        case ("GET", let p) where renders && p == "/api/device/library/luts/\(lutID)/file":
            return response(200, lutFile, type: "text/plain")
        case ("GET", "/api/device/library/recent"):
            return json(200, recent.map { ["assetKey": $0.key, "fileName": $0.name, "openedAt": "2026-12-15T12:00:00Z"] })
        default:
            break
        }
        // A panorama's package, sent and merged (the stand-in's panoramas, below).
        if panoramas, let answer = panorama(r, body: body, device: device.key) { return answer }
        // The phone's own photos (DeviceAssets.swift).
        let parts = r.path.split(separator: "/").map(String.init)
        if parts.count >= 4, parts[2] == "assets" { return asset(r, Array(parts.dropFirst(3)), body: body, device: device.key) }
        // A photo's routes.
        guard parts.count >= 6, parts[2] == "library", parts[3] == "assets" else { return text(404, "Not here.") }
        let key = parts[4], what = parts[5]
        let merge = mergeName(key)
        let name = recent.first { $0.key == key }?.name ?? merge ?? "IMG_0001.JPG"
        if let m = mosaic, key == Self.key(for: m.name) {
            switch (r.method, what) {
            case ("GET", "meta"):
                return json(200, ["assetKey": key, "fileName": m.name, "processVersion": 12, "info": [
                    "make": "Nikon", "model": "D5", "lens": "", "width": m.width, "height": m.height, "orientationFlip": 0,
                    "sensor": "bayer", "iso": 100, "color": m.color, "sourceKind": "raw",
                ] as [String: Any]])
            case ("GET", "mosaic") where parts.count == 6:
                return json(200, m.description)
            case ("GET", "mosaic") where parts.count == 7 && parts[6] == "data":
                if r.headers["if-none-match"] == m.etag { return response(304, Data(), extra: ["ETag": m.etag]) }
                // As the server: deflate on the way to a client that takes it (URLSession undoes it), else the
                // zlib stream as itself.
                if r.headers["accept-encoding"]?.contains("deflate") == true {
                    return response(200, m.stream, type: "application/octet-stream", extra: ["ETag": m.etag, "Content-Encoding": "deflate"])
                }
                return response(200, m.stream, type: "application/zlib", extra: ["ETag": m.etag])
            case ("GET", "original"):
                guard let data = try? Data(contentsOf: m.original) else { return text(404, "Not here.") }
                return response(200, data, type: "image/x-nikon-nef",
                                extra: ["ETag": "\"\(Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined())\"",
                                        "Content-Disposition": "attachment; filename=\"\(m.name)\""])
            default:
                break
            }
        }
        if let plain, key == Self.key(for: plain.lastPathComponent) {
            switch (r.method, what) {
            case ("GET", "meta"):
                let size = Self.pixelSize(plain)
                return json(200, ["assetKey": key, "fileName": plain.lastPathComponent, "processVersion": 12, "info": [
                    "make": "Stand-in", "model": "", "lens": "", "width": size.width, "height": size.height,
                    "orientationFlip": 0, "sensor": "bayer", "iso": 100,
                    "color": ["asShotMul": [1, 1, 1], "calibrations": [["temperatureK": 6504, "xyzToCamera": [
                        [3.2406, -1.5372, -0.4986], [-0.9689, 1.8758, 0.0415], [0.0557, -0.2040, 1.0570],
                    ]]]] as [String: Any],
                    // A DNG (a ProRAW: a linear DNG, which the server decodes itself) is a RAW; anything else developed.
                ].merging(plain.pathExtension.lowercased() == "dng" ? ["sourceKind": "raw"] : ["sourceKind": "developed", "sourceSpace": "srgb"]) { $1 } as [String: Any]])
            case ("GET", "mosaic"):
                return text(422, "LibRaw can't unpack \(plain.lastPathComponent).")
            case ("GET", "original"):
                guard let data = try? Data(contentsOf: plain) else { return text(404, "Not here.") }
                let etag = "\"\(Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined())\""
                if r.headers["if-none-match"] == etag { return response(304, Data(), extra: ["ETag": etag]) }
                return response(200, data, type: plain.pathExtension.lowercased() == "dng" ? "image/x-adobe-dng" : "image/jpeg",
                                extra: ["ETag": etag, "Content-Disposition": "attachment; filename=\"\(plain.lastPathComponent)\""])
            default:
                break
            }
        }
        switch (r.method, what) {
        case ("GET", "meta"):
            var info: [String: Any] = [
                "make": "Stand-in", "model": "", "lens": "", "width": Self.width, "height": Self.height,
                "orientationFlip": 0, "sensor": "bayer", "iso": 100, "shutterS": 0.01, "aperture": 4, "focalLengthMm": 50,
                "capturedUnix": 1_765_600_000,
                "color": [
                    "asShotMul": [1, 1, 1],
                    "calibrations": [["temperatureK": 6504, "xyzToCamera": [
                        [3.2406, -1.5372, -0.4986], [-0.9689, 1.8758, 0.0415], [0.0557, -0.2040, 1.0570],
                    ]]],
                ],
                "sourceKind": "developed", "sourceSpace": "srgb",
            ]
            // With a camera profile, the NEF is the RAW it is named for.
            if profilesOn || slidesOn, key == Self.key(for: "DSC_0096.NEF") {
                info["sourceKind"] = "raw"
                info["sourceSpace"] = nil
                // The profile its file carries, by name (`color.profile`, `dcp::Profile`), as White balance shows it.
                if profilesOn, var color = info["color"] as? [String: Any] {
                    color["profile"] = Self.cameraProfile
                    info["color"] = color
                }
            }
            // A merge filed here says where its picture is whole, as the server's merges do (its S-52:
            // `info.userCrop`, a DNG's DefaultUserCrop): never edited, it opens cropped to that.
            if merge != nil { info["userCrop"] = Self.mergeWhole }
            return json(200, ["assetKey": key, "fileName": name, "processVersion": 12, "info": info])
        case ("GET", "proxy"):
            let (w, h) = (Self.width, Self.height)
            return response(200, Self.proxy(w, h), type: "application/x-tonality-rgba16f",
                            extra: ["X-Width": String(w), "X-Height": String(h), "X-Process-Version": "12"])
        case ("GET", "thumb"):
            return response(200, Self.thumbnail(), type: "image/jpeg")
        case ("GET", "edit"):
            return json(200, state(key))
        case ("GET", "history"):
            return json(200, ["head": head(key), "photoHead": head(key), "nodes": nodes(key), "copies": []])
        case ("PUT", "edit"):
            var body = body, kept: [String: Any] = [:]
            if clamps, var edit = body["edit"] as? [String: Any] {
                let sent = edit["saturation"] as? Double ?? 0
                saturationsSent.append(sent)
                if sent > 100 {
                    edit["saturation"] = 100.0
                    (body["edit"], kept) = (edit, ["clamped": ["saturation"]])
                }
            }
            let answer = json(200, save(key, body).merging(kept) { a, _ in a })
            pushEdit(key)
            return answer
        case ("GET", "render") where renders:
            let edit = node(key, head(key))?["edit"] as? [String: Any] ?? [:]
            let lens = edit["lens"] as? [String: Any]
            var lut: Any = NSNull(), needs: [[String: Any]] = []
            if let l = edit["lut"] as? [String: Any], let id = l["id"] as? String {
                lut = ["id": id, "name": l["name"] ?? "", "amount": l["amount"] ?? 100, "space": "srgb",
                       "file": "/api/device/library/luts/\(id)/file"]
                needs = [["kind": "module", "name": "luts"], ["kind": "lut", "id": id, "name": l["name"] ?? ""]]
            }
            let profile: Any = key == Self.key(for: "DSC_0096.NEF") ? Self.nefLens : NSNull()
            let camera: Any = profilesOn && edit["cameraProfile"] as? String == "file"
                ? ["id": "file", "name": "Stand-in", "route": "/api/device/library/assets/\(key)/camera-profile"] : NSNull()
            var film: Any = NSNull()
            if slidesOn, let id = (edit["film"] as? [String: Any])?["stock"] as? String, !id.isEmpty {
                let at = "/api/device/library/stocks/\(id)"
                film = ["id": id, "route": at, "file": at + "/file", "profile": at + "/profile"]
                needs += [["kind": "module", "name": "film"], ["kind": "stock", "id": id]]
            }
            return json(200, ["assetKey": key, "etag": "e", "needs": needs, "lens": lens == nil ? NSNull() : profile,
                              "lensProfile": profile, "cameraProfile": camera, "filmStock": film, "lut": lut,
                              "monochromeStock": NSNull()])
        case ("GET", "camera-profile") where profilesOn && key == Self.key(for: "DSC_0096.NEF"):
            if profileFailures > 0 {
                profileFailures -= 1
                return text(500, "The profile couldn't be read.")
            }
            return json(200, Self.cameraProfile)
        // The photo's versions (docs/PEER.md P-16, the browser's routes for a device).
        case ("POST", "history") where parts.count == 7 && parts[6] == "checkout":
            guard let id = body["node"] as? String, node(key, id) != nil else { return text(404, "No such version.") }
            heads[key] = id
            pushEdit(key)
            return json(200, state(key))
        case ("PUT", "history") where parts.count == 8 && parts[7] == "label":
            guard let i = nodes(key).firstIndex(where: { $0["id"] as? String == parts[6] }) else { return text(404, "No such version.") }
            histories[key]![i]["label"] = body["label"] as? String
            pushEdit(key)
            return json(200, state(key))
        case ("DELETE", "history") where parts.count == 8 && parts[7] == "after":
            guard let i = nodes(key).firstIndex(where: { $0["id"] as? String == parts[6] }) else { return text(404, "No such version.") }
            histories[key]!.removeSubrange((i + 1)...)
            heads[key] = parts[6]
            pushEdit(key)
            return json(200, state(key))
        default:
            return text(404, "Not here.")
        }
    }

    // MARK: The phone's own photos

    private func asset(_ r: Request, _ parts: [String], body: [String: Any], device: String) -> Data {
        let key = parts[0], rest = Array(parts.dropFirst())
        let mine = proved.contains(device + key)
        switch (r.method, rest) {
        case ("POST", ["claim"]):
            guard held[key] != nil else { return text(404, "Not here.") }
            let nonce = Self.hex(64)
            challenges[nonce] = device + key
            return json(200, ["nonce": nonce, "expiresIn": 600, "proved": mine])
        case ("POST", ["claim", "answer"]):
            guard let nonce = body["nonce"] as? String, challenges.removeValue(forKey: nonce) == device + key,
                  let file = held[key] else { return text(409, "No challenge waits for that nonce.") }
            let answer = SHA256.hash(data: Data(nonce.utf8) + file).map { String(format: "%02x", $0) }.joined()
            guard answer == body["answer"] as? String else { return text(403, "That answer is not the photo's.") }
            proved.insert(device + key)
            return json(200, ["key": key, "uploaded": false, "size": 0, "expiresIn": 604_800])
        case ("PUT", []):
            let sha = Insecure.SHA1.hash(data: r.body).map { String(format: "%02x", $0) }.joined()
            guard sha == key, !(r.query["name"] ?? "").isEmpty else { return text(422, "The file is not the key's.") }
            held[key] = r.body
            proved.insert(device + key)
            return json(201, ["key": key, "uploaded": true, "size": r.body.count, "expiresIn": 604_800])
        case ("GET", ["masks"]):
            guard mine else { return text(404, "Not here.") }
            var madeBy: [String: Any] = ["subject": refined.contains(key) ? "BiRefNet HR-matting, edges by ViTMatte" : "BiRefNet HR-matting",
                                         "sky": "Stand-in sky", "depth": "Depth Anything 3 Metric-Large"]
            var faces: [[String: Any]] = []
            if people {
                madeBy["person"] = "SAM 2.1, prompted by each face"
                madeBy["faces"] = "YuNet"
                faces = [["score": 0.93, "bounds": [0.2, 0.25, 0.12, 0.16],
                          "landmarks": [[0.23, 0.3], [0.29, 0.3], [0.26, 0.33], [0.24, 0.36], [0.28, 0.36]], "person": "person-1"]]
            }
            return json(200, ["available": true, "names": maskNames, "faces": faces, "airlight": NSNull(), "madeBy": madeBy,
                              "refined": refined.contains(key), "refinable": !refined.contains(key)])
        case ("POST", ["masks", "refine"]):
            guard mine else { return text(404, "Not here.") }
            refined.insert(key)
            return json(200, ["available": true, "names": ["subject", "sky", "depth"], "faces": [], "airlight": NSNull(),
                              "madeBy": ["subject": "BiRefNet HR-matting, edges by ViTMatte", "sky": "Stand-in sky",
                                         "depth": "Depth Anything 3 Metric-Large"],
                              "refined": true, "refinable": false])
        case ("GET", let p) where p.count == 2 && p[0] == "masks":
            guard mine, maskNames.contains(p[1]) else { return text(404, "Not here.") }
            return response(200, Self.mask(p[1]), type: "image/png")
        case ("DELETE", []):
            proved.remove(device + key)
            held[key] = nil
            return response(204, Data())
        default:
            return text(404, "Not here.")
        }
    }

    /// The masks the set names, in the server's order (the people's after the parts, before depth and sky).
    private var maskNames: [String] { people ? ["subject", "person-1", "person-2", "depth", "sky"] : ["subject", "sky", "depth"] }

    /// A made-up mask, greyscale: the subject an ellipse in the middle, the sky the upper part, depth nearest at the
    /// foot, the first person the left half of the subject and the second its right half.
    private static func mask(_ name: String) -> Data {
        let (w, h) = (256, 192)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return Data() }
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(gray: 1, alpha: 1)
        if name == "sky" {
            c.fill(CGRect(x: 0, y: h / 2, width: w, height: h / 2))
        } else if name == "depth" {
            // Nearness: the foot of the picture nearest, its top farthest.
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray, locations: nil)!
            c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        } else if name == "person-1" || name == "person-2" {
            c.clip(to: CGRect(x: name == "person-1" ? 0 : w / 2, y: 0, width: w / 2, height: h))
            c.fillEllipse(in: CGRect(x: w / 4, y: h / 5, width: w / 2, height: h * 3 / 5))
        } else {
            c.fillEllipse(in: CGRect(x: w / 4, y: h / 5, width: w / 2, height: h * 3 / 5))
        }
        guard let image = c.makeImage() else { return Data() }
        return UIImage(cgImage: image).pngData() ?? Data()
    }

    /// What the server holds of the phone's photos, by key, and each one's size.
    var heldSizes: [String: Int] { lock.withLock { held.mapValues(\.count) } }

    // MARK: Panoramas (the server's S-41, S-45 and S-59; Server's Panoramas.swift, ServerPanoramas.swift)

    /// Takes a panorama's package and merges it: `panoramas` in the capabilities, `push/plan` and `push/uploads`, and
    /// `library/panoramas` (the rules of tonality-editor's crates/api/src/push.rs and panoramas.rs, as the engine's own
    /// stand-in keeps them: Tests/ServerTests/PanoramasTests.swift). Off, the stand-in is a server older than that.
    var panoramas = false
    /// It takes the phone's own merge in place of the frames (its S-59). Off, it waits for every file a record names.
    var finishedPanoramas = true
    /// How long a merge asked for from now on takes here, in seconds: its first quarter waiting its turn, the rest
    /// merging. A test that stops a merge makes it long first.
    var mergeSeconds = 4.0
    /// The size of the pieces a file is sent in, as the plan says it.
    var piece = 1 << 20
    /// The memory the stand-in says is free: less than its own merge in its other shape needs.
    static let memoryFree = 8_000_000_000
    /// What a merge the stand-in hasn't the memory for fails with, when its turn comes. The stand-in's own words.
    static let noMemory = "The stand-in server hasn’t the memory for it: it needs about 12 GB and 8.0 GB is free."
    /// Where a merge filed here says its picture is whole (`info.userCrop`).
    nonisolated(unsafe) static let mergeWhole: [String: Any] = ["left": 0.1, "top": 0.15, "right": 0.9, "bottom": 0.85]
    static let recordName = "panorama.json", decidedName = "merge.json"

    /// The repository's `contract` folder, from this file's place in it.
    private static let contract = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("contract", isDirectory: true)

    /// The ways the stand-in merges, as the server's example kept in this repository names them
    /// (`contract/server/capabilities-panoramas.json`): `phone`, `larger`, `server`, and whatever that server calls
    /// its own merge in its other shape. So the stand-in follows the server this phone was written against.
    static let panoramaWays: [String] = {
        let url = contract.appendingPathComponent("server/capabilities-panoramas.json")
        guard let data = try? Data(contentsOf: url),
              let offer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ways = offer["ways"] as? [String], !ways.isEmpty else { return ["phone", "larger", "server"] }
        return ways
    }()

    /// A package's record as this phone writes one: the example its own tests keep (`contract/phone/panorama.json`:
    /// two frames, the first with its burst's three, and the motion).
    static let panoramaRecord: Data = (try? Data(contentsOf: contract.appendingPathComponent("phone/panorama.json"))) ?? Data()

    /// What a merge decided, as this phone writes it (`merge.json`): the first of the merges its own tests keep
    /// (`contract/phone/panorama-merge.json`), as though drawn at `share` of its frames' own size.
    static func decided(at share: Double) throws -> Data {
        let kept = try Data(contentsOf: contract.appendingPathComponent("phone/panorama-merge.json"))
        guard let all = try JSONSerialization.jsonObject(with: kept) as? [String: Any],
              let method = all["method"] as? String, let one = (all["cases"] as? [[String: Any]])?.first,
              var solution = one["solution"] as? [String: Any], let frame = (solution["frames"] as? [[String: Any]])?.first,
              let focal = (frame["focal"] as? NSNumber)?.doubleValue else { throw CocoaError(.fileReadCorruptFile) }
        solution["planFocal"] = focal * share
        let decided: [String: Any] = ["version": 1, "method": method, "notes": [String](), "solution": solution]
        return try JSONSerialization.data(withJSONObject: decided)
    }

    /// The files a record names beside itself: its motion, its frames and their bursts' kept frames
    /// (Still's `Panorama.files`).
    static func named(by record: Data) -> [String] {
        guard let r = (try? JSONSerialization.jsonObject(with: record)) as? [String: Any] else { return [] }
        var names: [String] = []
        if let motion = (r["motion"] as? [String: Any])?["file"] as? String { names.append(motion) }
        for frame in r["frames"] as? [[String: Any]] ?? [] {
            if let file = frame["file"] as? String { names.append(file) }
            for one in frame["burst"] as? [[String: Any]] ?? [] {
                if let file = one["file"] as? String { names.append(file) }
            }
        }
        return names
    }

    /// The files a merge needs of those: a burst's kept frames aside (Still's `Panorama.needed`, but for the record).
    static func needed(by record: Data) -> [String] {
        named(by: record).filter { $0.range(of: #"-b[0-9]+\.dng$"#, options: .regularExpression) == nil }
    }

    /// A file being sent: where it goes, and what has arrived of it.
    private struct Upload {
        let path: String
        let size: Int
        let merge: String
        let day: String
        var data = Data()
    }

    /// A way of a package asked for: when, how long its merge takes, and whether it was given up.
    private struct Asked {
        var at: Date
        var seconds: Double
        var cancelled = false
    }

    /// A package: its files, when it is merged (`arrival` or `later`), the day and the device it came from, and
    /// the ways asked for.
    private struct Package {
        var files: [String: Data] = [:]
        var merge = "arrival"
        var day = "2026-12-20"
        var owner = ""
        var asked: [String: Asked] = [:]
    }

    // The panoramas' state, under `lock`.
    private var plans: [String: [[String: Any]]] = [:]
    /// The names the last plan listed for a package: its picture or its bursts' kept frames are waited for only then.
    private var announced: [String: Set<String>] = [:]
    private var uploads: [String: Upload] = [:]
    private var packages: [String: Package] = [:]
    private var arrived: [String] = []
    private var pieces: [String: Int] = [:]

    /// `panoramas` in the capabilities (`contract/server/capabilities-panoramas.json`).
    private var panoramaOffer: Any {
        guard panoramas else { return NSNull() }
        let offer: [String: Any] = ["receive": true, "finished": finishedPanoramas, "merge": true, "ways": Self.panoramaWays]
        return offer
    }

    /// A package the stand-in holds before the test begins, as though sent earlier: the record this repository's
    /// tests keep, a made-up file for each it names, what the phone's merge decided where `decided`, and its first
    /// merge filed where `merged`.
    func hold(_ id: String, decided: Bool = true, merged: Bool = true) {
        var p = Package()
        p.files[Self.recordName] = Self.panoramaRecord
        for name in Self.named(by: Self.panoramaRecord) { p.files[name] = Data(repeating: 7, count: 4096) }
        if decided { p.files[Self.decidedName] = Data("{}".utf8) }
        if merged { p.asked["phone"] = Asked(at: .distantPast, seconds: 1) }
        lock.withLock { packages[id] = p }
    }

    /// What the stand-in holds of a package, each file's size; the files in the order they arrived whole; and how
    /// many pieces each came in: for the test to check.
    /// The photos sent, by the path the phone gave each, and their sizes.
    private var photos: [String: Int] = [:]
    var photosSent: [String: Int] { lock.withLock { photos } }
    func panoramaFiles(_ id: String) -> [String: Int] { lock.withLock { packages[id]?.files.mapValues(\.count) ?? [:] } }
    var panoramaArrivals: [String] { lock.withLock { arrived } }
    var panoramaPieces: [String: Int] { lock.withLock { pieces } }
    /// Where a way of a package stands now (`queued`, `merging`, `merged`, `failed`, `cancelled`); nil where it
    /// wasn't asked for.
    func panoramaState(_ id: String, _ way: String) -> String? {
        lock.withLock {
            guard let p = packages[id], let asked = p.asked[way] else { return nil }
            return wayView(asked, way, of: id, p, now: Date())["state"] as? String
        }
    }

    /// The panoramas' routes; nil where `r` is none of them. Called under `lock`.
    private func panorama(_ r: Request, body: [String: Any], device: String) -> Data? {
        let uploadsAt = "/api/device/push/uploads/"
        let packagesAt = "/api/device/library/panoramas/"
        switch (r.method, r.path) {
        case ("POST", "/api/device/push/plan"):
            return plan(body)
        case ("POST", "/api/device/push/uploads"):
            return startUpload(body)
        case ("PATCH", let p) where p.hasPrefix(uploadsAt):
            return takePiece(String(p.dropFirst(uploadsAt.count)), r, device: device)
        case ("GET", "/api/device/library/panoramas"):
            // Newest first; of each, the ways asked for so far (the ways on offer are in a single package's answer).
            let now = Date()
            let listed: [[String: Any]] = packages.keys.sorted().reversed().map { packageView($0, offers: false, now: now) }
            return json(200, ["panoramas": listed])
        case ("POST", let p) where p.hasPrefix(packagesAt) && p.hasSuffix("/merge"):
            let id = String(p.dropFirst(packagesAt.count).dropLast("/merge".count))
            return startMerge(id, way: body["way"] as? String ?? "phone")
        case ("DELETE", let p) where p.hasPrefix(packagesAt) && p.hasSuffix("/merge"):
            let id = String(p.dropFirst(packagesAt.count).dropLast("/merge".count))
            return stopMerge(id, way: r.query["way"] ?? "phone")
        case ("GET", let p) where p.hasPrefix(packagesAt):
            let id = String(p.dropFirst(packagesAt.count))
            guard packages[id] != nil else { return text(404, "No such panorama.") }
            return json(200, packageView(id, offers: true, now: Date()))
        default:
            return nil
        }
    }

    /// `Shots/<package>/<name>`: its package and its name.
    private static func packageAndName(_ path: String) -> (package: String, name: String) {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return ("", path) }
        return (parts[parts.count - 2], parts[parts.count - 1])
    }

    /// `POST /api/device/push/plan`: each file named for where it goes, and whether it is to be sent, is here
    /// already, or is refused and why (`contract/server/push-plan-panorama.json`).
    private func plan(_ body: [String: Any]) -> Data {
        let merge = body["panoramaMerge"] as? String ?? "arrival"
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        var bytes = 0
        var files: [[String: Any]] = []
        for f in body["files"] as? [[String: Any]] ?? [] {
            let path = f["path"] as? String ?? "", size = (f["size"] as? NSNumber)?.intValue ?? 0
            let (package, name) = Self.packageAndName(path)
            var out: [String: Any] = [
                "path": path, "size": size, "name": name, "kind": "panorama", "package": package, "merge": merge,
                "to": "panoramas", "dest": "\(package)/\(name)", "day": f["day"] as? String ?? "",
                "modified": f["modified"] ?? 0, "imported": false, "ticked": true,
            ]
            if !path.hasPrefix("Shots/"), !package.hasPrefix("pano-") {
                // A card's or a folder's file (Send to server), by its ending (`contract/server/push-plan-card.json`).
                let day = f["day"] as? String ?? "", dest = "\(day.prefix(4))/\(day)/\(name)"
                out["package"] = nil
                switch name.split(separator: ".").last.map({ $0.lowercased() }) {
                case _ where name.hasPrefix("."):
                    (out["kind"], out["state"], out["to"], out["dest"], out["ticked"], out["why"]) = ("skipped", "skipped", nil, nil, false, "A hidden file.")
                case "nef", "dng", "jpg":
                    (out["kind"], out["to"], out["folder"], out["dest"]) = ("photo", "photos", "Editing", dest)
                case "mp4", "mov":
                    (out["kind"], out["to"], out["folder"], out["dest"]) = ("video", "videos", footageFolder ?? "Videos", dest)
                default:
                    (out["kind"], out["state"], out["to"], out["dest"], out["ticked"], out["why"]) = ("unknown", "unreadable", nil, nil, false, "Not a photo or a film this server reads.")
                }
                if out["to"] != nil {
                    out["state"] = photos[path] == size ? "here" : "send"
                    if out["state"] as? String == "send" { bytes += size }
                }
            } else if !package.hasPrefix("pano-"), name.lowercased().hasSuffix(".dng") {
                // A shot of the phone's library: a photo, filed by its day.
                let day = f["day"] as? String ?? ""
                (out["kind"], out["to"], out["package"]) = ("photo", "photos", nil)
                (out["folder"], out["dest"]) = ("Editing", "\(day.prefix(4))/\(day)/\(name)")
                out["state"] = photos[path] == size ? "here" : "send"
                bytes += size
            } else if let here = packages[package]?.files[name] {
                out["state"] = here.count == size ? "here" : "refused"
                if here.count != size { out["why"] = "A different \(name) is already in this panorama here: it is never replaced." }
            } else if !package.hasPrefix("pano-") || name.unicodeScalars.contains(where: { !plain.contains($0) }) {
                out["state"] = "refused"
                out["why"] = "\(name) has a name this server can't keep in a panorama (letters, digits, '.', '_' and '-')."
            } else {
                out["state"] = "send"
                bytes += size
            }
            files.append(out)
        }
        let id = "plan-" + Self.hex(12)
        plans[id] = files
        for (package, listed) in Dictionary(grouping: files.filter { $0["package"] != nil }, by: { $0["package"] as? String ?? "" }) {
            announced[package] = Set(listed.compactMap { $0["name"] as? String })
        }
        let counts: [String: Int] = [
            "panoramas": Set(files.compactMap { $0["package"] as? String }).count,
            "here": files.count { $0["state"] as? String == "here" },
            "refused": files.count { $0["state"] as? String == "refused" },
            "photos": files.count { $0["kind"] as? String == "photo" && $0["state"] as? String == "send" },
        ]
        let space: [String: Int] = ["free": 500_000_000_000, "left": 500_000_000_000, "quota": 0, "used": 0]
        let answer: [String: Any] = ["plan": id, "files": files, "piece": piece, "bytes": bytes, "counts": counts, "space": space]
        return json(200, answer)
    }

    /// `POST /api/device/push/uploads`: a file of the plan about to be sent, and how much of it is here already.
    private func startUpload(_ body: [String: Any]) -> Data {
        let path = body["path"] as? String ?? ""
        guard let plan = body["plan"] as? String, let files = plans[plan] else {
            return text(404, "That plan is no longer here: make it again.")
        }
        guard let file = files.first(where: { $0["path"] as? String == path }) else { return text(404, "That file isn't in the plan.") }
        let size = file["size"] as? Int ?? 0
        switch file["state"] as? String {
        case "here":
            let answer: [String: Any] = ["offset": size, "size": size, "done": true, "here": true]
            return json(200, answer)
        case "send":
            break
        default:
            return text(422, file["why"] as? String ?? "It isn't to be sent.")
        }
        // An upload begun before carries on from what arrived.
        if let begun = uploads.first(where: { $0.value.path == path }) {
            let answer: [String: Any] = ["id": begun.key, "offset": begun.value.data.count, "size": size, "done": false, "piece": piece]
            return json(200, answer)
        }
        let id = Self.hex(16)
        uploads[id] = Upload(path: path, size: size, merge: file["merge"] as? String ?? "arrival", day: file["day"] as? String ?? "")
        let answer: [String: Any] = ["id": id, "offset": 0, "size": size, "done": false, "piece": piece]
        return json(201, answer)
    }

    /// `PATCH /api/device/push/uploads/{id}`: a piece at `Upload-Offset`; one from anywhere else is answered where
    /// the file stands (`409`). The last piece files it, and answers its package as it then stands (`panorama`).
    private func takePiece(_ id: String, _ r: Request, device: String) -> Data {
        guard var upload = uploads[id] else { return text(404, "No such upload.") }
        func standing(_ u: Upload) -> [String: Any] {
            ["id": id, "offset": u.data.count, "size": u.size, "done": u.data.count == u.size]
        }
        guard Int(r.headers["upload-offset"] ?? "") == upload.data.count, upload.data.count + r.body.count <= upload.size else {
            return json(409, standing(upload))
        }
        upload.data.append(r.body)
        let (package, name) = Self.packageAndName(upload.path)
        pieces[name, default: 0] += 1
        guard upload.data.count == upload.size else {
            uploads[id] = upload
            return json(200, standing(upload))
        }
        uploads[id] = nil
        if !package.hasPrefix("pano-") {
            photos[upload.path] = upload.size
            var answer = standing(upload)
            (answer["to"], answer["path"]) = ("photos", "\(upload.day.prefix(4))/\(upload.day)/\(name)")
            return json(200, answer)
        }
        // Filed. Once every file it waits for is here the package is whole, and merged the first way where it was
        // sent to be merged on arrival; a picture the phone made is that merge as it is, filed at once.
        var p = packages[package] ?? Package(merge: upload.merge, day: upload.day.isEmpty ? "2026-12-20" : upload.day, owner: device)
        p.files[name] = upload.data
        arrived.append(name)
        if p.asked["phone"] == nil, p.merge == "arrival", missing(p, of: package).isEmpty {
            p.asked["phone"] = p.files[Self.mergeFile(package, "phone")] == nil ? Asked(at: Date(), seconds: mergeSeconds)
                : Asked(at: .distantPast, seconds: 1)
        }
        packages[package] = p
        var answer = standing(upload)
        answer["to"] = "panoramas"
        answer["path"] = "\(package)/\(name)"
        answer["panorama"] = packageView(package, offers: false, now: Date())
        return json(200, answer)
    }

    /// The files a package still waits for: its record; then the picture the phone made of it, where the last plan
    /// listed it, and nothing else; else whatever its record names that a merge needs, a burst's kept frames only
    /// where that plan listed them. What the phone's merge decided (`merge.json`) is not one of them.
    private func missing(_ p: Package, of id: String) -> [String] {
        guard let record = p.files[Self.recordName] else { return [Self.recordName] }
        guard finishedPanoramas else { return Self.named(by: record).filter { p.files[$0] == nil } }
        let picture = Self.mergeFile(id, "phone"), coming = announced[id] ?? []
        if p.files[picture] != nil { return [] }
        if coming.contains(picture) { return [picture] }
        let needed = Set(Self.needed(by: record))
        return Self.named(by: record).filter { p.files[$0] == nil && (needed.contains($0) || coming.contains($0)) }
    }

    /// Of a package sent finished, the files a merge here would need that the phone still has.
    private static func unsent(_ p: Package) -> [String] {
        guard let record = p.files[recordName] else { return [] }
        return needed(by: record).filter { p.files[$0] == nil }
    }

    /// What a way would be, as the server says it of one on offer: the size where it is known before the merge, how
    /// many times this phone's picture it is, the memory it needs and whether that is free now. Nil where the way
    /// isn't offered: the larger, of a package this phone decided nothing of.
    private static func offer(_ way: String, of p: Package) -> [String: Any]? {
        switch way {
        case "phone":
            return [:]
        case "larger":
            guard p.files[decidedName] != nil else { return nil }
            return ["width": 6000, "height": 3000, "times": 1.5, "needs": 2_000_000_000, "fits": true]
        case "server":
            return ["needs": 5_000_000_000, "fits": true]
        default:
            // The server's own merge in its other shape, whatever this repository's server calls it: more than is free.
            return ["needs": 12_000_000_000, "fits": false]
        }
    }

    /// The picture a way makes here, in pixels.
    private static func made(_ way: String) -> (width: Int, height: Int) {
        switch way {
        case "phone": return (4000, 2000)
        case "larger": return (6000, 3000)
        default: return (4200, 2100)
        }
    }

    /// The file a way's merge is filed as: `merged_<package>.dng` the first, the others with the way after it.
    private static func mergeFile(_ id: String, _ way: String) -> String {
        "merged_\(id)\(way == "phone" ? "" : "_\(way)").dng"
    }

    /// The name of the merge filed under `key`, if it is one. Called under `lock`.
    private func mergeName(_ key: String) -> String? {
        for id in packages.keys {
            for way in Self.panoramaWays where Self.key(for: Self.mergeFile(id, way)) == key { return Self.mergeFile(id, way) }
        }
        return nil
    }

    /// A way asked for, as the server's answers have it (`contract/server/panorama-ways.json`), where it stands at
    /// `now`: a quarter of its time waiting its turn, then merging, then filed; one the stand-in hasn't the memory
    /// for fails when its turn comes; one given up is `cancelled`, and can be asked for again.
    private func wayView(_ asked: Asked, _ way: String, of id: String, _ p: Package, now: Date) -> [String: Any] {
        var out = Self.offer(way, of: p) ?? [:]
        out["way"] = way
        if asked.cancelled {
            out["state"] = "cancelled"
            return out
        }
        let gone = now.timeIntervalSince(asked.at) / max(0.05, asked.seconds)
        if gone < 0.25 { return ["way": way, "state": "queued"] }
        if out["fits"] as? Bool == false {
            out["state"] = "failed"
            out["error"] = Self.noMemory
            return out
        }
        if gone < 1 { return ["way": way, "state": "merging", "progress": (gone - 0.25) / 0.75, "stage": "stitching"] }
        let size = Self.made(way)
        let name = Self.mergeFile(id, way)
        let filed: [String: Any] = ["path": "\(p.day.prefix(4))/\(p.day)/\(name)", "key": Self.key(for: name)]
        out = ["way": way, "state": "merged", "width": size.width, "height": size.height, "result": filed]
        if way == "larger" { out["times"] = 1.5 }
        return out
    }

    /// A package as the routes answer it (the server's `panoramas::view`; `contract/server/panorama.json` and
    /// `panorama-ways.json`): its own standing is its first merge's. With `offers`, a single package's answer: the
    /// ways that can be asked for now too, the first where it isn't merged yet and the others once it is, and the
    /// memory free.
    private func packageView(_ id: String, offers: Bool, now: Date) -> [String: Any] {
        guard let p = packages[id] else { return [:] }
        let missing = self.missing(p, of: id)
        let unsent = missing.isEmpty ? Self.unsent(p) : []
        var ways: [[String: Any]] = []
        if missing.isEmpty {
            let firstFiled = p.asked["phone"].map { wayView($0, "phone", of: id, p, now: now)["state"] as? String == "merged" } ?? false
            for way in Self.panoramaWays {
                if let asked = p.asked[way] {
                    ways.append(wayView(asked, way, of: id, p, now: now))
                } else if offers, way == "phone" || (firstFiled && unsent.isEmpty), var offer = Self.offer(way, of: p) {
                    offer["way"] = way
                    offer["state"] = "offered"
                    ways.append(offer)
                }
            }
        }
        let first = ways.first { $0["way"] as? String == "phone" && $0["state"] as? String != "offered" }
        let state = first?["state"] as? String
        var out: [String: Any] = [
            "id": id, "owner": p.owner, "merge": p.merge, "day": p.day, "missing": missing,
            "files": p.files.keys.sorted().map { ["name": $0, "size": p.files[$0]?.count ?? 0] as [String: Any] },
            "state": missing.isEmpty ? (state ?? "ready") : "receiving",
            "progress": first?["progress"] ?? (state == "merged" ? 1.0 : 0.0),
            "ways": ways,
        ]
        for k in ["stage", "error", "result"] {
            if let v = first?[k] { out[k] = v }
        }
        if state == "merged" {
            let size = Self.made("phone")
            let made: [String: Any] = ["width": size.width, "height": size.height, "method": "Tonalité stitch 5"]
            out["made"] = made
        }
        if p.files[Self.mergeFile(id, "phone")] != nil { out["finished"] = true }
        if !unsent.isEmpty { out["unsent"] = unsent }
        if offers { out["memoryFree"] = Self.memoryFree }
        return out
    }

    /// `POST /api/device/library/panoramas/{id}/merge { way }`: that way queued, where the server's rules let it
    /// start (its `Record::held`); else its sentence.
    private func startMerge(_ id: String, way: String) -> Data {
        guard var p = packages[id] else { return text(404, "No such panorama.") }
        guard Self.panoramaWays.contains(way) else {
            return text(422, "The way to merge it is one of \(Self.panoramaWays.joined(separator: ", ")).")
        }
        let now = Date()
        let missing = self.missing(p, of: id)
        guard missing.isEmpty else {
            return text(409, "It isn't all here yet: \(missing.count) of its files are still to come.")
        }
        func state(_ w: String) -> String? {
            p.asked[w].flatMap { wayView($0, w, of: id, p, now: now)["state"] as? String }
        }
        let first = state("phone")
        if way == "phone" {
            if first == "queued" || first == "merging" { return text(409, "It is being merged already.") }
            if first == "merged" { return text(409, "It is merged already.") }
        } else {
            guard first == "merged" else {
                return text(409, "It is merged as the phone would first: another way is offered once that is done.")
            }
            let standing = state(way)
            if standing == "queued" || standing == "merging" { return text(409, "It is being merged that way already.") }
            if standing == "merged" { return text(409, "It is merged that way already.") }
            guard Self.unsent(p).isEmpty else {
                return text(409, "The phone sent the picture it made, not its frames: send them from the phone first.")
            }
            guard Self.offer(way, of: p) != nil else {
                return text(409, "There is no larger picture to make of it: the phone decided nothing of it.")
            }
        }
        p.asked[way] = Asked(at: now, seconds: mergeSeconds)
        packages[id] = p
        return json(202, packageView(id, offers: true, now: now))
    }

    /// `DELETE /api/device/library/panoramas/{id}/merge?way=`: that way's merge given up, where it is under way.
    private func stopMerge(_ id: String, way: String) -> Data {
        guard var p = packages[id] else { return text(404, "No such panorama.") }
        let now = Date()
        let standing = p.asked[way].flatMap { wayView($0, way, of: id, p, now: now)["state"] as? String }
        guard standing == "queued" || standing == "merging" else { return text(409, "It isn't being merged.") }
        p.asked[way]?.cancelled = true
        packages[id] = p
        return json(200, packageView(id, offers: true, now: now))
    }

    // MARK: The history

    private func nodes(_ key: String) -> [[String: Any]] {
        if histories[key] == nil {
            histories[key] = [[
                "id": "original", "etag": "e0", "created": "2026-12-15T10:00:00Z", "kind": "original", "delta": [:],
                "edit": ["processVersion": 12, "lens": NSNull()], "exports": [],
            ]]
            heads[key] = "original"
            // A NEF edited on the server: its lens corrected from lensfun's tables, which the phone hasn't
            // (the owner's _D5N5682.NEF, 2026-12-19).
            if key == Self.key(for: "DSC_0096.NEF") {
                histories[key]!.append([
                    "id": "nef0lensfun0", "parent": "original", "etag": "e1", "created": "2026-12-16T10:00:00Z", "kind": "save",
                    "delta": [:], "session": "web", "exports": [],
                    "edit": ["processVersion": 12, "exposure": ["ev": 0.3],
                             "lens": ["profile": "lensfun:Nikon/Nikon AF-S Nikkor 85mm f/1.8G 179", "distortion": 100,
                                      "lateralCa": 100, "vignetting": 100]]
                        .merging(renders ? ["lut": ["id": lutID, "name": "Stand-in look", "amount": 80, "space": "srgb"]] : [:]) { a, _ in a }
                        .merging(profiles ? ["cameraProfile": "file"] : [:]) { a, _ in a }
                        .merging(slides ? ["film": ["amount": 100, "interlayer": 45, "stock": Self.slideID]] : [:]) { a, _ in a }
                        .merging(choices ? ["film": ["amount": 100, "interlayer": 45]] : [:]) { a, _ in a }
                        .merging(clamps ? ["saturation": 140] : [:]) { a, _ in a },
                ])
                heads[key] = "nef0lensfun0"
            }
        }
        return histories[key]!
    }

    private func head(_ key: String) -> String {
        _ = nodes(key)
        return heads[key]!
    }

    private func node(_ key: String, _ id: String) -> [String: Any]? { nodes(key).first { $0["id"] as? String == id } }

    private func state(_ key: String, extra: [String: Any] = [:]) -> [String: Any] {
        let h = head(key)
        let n = node(key, h) ?? [:]
        var s: [String: Any] = [
            "edit": n["edit"] ?? [:], "etag": n["etag"] ?? "", "head": h, "readOnly": false, "writable": true,
            "write": "sidecar", "exports": [], "copies": [],
        ]
        for (k, v) in extra { s[k] = v }
        return s
    }

    private func commit(_ key: String, edit: [String: Any], parent: String, kind: String, session: String?, merged: String? = nil) -> String {
        _ = nodes(key)
        let id = Self.hex(12)
        var n: [String: Any] = [
            "id": id, "parent": parent, "etag": Self.hex(12), "created": ISO8601DateFormatter().string(from: Date()),
            "kind": kind, "delta": [:], "edit": edit, "exports": [],
        ]
        if let session { n["session"] = session }
        if let merged { n["merged"] = merged; n["label"] = "Merged" }
        histories[key]!.append(n)
        heads[key] = id
        return id
    }

    /// A save as the server answers one: kept as a node; a conflict on the exposure when asked for.
    private func save(_ key: String, _ body: [String: Any]) -> [String: Any] {
        let edit = body["edit"] as? [String: Any] ?? [:]
        let base = body["base"] as? String ?? head(key)
        let session = body["session"] as? String
        let checkpoint = body["checkpoint"] as? Bool ?? false
        if let resolves = body["resolves"] as? String {
            let id = commit(key, edit: edit, parent: base, kind: "save", session: session, merged: resolves)
            return state(key, extra: ["merged": ["node": id, "from": [base, resolves]]])
        }
        if conflictNext {
            conflictNext = false
            let theirsEdit = (node(key, base)?["edit"] as? [String: Any]) ?? [:]
            var theirs = theirsEdit
            let yoursEv = ((edit["exposure"] as? [String: Any])?["ev"] as? Double) ?? 0
            let baseEv = ((theirsEdit["exposure"] as? [String: Any])?["ev"] as? Double) ?? 0
            theirs["exposure"] = ["ev": baseEv + 1.5]
            let theirsId = commit(key, edit: theirs, parent: base, kind: "save", session: "elsewhere")
            let yoursId = commit(key, edit: edit, parent: base, kind: "save", session: session)
            heads[key] = yoursId
            return state(key, extra: [
                "forked": true,
                "conflict": [
                    "base": base, "theirs": theirsId, "yours": yoursId,
                    "settings": [["path": "exposure.ev", "base": (baseEv == 0 ? NSNull() : baseEv) as Any, "theirs": baseEv + 1.5, "yours": yoursEv]],
                ],
            ])
        }
        // A save made from a version that is no longer the head is merged with what came since, as the server does
        // (here, simply, the save on top), and the answer says so: the phone tells the person.
        if base != heads[key] {
            mergedSaves += 1
            let id = commit(key, edit: edit, parent: heads[key]!, kind: checkpoint ? "auto" : "save", session: session)
            return state(key, extra: ["merged": ["node": id, "from": [base, id]]])
        }
        // A checkpoint from the same session folds into the head when the head is its own.
        if checkpoint, let h = node(key, base), h["session"] as? String == session, h["kind"] as? String == "auto", heads[key] == base {
            var folded = h
            folded["edit"] = edit
            folded["etag"] = Self.hex(12)
            histories[key]![histories[key]!.count - 1] = folded
            return state(key)
        }
        _ = commit(key, edit: edit, parent: base, kind: checkpoint ? "auto" : "save", session: session)
        return state(key)
    }

    /// The versions a photo has, for the test to check.
    /// The names in the person's Recent, for the test to check.
    var recentNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recent.map(\.name)
    }

    /// The head version's id, for the test to check.
    func headID(_ key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return head(key)
    }

    /// The head version's edit, for the test to check.
    func headEdit(_ key: String) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return node(key, head(key))?["edit"] as? [String: Any] ?? [:]
    }

    static func keyOf(_ name: String) -> String { key(for: name) }

    /// A picture file's size in pixels, upright (ImageIO).
    static func pixelSize(_ url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int
        else { return (0, 0) }
        let turned = [5, 6, 7, 8].contains(p[kCGImagePropertyOrientation] as? Int ?? 1)
        return turned ? (h, w) : (w, h)
    }

    func versions(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return nodes(key).count
    }

    var recentKey: String {
        lock.lock()
        defer { lock.unlock() }
        return recent.first!.key
    }

    // MARK: Made-up pictures

    private static func hex(_ count: Int) -> String {
        (0..<count).map { _ in String("0123456789abcdef".randomElement()!) }.joined()
    }

    private static func key(for name: String) -> String {
        if name == "IMG_0001.JPG" { return "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678" }
        var h: UInt64 = 1_469_598_103_934_665_603
        for b in name.utf8 { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        return String(repeating: String(h, radix: 16), count: 4).prefix(40).description
    }

    /// IEEE half floats by hand: the simulator on an Intel Mac has no `Float16`.
    private static func half(_ f: Float) -> UInt16 {
        if f <= 0 { return 0 }
        let e = Int(f.exponent), m = f.significandBitPattern >> 13
        return UInt16(max(0, min(30, e + 15))) << 10 | UInt16(m)
    }

    /// A scene in linear sRGB: a sky from blue to pale, a darker ground, and a warm square — enough for a
    /// histogram and for every tool to have something to do. Rows top first.
    private static func proxy(_ w: Int, _ h: Int) -> Data {
        var halves = [UInt16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = Float(y) / Float(h - 1), u = Float(x) / Float(w - 1)
                var r: Float, g: Float, b: Float
                if v < 0.55 {
                    r = 0.15 + 0.35 * v; g = 0.3 + 0.3 * v; b = 0.7
                } else {
                    r = 0.12 - 0.08 * (v - 0.55); g = 0.1; b = 0.05
                }
                if u > 0.6 && u < 0.85 && v > 0.35 && v < 0.75 { r = 0.6; g = 0.3; b = 0.08 }
                let i = (y * w + x) * 4
                halves[i] = half(r); halves[i + 1] = half(g); halves[i + 2] = half(b); halves[i + 3] = 0
            }
        }
        return halves.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    private static func thumbnail() -> Data {
        let size = CGSize(width: 240, height: 180)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(red: 0.45, green: 0.6, blue: 0.85, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height * 0.55)))
            UIColor(red: 0.3, green: 0.25, blue: 0.18, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: size.height * 0.55, width: size.width, height: size.height * 0.45))
            UIColor(red: 0.8, green: 0.5, blue: 0.2, alpha: 1).setFill()
            context.fill(CGRect(x: size.width * 0.6, y: size.height * 0.35, width: size.width * 0.25, height: size.height * 0.4))
        }
        return image.jpegData(compressionQuality: 0.8) ?? Data()
    }
}
