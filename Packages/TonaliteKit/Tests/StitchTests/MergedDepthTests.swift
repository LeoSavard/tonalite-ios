// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The rim of a three-camera merge's depth, on a made-up room whose distances are known everywhere.

import Foundation
import Testing
@testable import Stitch

/// A floor that comes nearer towards the feet, a wall that runs away to one side, and a post before it: known in the
/// middle, as the main camera sees the ultra wide's view, and gone on from there. At a slope each goes on at it, and a thing
/// ends where the picture says it does.
@Test(arguments: [1, 3]) func theRimGoesOnAtTheSlopeOfWhatIsKnown(_ size: Int) {
    let (w, h) = (200 * size, 144 * size)
    var truth = [Float](repeating: 0, count: w * h), looks = truth, known = truth
    for y in 0..<h {
        for x in 0..<w {
            let (u, v) = ((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h)), i = y * w + x
            let wall = 0.45 - 0.25 * u, floor = wall + 1.6 * (v - 0.55)
            (truth[i], looks[i]) = v > 0.55 ? (floor, -3) : (wall, -1)
            if u > 0.3, u < 0.4, v < 0.7 { (truth[i], looks[i]) = (0.9, -5) }
            if abs(u - 0.5) < 0.285, abs(v - 0.5) < 0.285 { known[i] = truth[i] }
        }
    }
    var made = known
    MergedDepth.spread(&made, looks, w, h)
    var off: [Float] = [], flat: [Float] = []
    for y in 0..<h {
        for x in 0..<w {
            let i = y * w + x
            guard known[i] == 0 else { #expect(made[i] == known[i]); continue }
            off.append(abs(log(made[i] / truth[i])))
            // The nearest known place's distance, for the measure of it.
            let nx = min(max(x, Int((0.215 * Float(w)).rounded(.up))), Int(0.785 * Float(w)) - 1), ny = min(max(y, Int((0.215 * Float(h)).rounded(.up))), Int(0.785 * Float(h)) - 1)
            flat.append(abs(log(max(known[ny * w + nx], 0.01) / truth[i])))
        }
    }
    off.sort(); flat.sort()
    let (a, b) = (off[off.count / 2], flat[flat.count / 2])
    print("the rim off by \(a), a tenth of it by \(off[off.count * 9 / 10]) or more; held at its edge's distance, \(b)")
    // The mean of the neighbours alone, before: 0.10 to 0.18, and 0.39 to 0.43. The slope let go more slowly: 0.03 and 0.1, but real
    // rooms do not go on so (docs/MERGES.md).
    #expect(a < 0.07 && a < b && off[off.count * 9 / 10] < 0.25)
}

/// Nothing known leaves nothing; one distance everywhere stays it.
@Test func aRimOfNothingAndOfOneDistance() {
    var none = [Float](repeating: 0, count: 600)
    MergedDepth.spread(&none, none, 30, 20)
    #expect(none.allSatisfy { $0 == 0 })
    var one = none
    for y in 6..<14 { for x in 8..<22 { one[y * 30 + x] = 0.5 } }
    MergedDepth.spread(&one, none, 30, 20)
    #expect(one.allSatisfy { abs($0 - 0.5) < 0.005 })
}
