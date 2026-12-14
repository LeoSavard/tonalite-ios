// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

#if canImport(Vision) && canImport(CoreGraphics)
import CoreGraphics
import CoreImage
import Cut
import Export
import Foundation
import Testing

/// A picture of 256 × 144 with something in it (squares of noise), its content moved by (x, y) pixels, y down.
private func picture(_ x: Int, _ y: Int) -> CGImage {
    let w = 256, h = 144
    var bytes = [UInt8](repeating: 0, count: w * h)
    for j in 0..<h {
        for i in 0..<w {
            let u = i - x, v = j - y
            // A fixed pattern of the scene's coordinates: blocks of 8, their level from a hash.
            var k = UInt32(truncatingIfNeeded: (u >> 3) &* 73856093 ^ (v >> 3) &* 19349663)
            k ^= k >> 13; k = k &* 0x5bd1e995; k ^= k >> 15
            bytes[j * w + i] = UInt8(k & 0xFF)
        }
    }
    let data = CFDataCreate(nil, bytes, bytes.count)!
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                   provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

@Test func theShakeIsMeasuredWhichWayThePictureMoved() {
    let m = SteadyAnalysis.moved(from: picture(0, 0), to: picture(10, 6))
    #expect(abs(m.0 - 10.0 / 256) < 1.5 / 256, "x \(m.0 * 256) px")
    #expect(abs(m.1 - 6.0 / 144) < 1.5 / 144, "y \(m.1 * 144) px")
}
#endif
