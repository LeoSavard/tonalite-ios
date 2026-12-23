// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's original and what the server's LibRaw unpacked of it (tonality-editor, docs/DEVICES.md, "A photo's
// original and its mosaic"; its PEER S-23, answering the phone's P-28): `GET …/assets/{key}/mosaic` describes the
// samples and every number the server's ingest takes, `…/mosaic/data` sends the samples (zlib), `…/original` the
// file as it is on disk. The phone runs its own copy of the server's ingest (RawIngest's MosaicIngest) on the
// server's samples with the server's numbers, so a server photo looks on the phone as on the server
// (docs/DESIGN.md, "A server photo's picture"). Only LibRaw's outputs come this way, never its source
// (docs/CLEAN-ROOM.md).

import ColorScience
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Compression)
import Compression
#endif
import RawDecode

/// What `/api/device/capabilities` says of a photo's original and mosaic (`library`); missing before S-23.
public struct LibraryOffer: Codable, Equatable, Sendable {
    /// `…/assets/{key}/original` answers.
    public let originals: Bool?
    /// `…/assets/{key}/mosaic` and `…/mosaic/data` answer.
    public let mosaic: Bool?
}

extension Capabilities {
    /// The server sends a photo's mosaic as LibRaw unpacked it (S-23), and this device may ask for it.
    public var sendsMosaics: Bool { library?.mosaic == true && device.grants.contains(libraryGrant) }
    /// The server sends a photo's own file.
    public var sendsOriginals: Bool { library?.originals == true && device.grants.contains(libraryGrant) }
}

/// The description `GET …/assets/{key}/mosaic` answers (the server's example: `contract/server/device-mosaic.json`).
public struct ServerMosaic: Codable, Equatable, Sendable {
    public struct Samples: Codable, Equatable, Sendable {
        /// `/api/device/library/assets/{key}/mosaic/data`.
        public var route: String
        /// The visible area before orientation.
        public var width: Int
        public var height: Int
        /// `u16le`: one sample a pixel, row-major, no padding.
        public var format: String
        /// Bytes once inflated: `width × height × 2`.
        public var length: Int
        /// `deflate` (a zlib stream, RFC 1950).
        public var encoding: String?
        /// Bytes deflated (as sent).
        public var bytes: Int?
        public var etag: String
        /// The samples are exactly LibRaw's; false only for a DNG whose black varies within a colour, which the
        /// server's shim took out of them.
        public var asUnpacked: Bool?
    }

    /// What the server's ingest takes, exactly.
    public struct Ingest: Codable, Equatable, Sendable {
        /// Per colour: 0 red, 1 green, 2 blue, 3 the second green; in the samples' units.
        public var black: [Float]
        public var white: Float
        /// 6 × 6: the colour of (row % period, column % period) from the visible area's corner.
        public var pattern: [[UInt8]]
        /// 2 Bayer, 6 X-Trans.
        public var period: Int
        /// `[x, y, width, height]` within the samples (a DNG's DefaultCrop), or nil for all of them.
        public var crop: [Int]?
        /// LibRaw's orientation, after the demosaic and the crop (`Orientation`).
        public var flip: Int
        /// As-shot multipliers, red, green 1, blue.
        public var wb: [Float]
        /// The clip level the server's ingest measures from these samples (`Levels.clipLevel` here).
        public var clip: Float
        /// The camera's colour, in place of LibRaw's `rgb_cam`.
        public var color: CameraColor
    }

    public var assetKey: String
    public var libraw: String?
    public var samples: Samples
    public var ingest: Ingest
    /// LibRaw's readings after the unpack, its own names (kept as they come: some vary in kind).
    public var readings: JSONValue?

    public struct Unusable: Error, CustomStringConvertible, Equatable {
        public let description: String
    }

    /// Why the phone can't run its ingest on this description, or nil.
    public var unusable: String? {
        if samples.format != "u16le" { return "samples as \(samples.format), not u16le" }
        if samples.width <= 0 || samples.height <= 0 || samples.length != samples.width * samples.height * 2 {
            return "\(samples.length) bytes for \(samples.width) × \(samples.height) samples"
        }
        if ingest.black.count != 4 { return "\(ingest.black.count) black levels, not 4" }
        if ingest.wb.count != 3 { return "\(ingest.wb.count) white balance multipliers, not 3" }
        if ingest.pattern.count != 6 || ingest.pattern.contains(where: { $0.count != 6 }) { return "a pattern that isn't 6 × 6" }
        if ingest.period != 2 && ingest.period != 6 { return "a pattern of period \(ingest.period)" }
        if let c = ingest.crop, c.count != 4 { return "a crop of \(c.count) numbers" }
        return nil
    }

    /// The crop as the mosaic holds it.
    public var crop: RawMosaic.Rect? {
        guard let c = ingest.crop, c.count == 4, c[2] > 0, c[3] > 0 else { return nil }
        return RawMosaic.Rect(x: c[0], y: c[1], width: c[2], height: c[3])
    }

    /// The mosaic the phone's ingest takes, from the samples: the server's levels, pattern, crop and orientation as
    /// they are (nothing measured again or looked up in the cameras' table).
    public func mosaic(_ data: [UInt16]) throws -> RawMosaic {
        if let why = unusable { throw Unusable(description: why) }
        guard data.count == samples.width * samples.height else {
            throw Unusable(description: "\(data.count) samples for \(samples.width) × \(samples.height)")
        }
        return RawMosaic(
            width: samples.width, height: samples.height, data: data, black: ingest.black, white: ingest.white,
            pattern: ingest.pattern.flatMap { $0 }, period: ingest.period, flip: ingest.flip, crop: crop)
    }

    /// What the phone's ingest takes (Decode's `ImageDecoder.decode(mosaicKey:…)`), from the samples kept at `url`:
    /// the mosaic, the server's white balance, its clip level and the camera's colour.
    public func ingestInput(samplesAt url: URL) throws -> (RawMosaic, wb: [Float], clip: Float?, camera: CameraColor) {
        (try mosaic(Self.samples(at: url)), ingest.wb, ingest.clip, ingest.color)
    }

    /// The samples of a file of `length` bytes, little-endian.
    public static func samples(at url: URL) throws -> [UInt16] {
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        guard bytes.count % 2 == 0 else { throw Unusable(description: "an odd number of bytes of samples") }
        var out = [UInt16](repeating: 0, count: bytes.count / 2)
        out.withUnsafeMutableBytes { to in bytes.withUnsafeBytes { from in to.copyMemory(from: from) } }
        if 1.littleEndian != 1 { for i in out.indices { out[i] = UInt16(littleEndian: out[i]) } }
        return out
    }
}

/// A photo's own file, brought to a temporary file.
public struct ServerOriginal: Sendable {
    public let file: URL
    /// The file's SHA-1, in quotes.
    public let etag: String?
    public let contentType: String?
}

/// The server's samples kept on the phone between openings, by photo, with the `ETag` they came with: one file a
/// photo in the caches folder (which the system may empty; they are fetched again then).
///
/// Kept inflated, not as sent: an opening then reads them straight into the mosaic (mapped, no inflate and no
/// second buffer of the deflated bytes at the moment memory matters most, just before the ingest's textures), and
/// URLSession inflates them on the way when the server sends `Content-Encoding: deflate` anyway. It costs disk: a
/// D5's 41.6 MB, against 26.7 MB deflated. The budget keeps it bounded: past it, the photos read least lately go.
public struct MosaicCache: Sendable {
    public let directory: URL?
    /// Bytes of samples kept at most (512 MB: a dozen 20-megapixel photos).
    public let budget: Int64

    public init(directory: URL?, budget: Int64 = 512 << 20) {
        self.directory = directory
        self.budget = budget
    }

    public static let standard = MosaicCache(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("server-mosaics", isDirectory: true))

    private func name(_ key: String) -> String {
        let safe = key.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) } && key.count <= 64
        if safe { return key }
        var h = SHA256Hasher()
        h.update(Data(key.utf8))
        return String(h.hex().prefix(40))
    }

    func samplesURL(_ key: String) -> URL? { directory?.appendingPathComponent(name(key) + ".u16") }
    private func tagURL(_ key: String) -> URL? { directory?.appendingPathComponent(name(key) + ".etag") }

    /// The photo's kept samples and their ETag, when kept whole (`length` bytes). Reading one marks it read.
    public func read(_ key: String, length: Int? = nil) -> (url: URL, etag: String)? {
        guard let f = samplesURL(key), let t = tagURL(key),
              let tag = try? String(contentsOf: t, encoding: .utf8),
              let size = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? NSNumber
        else { return nil }
        if let length, size.intValue != length { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return (f, tag)
    }

    /// Takes `file` (inflated samples) as the photo's, replacing what was kept, then trims to the budget.
    func keep(_ file: URL, key: String, etag: String) throws -> URL {
        guard let directory, let f = samplesURL(key), let t = tagURL(key) else { return file }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.removeItem(at: t)
        try? fm.removeItem(at: f)
        try fm.moveItem(at: file, to: f)
        try Data(etag.utf8).write(to: t, options: .atomic)
        trim(keeping: f)
        return f
    }

    /// The photos read least lately let go until the kept samples fit the budget; `keeping` stays whatever its size.
    func trim(keeping: URL? = nil) {
        guard let directory else { return }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var kept = files.filter { $0.pathExtension == "u16" }.map { url -> (URL, Date, Int64) in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return (url, v?.contentModificationDate ?? .distantPast, Int64(v?.fileSize ?? 0))
        }.sorted { $0.1 < $1.1 }
        var total = kept.reduce(0) { $0 + $1.2 }
        while total > budget, let oldest = kept.first {
            kept.removeFirst()
            if oldest.0.standardizedFileURL == keeping?.standardizedFileURL { continue }
            try? fm.removeItem(at: oldest.0)
            try? fm.removeItem(at: oldest.0.deletingPathExtension().appendingPathExtension("etag"))
            total -= oldest.2
        }
        // A download cut short leaves a part behind.
        for f in files where f.pathExtension == "part" { try? fm.removeItem(at: f) }
    }
}

/// Photos' own files (`…/original`) kept on the phone between openings, by photo, with the `ETag` they came with: a
/// folder a photo in the caches folder, the file under its own name (decoders go by its extension). For a server
/// photo with no mosaic (a ProRAW, a linear DNG, a JPEG or HEIC): what the loupe and the focus measure read at full
/// resolution (docs/DESIGN.md, "Inspecting"). Past the budget, the photos read least lately go.
public struct OriginalCache: Sendable {
    public let directory: URL?
    /// Bytes of files kept at most (1 GB: a dozen 75 MB ProRAWs).
    public let budget: Int64

    public init(directory: URL?, budget: Int64 = 1 << 30) {
        self.directory = directory
        self.budget = budget
    }

    public static let standard = OriginalCache(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("server-originals", isDirectory: true))

    private func folder(_ key: String) -> URL? {
        let safe = key.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) } && key.count <= 64
        var h = SHA256Hasher()
        h.update(Data(key.utf8))
        return directory?.appendingPathComponent(safe ? key : String(h.hex().prefix(40)), isDirectory: true)
    }

    /// The photo's kept file and its ETag. Reading one marks it read.
    public func read(_ key: String) -> (url: URL, etag: String)? {
        guard let f = folder(key), let tag = try? String(contentsOf: f.appendingPathComponent(".etag"), encoding: .utf8),
              let name = try? FileManager.default.contentsOfDirectory(atPath: f.path).first(where: { !$0.hasPrefix(".") })
        else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
        return (f.appendingPathComponent(name), tag)
    }

    /// Takes `file` as the photo's, replacing what was kept, then trims to the budget. Without a folder, `file`
    /// stays where it is.
    func keep(_ file: URL, key: String, etag: String) throws -> URL {
        guard let directory, let f = folder(key) else { return file }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.removeItem(at: f)
        try fm.createDirectory(at: f, withIntermediateDirectories: true)
        let to = f.appendingPathComponent(file.lastPathComponent)
        try fm.moveItem(at: file, to: to)
        try Data(etag.utf8).write(to: f.appendingPathComponent(".etag"), options: .atomic)
        trim(keeping: f)
        return to
    }

    /// The photos read least lately let go until the kept files fit the budget; `keeping` stays whatever its size.
    func trim(keeping: URL? = nil) {
        guard let directory else { return }
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var kept = folders.map { url -> (URL, Date, Int64) in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let files = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            return (url, date, size)
        }.sorted { $0.1 < $1.1 }
        var total = kept.reduce(0) { $0 + $1.2 }
        while total > budget, let oldest = kept.first {
            kept.removeFirst()
            if oldest.0.standardizedFileURL == keeping?.standardizedFileURL { continue }
            try? fm.removeItem(at: oldest.0)
            total -= oldest.2
        }
    }
}

/// RFC 1950's checksum (§9, "ADLER32"), summed in blocks short enough that the sums never overflow.
struct Adler32 {
    private var a: UInt32 = 1
    private var b: UInt32 = 0
    var value: UInt32 { b << 16 | a }

    mutating func update(_ bytes: UnsafeBufferPointer<UInt8>) {
        var i = 0
        while i < bytes.count {
            let end = min(i + 5552, bytes.count)
            while i < end {
                a &+= UInt32(bytes[i])
                b &+= a
                i += 1
            }
            a %= 65521
            b %= 65521
        }
    }
}

/// A zlib stream (RFC 1950) inflated from one file into another, a piece at a time: a D5's samples never sit in
/// memory deflated and inflated at once.
public enum Zlib {
    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
    }

    /// Whether `head` starts a zlib stream: deflate, a window of at most 32 KB, a header that checks (RFC 1950 §2.2).
    public static func isStream(_ head: Data) -> Bool {
        guard head.count >= 2 else { return false }
        let (cmf, flg) = (head[head.startIndex], head[head.startIndex + 1])
        return cmf & 0x0F == 8 && cmf >> 4 <= 7 && (UInt16(cmf) << 8 | UInt16(flg)) % 31 == 0
    }

    /// Inflates `source` (a zlib stream) into `destination`; returns the bytes written. The stream's Adler-32 is
    /// checked against what came out.
    @discardableResult
    public static func inflate(_ source: URL, to destination: URL) throws -> Int {
        #if canImport(Compression)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let head = try input.read(upToCount: 2) ?? Data()
        guard isStream(head) else { throw Failure(description: "not a zlib stream") }
        if head[head.startIndex + 1] & 0x20 != 0 { throw Failure(description: "a zlib stream with a preset dictionary") }

        let chunk = 1 << 20
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        // COMPRESSION_ZLIB is raw DEFLATE (RFC 1951): the two-byte header is skipped above, the Adler-32 after it
        // read from the end.
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure(description: "no inflater")
        }
        defer { compression_stream_destroy(stream) }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { out.deallocate() }
        var written = 0
        var adler = Adler32()
        var tail = Data()  // the last bytes read: the Adler-32 follows the deflate data
        var buffer = Data()
        var at = 0
        var ended = false
        while true {
            if at == buffer.count && !ended {
                buffer = try input.read(upToCount: chunk) ?? Data()
                at = 0
                if buffer.isEmpty { ended = true }
                tail = (tail + buffer).suffix(4)
            }
            let status: compression_status = buffer.withUnsafeBytes { raw in
                if let base = raw.bindMemory(to: UInt8.self).baseAddress, at < buffer.count {
                    stream.pointee.src_ptr = base + at
                } else {
                    stream.pointee.src_ptr = UnsafePointer(out)  // nothing is read from it: src_size is 0
                }
                stream.pointee.src_size = buffer.count - at
                stream.pointee.dst_ptr = out
                stream.pointee.dst_size = chunk
                let s = compression_stream_process(stream, ended ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                at = buffer.count - stream.pointee.src_size
                return s
            }
            if status == COMPRESSION_STATUS_ERROR { throw Failure(description: "the zlib stream is damaged") }
            let produced = chunk - stream.pointee.dst_size
            if produced > 0 {
                adler.update(UnsafeBufferPointer(start: out, count: produced))
                try output.write(contentsOf: Data(bytesNoCopy: out, count: produced, deallocator: .none))
                written += produced
            }
            if status == COMPRESSION_STATUS_END { break }
            if ended && produced == 0 { throw Failure(description: "the zlib stream ends early") }
        }
        // The Adler-32: the stream's last four bytes, big-endian (RFC 1950 §2.2).
        let rest = try input.readToEnd() ?? Data()
        let last = (tail + rest).suffix(4)
        if last.count == 4 {
            let sent = last.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            if sent != adler.value { throw Failure(description: "the zlib stream's checksum doesn't match") }
        }
        return written
        #else
        throw Failure(description: "no inflater on this platform")
        #endif
    }
}

extension ServerClient {
    /// The photo's mosaic, described (S-23); nil where the server has none to send (`422`: a file LibRaw can't
    /// unpack, a JPEG XL or linear DNG, sRAW, a developed picture), and the photo is developed from its proxy.
    public func mosaic(server: URL, token: String, key: String) async throws -> ServerMosaic? {
        // Made on the first request: the unpack and the deflate take the server a few seconds.
        let (http, data) = try await exchange(libraryRequest(server, "assets/\(key)/mosaic", token: token), timeout: 120)
        if http.statusCode == 422 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Self.refusal(http, data) }
        return try decode(data)
    }

    /// A download to a temporary file the caller moves or deletes, as `URLSession.download(for:)` gives it. On Apple
    /// platforms that call, so a large body goes to disk as it comes. Where FoundationNetworking stands in (Linux,
    /// where only the tests run), the body is read whole and written to the file here: its `download(for:)` leaves
    /// no file when a `URLProtocol` answers (the tests' stand-in server) and traps unwrapping the missing location
    /// (signal 4 on the Beelink, 2026-12-21…22).
    func downloadToFile(_ request: URLRequest) async throws -> (URL, URLResponse) {
        #if canImport(FoundationNetworking)
        let (body, response) = try await session.data(for: request)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".download")
        try body.write(to: file)
        return (file, response)
        #else
        return try await session.download(for: request)
        #endif
    }

    /// The mosaic's samples, inflated, as a file of `samples.length` bytes kept in `cache`: from the cache when
    /// the ETag the description names is the one kept, else asked for (`If-None-Match` with the one kept, a `304`
    /// keeping it). The body comes inflated when URLSession undid the server's `Content-Encoding: deflate`, or as
    /// the zlib stream (`application/zlib`) otherwise, inflated here.
    public func mosaicSamples(server: URL, token: String, mosaic: ServerMosaic, cache: MosaicCache = .standard) async throws -> URL {
        let s = mosaic.samples
        let key = mosaic.assetKey
        let kept = cache.read(key, length: s.length)
        if let kept, kept.etag == s.etag { return kept.url }
        guard s.route.hasPrefix(Self.prefix) else { throw ServerError.notTonalite }
        var request = authorized(server, String(s.route.dropFirst(Self.prefix.count)), token: token)
        request.timeoutInterval = 600
        if let kept { request.setValue(kept.etag, forHTTPHeaderField: "If-None-Match") }
        let (file, response): (URL, URLResponse)
        do {
            (file, response) = try await downloadToFile(request)
        } catch {
            throw ServerError.unreachable(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw ServerError.notTonalite }
        if http.statusCode == 304, let kept { return kept.url }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.refusal(http, (try? Data(contentsOf: file)) ?? Data())
        }
        let etag = http.value(forHTTPHeaderField: "ETag") ?? s.etag
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
        let fm = FileManager.default
        let part = (cache.directory ?? fm.temporaryDirectory).appendingPathComponent(UUID().uuidString + ".part")
        try fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        if size == s.length {
            try fm.moveItem(at: file, to: part)
        } else {
            let head = try FileHandle(forReadingFrom: file).read(upToCount: 2) ?? Data()
            guard Zlib.isStream(head) else {
                throw ServerError.refused(status: 0, message: "Your server sent \(size) bytes of samples, not \(s.length).")
            }
            do {
                let inflated = try Zlib.inflate(file, to: part)
                guard inflated == s.length else {
                    try? fm.removeItem(at: part)
                    throw ServerError.refused(status: 0, message: "Your server’s samples inflate to \(inflated) bytes, not \(s.length).")
                }
            } catch let failure as Zlib.Failure {
                try? fm.removeItem(at: part)
                throw ServerError.refused(status: 0, message: "Your server’s samples couldn’t be read: \(failure.description).")
            }
        }
        if cache.directory == nil { return part }
        return try cache.keep(part, key: key, etag: etag)
    }

    /// The photo's own file as it is on disk, to a temporary file the caller moves or deletes; nil on a `304` to
    /// `ifNoneMatch` (the file is the one the caller has).
    public func original(server: URL, token: String, key: String, ifNoneMatch: String? = nil) async throws -> ServerOriginal? {
        var request = libraryRequest(server, "assets/\(key)/original", token: token)
        request.timeoutInterval = 600
        if let ifNoneMatch { request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match") }
        let (file, response): (URL, URLResponse)
        do {
            (file, response) = try await downloadToFile(request)
        } catch {
            throw ServerError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ServerError.notTonalite }
        if http.statusCode == 304 {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? Data(contentsOf: file)) ?? Data()
            try? FileManager.default.removeItem(at: file)
            throw Self.refusal(http, body)
        }
        // Moved under its own name (its extension is what decoders go by): the download's file is let go on return.
        let name = Self.fileName(http.value(forHTTPHeaderField: "Content-Disposition")) ?? key
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("original-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = dir.appendingPathComponent(name)
        try FileManager.default.moveItem(at: file, to: to)
        return ServerOriginal(file: to, etag: http.value(forHTTPHeaderField: "ETag"), contentType: http.value(forHTTPHeaderField: "Content-Type"))
    }

    /// The photo's own file, kept in `cache`: asked for with the ETag of the one kept (`If-None-Match`), a `304`
    /// keeping it; a new one replaces it.
    public func originalFile(server: URL, token: String, key: String, cache: OriginalCache = .standard) async throws -> URL {
        let kept = cache.read(key)
        guard let fresh = try await original(server: server, token: token, key: key, ifNoneMatch: kept?.etag) else {
            if let kept { return kept.url }
            throw ServerError.refused(status: 304, message: "Your server said the photo’s file is the one kept, and none is.")
        }
        guard cache.directory != nil else { return fresh.file }
        defer { try? FileManager.default.removeItem(at: fresh.file.deletingLastPathComponent()) }
        return try cache.keep(fresh.file, key: key, etag: fresh.etag ?? "")
    }

    /// The file's name in a `Content-Disposition`: `filename*` (RFC 5987, UTF-8) before `filename`; only its last
    /// path component.
    static func fileName(_ disposition: String?) -> String? {
        guard let disposition else { return nil }
        var plain: String?
        for part in disposition.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.lowercased().hasPrefix("filename*="), let quote = part.range(of: "''") {
                if let name = String(part[quote.upperBound...]).removingPercentEncoding { return clean(name) }
            } else if part.lowercased().hasPrefix("filename=") {
                plain = String(part.dropFirst("filename=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return plain.flatMap(clean)
    }

    private static func clean(_ name: String) -> String? {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        return last.isEmpty || last == "." || last == ".." ? nil : last
    }
}
