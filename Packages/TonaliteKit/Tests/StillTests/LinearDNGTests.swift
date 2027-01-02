// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
#if canImport(CoreImage)
import CoreImage
#endif

@Test func aMosaicDNGReadsBackAsItWasWritten() throws {
    let k = Intrinsics(fieldOfView: 60, width: 64, height: 48)
    let f = TestWorld.frame(name: "main", rotation: .camera(yaw: 0.2, pitch: 0.1), camera: k, width: 64, height: 48)
    var dng = ShotWriter.dng(f, orientation: 6, date: Date(timeIntervalSince1970: 0))
    dng.baselineExposure = 1.25
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("m-\(UUID().uuidString).dng")
    try dng.write(to: url)
    let back = try MosaicDNG.read(url)
    #expect(back.width == 64 && back.height == 48 && back.sensels == dng.sensels)
    #expect(back.pattern == dng.pattern && back.black == dng.black && back.white == dng.white && back.orientation == 6)
    #expect(abs(back.baselineExposure - 1.25) < 1e-5)
    #expect(zip(back.cameraToXYZ, dng.cameraToXYZ).allSatisfy { abs($0 - $1) < 1e-3 })
}

/// A linear DNG of `w` × `h`: a grey left half and a red right half, at a fifth of white.
private func writeLinear(_ url: URL, w: Int, h: Int, previewEdge: Int = 32) throws {
    let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0.5, previewEdge: previewEdge)
    var rows = [UInt16](repeating: 0, count: w * 3 * 16)
    var y = 0
    while y < h {
        let n = min(16, h - y)
        for r in 0..<n {
            for x in 0..<w {
                let i = (r * w + x) * 3
                if x < w / 2 { rows[i] = 13107; rows[i + 1] = 13107; rows[i + 2] = 13107 } else { rows[i] = 13107; rows[i + 1] = 0; rows[i + 2] = 0 }
            }
        }
        try rows.withUnsafeBufferPointer { try writer.append($0, rows: n) }
        y += n
    }
    try writer.finish()
}

@Test func aLinearDNGIsItsTilesAndAPreview() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("l-\(UUID().uuidString).dng")
    try writeLinear(url, w: 300, h: 40)
    let r = try TIFF.Reader(Data(contentsOf: url))
    let ifd0 = try r.directory(r.first)
    #expect(r.numbers(ifd0[262]) == [34892] && r.numbers(ifd0[256]) == [300] && r.numbers(ifd0[277]) == [3])
    // Half floats in 256² tiles, Deflate with the floating-point predictor (Tonalité's own layout).
    #expect(r.numbers(ifd0[259]) == [8] && r.numbers(ifd0[317]) == [3] && r.numbers(ifd0[339]) == [3, 3, 3])
    #expect(r.numbers(ifd0[322]) == [256] && r.numbers(ifd0[323]) == [256])
    let offsets = r.numbers(ifd0[324]).map(Int.init), counts = r.numbers(ifd0[325]).map(Int.init)
    #expect(offsets.count == 2 && counts.count == 2, "two tiles across, one down")
    func tile(_ k: Int) throws -> [Float] {
        let bytes = Array(r.data[offsets[k]..<(offsets[k] + counts[k])])
        return try #require(FloatTiles.read(bytes))
    }
    let left = try tile(0), right = try tile(1)
    // 13107 of 65535 is 0.2: grey on the left half, red on the right; the second tile repeats the last column.
    #expect(abs(left[0] - 0.2) < 0.0002 && abs(left[1] - 0.2) < 0.0002, "\(left[0])")
    #expect(abs(right[(300 - 256 - 1) * 3] - 0.2) < 0.0002 && right[(300 - 256 - 1) * 3 + 1] == 0, "red on the right")
    #expect(right[255 * 3 + 1] == 0 && abs(right[255 * 3] - 0.2) < 0.0002, "padded with the last column")
    let preview = try r.directory(Int(r.numbers(ifd0[330])[0]))
    #expect(r.numbers(preview[254]) == [1] && r.numbers(preview[256]) == [30], "300 pixels in steps of 10")
    #expect(try LinearDNGWriter.pixel(url, x: 299, y: 39)[1] == 0 && abs(try LinearDNGWriter.pixel(url, x: 0, y: 0)[1] - 0.2) < 0.0002)
}

/// A linear DNG of `w` × `h` with a place for its crop, stored turned as `orientation` says, finished with `crop`.
private func writeCropped(w: Int, h: Int, orientation: UInt16 = 1, crop: (x0: Int, y0: Int, x1: Int, y1: Int)?) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("c-\(UUID().uuidString).dng")
    let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0, orientation: orientation,
                                     previewEdge: 32, userCrop: true)
    let rows = [Float](repeating: 0.2, count: w * 3 * h)
    try rows.withUnsafeBufferPointer { try writer.append($0, rows: h) }
    try writer.finish(userCrop: crop)
    return url
}

/// A merge stopped halfway left half a picture under the merge's own name, and the library showed it as merged (2027-01-02).
@Test func aLinearDNGHasItsNameOnceItIsWhole() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("merged.dng"), row = [Float](repeating: 0.5, count: 300 * 3 * 100)
    func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    var writer: LinearDNGWriter? = try LinearDNGWriter(url: url, width: 300, height: 200, baselineExposure: 0)
    try row.withUnsafeBufferPointer { try writer!.append($0, rows: 100) }
    #expect(names() == [".merged.dng.part"])
    // Left halfway: nothing of it stays.
    writer = nil
    #expect(names().isEmpty)
    let whole = try LinearDNGWriter(url: url, width: 300, height: 200, baselineExposure: 0)
    for _ in 0..<2 { try row.withUnsafeBufferPointer { try whole.append($0, rows: 100) } }
    try whole.finish()
    #expect(names() == ["merged.dng"])
    #expect(try LinearDNGWriter.pixel(url, x: 10, y: 150)[0] == 0.5)
    // One made again takes its place only once it is whole.
    var again: LinearDNGWriter? = try LinearDNGWriter(url: url, width: 300, height: 200, baselineExposure: 0)
    try [Float](repeating: 0.25, count: row.count).withUnsafeBufferPointer { try again!.append($0, rows: 100) }
    again = nil
    #expect(try LinearDNGWriter.pixel(url, x: 10, y: 150)[0] == 0.5)
}

@Test func aLinearDNGSaysWhereItsPictureIsWholeAsACropToStartWith() throws {
    // DNG's DefaultUserCrop: top, left, bottom, right, each the picture's own pixels over its size.
    let url = try writeCropped(w: 300, h: 40, crop: (30, 4, 270, 38))
    let r = try TIFF.Reader(Data(contentsOf: url))
    let e = try #require(try r.directory(r.first)[51125])
    #expect(e.kind == 5 && e.count == 4)
    #expect((0..<8).map { r.u32(e.at + 4 * $0) } == [4, 40, 30, 300, 38, 40, 270, 300], "exact, not rounded to six decimals")
    #expect(LinearDNGWriter.userCrop(url) == UserCrop(left: 0.1, top: 0.1, right: 0.9, bottom: 0.95, width: 300, height: 40))
    // The picture and its preview are where they were: the crop is said, nothing is cut.
    let (first, last) = (try LinearDNGWriter.pixel(url, x: 0, y: 0), try LinearDNGWriter.pixel(url, x: 299, y: 39))
    #expect(abs(first[0] - 0.2) < 0.0002 && abs(last[2] - 0.2) < 0.0002)

    // All of the picture, a crop outside it, or a file with no place for one: none.
    #expect(LinearDNGWriter.userCrop(try writeCropped(w: 300, h: 40, crop: nil)) == nil)
    #expect(LinearDNGWriter.userCrop(try writeCropped(w: 300, h: 40, crop: (0, 0, 300, 40))) == nil)
    #expect(LinearDNGWriter.userCrop(try writeCropped(w: 300, h: 40, crop: (10, 0, 301, 40))) == nil)
    #expect(LinearDNGWriter.userCrop(try writeCropped(w: 300, h: 40, crop: (10, 30, 20, 30))) == nil)
    let plain = FileManager.default.temporaryDirectory.appendingPathComponent("l-\(UUID().uuidString).dng")
    try writeLinear(plain, w: 300, h: 40)
    #expect(try TIFF.Reader(Data(contentsOf: plain)).directory(8)[51125] == nil && LinearDNGWriter.userCrop(plain) == nil)
}

@Test func theCropToStartWithIsTurnedAsThePictureIs() throws {
    // Stored 300 × 40 with a crop off its left and top; shown upright, the crop is where those pixels are then.
    let stored = (x0: 30, y0: 4, x1: 300, y1: 40)
    func crop(_ orientation: UInt16) throws -> UserCrop {
        try #require(LinearDNGWriter.userCrop(try writeCropped(w: 300, h: 40, orientation: orientation, crop: stored)))
    }
    func near(_ a: UserCrop, _ l: Double, _ t: Double, _ r: Double, _ b: Double, _ w: Int, _ h: Int) -> Bool {
        abs(a.left - l) < 1e-12 && abs(a.top - t) < 1e-12 && abs(a.right - r) < 1e-12 && abs(a.bottom - b) < 1e-12
            && a.width == w && a.height == h
    }
    let turned = try (1...8).map { try crop(UInt16($0)) }
    #expect(near(turned[0], 0.1, 0.1, 1, 1, 300, 40))
    #expect(near(turned[2], 0, 0, 0.9, 0.9, 300, 40), "half a turn: off its right and bottom")
    // A quarter turn clockwise to stand upright (6): the stored left is the top, the stored top the right.
    #expect(near(turned[5], 0, 0.1, 0.9, 1, 40, 300))
    // A quarter turn the other way (8): the stored left is the bottom, the stored top the left.
    #expect(near(turned[7], 0.1, 0, 1, 0.9, 40, 300))
    #expect(near(turned[1], 0, 0.1, 0.9, 1, 300, 40) && near(turned[3], 0.1, 0, 1, 0.9, 300, 40), "mirrored")
    #expect(near(turned[4], 0.1, 0.1, 1, 1, 40, 300) && near(turned[6], 0, 0, 0.9, 0.9, 40, 300), "mirrored and turned")
}

@Test func anyFilesFirstBytesMayBeAskedForACrop() {
    // Not a TIFF, a TIFF cut short, a directory that points past the end, a big-endian DNG: no crop or the crop,
    // never a crash.
    #expect(LinearDNGWriter.userCrop(head: []) == nil && LinearDNGWriter.userCrop(head: Array("not a tiff at all".utf8)) == nil)
    #expect(LinearDNGWriter.userCrop(head: [0x49, 0x49, 42, 0, 8, 0, 0, 0]) == nil)
    #expect(LinearDNGWriter.userCrop(head: [0x49, 0x49, 42, 0, 0xFF, 0xFF, 0xFF, 0x7F]) == nil)
    #expect(LinearDNGWriter.userCrop(head: [0x49, 0x49, 42, 0, 8, 0, 0, 0, 0xFF, 0xFF, 1, 1]) == nil, "a count of entries past the end")
    func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v & 0xFFFF) }
    func entry(_ tag: Int, _ kind: Int, _ count: Int, _ value: [UInt8]) -> [UInt8] { be16(tag) + be16(kind) + be32(count) + value }
    // Big-endian: 100 × 50, strips, DNGVersion, and a crop of the lower right quarter held after the directory.
    let entries = [entry(256, 4, 1, be32(100)), entry(257, 4, 1, be32(50)), entry(273, 4, 1, be32(0)),
                   entry(50706, 1, 4, [1, 4, 0, 0]), entry(51125, 5, 4, be32(8 + 2 + 5 * 12 + 4))]
    let values = [1, 2, 1, 2, 1, 1, 1, 1].flatMap(be32)
    let file = [0x4D, 0x4D] + be16(42) + be32(8) + be16(entries.count) + entries.flatMap { $0 } + be32(0) + values
    #expect(LinearDNGWriter.userCrop(head: file) == UserCrop(left: 0.5, top: 0.5, right: 1, bottom: 1, width: 100, height: 50))
    #expect(LinearDNGWriter.userCrop(head: Array(file.dropLast(3))) == nil, "its last value cut off")
}

@Test func halfFloatsThePredictorAndZlibRoundTrip() {
    for f: Float in [0, 1, 0.2, 0.5, 65504, 1e-5, 6.1e-5, 3e-8, 0.333333, 2.71828] {
        let back = FloatTiles.float(FloatTiles.half(f))
        #expect(abs(back - f) <= max(f * 0.0005, 6e-8), "\(f) → \(back)")
    }
    #expect(FloatTiles.half(1) == 0x3C00 && FloatTiles.half(65520) == 0x7C00, "1.0, and beyond the largest half")
    var row = (0..<96).map { UInt8($0 * 7 % 256) }
    let original = row
    FloatTiles.predict(&row, samples: 48, spp: 3)
    FloatTiles.unpredict(&row, samples: 48, spp: 3)
    #expect(row == original)
    #expect(FloatTiles.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)
    let data = (0..<200_000).map { UInt8($0 % 251) }
    #expect(FloatTiles.unstored([0x78, 0x9C] + FloatTiles.stored(data)) == data, "stored blocks, as on Linux")
    #if canImport(Compression)
    #expect(FloatTiles.inflate(FloatTiles.zlib(data), count: data.count) == data, "Deflate, as on Apple's")
    #endif
}

#if canImport(CoreImage)
@Test func coreImageOpensALinearDNGInItsColours() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("l-\(UUID().uuidString).dng")
    // Core Image opens no DNG of under about 100 kB (2026-12-13: every tile of the ones it refused inflated whole in
    // Python's zlib; 48 kB and 100 kB files refused, 120 kB and larger opened). Two flat colours compress to 1.4 kB a
    // tile, so the picture's full-size preview makes the file a photo's size; a merge is a hundred megabytes.
    try writeLinear(url, w: 512, h: 256, previewEdge: 512)
    let filter = try #require(CIRAWFilter(imageURL: url), "Core Image reads it as a RAW")
    filter.boostAmount = 0
    filter.baselineExposure = 0
    let image = try #require(filter.outputImage)
    #expect(image.extent.width == 512 && image.extent.height == 256)
    let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    let ctx = CIContext(options: [.workingColorSpace: space])
    func pixel(_ x: Int) -> [Float] {
        var px = [Float](repeating: 0, count: 4)
        ctx.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: x, y: 64, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        return px
    }
    let grey = pixel(80), red = pixel(400)
    #expect(abs(grey[0] - grey[1]) < 0.01 && abs(grey[2] - grey[1]) < 0.01 && grey[1] > 0.1, "a neutral grey: \(grey)")
    #expect(abs(grey[1] - 0.2) < 0.03, "linear, a fifth of white: \(grey)")
    #expect(red[0] > 0.15 && red[1] < 0.02 && red[2] < 0.02, "Rec. 2020's red: \(red)")
}
#endif
