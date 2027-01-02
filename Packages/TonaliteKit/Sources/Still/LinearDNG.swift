// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A linear DNG written band by band (docs/PANORAMA.md, "The merged DNG"): a merge's picture, demosaicked, in linear
// Rec. 2020 (D65), too large to hold in memory at once. Laid out as Tonalité writes its own linear DNGs
// (tonality-editor, crates/raw/src/dng_write.rs): 16-bit IEEE floats in 256² tiles, Deflate with the floating-point
// predictor (FloatTiles.swift), WhiteLevel 1.0, so that Tonalité's server and this app's editor decode it themselves
// and keep its BaselineExposure, and half floats keep the shadows' precision however much headroom the merge needs.
// From the DNG specification 1.7.1 (PhotometricInterpretation LinearRaw; floating point and Deflate, DNG 1.4) and
// TIFF 6.0 (tiles): IFD0 is the picture, with the colour tags, a small sRGB preview its SubIFD, EXIF's directory
// after it; the directories first, then the preview, then the tiles as each band of 256 rows is complete; the tile
// tables filled in at the end. A merge that leaves part of its picture unseen says where the picture is whole
// (DNG 1.4's DefaultUserCrop: the crop an editor starts with, which a person can undo), known only once the last
// row is drawn and so filled in at the end too. It is written under a name of its own and has the picture's once it is whole: a
// merge stopped halfway, the app closed or the drive pulled out, left half a picture that the library took for the merge (found on
// 2027-01-02). Plain Swift, tested on Linux.

import Foundation

public final class LinearDNGWriter {
    public let width: Int
    public let height: Int
    private let handle: FileHandle
    private let url: URL
    /// Where it is written until it is whole.
    private let part: URL
    private var finished = false
    private var rowsWritten = 0
    private let previewStep: Int
    private let previewWidth: Int
    private let previewHeight: Int
    private var preview: [UInt8]
    private let previewStart: Int
    /// Linear Rec. 2020 → sRGB, for the preview, and the scale from the picture's values to its brightness.
    private let toSRGB: [Float]
    private let previewScale: Float
    /// The band of tile rows being filled: half floats, `edge` rows of the picture's width.
    private var band: [UInt16]
    private var bandRows = 0
    private let across: Int
    private var offsets: [UInt32] = []
    private var counts: [UInt32] = []
    /// Where the next tile goes, and where the tile tables' values are.
    private var at: Int
    private let offsetsAt: Int
    private let countsAt: Int
    /// Where DefaultUserCrop's four rationals are, for a file that keeps a place for them.
    private let userCropAt: Int?

    /// Rec. 2020 (D65) → CIE XYZ.
    public static let rec2020ToXYZ: [Float] = [0.6369580, 0.1446169, 0.1688810,
                                               0.2627002, 0.6779981, 0.0593017,
                                               0.0000000, 0.0280727, 1.0609851]

    /// `baselineExposure`: the stops a normal rendering brightens 1.0 by (the picture's white is 1.0 at 0); values
    /// above 1.0 are clipped, as DNG says, so the picture is kept within it.
    /// `make`: the camera's maker, nil where the photos merged come from more than one (TIFF's Make is optional).
    /// `subsecond` and `focalLength35` are EXIF's SubsecTimeOriginal and FocalLenIn35mmFilm, for a photo rather
    /// than a merge (a test set's, `docs/PANORAMA.md`); `uniqueCameraModel` DNG's, "Tonalité merge" for a merge.
    /// `userCrop`: the file keeps a place for DefaultUserCrop, the whole picture until `finish(userCrop:)` says less.
    /// `depth`: a map of what the picture sees, as it is stored, carried as a camera's DNG carries one (DepthDNG.swift).
    public init(url: URL, width: Int, height: Int, baselineExposure: Float, orientation: UInt16 = 1,
                make: String? = "Apple", model: String = "iPhone", dateTime: String? = nil, notes: String? = nil, previewEdge: Int = 512,
                subsecond: String? = nil, focalLength35: Int? = nil, uniqueCameraModel: String = "Tonalité merge",
                userCrop: Bool = false, depth: DepthMap? = nil) throws {
        guard width > 0, height > 0, width * height * 6 + width * height / 4 < Int(UInt32.max) else {
            throw MosaicDNG.Failure.shape("a picture of \(width) × \(height) is beyond what a TIFF can address")
        }
        if let d = depth, d.metres.count != d.width * d.height || d.width < 1 || d.height < 1 {
            throw MosaicDNG.Failure.shape("the depth map is \(d.width) × \(d.height) with \(d.metres.count) values")
        }
        let depth = depth.flatMap { DepthDNG($0) }
        (self.width, self.height, self.url) = (width, height, url)
        part = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".part")
        previewStep = max(1, Int((Double(max(width, height)) / Double(previewEdge)).rounded(.up)))
        previewWidth = max(1, width / previewStep)
        previewHeight = max(1, height / previewStep)
        preview = [UInt8](repeating: 0, count: previewWidth * previewHeight * 3)
        let xyzToSRGB: [Float] = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        toSRGB = MosaicDNG.multiply(xyzToSRGB, Self.rec2020ToXYZ)
        previewScale = pow(2, baselineExposure)
        let edge = FloatTiles.edge
        across = (width + edge - 1) / edge
        let tiles = across * ((height + edge - 1) / edge)
        band = [UInt16](repeating: 0, count: width * edge * 3)

        var ifd0: [TIFF.Entry] = [
            .long(254, [0]),
            .long(256, [UInt32(width)]),
            .long(257, [UInt32(height)]),
            .short(258, [16, 16, 16]),
            .short(259, [8]),                      // Deflate
            .short(262, [34892]),                  // LinearRaw
            .ascii(272, model),
            .short(274, [min(max(orientation, 1), 8)]),
            .short(277, [3]),
            .short(284, [1]),
            .ascii(305, "Tonalité"),
            .short(317, [3]),                      // Predictor: floating point
            .long(322, [UInt32(edge)]),            // TileWidth
            .long(323, [UInt32(edge)]),            // TileLength
            .long(324, [UInt32](repeating: 0, count: tiles)),  // TileOffsets, filled in at the end
            .long(325, [UInt32](repeating: 0, count: tiles)),  // TileByteCounts, likewise
            .long(330, depth == nil ? [0] : [0, 0]),  // SubIFDs: the preview and the depth, placed below
            .short(339, [3, 3, 3]),                // SampleFormat: IEEE float
            .bytes(50706, [1, 7, 1, 0]),           // DNGVersion: written to DNG 1.7.1.0
            .bytes(50707, [1, 4, 0, 0]),           // DNGBackwardVersion: 1.4 for floats and Deflate (DNG 1.7.1, Appendix A)
            .ascii(50708, uniqueCameraModel),
            .long(50717, [1, 1, 1]),               // WhiteLevel 1.0, floating point's default, stated as Tonalité does
            .srational(50721, MosaicDNG.inverse(Self.rec2020ToXYZ).map(Double.init)),
            .rational(50728, [1, 1, 1]),           // AsShotNeutral: D65 is (1, 1, 1) in Rec. 2020
            .srational(50730, [Double(baselineExposure)]),
            .short(50778, [21]),                   // CalibrationIlluminant1: D65
        ] + TIFF.Entry.resolution
        if let dateTime { ifd0.append(.ascii(306, dateTime)) }
        // EXIF's own directory (EXIF 2.32; DNG prefers it to TIFF/EP's tags in IFD 0): when the photos were taken.
        var exif: [TIFF.Entry] = dateTime.map { [.undefined(36864, Array("0232".utf8)), .ascii(36867, $0)] } ?? []
        if !exif.isEmpty, let subsecond { exif.append(.ascii(37521, subsecond)) }
        if !exif.isEmpty, let focalLength35 { exif.append(.short(41989, [UInt16(focalLength35)])) }
        if !exif.isEmpty { ifd0.append(.long(34665, [0])) }
        if let make { ifd0.append(.ascii(271, make)) }
        if let notes { ifd0.append(.ascii(270, notes)) }
        // DefaultUserCrop (DNG 1.4): top, left, bottom, right as shares of the picture; 0, 0, 1, 1 is all of it.
        if let depth { ifd0 += depth.main }
        if userCrop { ifd0.append(.fractions(Self.userCropTag, [(0, 1), (0, 1), (1, 1), (1, 1)])) }
        let previewIFD: [TIFF.Entry] = [
            .long(254, [1]),
            .long(256, [UInt32(previewWidth)]),
            .long(257, [UInt32(previewHeight)]),
            .short(258, [8, 8, 8]),
            .short(259, [1]),
            .short(262, [2]),
            .long(273, [0]),
            .short(277, [3]),
            .long(278, [UInt32(previewHeight)]),
            .long(279, [UInt32(preview.count)]),
            .short(284, [1]),
            TIFF.Entry.previewSRGB,
        ] + TIFF.Entry.resolution
        var dirs: [(entries: [TIFF.Entry], pixels: Int)] = [(ifd0, 0), (previewIFD, preview.count)]
        if let depth { dirs.append((depth.directory, depth.samples.count)) }
        let subs = dirs.count - 1
        if !exif.isEmpty { dirs.append((exif, 0)) }
        let (head, strips) = TIFF.head(dirs) { at in
            var links: [TIFF.Entry] = [.long(330, at[1...subs].map(UInt32.init))]
            if !exif.isEmpty { links.append(.long(34665, [UInt32(at[subs + 1])])) }
            return [0: links]
        }
        previewStart = strips[1]
        // The tile tables' places, read back from the directory as written.
        let r = try TIFF.Reader(head)
        let d0 = try r.directory(r.first)
        guard let o = d0[324], let c = d0[325] else { throw MosaicDNG.Failure.shape("no tile tables") }
        (offsetsAt, countsAt) = (o.at, c.at)
        userCropAt = d0[Self.userCropTag]?.at
        // The tiles after the preview, or after the depth map that follows it.
        at = depth.map { strips[2] + $0.samples.count } ?? previewStart + preview.count
        at += at % 2
        FileManager.default.createFile(atPath: part.path, contents: nil)
        handle = try FileHandle(forWritingTo: part)
        var start = head
        start.count = at                           // the preview's place, written at the end
        if let depth { start.replaceSubrange(strips[2]..<(strips[2] + depth.samples.count), with: depth.samples) }
        try handle.write(contentsOf: start)
    }

    /// The next `rows` rows, each `width` pixels of red, green and blue, 1.0 the picture's white.
    public func append(_ rgb: UnsafeBufferPointer<Float>, rows: Int) throws {
        precondition(rgb.count >= rows * width * 3 && rowsWritten + rows <= height, "rows of \(width) RGB pixels")
        var r = 0
        while r < rows {
            let n = min(rows - r, FloatTiles.edge - bandRows)
            let from = r * width * 3, to = bandRows * width * 3
            band.withUnsafeMutableBufferPointer { b in
                for i in 0..<(n * width * 3) { b[to + i] = FloatTiles.half(max(0, rgb[from + i])) }
            }
            for k in 0..<n { addToPreview(rowsWritten + k, rgb, start: from + k * width * 3) }
            bandRows += n
            rowsWritten += n
            r += n
            if bandRows == FloatTiles.edge || rowsWritten == height { try writeBand() }
        }
    }

    /// The next `rows` rows as 16-bit codes, 65535 the picture's white.
    public func append(_ rgb: UnsafeBufferPointer<UInt16>, rows: Int) throws {
        let floats = (0..<(rows * width * 3)).map { Float(rgb[$0]) / 65535 }
        try floats.withUnsafeBufferPointer { try append($0, rows: rows) }
    }

    private func addToPreview(_ y: Int, _ rgb: UnsafeBufferPointer<Float>, start: Int) {
        guard y % previewStep == 0, y / previewStep < previewHeight else { return }
        let py = y / previewStep
        for px in 0..<previewWidth {
            let i = start + px * previewStep * 3
            let lin = (rgb[i] * previewScale, rgb[i + 1] * previewScale, rgb[i + 2] * previewScale)
            for c in 0..<3 {
                let v = max(0, min(1, toSRGB[c * 3] * lin.0 + toSRGB[c * 3 + 1] * lin.1 + toSRGB[c * 3 + 2] * lin.2))
                let s = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
                preview[(py * previewWidth + px) * 3 + c] = UInt8((s * 255).rounded())
            }
        }
    }

    /// The band's tiles, each whole (the band's last row and column repeated, as TIFF wants every tile whole),
    /// through the predictor and Deflate, written in order.
    private func writeBand() throws {
        let edge = FloatTiles.edge, w = width, rows = bandRows
        var tiles = [[UInt8]](repeating: [], count: across)
        band.withUnsafeBufferPointer { b in
            tiles.withUnsafeMutableBufferPointer { out in
                Parallel.each(across) { tx in
                    var raw = [UInt8](repeating: 0, count: edge * edge * 6)
                    var row = [UInt8](repeating: 0, count: edge * 6)
                    for y in 0..<edge {
                        let gy = min(y, rows - 1)
                        for x in 0..<edge {
                            let gx = min(tx * edge + x, w - 1)
                            for c in 0..<3 {
                                let h = b[(gy * w + gx) * 3 + c]
                                row[(x * 3 + c) * 2] = UInt8(h & 0xFF)
                                row[(x * 3 + c) * 2 + 1] = UInt8(h >> 8)
                            }
                        }
                        FloatTiles.predict(&row, samples: edge * 3, spp: 3)
                        raw.replaceSubrange((y * edge * 6)..<((y + 1) * edge * 6), with: row)
                    }
                    out[tx] = FloatTiles.zlib(raw)
                }
            }
        }
        var bytes = Data()
        for t in tiles {
            guard at + t.count < Int(UInt32.max) else { throw MosaicDNG.Failure.shape("beyond what a TIFF can address") }
            offsets.append(UInt32(at))
            counts.append(UInt32(t.count))
            bytes += t
            at += t.count
            if at % 2 == 1 { bytes.append(0); at += 1 }
        }
        try handle.write(contentsOf: bytes)
        bandRows = 0
    }

    /// The rows not given (black), the tile tables and the preview. `userCrop`: the part of the picture an editor
    /// starts cropped to, in its pixels as stored (`x1` and `y1` past its last ones), for a file made to say one;
    /// nil leaves the whole picture.
    public func finish(userCrop: (x0: Int, y0: Int, x1: Int, y1: Int)? = nil) throws {
        if rowsWritten < height {
            let empty = [Float](repeating: 0, count: width * 3 * 64)
            while rowsWritten < height {
                let n = min(64, height - rowsWritten)
                try empty.withUnsafeBufferPointer { try append($0, rows: n) }
            }
        }
        func le(_ v: [UInt32]) -> Data { Data(v.flatMap { TIFF.le32($0) }) }
        try handle.seek(toOffset: UInt64(offsetsAt))
        try handle.write(contentsOf: le(offsets))
        try handle.seek(toOffset: UInt64(countsAt))
        try handle.write(contentsOf: le(counts))
        try handle.seek(toOffset: UInt64(previewStart))
        try handle.write(contentsOf: Data(preview))
        if let at = userCropAt, let c = userCrop, c.x0 >= 0, c.y0 >= 0, c.x0 < c.x1, c.y0 < c.y1, c.x1 <= width, c.y1 <= height {
            let (w, h) = (UInt32(width), UInt32(height))
            try handle.seek(toOffset: UInt64(at))
            try handle.write(contentsOf: le([UInt32(c.y0), h, UInt32(c.x0), w, UInt32(c.y1), h, UInt32(c.x1), w]))
        }
        try handle.close()
        // In one step, over what was there.
        guard rename(part.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        finished = true
    }

    deinit {
        guard !finished else { return }
        try? handle.close()
        try? FileManager.default.removeItem(at: part)
    }
}

/// The crop a DNG asks an editor to start with, upright: shares of the picture's width and height once it is turned
/// as its Orientation says, and that picture's size.
public struct UserCrop: Sendable, Equatable {
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double
    /// The whole picture's size, upright, in pixels.
    public var width: Int
    public var height: Int

    public init(left: Double, top: Double, right: Double, bottom: Double, width: Int, height: Int) {
        (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom)
        (self.width, self.height) = (width, height)
    }

    /// A crop said in a picture as stored (DNG's order: top, left, bottom, right), turned as TIFF's `orientation`
    /// (1 to 8) turns the picture. nil unless it is four shares in order within the picture and less than all of it.
    public init?(stored v: [Double], width: Int, height: Int, orientation: Int) {
        guard v.count == 4, v.allSatisfy(\.isFinite), width > 0, height > 0 else { return nil }
        let (t, l, b, r) = (v[0], v[1], v[2], v[3])
        guard t >= 0, l >= 0, b <= 1, r <= 1, t < b, l < r, !(t == 0 && l == 0 && b == 1 && r == 1) else { return nil }
        switch orientation {
        case 2: (left, top, right, bottom) = (1 - r, t, 1 - l, b)
        case 3: (left, top, right, bottom) = (1 - r, 1 - b, 1 - l, 1 - t)
        case 4: (left, top, right, bottom) = (l, 1 - b, r, 1 - t)
        case 5: (left, top, right, bottom) = (t, l, b, r)
        case 6: (left, top, right, bottom) = (1 - b, l, 1 - t, r)
        case 7: (left, top, right, bottom) = (1 - b, 1 - r, 1 - t, 1 - l)
        case 8: (left, top, right, bottom) = (t, 1 - r, b, 1 - l)
        default: (left, top, right, bottom) = (l, t, r, b)
        }
        (self.width, self.height) = (5...8).contains(orientation) ? (height, width) : (width, height)
    }
}

extension LinearDNGWriter {
    /// DNG's DefaultUserCrop.
    static let userCropTag: UInt16 = 51125

    /// The crop the DNG at `url` asks an editor to start with (`UserCrop`), read from its picture's directory: IFD 0
    /// where that holds the picture, as this writer's files and Tonalité's server's do, else the first SubIFD that
    /// does. nil where the file says none, or all of the picture, or is no DNG. Any file may be asked: every read
    /// is checked, and only the file's first mebibyte is read, where a DNG keeps its directories.
    public static func userCrop(_ url: URL) -> UserCrop? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 20) else { return nil }
        return userCrop(head: [UInt8](head))
    }

    /// The same of a file's first bytes.
    static func userCrop(head d: [UInt8]) -> UserCrop? {
        guard d.count >= 8 else { return nil }
        let le: Bool
        switch (d[0], d[1]) {
        case (0x49, 0x49): le = true
        case (0x4D, 0x4D): le = false
        default: return nil
        }
        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= d.count else { return nil }
            return le ? Int(d[at]) | Int(d[at + 1]) << 8 : Int(d[at]) << 8 | Int(d[at + 1])
        }
        func u32(_ at: Int) -> Int? {
            guard let a = u16(at), let b = u16(at + 2) else { return nil }
            return le ? a | b << 16 : a << 16 | b
        }
        // A directory's tags of interest: each one's type, count and where its values are.
        func directory(_ at: Int?) -> [Int: (kind: Int, count: Int, at: Int)]? {
            guard let at, let n = u16(at) else { return nil }
            var out: [Int: (Int, Int, Int)] = [:]
            for i in 0..<n {
                let e = at + 2 + 12 * i
                guard let tag = u16(e), let kind = u16(e + 2), let count = u32(e + 4) else { return nil }
                guard [254, 256, 257, 273, 274, 324, 330, 50706, Int(userCropTag)].contains(tag) else { continue }
                let size = [1: 1, 3: 2, 4: 4, 5: 8, 13: 4][kind] ?? 0
                guard size > 0, let place = size * count <= 4 ? e + 8 : u32(e + 8) else { continue }
                out[tag] = (kind, count, place)
            }
            return out
        }
        func numbers(_ e: (kind: Int, count: Int, at: Int)?, most: Int = 16) -> [Double] {
            guard let e, e.count <= most else { return [] }
            return (0..<e.count).compactMap { i in
                switch e.kind {
                case 1: e.at + i < d.count && e.at + i >= 0 ? Double(d[e.at + i]) : nil
                case 3: u16(e.at + 2 * i).map(Double.init)
                case 5: u32(e.at + 8 * i).flatMap { a in u32(e.at + 8 * i + 4).flatMap { $0 > 0 ? Double(a) / Double($0) : nil } }
                default: u32(e.at + 4 * i).map(Double.init)
                }
            }
        }
        guard u16(2) == 42, let ifd0 = directory(u32(4)), ifd0[50706] != nil else { return nil }
        var picture = ifd0
        if (numbers(ifd0[254]).first ?? 0) != 0 || (ifd0[324] == nil && ifd0[273] == nil) {
            let subs = numbers(ifd0[330]).compactMap { directory(Int($0)) }
            guard let main = subs.first(where: { (numbers($0[254]).first ?? 0) == 0 }) else { return nil }
            picture = main
        }
        guard let e = picture[Int(userCropTag)] ?? ifd0[Int(userCropTag)], e.kind == 5, e.count == 4,
              let w = numbers(picture[256]).first, let h = numbers(picture[257]).first else { return nil }
        let stored = numbers(e)
        return UserCrop(stored: stored, width: Int(w), height: Int(h), orientation: Int(numbers(ifd0[274]).first ?? 1))
    }
}

extension LinearDNGWriter {
    /// A pixel of a linear DNG this writer made, read back (1.0 its white, before BaselineExposure): for tests and
    /// checks, not for decoding a whole picture.
    public static func pixel(_ url: URL, x: Int, y: Int) throws -> [Float] {
        let r = try TIFF.Reader(FileBytes.of(url))
        let ifd0 = try r.directory(r.first)
        let w = Int(r.numbers(ifd0[256]).first ?? 0), edge = Int(r.numbers(ifd0[322]).first ?? 0)
        let offsets = r.numbers(ifd0[324]).map(Int.init), counts = r.numbers(ifd0[325]).map(Int.init)
        guard edge > 0, x >= 0, x < w, y >= 0 else { throw MosaicDNG.Failure.shape("not one of this writer's DNGs") }
        let k = (y / edge) * ((w + edge - 1) / edge) + x / edge
        guard k < offsets.count, k < counts.count, offsets[k] + counts[k] <= r.data.count,
              let tile = FloatTiles.read(Array(r.data[(r.data.startIndex + offsets[k])..<(r.data.startIndex + offsets[k] + counts[k])]),
                                         edge: edge)
        else { throw MosaicDNG.Failure.shape("tile \(k) unreadable") }
        let i = ((y % edge) * edge + x % edge) * 3
        return Array(tile[i..<(i + 3)])
    }
}

extension MosaicDNG {
    /// A mosaic DNG as Still writes it, read back: IFD0's colour tags and orientation, the first SubIFD's mosaic. The
    /// depth, if any, is left.
    public static func read(_ url: URL) throws -> MosaicDNG {
        let r = try TIFF.Reader(FileBytes.of(url))
        let ifd0 = try r.directory(r.first)
        guard let sub = r.numbers(ifd0[330]).first else { throw Failure.shape("no SubIFD: not one of Still's DNGs") }
        let m = try r.directory(Int(sub))
        let w = Int(r.numbers(m[256]).first ?? 0), h = Int(r.numbers(m[257]).first ?? 0)
        guard r.numbers(m[262]).first == 32803, r.numbers(m[258]).first == 16, r.numbers(m[259]).first == 1,
              let at = r.numbers(m[273]).first, Int(at) + w * h * 2 <= r.data.count else {
            throw Failure.shape("not an uncompressed 16-bit mosaic")
        }
        var sensels = [UInt16](repeating: 0, count: w * h)
        sensels.withUnsafeMutableBytes { o in
            r.data.withUnsafeBytes { b in o.copyMemory(from: UnsafeRawBufferPointer(rebasing: b[Int(at)..<(Int(at) + w * h * 2)])) }
        }
        for i in sensels.indices { sensels[i] = UInt16(littleEndian: sensels[i]) }
        let pattern = r.numbers(m[33422]).map { UInt8($0) }
        let colour = r.numbers(ifd0[50721]).map(Float.init)
        var d = MosaicDNG(width: w, height: h, sensels: sensels, pattern: pattern,
                          black: Float(r.numbers(m[50714]).first ?? 0), white: Float(r.numbers(m[50717]).first ?? 65535),
                          cameraToXYZ: colour.count == 9 ? inverse(colour) : [1, 0, 0, 0, 1, 0, 0, 0, 1])
        d.baselineExposure = Float(r.numbers(ifd0[50730]).first ?? 0)
        d.orientation = UInt16(r.numbers(ifd0[274]).first ?? 1)
        let neutral = r.numbers(ifd0[50728]).map(Float.init)
        if neutral.count == 3 { d.asShotNeutral = neutral }
        return d
    }
}
