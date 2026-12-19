// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: a server's mask read from its PNG (`ModelMask(png:)`, Decode/ModelMasks.swift), as library mode fetches
// them (tonality-editor crates/api/src/masks.rs `one`): eight-bit grey read as stored, the rows from the top, at the
// PNG's own size; another kind of PNG drawn to grey.

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
@testable import Decode
import Develop
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("A server's mask")
struct ServerMaskPNGTests {
    private func png(width: Int, height: Int, bytes: [UInt8], space: CGColorSpace, components: Int, alpha: CGImageAlphaInfo) throws -> Data {
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * components, bytesPerRow: width * components,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    @Test("Eight-bit grey reads as stored, at its own size, the first row at the top")
    func grey() throws {
        // 3 × 2, every value distinct; a mask's size is its model's, not the proxy's.
        let values: [UInt8] = [0, 17, 128, 200, 254, 255]
        let data = try png(width: 3, height: 2, bytes: values, space: CGColorSpaceCreateDeviceGray(), components: 1, alpha: .none)
        let mask = try #require(ModelMask(png: data))
        #expect(mask.width == 3 && mask.height == 2)
        #expect(mask.values == values)
    }

    @Test("A colour PNG is drawn to grey; something else is no mask")
    func otherKinds() throws {
        // White and black pixels, RGBA.
        let rgba: [UInt8] = [255, 255, 255, 255, 0, 0, 0, 255]
        let data = try png(width: 2, height: 1, bytes: rgba, space: CGColorSpaceCreateDeviceRGB(), components: 4, alpha: .premultipliedLast)
        let mask = try #require(ModelMask(png: data))
        #expect(mask.width == 2 && mask.height == 1)
        #expect(mask.values[0] > 250 && mask.values[1] < 5)
        #expect(ModelMask(png: Data("not a picture".utf8)) == nil)
    }
}
#endif
