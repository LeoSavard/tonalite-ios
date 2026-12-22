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

@Test func aPictureTurnsAsItsOrientationSays() {
    // 3 × 2: pixel k's red is k.
    let p = Picture(width: 3, height: 2, rgb: (0..<6).flatMap { [UInt16($0), 0, 0] })
    func reds(_ q: Picture) -> [UInt16] { stride(from: 0, to: q.rgb.count, by: 3).map { q.rgb[$0] } }
    // A quarter turn clockwise: the stored first column the top row, read from the bottom up.
    let six = p.oriented(6)
    #expect(six.width == 2 && six.height == 3)
    #expect(reds(six) == [3, 0, 4, 1, 5, 2])
    #expect(reds(p.oriented(8)) == [2, 5, 1, 4, 0, 3])
    #expect(reds(p.oriented(3)) == [5, 4, 3, 2, 1, 0])
    for o: UInt16 in 1...8 { #expect(reds(p.oriented(o).oriented(Picture.inverse(o))) == reds(p), "orientation \(o)") }
}

@Test func theToneSmoothingTakesOutWhatTheGainsLeave() throws {
    // Three photos, the middle one brighter on its right than its left (a phone's own tone, light that changed): no
    // gain or fall-off says that, the smoothing does.
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 0.4, pitch: 0.05), .camera(yaw: 0.4 - 25 * deg, pitch: 0.05), .camera(yaw: 0.4 - 50 * deg, pitch: 0.05)]
    let frames = (0..<3).map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240, exposure: 0.7)
        var picture = Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date()))
        if i == 1 {
            var rgb = picture.rgb
            for y in 0..<240 {
                for x in 0..<320 {
                    let gain = Float(exp(0.5 * (Double(x) / 320 - 0.5)))
                    for c in 0..<3 { let j = (y * 320 + x) * 3 + c; rgb[j] = Picture.code(Picture.value(rgb[j]) * gain) }
                }
            }
            picture = Picture(width: 320, height: 240, rgb: rgb)
        }
        return Frame(name: "\(i)", lens: "test", picture: picture, rotation: truth[i], camera: k)
    }
    // How far apart the frames are where they overlap, corrected: the mean of the logs' differences.
    func apart(_ p: Photometric) -> Double {
        var sum = 0.0, n = 0
        for (i, j) in [(0, 1), (1, 2)] {
            for y in stride(from: 10, to: 230, by: 9) {
                for x in stride(from: 5, to: 315, by: 7) {
                    guard let q = frames[j].project(frames[i].direction(Double(x), Double(y))),
                          let a = frames[i].picture.sample(Double(x), Double(y)), let b = frames[j].picture.sample(q.0, q.1) else { continue }
                    let la = Double(a.1) / Double(p.factor(i, frames[i], x: Double(x), y: Double(y)))
                    let lb = Double(b.1) / Double(p.factor(j, frames[j], x: q.0, y: q.1))
                    guard la > 0.01, lb > 0.01 else { continue }
                    sum += abs(log(la / lb)); n += 1
                }
            }
        }
        return sum / Double(max(n, 1))
    }
    let fit = Photometric.fit(frames, reference: 0, fitFalloff: false)
    let smoothed = fit.smoothed(frames)
    print(String(format: "apart: %.3f fitted, %.3f smoothed", apart(fit), apart(smoothed)))
    #expect(apart(smoothed) < apart(fit) / 2)
    #expect(apart(smoothed) < 0.03)
}
