// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How the phone leans over a print (Still's PrintLevel.swift), and the small grey picture of a frame (Glimpse.swift).

import Foundation
import Testing
@testable import Still

private let degree = Double.pi / 180

@Suite struct OverAPrint {
    @Test func aPrintOnATableIsLevelHoweverThePhoneIsTurned() {
        for yaw in [0.0, 70, 200] {
            // Straight down, turned any way about it.
            var level = PrintLevel()
            let straight = Rotation.camera(yaw: yaw * degree, pitch: -90 * degree)
            #expect(level.lean(straight).degrees < 0.01 && level.lean(straight).shows == 0)
            // The first photo taken a little askew does not make the table lean.
            level.took(.camera(yaw: yaw * degree, pitch: -80 * degree))
            #expect(level.lean(straight).degrees < 0.01)
            let off = level.lean(.camera(yaw: yaw * degree, pitch: -80 * degree))
            #expect(abs(off.degrees - 10) < 0.01 && off.shows > 0.5 && off.shows < 0.7)
            #expect(level.lean(.camera(yaw: yaw * degree, pitch: -60 * degree)).shows == 1)
        }
    }

    @Test func aPrintOnAWallFacesWhereItsFirstPhotoWasTakenFrom() {
        var level = PrintLevel()
        level.took(.camera(yaw: 30 * degree, pitch: 4 * degree))
        #expect(level.lean(.camera(yaw: 30 * degree, pitch: 0)).degrees < 0.01, "a wall stands upright, whatever the first photo's lean")
        #expect(abs(level.lean(.camera(yaw: 42 * degree, pitch: 0)).degrees - 12) < 0.01)
        #expect(abs(level.lean(.camera(yaw: 30 * degree, pitch: -7 * degree)).degrees - 7) < 0.01)
        // On an easel: the first photo is taken for straight.
        level.took(.camera(yaw: 0, pitch: -45 * degree))
        #expect(level.lean(.camera(yaw: 0, pitch: -45 * degree)).degrees < 0.01)
    }

    @Test func thePlaneIsTheRectangleWhenSquareAndLeansTheWayThePhoneDoes() {
        let square = PrintLevel.Lean(x: 0, y: 0, z: 1).rectangle(across: 0.4, down: 0.4)
        for (p, q) in zip(square, [(0.3, 0.3), (0.7, 0.3), (0.7, 0.7), (0.3, 0.7)]) { #expect(abs(p.x - q.0) < 1e-9 && abs(p.y - q.1) < 1e-9) }
        // The paper nearer on the right: that side is drawn larger.
        let right = PrintLevel.Lean(x: sin(8 * degree), y: 0, z: cos(8 * degree)).rectangle(across: 0.4, down: 0.4)
        #expect(right[2].y - right[1].y > 1.05 * (right[3].y - right[0].y))
        #expect(right[1].x - 0.5 < 0.22 && 0.5 - right[0].x < 0.2)
        // And below: the lower side.
        let low = PrintLevel.Lean(x: 0, y: sin(8 * degree), z: cos(8 * degree)).rectangle(across: 0.4, down: 0.4)
        #expect(low[2].x - low[3].x > 1.05 * (low[1].x - low[0].x))
    }

    @Test func aFramesSmallPictureIsItsLight() throws {
        // Two 12-bit sensels in three bytes; brighter to the right, and one dark band.
        let (w, h, row) = (256, 192, 256 / 2 * 3 + 16)
        var bytes = [UInt8](repeating: 0, count: row * h)
        func light(_ x: Int, _ y: Int) -> Int { y >= 96 && y < 128 ? 200 : 200 + x * 14 }
        for y in 0..<h {
            for x in stride(from: 0, to: w, by: 2) {
                let (a, b) = (light(x & ~7, y), light(x & ~7, y)), at = y * row + x / 2 * 3
                (bytes[at], bytes[at + 1], bytes[at + 2]) = (UInt8(a >> 4), UInt8(b >> 4), UInt8(a & 15 | (b & 15) << 4))
            }
        }
        let g = try #require(bytes.withUnsafeBytes { Glimpse($0, width: w, height: h, bytesPerRow: row, black: 200, white: 4000) })
        #expect(g.width == 32 && g.height == 24)
        #expect(g.values[13 * 32 + 20] == 0, "black is nothing")
        let lit = (20.0 * 8 * 14 / 3800).squareRoot(), read = Double(g.values[2 * 32 + 20])
        #expect(abs(read - lit) < 1e-3)
        let half = g.halved()
        let two = (g.values[2 * 32 + 20] + g.values[2 * 32 + 21]) / 2, one = half.values[16 + 10]
        #expect(half.width == 16 && half.height == 12)
        #expect(abs(one - two) < 1e-3)
        #expect(bytes.withUnsafeBytes { Glimpse($0, width: w, height: h * 2, bytesPerRow: row, black: 200, white: 4000) } == nil, "more rows than there are bytes")
    }
}
