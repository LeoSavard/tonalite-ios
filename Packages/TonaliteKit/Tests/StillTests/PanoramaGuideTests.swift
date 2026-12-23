// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still

private let deg = Double.pi / 180

/// A phone held upright (portrait), its screen to the user, its back camera looking along the world's +x turned by `yaw`.
private func uprightPhone(yaw: Double) -> Rotation {
    // Rows: the phone's axes in the world (x right, y up the screen, z out of the screen).
    let facingX = Rotation([0, -1, 0, 0, 0, 1, -1, 0, 0])
    let turn = Rotation([cos(yaw), -sin(yaw), 0, sin(yaw), cos(yaw), 0, 0, 0, 1])
    return facingX * turn.transposed
}

@Test func thePhonesMotionGivesWhereItsBackCameraLooksAndHowItsPictureTurnsUpright() {
    let phone = uprightPhone(yaw: 20 * deg)
    let gravity = phone.apply((0, 0, -1))
    // CoreMotion's matrix, either way round, gives the same.
    #expect(PanoramaGuide.worldToPhone(attitude: phone.m, gravity: gravity) == phone)
    #expect(PanoramaGuide.worldToPhone(attitude: phone.transposed.m, gravity: gravity) == phone)
    let camera = PanoramaGuide.camera(worldToPhone: phone)
    let yp = camera.yawPitch
    #expect(abs(yp.yaw - 20 * deg) < 1e-9 && abs(yp.pitch) < 1e-9)
    // Held upright, the sensor's frame turns a quarter clockwise (TIFF orientation 6).
    #expect(abs(PanoramaGuide.roll(camera) - .pi / 2) < 1e-9)
    #expect(abs(PanoramaGuide.roll(.camera(yaw: 0.3, pitch: 0.1))) < 1e-9)
}

@Test func theTargetsRingTheFirstFrameAndTheNextIsBesideWhatWasTaken() {
    // The main lens upright: 50° across, 65° up.
    let first = PanoramaGuide.camera(worldToPhone: uprightPhone(yaw: 0))
    let guide = PanoramaGuide(first: first, rows: 65 * deg, columns: 50 * deg)
    #expect(abs(guide.across - 50 * deg) < 1e-9 && abs(guide.up - 65 * deg) < 1e-9)
    let ring = guide.targets(rings: 0)
    #expect(ring.count == 11)   // 360 / (50 × 0.7) = 10.3
    #expect(ring.contains { abs($0.yaw) < 1e-9 })
    #expect(guide.targets(rings: 1).count > ring.count)
    // Every ring while off the poles, unless told how many: a long lens (15° across, 20° up) has six each way (14° apart,
    // the last under 85°, its frames over the pole), not one.
    let long = PanoramaGuide(first: first, rows: 20 * deg, columns: 15 * deg)
    let all = long.targets()
    #expect(Set(all.map(\.ring)) == Set(-6...6))
    #expect(all.allSatisfy { abs($0.pitch) < 85 * deg })
    #expect(long.targets(rings: 1).count < all.count)
    // The main lens's last ring stops short of the poles: a frame straight up and one straight down close the sphere.
    let whole = guide.targets()
    #expect(whole.filter { abs($0.pitch) > 89 * deg }.count == 2)
    // A ring off the horizon is spaced by its frames' edge nearest the horizon, where they span the least yaw.
    let upper = whole.filter { $0.ring == 1 }
    // At 45.5° their lower edge is at 13°: 360 × cos 13° / 35 = 10.02, eleven frames (eight, spaced by their middle).
    #expect(upper.count == 11, "\(upper.count) frames at \(upper[0].pitch / deg)°")
    // After the first frame: a neighbour, the one the camera turns towards.
    let towardsLeft = Rotation.camera(yaw: 15 * deg, pitch: 0)
    let next = guide.next(looking: towardsLeft, frames: [first], rings: 0)!
    #expect(abs(next.yaw - 360.0 / 11 * deg) < 1e-6)
    #expect(!guide.aimed(towardsLeft, at: next))
    #expect(guide.aimed(.camera(yaw: next.yaw + 0.5 * deg, pitch: 0), at: next))
    // Straight ahead, the target falls in the middle of the picture.
    let p = PanoramaGuide.point(next, rotation: .camera(yaw: next.yaw, pitch: 0), camera: Intrinsics(fieldOfView: 65, width: 400, height: 300),
                                width: 400, height: 300)!
    #expect(abs(p.0 - 0.5) < 1e-9 && abs(p.1 - 0.5) < 1e-9)
}
