// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth photo mode writes in its DNG (Still's MosaicDNG), read back for the editor (RawDecode's DNGDepth).

import Foundation
import RawDecode
import Still
import Testing

@Test func theDepthPhotoModeWritesIsReadBackUpright() throws {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dng-depth-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // The simulator's own shot: held upright, so the sensor's rows run down the picture.
    let shot = try TestChart.shot(into: folder, date: date, threeCameras: false, depth: true)
    let main = try #require(shot.cameras.first { $0.name == "main" })
    let read = try #require(DNGDepth(try Data(contentsOf: folder.appendingPathComponent(main.file))))
    #expect(read.width < read.height, "turned upright: \(read.width) × \(read.height)")
    #expect(read.metres.allSatisfy { $0.isFinite && $0 > 0 }, "no holes")
    let lo = try #require(read.metres.min()), hi = try #require(read.metres.max())
    #expect(hi > lo * 1.05, "the chart's slope: \(lo) to \(hi) m")
}

@Test func aDNGWithoutDepthHasNone() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dng-flat-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let shot = try TestChart.shot(into: folder, date: Date(timeIntervalSince1970: 1_800_000_000), threeCameras: false, depth: false)
    let main = try #require(shot.cameras.first)
    #expect(DNGDepth(try Data(contentsOf: folder.appendingPathComponent(main.file))) == nil)
    #expect(DNGDepth(Data([1, 2, 3])) == nil)
}
