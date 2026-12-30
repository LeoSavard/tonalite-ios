// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The compositor's framing (Export/VideoGrade.swift's `framed`): the window of Cut's Framing shown in the clip's place.

#if canImport(CoreImage)
import CoreImage
import Cut
import Foundation
import Testing
@testable import Export

@Suite struct FramedTests {
    /// A picture 400 × 300, black, with a white square of 20 whose middle is at (300, 75) from the top left.
    static func picture() -> CIImage {
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        // Core Image's y is up: 75 from the top is 225 from the bottom.
        return CIImage(color: .white).cropped(to: CGRect(x: 290, y: 215, width: 20, height: 20)).composited(over: black)
    }

    /// The pixel `x`, `y` from the top left, its red from 0 to 255.
    static func red(_ image: CIImage, _ x: Int, _ y: Int) -> UInt8 {
        var px = [UInt8](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 299 - y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return px[0]
    }

    @Test func theWindowIsShownInThePicturesPlace() {
        // A window half the picture's side about the square: the square comes to the middle, twice its size.
        let framing = Framing(times: [0, 1], cx: [0.75, 0.75], cy: [0.25, 0.25], size: [0.5, 0.5])
        let out = GradeCompositor.framed(Self.picture(), framing, at: 0.5)
        #expect(out.extent == CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(Self.red(out, 200, 150) > 250)
        #expect(Self.red(out, 215, 165) > 250)
        #expect(Self.red(out, 225, 150) < 5)
        #expect(Self.red(out, 300, 75) < 5)
    }

    @Test func theWholeFrameIsLeftAsItIs() {
        let framing = Framing(times: [0], cx: [0.5], cy: [0.5], size: [1])
        let out = GradeCompositor.framed(Self.picture(), framing, at: 0)
        #expect(Self.red(out, 300, 75) > 250)
        #expect(Self.red(out, 200, 150) < 5)
    }
}
#endif
