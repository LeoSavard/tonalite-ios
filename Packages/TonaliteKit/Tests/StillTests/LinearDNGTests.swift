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
private func writeLinear(_ url: URL, w: Int, h: Int) throws {
    let writer = try LinearDNGWriter(url: url, width: w, height: h, baselineExposure: 0.5, previewEdge: 32)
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

@Test func aLinearDNGIsItsRowsAndAPreview() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("l-\(UUID().uuidString).dng")
    try writeLinear(url, w: 96, h: 40)
    let r = try TIFF.Reader(Data(contentsOf: url))
    let ifd0 = try r.directory(r.first)
    #expect(r.numbers(ifd0[262]) == [34892] && r.numbers(ifd0[256]) == [96] && r.numbers(ifd0[277]) == [3])
    let at = Int(r.numbers(ifd0[273])[0])
    #expect(r.u16(at) == 13107 && r.u16(at + 95 * 6 + 2) == 0, "grey on the left, red on the right")
    let preview = try r.directory(Int(r.numbers(ifd0[330])[0]))
    #expect(r.numbers(preview[254]) == [1] && r.numbers(preview[256]) == [32])
}

#if canImport(CoreImage)
@Test func coreImageOpensALinearDNGInItsColours() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("l-\(UUID().uuidString).dng")
    try writeLinear(url, w: 256, h: 128)
    let filter = try #require(CIRAWFilter(imageURL: url), "Core Image reads it as a RAW")
    filter.boostAmount = 0
    filter.baselineExposure = 0
    let image = try #require(filter.outputImage)
    #expect(image.extent.width == 256 && image.extent.height == 128)
    let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    let ctx = CIContext(options: [.workingColorSpace: space])
    func pixel(_ x: Int) -> [Float] {
        var px = [Float](repeating: 0, count: 4)
        ctx.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: x, y: 64, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        return px
    }
    let grey = pixel(40), red = pixel(200)
    #expect(abs(grey[0] - grey[1]) < 0.01 && abs(grey[2] - grey[1]) < 0.01 && grey[1] > 0.1, "a neutral grey: \(grey)")
    #expect(abs(grey[1] - 0.2) < 0.03, "linear, a fifth of white: \(grey)")
    #expect(red[0] > 0.15 && red[1] < 0.02 && red[2] < 0.02, "Rec. 2020's red: \(red)")
}
#endif
