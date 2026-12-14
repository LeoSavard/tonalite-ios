// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still

private func close(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ e: Double = 1e-9) -> Bool {
    abs(a.0 - b.0) < e && abs(a.1 - b.1) < e && abs(a.2 - b.2) < e
}

@Test func aCameraLooksWhereItsYawAndPitchSay() {
    #expect(close(Rotation.camera(yaw: 0, pitch: 0).forward, (1, 0, 0)))
    #expect(close(Rotation.camera(yaw: .pi / 2, pitch: 0).forward, (0, 1, 0)), "yaw turns left, from +x to +y")
    let up = Rotation.camera(yaw: 0.3, pitch: 0.4)
    #expect(abs(up.yawPitch.yaw - 0.3) < 1e-9 && abs(up.yawPitch.pitch - 0.4) < 1e-9)
    // Level and upright: the camera's up (−y) is the world's up.
    #expect(close(Rotation.camera(yaw: 1, pitch: 0).transposed.apply((0, -1, 0)), (0, 0, 1)))
    // Rolled a quarter turn: its rows run up the world.
    let rolled = Rotation.camera(yaw: 0, pitch: 0, roll: .pi / 2).transposed.apply((1, 0, 0))
    #expect(abs(abs(rolled.2) - 1) < 1e-9)
}

@Test func thePhonesAxesMakeTheBackCamerasAsTheSensorReadsThem() {
    // The phone upright, its back to the world's +x: phone x = world −y, phone y = world +z, phone z = world −x.
    let worldToPhone = Rotation([0, -1, 0, 0, 0, 1, -1, 0, 0])
    let camera = Rotation.phoneToBackCamera * worldToPhone
    #expect(close(camera.forward, (1, 0, 0)), "the back camera looks away from whoever holds the phone")
    // The sensor's rows run down the phone held upright: its x is the world's down.
    #expect(close(camera.transposed.apply((1, 0, 0)), (0, 0, -1)))
}

@Test func aMeasuredMatrixComesBackToItsRotation() throws {
    let r = Rotation.camera(yaw: 0.7, pitch: -0.2, roll: 0.1)
    let noisy = r.m.enumerated().map { $0.element * 2.5 + ($0.offset == 1 ? 0.01 : 0) }
    let back = try #require(Rotation.nearest(noisy))
    #expect((back * r.transposed).angle < 0.01)
}

@Test func theWorldSeenThroughACameraIsAMosaicDNG() throws {
    let k = Intrinsics(fieldOfView: 60, width: 64, height: 48)
    let f = TestWorld.frame(name: "main", rotation: .camera(yaw: 0.2, pitch: 0.1), camera: k, width: 64, height: 48, vignette: 0.3)
    #expect(f.packed.count == 64 * 48 * 3 / 2 && f.camera.intrinsics?.count == 9)
    let dng = ShotWriter.dng(f, orientation: 1, date: Date(timeIntervalSince1970: 0))
    #expect(try dng.data().count > 64 * 48 * 2)
    // The corners darker than the middle, with a vignette.
    let s = dng.sensels
    #expect(s[0] < s[24 * 64 + 32] || s[1] < s[24 * 64 + 33])
    var p = Panorama(taken: "2026-12-13T00:00:00Z", lens: "main", exposureHeld: true)
    p.frames.append(.init(file: Panorama.fileName(1, lens: "main"), width: 64, height: 48, time: 0, rotation: .camera(yaw: 0.2, pitch: 0.1)))
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pano-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try p.write(dir)
    #expect(try Panorama.read(dir) == p)
    #expect(abs(p.frames[0].yaw - 0.2 * 180 / .pi) < 1e-9 && p.frames[0].file == "001-main.dng")
}
