// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The virtual horizon's numbers (Still's Horizon.swift): a phone held every way, turned and tipped, with either camera.

import Foundation
import Testing
@testable import Still

private let degree = Double.pi / 180

/// The phone's axes in the world's (x right, y to its top, z towards whoever holds it), as a camera's rotation.
private func phone(right: (Double, Double, Double), top: (Double, Double, Double)) -> Rotation {
    let z = (right.1 * top.2 - right.2 * top.1, right.2 * top.0 - right.0 * top.2, right.0 * top.1 - right.1 * top.0)
    return .phoneToBackCamera * Rotation([right.0, right.1, right.2, top.0, top.1, top.2, z.0, z.1, z.2])
}

@Suite struct TheHorizon {
    @Test func aPhoneHeldUprightIsLevelAndReadsItsRollAndPitch() {
        // Upright, looking along +y of the world.
        let straight = Horizon(phone(right: (1, 0, 0), top: (0, 0, 1)))
        #expect(abs(straight.roll) < 1e-6 && abs(straight.pitch) < 1e-6 && straight.rollIsLevel && straight.pitchIsLevel && straight.lean == nil)
        // Its top tipped to the right by 10°: the world's level lies across the screen turned the other way.
        let a = 10 * degree
        let rolled = Horizon(phone(right: (cos(a), 0, -sin(a)), top: (sin(a), 0, cos(a))))
        #expect(abs(rolled.roll + 10) < 1e-6 && abs(rolled.pitch) < 1e-6 && !rolled.rollIsLevel && abs(rolled.offLevel - 10) < 1e-6)
        // Looking up by 20°: its top leans back, towards whoever holds it. The horizon is under the middle.
        let p = 20 * degree
        let up = Horizon(phone(right: (1, 0, 0), top: (0, -sin(p), cos(p))))
        #expect(abs(up.pitch - 20) < 1e-6 && abs(up.roll) < 1e-6 && up.drop > 0.4 && up.drop < 0.6)
        #expect(abs(Horizon(phone(right: (1, 0, 0), top: (0, -sin(p), cos(p))), front: true).pitch + 20) < 1e-6, "the front camera looks the other way")
    }

    @Test func aPhoneHeldSidewaysIsLevelWithItsScreenTurnedOrNot() {
        // Its top to the left, its right side up.
        let left = phone(right: (0, 0, 1), top: (-1, 0, 0))
        #expect(abs(Horizon(left, held: .topAtLeft).roll) < 1e-6)
        let locked = Horizon(left)
        #expect(abs(abs(locked.roll) - 90) < 1e-6 && locked.rollIsLevel, "the screen locked upright")
        let right = phone(right: (0, 0, -1), top: (1, 0, 0))
        #expect(abs(Horizon(right, held: .topAtRight).roll) < 1e-6)
        #expect(abs(Horizon(phone(right: (-1, 0, 0), top: (0, 0, -1)), held: .upsideDown).roll) < 1e-6)
        // Turned a little clockwise as it is held so: the level turns the other way on the screen, as upright.
        let a = 5 * degree
        let turned = phone(right: (sin(a), 0, cos(a)), top: (-cos(a), 0, sin(a)))
        #expect(abs(Horizon(turned, held: .topAtLeft).roll + 5) < 1e-6)
    }

    @Test func straightDownItIsHowThePhoneLeansFromFlat() {
        // Face up on a table, the back camera looking down.
        let flat = Horizon(phone(right: (1, 0, 0), top: (0, 1, 0)))
        #expect(abs(flat.pitch + 90) < 1e-3 && flat.isFlat && !flat.rollIsLevel)
        // Its top lifted by 6°.
        let a = 6 * degree
        let lifted = Horizon(phone(right: (1, 0, 0), top: (0, cos(a), sin(a))))
        #expect(!lifted.isFlat && abs((lifted.lean?.up ?? 0) - sin(a)) < 1e-9 && abs(lifted.lean?.right ?? 1) < 1e-9)
        #expect(Horizon(phone(right: (1, 0, 0), top: (0, sin(40 * degree), cos(40 * degree)))).lean == nil)
    }
}
