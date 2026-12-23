// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's mosaic from the server (ServerMosaic.swift; the server's S-23): its description read as the server's
// example has it, the samples inflated and kept by their ETag (a `304` keeps them, a new ETag replaces them, the
// budget lets the oldest go), and the photo's own file brought to a file under its name.

import ColorScience
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RawDecode
@testable import Server
import Testing
#if canImport(Compression)
import Compression
#endif

/// A zlib stream (RFC 1950) of `data`, as the server deflates its samples.
func zlibStream(_ data: Data) -> Data {
    #if canImport(Compression)
    var out = Data([0x78, 0x9C])
    let capacity = data.count + 1024
    var deflated = [UInt8](repeating: 0, count: capacity)
    let n = data.withUnsafeBytes { src in
        compression_encode_buffer(&deflated, capacity, src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
    }
    out.append(contentsOf: deflated.prefix(n))
    var adler = Adler32()
    data.withUnsafeBytes { adler.update($0.bindMemory(to: UInt8.self)) }
    let v = adler.value
    out.append(contentsOf: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
    return out
    #else
    return Data()
    #endif
}

final class MosaicServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var samples = Data()
    nonisolated(unsafe) static var etag = "\"m1-a\""
    /// The answer as the server sends it to a client that takes `Content-Encoding: deflate`, undone already (as
    /// URLSession undoes it), or as `application/zlib`.
    nonisolated(unsafe) static var inflatedOnTheWay = false
    nonisolated(unsafe) static var original = Data()
    nonisolated(unsafe) static var asked: [String] = []
    static let lock = NSLock()

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MosaicServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let sent = request.value(forHTTPHeaderField: "If-None-Match")
        let (status, headers, body): (Int, [String: String], Data) = Self.lock.withLock {
            Self.asked.append(url.path + (sent.map { " If-None-Match \($0)" } ?? ""))
            if url.path.hasSuffix("/mosaic/data") {
                if sent == Self.etag { return (304, ["ETag": Self.etag], Data()) }
                return Self.inflatedOnTheWay
                    ? (200, ["ETag": Self.etag, "Content-Type": "application/octet-stream"], Self.samples)
                    : (200, ["ETag": Self.etag, "Content-Type": "application/zlib"], zlibStream(Self.samples))
            }
            if url.path.hasSuffix("/mosaic") { return (422, [:], Data("LibRaw can't unpack broken.NEF.".utf8)) }
            if url.path.hasSuffix("/original") {
                if sent == "\"abc\"" { return (304, ["ETag": "\"abc\""], Data()) }
                return (200, ["ETag": "\"abc\"", "Content-Type": "image/x-nikon-nef",
                              "Content-Disposition": "attachment; filename=\"_D5N8587.NEF\"; filename*=UTF-8''_D5N8587.NEF"], Self.original)
            }
            return (404, [:], Data())
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The server's example of the description, with the D5's numbers, its `"<varies>"` given values.
func exampleMosaic() throws -> ServerMosaic? {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../contract/server/device-mosaic.json").standardizedFileURL
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    var text = try String(contentsOf: url, encoding: .utf8)
    text = text.replacingOccurrences(of: "\"bytes\": \"<varies>\"", with: "\"bytes\": 26705586")
    return try JSONDecoder().decode(ServerMosaic.self, from: Data(text.utf8))
}

/// A small description in the example's shape, for `samples` of `width × height`.
func smallMosaic(width: Int, height: Int, etag: String) throws -> ServerMosaic {
    guard var m = try exampleMosaic() else { throw ServerError.notTonalite }
    m.assetKey = "0123456789abcdef0123456789abcdef01234567"
    m.samples.route = "/api/device/library/assets/\(m.assetKey)/mosaic/data"
    (m.samples.width, m.samples.height, m.samples.length, m.samples.etag) = (width, height, width * height * 2, etag)
    return m
}

func ramp(_ count: Int) -> Data {
    var d = Data(count: count * 2)
    d.withUnsafeMutableBytes { b in
        let v = b.bindMemory(to: UInt16.self)
        for i in 0..<count { v[i] = UInt16(400 + (i * 37) % 15000).littleEndian }
    }
    return d
}

@Suite(.serialized) struct ServerMosaicTests {
    /// The server's example (a D5's NEF) reads, and becomes the mosaic the ingest takes with its numbers as they are.
    @Test func theServersExampleIsTheMosaicTheIngestTakes() throws {
        guard let m = try exampleMosaic() else { return }
        #expect(m.unusable == nil)
        #expect(m.samples.width == 5584 && m.samples.height == 3728 && m.samples.length == 5584 * 3728 * 2)
        #expect(m.samples.format == "u16le" && m.samples.asUnpacked == true)
        #expect(m.ingest.black == [400, 400, 400, 400] && m.ingest.white == 16383)
        #expect(m.ingest.wb == [2.23876953125, 1.0, 1.5126953125] && m.ingest.flip == 0 && m.crop == nil)
        #expect(abs(m.ingest.clip - 0.98) < 1e-6)
        #expect(m.ingest.color.calibrations.count == 1 && m.ingest.color.calibrations[0].temperatureK == 6504)
        let mosaic = try m.mosaic([UInt16](repeating: 500, count: 5584 * 3728))
        #expect(mosaic.pattern == RawMosaic.bayerPattern([0, 1, 3, 2]) && mosaic.period == 2)
        #expect(mosaic.black == m.ingest.black && mosaic.white == m.ingest.white && mosaic.unusable == nil)
        #expect(throws: ServerMosaic.Unusable.self) { try m.mosaic([1, 2, 3]) }
    }

    /// A server that sends mosaics says so in its capabilities (`library`), and only with the `library` grant.
    @Test func theCapabilitiesSayTheServerSendsMosaics() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../contract/server/capabilities.json").standardizedFileURL
        guard var text = try? String(contentsOf: url, encoding: .utf8) else { return }
        text = text.replacingOccurrences(of: "\"modules\": \"<varies>\"", with: "\"modules\": []")
            .replacingOccurrences(of: "\"free\": \"<varies>\"", with: "\"free\": 1")
            .replacingOccurrences(of: "\"left\": \"<varies>\"", with: "\"left\": 1")
            .replacingOccurrences(of: "\"codecs\": \"<varies>\"", with: "\"codecs\": [\"av1\"]")
            .replacingOccurrences(of: "\"<varies>\"", with: "\"varies\"")
        let c = try JSONDecoder().decode(Capabilities.self, from: Data(text.utf8))
        #expect(c.sendsMosaics && c.sendsOriginals)
    }

    #if canImport(Compression)
    @Test func aZlibStreamIsInflatedFromFileToFile() throws {
        let data = ramp(3_000_000)  // past the inflater's 1 MB pieces
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zlib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (from, to) = (dir.appendingPathComponent("in.zlib"), dir.appendingPathComponent("out.u16"))
        var stream = zlibStream(data)
        try stream.write(to: from)
        #expect(try Zlib.inflate(from, to: to) == data.count)
        #expect(try Data(contentsOf: to) == data)
        // A damaged checksum is said.
        stream[stream.count - 1] ^= 0xFF
        try stream.write(to: from)
        #expect(throws: Zlib.Failure.self) { try Zlib.inflate(from, to: to) }
        #expect(!Zlib.isStream(Data([0x1F, 0x8B])))
    }

    /// The samples come once, inflated, and are kept by their ETag: the same ETag reads them without asking; a new
    /// one asks with the kept ETag (a `304` keeps them); the server's zlib stream and URLSession's inflated body both.
    @Test func theSamplesAreKeptByTheirETag() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mosaics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = MosaicCache(directory: dir)
        let client = ServerClient(session: MosaicServer.session())
        let server = URL(string: "https://photos.example.com")!
        let (w, h) = (300, 200)
        MosaicServer.lock.withLock {
            MosaicServer.samples = ramp(w * h)
            MosaicServer.etag = "\"m1-a\""
            MosaicServer.inflatedOnTheWay = false
            MosaicServer.asked = []
        }
        var m = try smallMosaic(width: w, height: h, etag: "\"m1-a\"")
        let first = try await client.mosaicSamples(server: server, token: "t", mosaic: m, cache: cache)
        #expect(try Data(contentsOf: first) == MosaicServer.samples)
        let input = try m.ingestInput(samplesAt: first)
        #expect(input.0.data.count == w * h && input.0.data[1] == 437 && input.clip == m.ingest.clip && input.wb == m.ingest.wb)
        // Kept: not asked again.
        _ = try await client.mosaicSamples(server: server, token: "t", mosaic: m, cache: cache)
        #expect(MosaicServer.lock.withLock { MosaicServer.asked.count } == 1)
        // The description names another ETag the server then says is the same: a 304, the kept samples.
        m.samples.etag = "\"m1-b\""
        let again = try await client.mosaicSamples(server: server, token: "t", mosaic: m, cache: cache)
        #expect(again == first)
        #expect(MosaicServer.lock.withLock { MosaicServer.asked.last } == "\(m.samples.route) If-None-Match \"m1-a\"")
        // New samples, sent inflated (URLSession undid the deflate): they replace the kept ones.
        MosaicServer.lock.withLock {
            MosaicServer.samples = ramp(w * h + 1).dropFirst(2)
            MosaicServer.etag = "\"m1-b\""
            MosaicServer.inflatedOnTheWay = true
        }
        let replaced = try await client.mosaicSamples(server: server, token: "t", mosaic: m, cache: cache)
        #expect(try Data(contentsOf: replaced) == MosaicServer.samples)
        #expect(cache.read(m.assetKey)?.etag == "\"m1-b\"")
    }

    /// Past the budget, the samples read least lately go; the ones just kept stay.
    @Test func theCacheKeepsToItsBudget() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mosaics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = MosaicCache(directory: dir, budget: 250_000)
        let client = ServerClient(session: MosaicServer.session())
        let server = URL(string: "https://photos.example.com")!
        let (w, h) = (300, 200)  // 120 000 bytes each
        MosaicServer.lock.withLock {
            MosaicServer.samples = ramp(w * h)
            MosaicServer.etag = "\"m1-a\""
            MosaicServer.inflatedOnTheWay = false
        }
        var keys: [String] = []
        for i in 0..<3 {
            var m = try smallMosaic(width: w, height: h, etag: "\"m1-a\"")
            m.assetKey = String(repeating: "\(i)", count: 40)
            m.samples.route = "/api/device/library/assets/\(m.assetKey)/mosaic/data"
            keys.append(m.assetKey)
            _ = try await client.mosaicSamples(server: server, token: "t", mosaic: m, cache: cache)
            // Distinct times to order them by.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 10))],
                                                  ofItemAtPath: cache.samplesURL(m.assetKey)!.path)
        }
        cache.trim()
        #expect(cache.read(keys[0]) == nil, "the oldest is let go")
        #expect(cache.read(keys[1]) != nil && cache.read(keys[2]) != nil)
    }
    #endif

    /// No mosaic (`422`): nil, and the photo is developed from its proxy.
    @Test func noMosaicIsNil() async throws {
        let client = ServerClient(session: MosaicServer.session())
        let m = try await client.mosaic(server: URL(string: "https://photos.example.com")!, token: "t", key: "abc")
        #expect(m == nil)
    }

    /// The photo's own file comes to a file under its own name.
    @Test func theOriginalComesUnderItsName() async throws {
        MosaicServer.lock.withLock { MosaicServer.original = Data("NEF bytes".utf8) }
        let client = ServerClient(session: MosaicServer.session())
        let o = try #require(try await client.original(server: URL(string: "https://photos.example.com")!, token: "t", key: "abc"))
        defer { try? FileManager.default.removeItem(at: o.file.deletingLastPathComponent()) }
        #expect(o.file.lastPathComponent == "_D5N8587.NEF" && o.etag == "\"abc\"" && o.contentType == "image/x-nikon-nef")
        #expect(try Data(contentsOf: o.file) == Data("NEF bytes".utf8))
        #expect(ServerClient.fileName("attachment; filename=\"../../etc/x.NEF\"") == "x.NEF")
        #expect(ServerClient.fileName("attachment; filename*=UTF-8''caf%C3%A9.dng; filename=\"cafe.dng\"") == "café.dng")
    }

    /// The original kept by its ETag (the loupe's file for a server photo with no mosaic): asked again with
    /// `If-None-Match`, a `304` keeps it; a budget lets the least lately read go.
    @Test func theOriginalIsKeptByItsETag() async throws {
        MosaicServer.lock.withLock {
            MosaicServer.original = Data("NEF bytes".utf8)
            MosaicServer.asked = []
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-originals-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = OriginalCache(directory: dir, budget: 20)
        let client = ServerClient(session: MosaicServer.session())
        let server = URL(string: "https://photos.example.com")!
        let first = try await client.originalFile(server: server, token: "t", key: "abc", cache: cache)
        #expect(first.lastPathComponent == "_D5N8587.NEF")
        #expect(try Data(contentsOf: first) == Data("NEF bytes".utf8))
        #expect(cache.read("abc")?.etag == "\"abc\"")
        let again = try await client.originalFile(server: server, token: "t", key: "abc", cache: cache)
        #expect(again == first)
        let asked = MosaicServer.lock.withLock { MosaicServer.asked }.filter { $0.contains("/original") }
        #expect(asked.count == 2 && asked[1].hasSuffix("If-None-Match \"abc\""), "\(asked)")
        // Past the budget (20 bytes, 9 a file), the least lately read goes; the one just kept stays.
        try await Task.sleep(for: .milliseconds(20))
        _ = try await client.originalFile(server: server, token: "t", key: "def", cache: cache)
        try await Task.sleep(for: .milliseconds(20))
        _ = try await client.originalFile(server: server, token: "t", key: "ghi", cache: cache)
        #expect(cache.read("abc") == nil && cache.read("ghi") != nil)
    }
}
