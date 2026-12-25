// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The LiDAR's map seen from another lens, and from a phone that has turned since the frame.

import Foundation
import Testing
@testable import Still

/// A slanted wall, n·p = d, before the main camera at the frame's moment: the map as the LiDAR sees it from where the
/// phone had turned to, then onto the telephoto's frame, against the wall itself.
@Test(arguments: [0.6, 3.0]) func theMapIsMovedToAnotherLensAndTurnedBack(_ far: Double) throws {
    let n = (0.2, -0.1, 0.97), d = far
    // Turned a degree and a half about two axes since the frame.
    let (a, b) = (0.02, -0.015)
    let turn = try #require(Rotation.nearest([1, 0, -b, 0, 1, a, b, -a, 1]))
    // The telephoto: 18 mm beside the main lens and 4 below, turned a little itself.
    let own = try #require(Rotation.nearest([1, 0.004, -0.006, -0.004, 1, 0.003, 0.006, -0.003, 1])), t = (-0.018, 0.004, 0.001)
    let fromMain = [own.m[0], own.m[1], own.m[2], t.0 * 1000, own.m[3], own.m[4], own.m[5], t.1 * 1000, own.m[6], own.m[7], own.m[8], t.2 * 1000]
    let kd: [Double] = [2780, 0, 2016, 0, 2780, 1512, 0, 0, 1], kt: [Double] = [12150, 0, 2160, 0, 12150, 1450, 0, 0, 1]
    var metres = [Float](repeating: 0, count: 320 * 240)
    for y in 0..<240 { for x in 0..<320 {
        let r = turn.back((((Double(x) + 0.5) * 12.6 - 2016) / 2780, ((Double(y) + 0.5) * 12.6 - 1512) / 2780, 1))
        // How far along that ray the wall is, and how deep that is for the turned camera, whose own rays have a depth of 1.
        metres[y * 320 + x] = Float(d / (n.0 * r.0 + n.1 * r.1 + n.2 * r.2))
    } }
    let map = DepthMap(width: 320, height: 240, metres: metres)
    func off(_ m: DepthMap) -> Double {
        var worst = 0.0
        for y in stride(from: 4, to: m.height, by: 9) { for x in stride(from: 4, to: m.width, by: 9) {
            let r = (((Double(x) + 0.5) * 4224 / Double(m.width) - 2160) / 12150, ((Double(y) + 0.5) * 3024 / Double(m.height) - 1450) / 12150, 1.0)
            // The wall in the telephoto's axes: p = Rᵀ(q − t).
            let v = own.back(r), o = own.back(t)
            let z = (d + n.0 * o.0 + n.1 * o.1 + n.2 * o.2) / (n.0 * v.0 + n.1 * v.1 + n.2 * v.2)
            worst = max(worst, abs(Double(m.metres[y * m.width + x]) / z - 1))
        } }
        return worst
    }
    let onto = map.registered(toFrame: 4224, 3024, frameIntrinsics: kt, intrinsics: kd, reference: (4032, 3024), fromMain: fromMain, turned: turn.m)
    #expect(onto.width == 335 && onto.height == 240)
    #expect(off(onto) < 2e-4, "\(off(onto))")
    #expect(off(map.registered(toFrame: 4224, 3024, frameIntrinsics: kt, intrinsics: kd, reference: (4032, 3024))) > 4e-3)
    // Neither said: the map as it always was. Nothing measured there: a hole.
    #expect(map.registered(toFrame: 4224, 3024, frameIntrinsics: kd, intrinsics: kd, reference: (4032, 3024), fromMain: nil, turned: nil)
            == map.registered(toFrame: 4224, 3024, frameIntrinsics: kd, intrinsics: kd, reference: (4032, 3024)))
    let empty = DepthMap(width: 320, height: 240, metres: [Float](repeating: 0, count: 320 * 240))
    #expect(empty.registered(toFrame: 4224, 3024, frameIntrinsics: kt, intrinsics: kd, reference: (4032, 3024), fromMain: fromMain, turned: turn.m).measuredShare == 0)
}
