// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

#if canImport(CoreImage)
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Decode

/// A half float's value (Float16 is not on every Mac this tests on).
private func half(_ h: UInt16) -> Float {
    let e = Int((h >> 10) & 0x1F), m = Float(h & 0x3FF)
    let v: Float = e == 0 ? m / 16_777_216 : (1 + m / 1024) * Float(sign: .plus, exponent: e - 15, significand: 1)
    return h & 0x8000 != 0 ? -v : v
}

/// Decoding into memory: the bands come top to bottom, linear (sRGB's 0.5 is 0.214), with the photo's metadata.
@Test func aPhotoDecodesIntoMemoryBandByBandTopFirst() throws {
    // 64 × 40: white over the top 10 rows, sRGB grey 128 below.
    let w = 64, h = 40
    var pixels = [UInt8](repeating: 128, count: w * h * 4)
    for y in 0..<h { for x in 0..<w { let i = (y * w + x) * 4; if y < 10 { pixels[i] = 255; pixels[i + 1] = 255; pixels[i + 2] = 255 }; pixels[i + 3] = 255 } }
    let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("rows-\(UUID().uuidString).tiff")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)!
    let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2026:12:13 10:20:30", kCGImagePropertyExifSubsecTimeOriginal: "05",
                                 kCGImagePropertyExifFocalLenIn35mmFilm: 24]
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    defer { try? FileManager.default.removeItem(at: url) }

    var size = (0, 0), firstRows: [Int] = []
    var top: Float = 0, bottom: Float = 0
    try ImageDecoder.decodeRows(url, maxDimension: 1000, rowsAtATime: 16, begin: { size = ($0, $1) }) { y, rows, bytes in
        firstRows.append(y)
        let halves = bytes.bindMemory(to: UInt16.self)
        func value(_ row: Int) -> Float { half(halves[row * w * 4 + 1]) }
        if y == 0 { top = value(0) }
        if y + rows == h { bottom = value(rows - 1) }
    }
    #expect(size == (64, 40))
    #expect(firstRows == [0, 16, 32])
    #expect(abs(top - 1) < 0.01, "the top row \(top)")
    #expect(abs(bottom - 0.2158) < 0.01, "the bottom row \(bottom)")
    let taken = ImageDecoder.taken(url)
    #expect(taken.focalLength35 == 24)
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
    #expect(abs(taken.date!.timeIntervalSince(f.date(from: "2026:12:13 10:20:30")!) - 0.05) < 1e-6)
}
#endif

#if canImport(CoreImage)
import PhotoMerge

/// Photos from anywhere merged, when MERGE_PHOTOS lists them (colon-separated), or a folder of them: a check by eye on
/// real photos. MERGE_OUT is the DNG written (a temporary file by default); MERGE_IGNORE_ROTATION=1,
/// MERGE_SMOOTH_TONES=0 and MERGE_CUT_SEAMS=0 as the sheet's options; MERGE_BUDGET the pixels read (all photos
/// together, 120 million by default) and MERGE_SEAM_CELLS the seams' grid (2 million).
///   MERGE_PHOTOS=a.dng:b.dng:c.dng swift test --filter photosFromAnywhereMerge
@Test(.enabled(if: ProcessInfo.processInfo.environment["MERGE_PHOTOS"] != nil))
func photosFromAnywhereMerge() throws {
    let env = ProcessInfo.processInfo.environment
    var urls = env["MERGE_PHOTOS"]!.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
    if urls.count == 1, (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        urls = try FileManager.default.contentsOfDirectory(at: urls[0], includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    let sources = PhotoMerge.ordered(urls.map { PhotoMerge.Source(url: $0, name: $0.lastPathComponent) })
    let out = env["MERGE_OUT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("photos-merged.dng")
    let start = Date()
    let outcome = try PhotoMerge.merge(sources, to: out, ignoreRotation: env["MERGE_IGNORE_ROTATION"] == "1",
                                       smoothTones: env["MERGE_SMOOTH_TONES"] != "0", cutSeams: env["MERGE_CUT_SEAMS"] != "0",
                                       seamCells: Int(env["MERGE_SEAM_CELLS"] ?? "") ?? 2_000_000,
                                       budget: Int(env["MERGE_BUDGET"] ?? "") ?? 120_000_000) { what, share in
        if share == 0 { print(String(format: "%@ from %.1f s", what, Date().timeIntervalSince(start))) }
    }
    print(outcome.notes.joined(separator: "\n"))
    print(String(format: "wrote %@ in %.1f s", out.path, Date().timeIntervalSince(start)))
}

/// A merge read at the phone's budget is read once: 39 photos of 48 MP in 120 million pixels come out about 2016 px
/// long, and reading each again at `matchEdge` crashed the phone out of memory (2026-12-13, 23:08). Read more than
/// twice as large (the Mac's 56 %, 4516 px), each is read small too, to be placed.
@Test func aMergeReadAtThePhonesBudgetIsReadOnce() {
    let (width, height) = (8064, 6048)    // 48 MP
    let reduce = (120_000_000 / Double(width * height * 39)).squareRoot()
    let longEdge = Int((Double(width) * reduce).rounded())
    #expect(longEdge > PhotoMerge.matchEdge)
    #expect(!PhotoMerge.readsSmallToMatch(longEdge: longEdge))
    #expect(PhotoMerge.readsSmallToMatch(longEdge: 4516))
    #expect(!PhotoMerge.readsSmallToMatch(longEdge: 2 * PhotoMerge.matchEdge))
}

/// Pointed up, a phone can't tell which way it is held: half the photos say it turned a quarter while it did not.
/// All are placed whether that is ignored or not; ignored, the result shows the way the first said.
@Test func photosWhoseRotationTurnedMidwayArePlacedIgnoringIt() throws {
    let deg = Double.pi / 180
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("turned-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    var sources: [PhotoMerge.Source] = []
    for i in 0..<4 {
        let f = TestWorld.frame(name: "main", rotation: .camera(yaw: 0.6 - Double(i) * 22 * deg, pitch: 0.05), camera: k,
                                width: 320, height: 240, exposure: 0.7)
        let url = dir.appendingPathComponent("\(i).dng")
        try ShotWriter.dng(f, orientation: i < 2 ? 1 : 6, date: Date()).write(to: url)
        sources.append(PhotoMerge.Source(url: url, name: "\(i).dng"))
    }
    let out = try PhotoMerge.merge(sources, to: dir.appendingPathComponent("merged.dng"), ignoreRotation: true)
    print(out.notes.joined(separator: "\n"))
    #expect(!out.notes.contains { $0.hasPrefix("found nowhere") })
    #expect(out.notes.contains { $0.contains("2 said to be held otherwise") })
    #expect(out.result.width > 3 * 320 / 2)
    // As they said they were held, the turned ones are found too, a quarter turned.
    let upright = try PhotoMerge.merge(sources, to: dir.appendingPathComponent("upright.dng"))
    print(upright.notes.joined(separator: "\n"))
    #expect(upright.leftOut.isEmpty && !upright.notes.contains { $0.hasPrefix("found nowhere") })
    #expect(upright.result.width > 3 * 320 / 2 || upright.result.height > 3 * 320 / 2)
}
#endif

#if canImport(CoreImage)
import Still

/// Photo mode's DNGs say how they were taken in EXIF's own directory, as other apps read it.
@Test func photoModesDNGsCarryTheirExposureAndLensInEXIF() throws {
    var f = TestWorld.frame(name: "main", rotation: .camera(yaw: 0, pitch: 0), camera: Intrinsics(fieldOfView: 70, width: 64, height: 48),
                            width: 64, height: 48)
    f.camera.exposureSeconds = 1.0 / 120
    f.camera.iso = 200
    f.camera.focalLength = 6.86
    f.camera.focalLength35 = 24
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("exif-\(UUID().uuidString).dng")
    try ShotWriter.dng(f, orientation: 6, date: Date(timeIntervalSince1970: 1_800_000_000)).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let taken = ImageDecoder.taken(url)
    #expect(taken.focalLength35 == 24)
    #expect(abs((taken.focalLength ?? 0) - 6.86) < 1e-6)
    #expect(taken.date != nil)
    // And the mosaic still reads.
    #expect(try MosaicDNG.read(url).width == 64)
}
#endif
