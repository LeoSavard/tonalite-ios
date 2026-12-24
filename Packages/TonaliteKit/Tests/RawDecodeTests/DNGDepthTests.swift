// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The depth photo mode writes in its DNG (Still's MosaicDNG), read back for the editor (RawDecode's DNGDepth).

import Foundation
import RawDecode
import Still
import Testing

@Test func theDepthPhotoModeWritesIsReadBackUpright() throws {
    // 2 m all over, its first sample the nearest and its last the farthest, in a frame taken with the phone upright
    // (TIFF's orientation 6: the sensor's first row is the picture's right side).
    var metres = [Float](repeating: 2, count: 8 * 6)
    metres[0] = 0.5
    metres[47] = 4.5
    var dng = MosaicDNG(width: 64, height: 48, sensels: [UInt16](repeating: 1000, count: 64 * 48), pattern: [2, 1, 1, 0],
                        black: 256, white: 4095, cameraToXYZ: [1, 0, 0, 0, 1, 0, 0, 0, 1])
    dng.depth = DepthMap(width: 8, height: 6, metres: metres)
    let flat = try #require(DNGDepth(try dng.data()))
    #expect(flat.width == 8 && flat.height == 6)
    #expect(abs(flat.metres[0] - 0.5) < 0.001 && abs(flat.metres[47] - 4.5) < 0.001 && abs(flat.metres[9] - 2) < 0.001)
    dng.orientation = 6
    let read = try #require(DNGDepth(try dng.data()))
    #expect(read.width == 6 && read.height == 8, "turned upright: \(read.width) × \(read.height)")
    #expect(abs(read.metres[5] - 0.5) < 0.001, "the sensor's first sample is at the top right")
    #expect(abs(read.metres[7 * 6] - 4.5) < 0.001, "its last at the bottom left")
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
