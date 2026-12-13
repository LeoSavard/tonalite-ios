// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

@Test func halfFloatsReadAsTheirValues() {
    #expect(Picture.half(0x3C00) == 1)
    #expect(Picture.half(0x4000) == 2)
    #expect(Picture.half(0x3800) == 0.5)
    #expect(Picture.half(0xC000) == -2)
    #expect(Picture.half(0x0001) == 1.0 / 16_777_216)
    #expect(abs(Picture.half(0x3555) - 0.33325) < 1e-4)
    // Rows into a picture: a pixel of 1, 0.5, 2.
    var b = Picture.Builder(width: 1, height: 1)
    let row: [UInt16] = [0x3C00, 0x3800, 0x4000, 0x3C00]
    row.withUnsafeBytes { b.add(rows: 0, count: 1, rgbaHalf: $0, bytesPerRow: 8) }
    let p = b.build()
    #expect(abs(Picture.value(p.rgb[0]) - 1) < 1e-3 && abs(Picture.value(p.rgb[1]) - 0.5) < 1e-3 && abs(Picture.value(p.rgb[2]) - 2) < 1e-3)
}

@Test func photosTakenBeforehandArePlacedByTheirPicturesAloneAndMerged() throws {
    // Four photos turning right, 22° apart, a little up and down, one rolled, exposed each on its own.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 0.6, pitch: 0.05), .camera(yaw: 0.6 - 22 * deg, pitch: 0.07),
                 .camera(yaw: 0.6 - 44 * deg, pitch: 0.03, roll: 2 * deg), .camera(yaw: 0.6 - 66 * deg, pitch: 0.06)]
    let exposures = [0.8, 0.65, 0.9, 0.7]
    var frames = (0..<4).map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240, exposure: exposures[i], vignette: 0.2)
        let dng = ShotWriter.dng(f, orientation: 1, date: Date())
        return Frame(name: "\(i)", lens: "test", picture: Picture.develop(dng), rotation: .identity, camera: k)
    }
    var t = Date()
    let report = Align.chain(&frames)
    print(String(format: "placed in %.1f s", Date().timeIntervalSince(t)))
    #expect(!report.kept.contains(true), "a photo was found nowhere: \(report.score)")
    // Each against the first: as the truth has it, within a tenth of a degree.
    for i in 1..<4 {
        let found = frames[i].rotation * frames[0].rotation.transposed
        let wanted = truth[i] * truth[0].transposed
        let error = (found * wanted.transposed).angle / deg
        #expect(error < 0.1, "photo \(i) off by \(error)° (score \(report.score[i]))")
    }
    // And merged: one picture, wider than three photos.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photos-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    t = Date()
    let out = try Merge.photos(frames, to: dir.appendingPathComponent("merged.dng"), date: Date()) { what, share in
        if share == 0 { print(String(format: "%@ from %.1f s", what, Date().timeIntervalSince(t))) }
    }
    print(String(format: "merged in %.1f s", Date().timeIntervalSince(t)))
    print(out.notes.joined(separator: "\n"))
    #expect(out.result.width > 3 * 320 / 2 && out.result.projection != .sphere)
}
