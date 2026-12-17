// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A storyline clip's transform as the compositor writes it (Export/VideoGrade.swift's `write`): the picture lands
// where Cut/Transform.swift's corners say, the viewer's outline and the frame agreeing, y down.

#if canImport(Metal) && canImport(CoreImage)
import CoreImage
import CoreVideo
import Cut
import Export
import Foundation
import Render
import Testing

@Test func aMovedScaledAndCroppedPictureLandsWhereItsCornersSay() throws {
    let grader = try FrameGrader(gpu: GPU())
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &buffer)
    let out = try #require(buffer)
    // White, 64 × 32: fitted, the full width, rows 16 to 48. Half its size and a quarter of the frame right: 32 × 16
    // about (48, 32). Its top half cropped: rows 32 to 40 are left.
    let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
    let t = Project.Transform(x: 0.25, scale: 0.5, crop: .init(top: 0.5))
    grader.write(white, to: out, colour: .sdr, transform: t)
    let c = t.corners(source: (64, 32), frame: (64, 64), fill: false)
    #expect(abs(c[0].x - 32) < 1e-9 && abs(c[0].y - 32) < 1e-9 && abs(c[2].x - 64) < 1e-9 && abs(c[2].y - 40) < 1e-9)
    CVPixelBufferLockBaseAddress(out, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(out, .readOnly) }
    let row = CVPixelBufferGetBytesPerRow(out)
    let base = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to: UInt8.self)
    func green(_ x: Int, _ y: Int) -> UInt8 { base[y * row + x * 4 + 1] }
    #expect(green(48, 36) > 200, "inside the kept half")
    #expect(green(48, 28) < 20, "the cropped half")
    #expect(green(16, 36) < 20, "left of the picture")
    #expect(green(48, 44) < 20, "below it")
}
#endif

#if canImport(CoreText)
import CoreText

/// Titles are drawn in Inter Display, the package's own files (the owner, 2026-12-17: one open font on every device).
@Test func titlesAreDrawnInInterDisplay() {
    let regular = CTFontCopyFamilyName(TitleRenderer.font(bold: false, size: 40)) as String
    let bold = CTFontCopyPostScriptName(TitleRenderer.font(bold: true, size: 40)) as String
    #expect(regular == "Inter Display", "the font: \(regular)")
    #expect(bold == "InterDisplay-Bold", "the bold face: \(bold)")
}
#endif
