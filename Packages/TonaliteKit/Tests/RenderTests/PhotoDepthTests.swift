// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's own depth (Decode/PhotoDepth.swift): a HEIC written with a disparity map, as a portrait carries one, read
// back.

#if canImport(CoreImage) && canImport(ImageIO)
import CoreGraphics
import CoreVideo
import Decode
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("A photo's own depth")
struct PhotoDepthTests {
    private func blank(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    /// A 64 × 48 grey photo with a 16 × 12 disparity map: near (2 / m) on the left half, far (0.25 / m) on the right.
    private func portrait() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("depth-\(UUID().uuidString).heic")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, blank(64, 48), nil)
        let (w, h) = (16, 12)
        var values = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { values[y * w + x] = x < w / 2 ? 2 : 0.25 } }
        let data = values.withUnsafeBytes { Data($0) }
        let description: [String: Any] = [
            "Width": w, "Height": h, "BytesPerRow": w * 4, "PixelFormat": kCVPixelFormatType_DisparityFloat32,
        ]
        let info: [String: Any] = [
            kCGImageAuxiliaryDataInfoData as String: data,
            kCGImageAuxiliaryDataInfoDataDescription as String: description,
        ]
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeDisparity, info as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return url
    }

    @Test("A portrait's disparity is read upright, and its nearness spans 0…1")
    func readsAPortrait() throws {
        let url = try portrait()
        defer { try? FileManager.default.removeItem(at: url) }
        let depth = try #require(ImageDecoder.photoDepth(url))
        #expect(depth.source == "portrait")
        #expect(depth.width == 16 && depth.height == 12)
        let row = Array(depth.disparity[(depth.height / 2) * depth.width ..< (depth.height / 2 + 1) * depth.width])
        #expect(abs(row.first! - 2) < 0.01 && abs(row.last! - 0.25) < 0.01)
        let near = depth.nearness()
        #expect(abs(near[0] - 1) < 1e-4 && abs(near[depth.width - 1]) < 1e-4)
    }

    @Test("A photo without depth has none")
    func noDepth() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flat-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, blank(8, 8), nil)
        #expect(CGImageDestinationFinalize(dest))
        #expect(ImageDecoder.photoDepth(url) == nil)
    }
}
#endif
