// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the luminance Upright reads is the developed picture, rows top first, box-averaged.

#if canImport(Metal)
import Foundation
import Metal
import Render
import Testing

@Suite("The luminance Upright reads")
struct LuminanceTests {
    @Test("Rows come top first, averaged to the edge asked")
    @MainActor func topFirst() throws {
        let gpu = try GPU()
        let renderer = try PhotoRenderer(gpu: gpu)
        let (w, h) = (64, 32)
        let t = try WarpTests.texture(gpu, w, h)
        // Grey, dark at the top and bright at the bottom.
        var rgba = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { rgba[(y * w + x) * 4 + c] = 0.05 + 0.6 * Float(y) / Float(h - 1) } } }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: rgba, bytesPerRow: w * 16)
        renderer.image = t
        let read = try #require(renderer.luminance(edge: 16))
        #expect(read.width == 16 && read.height == 8)
        #expect(read.lum.count == 16 * 8)
        let top = read.lum[0..<16].reduce(0, +) / 16
        let bottom = read.lum[(7 * 16)...].reduce(0, +) / 16
        #expect(top < bottom, "top \(top) should be darker than bottom \(bottom)")
        #expect(abs(read.lum[7 * 16] - read.lum[7 * 16 + 15]) < 1e-3)
    }

    @Test("The eyedropper's patch is the photo's own pixels, from where it is asked, rows top first")
    @MainActor func patch() throws {
        let gpu = try GPU()
        let renderer = try PhotoRenderer(gpu: gpu)
        #expect(renderer.sourcePatch(x: 0..<1, y: 0..<1) == nil, "a patch of no photo")
        let (w, h) = (24, 16)
        let t = try WarpTests.texture(gpu, w, h)
        var rgba = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { (rgba[(y * w + x) * 4], rgba[(y * w + x) * 4 + 1], rgba[(y * w + x) * 4 + 2]) = (Float(x) / 32, Float(y) / 32, 0.25) } }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: rgba, bytesPerRow: w * 16)
        renderer.image = t
        let read = try #require(renderer.sourcePatch(x: 5..<8, y: 2..<4))
        #expect(read.count == 6)
        for (i, c) in read.enumerated() {
            let want = SIMD3(Double(5 + i % 3) / 32, Double(2 + i / 3) / 32, 0.25)
            #expect((c - want).max() < 1e-3 && (want - c).max() < 1e-3, "\(i): \(c), not \(want)")
        }
        #expect(renderer.sourcePatch(x: 22..<40, y: 14..<40)?.count == 4, "it reads past the photo's edge")
    }
}
#endif
