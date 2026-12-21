// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The cross-check of the server's mosaic (S-23) against the phone's own unpack (docs/TESTING.md, "The server's
// mosaic"): for a photo the phone can unpack itself (a NIKON D5's NEF), its unpack of `…/original` is the server's
// `…/mosaic` samples sample for sample, its levels, pattern, orientation and white balance are the server's `ingest`,
// and the clip level it measures is the server's `ingest.clip`.
//
// Two servers:
// - a stand-in (TONALITE_NEF_FILE: a copy of a D5's NEF, as NEFTests takes it), whose answer is made the only way
//   this side may make it: the shape of the server's example (contract/server/device-mosaic.json) filled with the
//   phone's own unpack of the file, nothing of LibRaw's behaviour invented. It checks the way there and back (the
//   description, the zlib stream inflated and kept, the original brought under its name).
// - the owner's server, read only (GET), with TONALITE_LIVE_DEVICE and TONALITE_LIVE_SERVER (LiveServerTests), for the
//   photo TONALITE_LIVE_PHOTO names (default `_D5N5327.NEF`) among the device's Recent: LibRaw's numbers against the
//   phone's. A server older than S-23, or a photo the device hasn't opened (`404`: opening is a POST, not made here),
//   is said and skipped.

import ColorScience
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RawDecode
@testable import Server
import Testing

/// What differs between the phone's unpack of the original and the server's mosaic; empty when nothing does.
func crossCheck(client: ServerClient, server: URL, token: String, key: String, cache: MosaicCache) async throws -> [String] {
    let mosaic = try #require(try await client.mosaic(server: server, token: token, key: key), "the server has no mosaic for \(key)")
    #expect(mosaic.unusable == nil)
    let samplesURL = try await client.mosaicSamples(server: server, token: token, mosaic: mosaic, cache: cache)
    let theirs = try ServerMosaic.samples(at: samplesURL)
    let original = try #require(try await client.original(server: server, token: token, key: key))
    defer { try? FileManager.default.removeItem(at: original.file.deletingLastPathComponent()) }
    let raw = try RawFile.unpack(try Data(contentsOf: original.file, options: .mappedIfSafe))
    let ours = raw.mosaic
    var differs: [String] = []
    func check(_ what: String, _ same: Bool, _ detail: @autoclosure () -> String) { if !same { differs.append("\(what): \(detail())") } }
    check("size", ours.width == mosaic.samples.width && ours.height == mosaic.samples.height,
          "phone \(ours.width) × \(ours.height), server \(mosaic.samples.width) × \(mosaic.samples.height)")
    if ours.data.count == theirs.count {
        var count = 0, largest = 0, first = ""
        for i in 0..<theirs.count where ours.data[i] != theirs[i] {
            if count == 0 { first = " (first at x \(i % ours.width), y \(i / ours.width): phone \(ours.data[i]), server \(theirs[i]))" }
            count += 1
            largest = max(largest, abs(Int(ours.data[i]) - Int(theirs[i])))
        }
        check("samples", count == 0, "\(count) differ, by up to \(largest)\(first)")
    } else {
        check("samples", false, "phone \(ours.data.count), server \(theirs.count)")
    }
    let s = mosaic.ingest
    check("black", ours.black == s.black, "phone \(ours.black), server \(s.black)")
    check("white", ours.white == s.white, "phone \(ours.white), server \(s.white)")
    check("pattern", ours.pattern == s.pattern.flatMap { $0 } && ours.period == s.period,
          "phone \(ours.pattern) / \(ours.period), server \(s.pattern) / \(s.period)")
    check("flip", ours.flip == s.flip, "phone \(ours.flip), server \(s.flip)")
    check("crop", ours.crop == mosaic.crop, "phone \(String(describing: ours.crop)), server \(String(describing: mosaic.crop))")
    check("white balance", zip(raw.wb, s.wb).allSatisfy { abs($0 - $1) <= 1e-6 * max(1, abs($1)) },
          "phone \(raw.wb), server \(s.wb)")
    // The clip level: the phone's measurement (Levels.swift, the server's levels.rs translated) on the phone's own
    // unpack, against what the server measured on its samples.
    let clip = Levels.clipLevel(ours)
    check("clip", abs(clip - s.clip) <= 1e-6, "phone \(clip), server \(s.clip)")
    // The camera's matrices: the phone's from its cameras' table, the server's from LibRaw (a NEF's) or the file.
    let matrices = raw.camera.calibrations.map(\.xyzToCamera), served = s.color.calibrations.map(\.xyzToCamera)
    let close = matrices.count == served.count && zip(matrices.joined().joined(), served.joined().joined()).allSatisfy { abs($0 - $1) <= 1e-4 }
    check("camera matrix", close, "phone \(matrices), server \(served)")
    return differs
}

/// The stand-in's answers for one photo: the description (the example's shape, the phone's numbers), the samples as
/// a zlib stream, the file.
final class CrossCheckServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var description = Data()
    nonisolated(unsafe) static var stream = Data()
    nonisolated(unsafe) static var original: URL?
    nonisolated(unsafe) static var asked: [String] = []
    static let lock = NSLock()

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CrossCheckServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let (status, headers, body): (Int, [String: String], Data) = Self.lock.withLock {
            Self.asked.append(url.path)
            if url.path.hasSuffix("/mosaic/data") { return (200, ["ETag": "\"m1-standin\"", "Content-Type": "application/zlib"], Self.stream) }
            if url.path.hasSuffix("/mosaic") { return (200, ["Content-Type": "application/json"], Self.description) }
            if url.path.hasSuffix("/original"), let file = Self.original, let data = try? Data(contentsOf: file) {
                return (200, ["ETag": "\"sha1\"", "Content-Type": "image/x-nikon-nef",
                              "Content-Disposition": "attachment; filename=\"\(file.lastPathComponent)\""], data)
            }
            return (404, [:], Data())
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ServerMosaicCrossCheckTests {
    static var nef: URL? {
        ProcessInfo.processInfo.environment["TONALITE_NEF_FILE"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }

    #if canImport(Compression)
    @Test(.enabled(if: nef != nil)) func theStandInsMosaicIsThePhonesOwnUnpack() async throws {
        let source = try #require(Self.nef)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cross-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A copy: nothing here writes to it, but the owner's photos are never served from where they are.
        let copy = dir.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        let raw = try RawFile.unpack(try Data(contentsOf: copy, options: .mappedIfSafe))
        let m = raw.mosaic
        let key = "0123456789abcdef0123456789abcdef01234567"
        // The example's shape, the phone's numbers.
        var example = try #require(try exampleMosaic())
        example.assetKey = key
        example.samples = ServerMosaic.Samples(
            route: "/api/device/library/assets/\(key)/mosaic/data", width: m.width, height: m.height, format: "u16le",
            length: m.width * m.height * 2, encoding: "deflate", bytes: nil, etag: "\"m1-standin\"", asUnpacked: true)
        example.ingest = ServerMosaic.Ingest(
            black: m.black, white: m.white, pattern: (0..<6).map { y in Array(m.pattern[(y * 6)..<(y * 6 + 6)]) },
            period: m.period, crop: m.crop.map { [$0.x, $0.y, $0.width, $0.height] }, flip: m.flip, wb: raw.wb,
            clip: Levels.clipLevel(m), color: raw.camera)
        example.readings = nil
        var bytes = Data(count: m.data.count * 2)
        bytes.withUnsafeMutableBytes { b in m.data.withUnsafeBytes { b.copyMemory(from: $0) } }
        CrossCheckServer.lock.withLock {
            CrossCheckServer.description = try! JSONEncoder().encode(example)
            CrossCheckServer.stream = zlibStream(bytes)
            CrossCheckServer.original = copy
            CrossCheckServer.asked = []
        }
        let differs = try await crossCheck(
            client: ServerClient(session: CrossCheckServer.session()), server: URL(string: "https://photos.example.com")!,
            token: "t", key: key, cache: MosaicCache(directory: dir.appendingPathComponent("cache")))
        #expect(differs.isEmpty, "\(differs)")
        #expect(CrossCheckServer.lock.withLock { CrossCheckServer.asked.count } == 3)
    }
    #endif

    struct Live {
        let server: URL
        let token: String
        let photo: String

        static var fromEnvironment: Live? {
            let env = ProcessInfo.processInfo.environment
            guard let device = env["TONALITE_LIVE_DEVICE"], let s = env["TONALITE_LIVE_SERVER"], let server = URL(string: s),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: (device as NSString).expandingTildeInPath)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let token = json["token"] as? String
            else { return nil }
            return Live(server: server, token: token, photo: env["TONALITE_LIVE_PHOTO"] ?? "_D5N5327.NEF")
        }
    }

    /// Read only: every request here is a GET.
    @Test(.enabled(if: Live.fromEnvironment != nil)) func theOwnersServersMosaicIsThePhonesUnpack() async throws {
        let live = Live.fromEnvironment!
        let client = ServerClient()
        let caps = try await client.capabilities(server: live.server, token: live.token)
        print("server \(caps.server) \(caps.build.map { "\($0.version) \($0.revision)" } ?? caps.version): library \(String(describing: caps.library))")
        guard caps.sendsMosaics, caps.sendsOriginals else {
            print("this server doesn't send mosaics and originals yet (S-23): nothing to check")
            return
        }
        let recent = try await client.recent(server: live.server, token: live.token)
        guard let key = recent.first(where: { $0.fileName == live.photo })?.assetKey else {
            print("\(live.photo) isn't among this device's Recent: open it on the device first (a POST, not made here)")
            return
        }
        guard try await client.mosaic(server: live.server, token: live.token, key: key) != nil else {
            print("\(live.photo): no mosaic (422): the server develops it without LibRaw, and so does the phone, from the proxy")
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-mosaic-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let started = Date()
        let differs = try await crossCheck(client: client, server: live.server, token: live.token, key: key,
                                           cache: MosaicCache(directory: dir))
        print("\(live.photo) (\(key)): checked in \(Int(Date().timeIntervalSince(started))) s; \(differs.isEmpty ? "the same" : differs.joined(separator: "; "))")
        #expect(differs.isEmpty, "\(differs)")
    }
}
