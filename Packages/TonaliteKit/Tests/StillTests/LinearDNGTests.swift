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
