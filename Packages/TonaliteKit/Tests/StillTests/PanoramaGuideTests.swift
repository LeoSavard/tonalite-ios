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

@Test func thePointsSortedOnceSayWhatTheGuideSays() {
    let first = PanoramaGuide.camera(worldToPhone: uprightPhone(yaw: 0))
    let guide = PanoramaGuide(first: first, rows: 20 * deg, columns: 15 * deg, overlap: 0.5)
    let frames = [first, .camera(yaw: 7.4 * deg, pitch: 0.3 * deg), .camera(yaw: 0, pitch: 10 * deg)]
    let points = PanoramaGuide.Points(guide, frames: frames)
    let all = guide.targets()
    #expect(points.taken == all.filter { guide.taken($0, by: frames) } && points.taken.count == 3)
    #expect(points.open.count + points.taken.count == all.count)
    #expect(!points.beside.isEmpty && points.beside.count < points.open.count)
    #expect(points.next(looking: .camera(yaw: 12 * deg, pitch: 0))?.yaw ?? 0 > 10 * deg)
    // Before the first frame (a survey's guide), any point may be next.
    #expect(PanoramaGuide.Points(guide, frames: []).beside.count == all.count)
}

/// The main lens held upright, its points all the way round.
private let sphere = PanoramaGuide(across: 57 * deg, up: 75 * deg, start: .init(yaw: 0.4, pitch: 0), overlap: 0.35)

private func points(_ guide: PanoramaGuide, taken: [PanoramaGuide.Target]) -> PanoramaGuide.Points {
    .init(guide, frames: taken.map { .camera(yaw: $0.yaw, pitch: $0.pitch) })
}

@Test func aPointLeftOutBetweenPointsTakenComesFirst() {
    let row = sphere.targets().filter { $0.ring == 0 }
    #expect(row.count == 10)
    // The third left out: known as soon as the fourth is taken, and aimed for from there though the fifth is as near.
    #expect(points(sphere, taken: [row[0], row[1]]).holes.isEmpty)
    let skipped = points(sphere, taken: [row[0], row[1], row[3]])
    #expect(skipped.holes == [row[2]] && skipped.beside.contains(row[4]) && skipped.open.contains(row[2]))
    let now = Rotation.camera(yaw: row[4].yaw, pitch: 0)
    #expect(skipped.next(looking: now) == row[2])
    // The camera may still take the one it is on.
    #expect(skipped.nearest(looking: now) == row[4])
    #expect(points(sphere, taken: [row[0], row[1], row[2], row[3]]).next(looking: now) == row[4])
    // Two side by side, both; three are not surrounded: the panorama may go on from either end.
    #expect(points(sphere, taken: [row[0], row[3]]).holes == [row[1], row[2]])
    #expect(points(sphere, taken: [row[0], row[4]]).holes.isEmpty)
    // Over the turn's end too, and the last of a ring all the way round.
    #expect(points(sphere, taken: Array(row.dropLast())).holes == [row[9]])
}

@Test func aRowsEndAndACornerAreNotLeftOut() {
    let all = sphere.targets(), row = all.filter { $0.ring == 0 }, above = all.filter { $0.ring == 1 }, below = all.filter { $0.ring == -1 }
    // The row above begun over a whole row: where it stops, nothing is left out.
    #expect(points(sphere, taken: row + above.prefix(2)).holes.isEmpty)
    // A column with its middle left out.
    #expect(points(sphere, taken: [above[0], below[0]]).holes == [row[0]])
    // A frame taken by hand between two points: neither point is left out.
    let between = Rotation.camera(yaw: (row[1].yaw + row[2].yaw) / 2, pitch: 0)
    let hand = PanoramaGuide.Points(sphere, frames: [row[0], row[3]].map { .camera(yaw: $0.yaw, pitch: 0) } + [between])
    #expect(hand.open.contains(row[1]) && hand.holes.isEmpty)
}

@Test func aPoleIsLeftOutOnceItsRingIsTaken() {
    let tele = PanoramaGuide(across: 40 * deg, up: 30 * deg, start: .init(yaw: 0, pitch: 0), overlap: 0.3)
    let all = tele.targets(), top = all.map(\.ring).max()!, pole = all.first { $0.ring == top }!
    #expect(pole.pitch == .pi / 2)
    let last = all.map(\.ring).filter { $0 < top }.max()!, ring = all.filter { $0.ring == last }
    #expect(points(tele, taken: ring).holes == [pole])
    #expect(!points(tele, taken: Array(ring.dropLast(3))).holes.contains(pole))
    // Every point taken in turn, the nearest first: at the end none is open.
    var taken = [all.first { $0.ring == 0 }!]
    while let next = points(tele, taken: taken).next(looking: .camera(yaw: taken.last!.yaw, pitch: taken.last!.pitch)), taken.count <= all.count { taken.append(next) }
    #expect(taken.count == all.count && Set(taken).count == all.count)
}

@Test func aSurveysPartGrowsToHoldAFirstPhotoBesideIt() {
    let part = PanoramaGuide.Extent(yaw: 170 * deg, halfAcross: 30 * deg, low: -20 * deg, high: 20 * deg)
    // Inside it: as it was.
    #expect(part.including(yaw: 170 * deg, pitch: 0, across: 20 * deg, up: 20 * deg) == part)
    // To its left, over the turn's end, and higher: its other edges stay.
    let grown = part.including(yaw: -140 * deg, pitch: 30 * deg, across: 20 * deg, up: 20 * deg)
    let half = 10 * deg / cos(30 * deg)
    #expect(abs(grown.halfAcross - (50 * deg + half + 30 * deg) / 2) < 1e-9)
    #expect(abs(remainder(grown.yaw - grown.halfAcross - 140 * deg, 2 * .pi)) < 1e-9)
    #expect(grown.low == part.low && abs(grown.high - 40 * deg) < 1e-9)
    #expect(grown.contains(yaw: -140 * deg, pitch: 30 * deg))
    // Never more than the whole way round.
    #expect(PanoramaGuide.Extent(yaw: 0, halfAcross: 175 * deg, low: 0, high: 1).including(yaw: .pi, pitch: 0, across: 1, up: 1).halfAcross <= .pi)
}

@Test func aFrameIsPlacedInThePictureWhereItWasTaken() {
    let k = Intrinsics(fieldOfView: 65, width: 400, height: 300)
    let frame = Rotation.camera(yaw: 0.2, pitch: 0.1, roll: 0.05), now = Rotation.camera(yaw: -0.15, pitch: 0.05, roll: -0.1)
    func place(_ m: [Double], _ x: Double, _ y: Double) -> (Double, Double, Double) {
        let v = Rotation(m).apply((x, y, 1))
        return (v.0 / v.2, v.1 / v.2, v.2)
    }
    // Where the camera looks as it did: every place where it was.
    let still = PanoramaGuide.placing(frame: frame, now: frame, camera: k, width: 400, height: 300)
    let corner = place(still, 0.1, 0.9)
    #expect(abs(corner.0 - 0.1) < 1e-9 && abs(corner.1 - 0.9) < 1e-9 && abs(corner.2 - 1) < 1e-9)
    // Turned: the frame's middle is where the guide draws the point it looked at, and a direction seen in both falls
    // on itself.
    let m = PanoramaGuide.placing(frame: frame, now: now, camera: k, width: 400, height: 300)
    let yp = frame.yawPitch
    let point = PanoramaGuide.point(.init(yaw: yp.yaw, pitch: yp.pitch), rotation: now, camera: k, width: 400, height: 300)!
    let middle = place(m, 0.5, 0.5)
    #expect(abs(middle.0 - point.0) < 1e-9 && abs(middle.1 - point.1) < 1e-9 && middle.2 > 0)
    let seen = PanoramaGuide.Target(yaw: 0.05, pitch: 0.12)
    let there = PanoramaGuide.point(seen, rotation: frame, camera: k, width: 400, height: 300)!
    let here = PanoramaGuide.point(seen, rotation: now, camera: k, width: 400, height: 300)!
    let carried = place(m, there.0, there.1)
    #expect(abs(carried.0 - here.0) < 1e-9 && abs(carried.1 - here.1) < 1e-9)
    // Behind the camera, the third is under nothing.
    #expect(place(PanoramaGuide.placing(frame: frame, now: .camera(yaw: 0.2 + .pi, pitch: 0), camera: k, width: 400, height: 300), 0.5, 0.5).2 < 0)
}

@Test func autoTakesADirectionAHandCanHold() {
    // A pixel of blur through 3000 pixels at 1/17 s is 0.0057 rad/s, stiller than a hand: the limit begins there,
    // doubles each quarter of a second on the point, and stops at the loosest.
    #expect(abs(PanoramaAuto.limit(seconds: 1.0 / 17, focal: 3000, aimed: 0) - 17.0 / 3000) < 1e-9)
    #expect(abs(PanoramaAuto.limit(seconds: 1.0 / 17, focal: 3000, aimed: 0.5) - 4 * 17.0 / 3000) < 1e-9)
    #expect(PanoramaAuto.limit(seconds: 1.0 / 17, focal: 3000, aimed: 5) == PanoramaAuto.loosest)
    #expect(PanoramaAuto.limit(seconds: 1.0 / 1000, focal: 3000, aimed: 0) == PanoramaAuto.loosest)

    /// Seconds on the point until a direction is due, turning at `speed`; nil, never in five seconds.
    func waits(_ speed: Double, seconds: Double, says: inout Bool) -> Double? {
        var auto = PanoramaAuto()
        for i in 0..<150 {
            auto.sees(time: Double(i) * 0.03, speed: speed, aimed: true, seconds: seconds, focal: 3000)
            if auto.state == .unsteady { says = true }
            if auto.state == .due { return Double(i) * 0.03 }
        }
        return nil
    }
    var says = false
    // Still enough at once: the hold alone.
    #expect(abs((waits(0.004, seconds: 1.0 / 60, says: &says) ?? 9) - 0.15) < 0.031 && !says)
    // A hand's usual turn, three hundredths, through frames of 1/60 s: within the second.
    #expect((waits(0.03, seconds: 1.0 / 60, says: &says) ?? 9) < 0.5 && !says)
    // Longer frames wait longer for it, and the screen says why.
    #expect((waits(0.05, seconds: 1.0 / 15, says: &says) ?? 9) < 1.2 && says)
    // Sweeping past a point: never.
    #expect(waits(0.2, seconds: 1.0 / 60, says: &says) == nil)

    // Off the point, or a direction taken: from the beginning.
    var auto = PanoramaAuto()
    for i in 0..<10 { auto.sees(time: Double(i) * 0.03, speed: 0.001, aimed: true, seconds: 0.01, focal: 3000) }
    #expect(auto.state == .due)
    auto.taken()
    #expect(auto.state == .away)
    auto.sees(time: 1, speed: 0.001, aimed: true, seconds: 0.01, focal: 3000)
    #expect(auto.state == .settling)
    auto.sees(time: 2, speed: 0.001, aimed: false, seconds: 0.01, focal: 3000)
    #expect(auto.state == .away && auto.limit == PanoramaAuto.loosest)
}

@Test func aFramesTilesLieOnTheScreenWhereThePictureShowsThem() {
    // The main lens's frame in two by two, the telephoto's whole, the ultra wide's in four by three.
    let main = Intrinsics(fieldOfView: 57, width: 400, height: 300)
    #expect(PanoramaGuide.tiles(camera: main, width: 400, height: 300) == (2, 2))
    #expect(PanoramaGuide.tiles(camera: Intrinsics(fieldOfView: 20, width: 400, height: 300), width: 400, height: 300) == (1, 1))
    let wide = Intrinsics(fieldOfView: 106, width: 400, height: 300)
    #expect(PanoramaGuide.tiles(camera: wide, width: 400, height: 300) == (4, 3))

    // Held upright: the sensor's rows run down the screen, its columns from right to left.
    let corner = (390.0, 0.0), along = (390.0, 520.0), down = (0.0, 0.0)
    func on(_ m: [Double], _ x: Double, _ y: Double) -> (Double, Double) {
        let v = Rotation(m).apply((x, y, 1))
        return (v.0 / v.2, v.1 / v.2)
    }
    let frame = Rotation.camera(yaw: 0.2, pitch: 0.1, roll: .pi / 2)
    // Not moved: the second tile of the second row covers the end of the rows and of the columns.
    let still = PanoramaGuide.floating(frame: frame, now: frame, camera: main, width: 400, height: 300, corner: corner, along: along, down: down)
    #expect(still.count == 4)
    let last = on(still[3]!, 1, 1), first = on(still[0]!, 0, 0)
    #expect(abs(last.0) < 1e-6 && abs(last.1 - 520) < 1e-6 && abs(first.0 - 390) < 1e-6 && abs(first.1) < 1e-6)
    // Turned: the tiles still meet, and their shared corner is the frame's middle, where its point is drawn.
    let now = Rotation.camera(yaw: 0.6, pitch: -0.1, roll: 1.4)
    let moved = PanoramaGuide.floating(frame: frame, now: now, camera: main, width: 400, height: 300, corner: corner, along: along, down: down)
    let q = PanoramaGuide.point(.init(yaw: 0.2, pitch: 0.1), rotation: now, camera: main, width: 400, height: 300)!
    let meet = on(moved[0]!, 1, 1), also = on(moved[3]!, 0, 0)
    #expect(abs(meet.0 - 390 * (1 - q.1)) < 1e-6 && abs(meet.1 - 520 * q.0) < 1e-6)
    #expect(abs(meet.0 - also.0) < 1e-6 && abs(meet.1 - also.1) < 1e-6)
    // The ultra wide turned half a frame: the tiles beside the camera are left out, those in view stay.
    let half = PanoramaGuide.floating(frame: .camera(yaw: 0, pitch: 0), now: .camera(yaw: 1.0, pitch: 0), camera: wide, width: 400, height: 300,
                                      corner: (0, 0), along: (1, 0), down: (0, 1))
    #expect(half.contains { $0 == nil } && half.contains { $0 != nil })
    #expect(PanoramaGuide.floating(frame: .camera(yaw: 0, pitch: 0), now: .camera(yaw: .pi, pitch: 0), camera: main, width: 400, height: 300,
                                   corner: (0, 0), along: (1, 0), down: (0, 1)).allSatisfy { $0 == nil })
}
