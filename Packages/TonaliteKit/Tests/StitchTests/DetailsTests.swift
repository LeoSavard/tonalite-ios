// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photos placed by the details they share (docs/PANORAMA.md, "From photos taken before").

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180
private let camera = Intrinsics(fieldOfView: 45, width: 480, height: 360)

private func photo(_ name: String, _ r: Rotation, exposure: Double = 0.7) -> Frame {
    let f = TestWorld.frame(name: "main", rotation: r, camera: camera, width: 480, height: 360, exposure: exposure)
    return Frame(name: name, lens: "test", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())), rotation: .identity, camera: camera)
}

@Test func photosArePlacedByTheDetailsTheyShareWhateverTheirOrder() throws {
    // Two rows of four, taken in no order, exposed each on its own, one of them turned a quarter, and one of somewhere
    // else that shares nothing with them.
    var truth: [Rotation] = []
    for row in 0..<2 { for column in 0..<4 { truth.append(.camera(yaw: (0.6 - Double(column) * 0.42), pitch: -0.1 + Double(row) * 0.36)) } }
    truth[5] = .camera(yaw: 0.6 - 0.42, pitch: 0.26, roll: 90 * deg)
    let order = [6, 1, 4, 3, 0, 7, 2, 5]
    let frames = order.enumerated().map { photo("\($0.element)", truth[$0.element], exposure: [0.8, 0.2, 0.5, 0.1][$0.offset % 4]) }
        + [photo("elsewhere", .camera(yaw: .pi, pitch: 0))]
    let t = Date()
    let placed = Details.place(frames)
    print(String(format: "%d pairs in %.2f s", placed.pairs.count, Date().timeIntervalSince(t)))
    let first = try #require(placed.rotations[0])
    for (k, i) in order.enumerated() {
        let found = try #require(placed.rotations[k], "photo \(i) was not placed")
        let error = ((found * first.transposed) * (truth[i] * truth[order[0]].transposed).transposed).angle / deg
        #expect(error < 0.2, "photo \(i) off by \(error)°")
    }
    #expect(placed.rotations[8] == nil)
}

@Test func aPhotoThatSharesNothingIsLeftOutAndSaid() throws {
    let frames = (0..<3).map { photo("\($0)", .camera(yaw: 0.4 - Double($0) * 0.42, pitch: 0)) }
        + [photo("elsewhere", .camera(yaw: .pi, pitch: 0))]
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("details-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let all = try Merge.photos(frames, to: dir.appendingPathComponent("all.dng"), date: Date())
    #expect(all.leftOut == ["elsewhere"])
    #expect(all.notes.contains("found nowhere, left out: elsewhere"))
    // The picture is the other three's alone.
    let three = try Merge.photos(Array(frames.prefix(3)), to: dir.appendingPathComponent("three.dng"), date: Date())
    #expect(three.leftOut.isEmpty)
    #expect(all.result.width == three.result.width && all.result.height == three.result.height)
}
