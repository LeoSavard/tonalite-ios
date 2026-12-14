// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The panorama test sets (docs/PANORAMA.md, "Test sets"): photos as the merge decodes them, smaller, kept in the
// repository (TestSets/), and the harness that makes them from the originals.

#if canImport(CoreImage)
@testable import Decode
import Foundation
import ImageIO
import PhotoMerge
@testable import Still
import Stitch
import Testing

/// The repository's TestSets folder.
private let testSets = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("TestSets")

/// Makes a test set: each photo in the folder MAKE_TEST_SET names decoded as the merge decodes it (Decode's
/// ImageDecoder: scene-referred linear Rec. 2020, upright), at most MAKE_TEST_SET_EDGE pixels on its long side (1008),
/// turned back as its sensor read it and written as Tonalité's linear DNG (half floats, Deflate) with its own
/// orientation, its maker and model, when it was taken (to the sub-second) and its 35 mm focal length: what the merge
/// reads of a photo. Into MAKE_TEST_SET_OUT.
///   MAKE_TEST_SET=~/photos MAKE_TEST_SET_OUT=TestSets/name swift test --filter aTestSetIsMadeFromPhotos
@Test(.enabled(if: ProcessInfo.processInfo.environment["MAKE_TEST_SET"] != nil))
func aTestSetIsMadeFromPhotos() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: env["MAKE_TEST_SET"]!)
    let out = URL(fileURLWithPath: env["MAKE_TEST_SET_OUT"]!)
    let edge = Int(env["MAKE_TEST_SET_EDGE"] ?? "") ?? 1008
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let photos = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    for url in photos {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { continue }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let orientation = UInt16((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        var width = 0, height = 0
        var rgb: [Float] = []
        try ImageDecoder.decodeRows(url, maxDimension: edge, begin: { w, h in
            (width, height) = (w, h)
            rgb = Array(repeating: 0, count: w * h * 3)
        }) { y, rows, bytes in
            let halves = bytes.bindMemory(to: UInt16.self)
            for r in 0..<rows {
                for x in 0..<width {
                    for c in 0..<3 { rgb[((y + r) * width + x) * 3 + c] = max(0, FloatTiles.float(halves[(r * width + x) * 4 + c])) }
                }
            }
        }
        // Back as the sensor read it: the inverse of the orientation, as Picture.oriented does it.
        let (sw, sh, stored) = storedAs(rgb, width: width, height: height, orientation: orientation)
        let peak = max(stored.max() ?? 1, 1e-6)
        let name = (url.lastPathComponent as NSString).deletingPathExtension + ".dng"
        let writer = try LinearDNGWriter(url: out.appendingPathComponent(name), width: sw, height: sh,
                                         baselineExposure: log2(peak), orientation: orientation,
                                         make: tiff[kCGImagePropertyTIFFMake] as? String ?? "Apple",
                                         model: tiff[kCGImagePropertyTIFFModel] as? String ?? "iPhone",
                                         dateTime: exif[kCGImagePropertyExifDateTimeOriginal] as? String,
                                         notes: "\(url.lastPathComponent), decoded as Tonalité's merge decodes it, at most \(edge) pixels on its long side",
                                         subsecond: exif[kCGImagePropertyExifSubsecTimeOriginal] as? String,
                                         focalLength35: (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.intValue,
                                         uniqueCameraModel: "Tonalité test set")
        let scaled = stored.map { $0 / peak }
        try scaled.withUnsafeBufferPointer { try writer.append($0, rows: sh) }
        try writer.finish()
        print(name, sw, sh, "orientation", orientation)
    }
}

/// Rows of RGB shown upright, as stored under `orientation` (TIFF's): the inverse of what showing does.
private func storedAs(_ rgb: [Float], width w: Int, height h: Int, orientation: UInt16) -> (Int, Int, [Float]) {
    let inverse: UInt16 = orientation == 6 ? 8 : orientation == 8 ? 6 : orientation
    guard (2...8).contains(inverse) else { return (w, h, rgb) }
    let across = inverse >= 5
    let ow = across ? h : w, oh = across ? w : h
    var out = [Float](repeating: 0, count: rgb.count)
    for y in 0..<oh {
        for x in 0..<ow {
            let (sx, sy): (Int, Int) = switch inverse {
            case 2: (w - 1 - x, y)
            case 3: (w - 1 - x, h - 1 - y)
            case 4: (x, h - 1 - y)
            case 5: (y, x)
            case 6: (y, h - 1 - x)
            case 7: (w - 1 - y, h - 1 - x)
            default: (w - 1 - y, x)
            }
            for c in 0..<3 { out[(y * ow + x) * 3 + c] = rgb[(sy * w + sx) * 3 + c] }
        }
    }
    return (ow, oh, out)
}

/// The trees overhead (TestSets/pano-trees, the owner's 39 photos of 13 December): merged as the phone would, ignoring
/// each photo's rotation, tones smoothed and seams cut. Every photo placed; the merge written to MERGE_OUT if given.
/// Slow (a minute or more): run with MERGE_TEST_SETS=1.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MERGE_TEST_SETS"] != nil))
func theTreesOverheadMergeWithEveryPhotoPlaced() throws {
    let folder = testSets.appendingPathComponent("pano-trees")
    let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension.lowercased() == "dng" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    #expect(urls.count == 39)
    let sources = PhotoMerge.ordered(urls.map { PhotoMerge.Source(url: $0, name: $0.lastPathComponent) })
    let env = ProcessInfo.processInfo.environment
    let out = env["MERGE_OUT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("pano-trees.dng")
    let start = Date()
    let outcome = try PhotoMerge.merge(sources, to: out, ignoreRotation: true) { what, share in
        if share == 0 { print(String(format: "%@ from %.1f s", what, Date().timeIntervalSince(start))) }
    }
    print(outcome.notes.joined(separator: "\n"))
    #expect(!outcome.notes.contains { $0.hasPrefix("found nowhere") })
}
#endif
