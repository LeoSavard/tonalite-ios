// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// One place of a frame against all of it (Still's SpotMeter).

import Foundation
import Still
import Testing

/// A packed frame whose sensels are `value(x, y)`, 0 to 1 over a black of 256.
private func frame(_ w: Int, _ h: Int, _ value: (Double, Double) -> Double) -> [UInt8] {
    let row = w * 3 / 2
    var out = [UInt8](repeating: 0, count: row * h)
    for y in 0..<h {
        for x in stride(from: 0, to: w, by: 2) {
            let a = [0, 1].map { Int(256 + 3839 * min(max(value((Double(x + $0) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h)), 0), 1)) }
            let at = y * row + x / 2 * 3
            (out[at], out[at + 1], out[at + 2]) = (UInt8(a[0] >> 4), UInt8(a[1] >> 4), UInt8(a[0] & 15 | (a[1] & 15) << 4))
        }
    }
    return out
}

private func stops(_ f: [UInt8], _ w: Int, _ h: Int, _ x: Double, _ y: Double) -> Double? {
    f.withUnsafeBytes { SpotMeter.stops($0, width: w, height: h, bytesPerRow: w * 3 / 2, pattern: [2, 1, 1, 0], black: 256, white: 4095, at: (x, y)) }
}

@Test func aPlaceIsMeteredAgainstTheWholeFrame() throws {
    // A dark frame, its right third four times as bright.
    let (w, h) = (640, 480), f = frame(w, h) { x, _ in x > 2.0 / 3 ? 0.4 : 0.1 }
    let all = 0.1 * 2 / 3 + 0.4 / 3
    #expect(abs(try #require(stops(f, w, h, 0.9, 0.5)) - log2(0.4 / all)) < 0.05)
    #expect(abs(try #require(stops(f, w, h, 0.2, 0.5)) - log2(0.1 / all)) < 0.05)
    // At the corner, as much of the place as in the middle; and no farther than four stops.
    #expect(abs(try #require(stops(f, w, h, 1, 1)) - log2(0.4 / all)) < 0.05)
    let lamp = frame(w, h) { x, y in abs(x - 0.5) < 0.08 && abs(y - 0.5) < 0.1 ? 1 : 0.001 }
    #expect(try #require(stops(lamp, w, h, 0.1, 0.1)) == -SpotMeter.most)
    // An even frame: nothing to move.
    #expect(abs(try #require(stops(frame(w, h) { _, _ in 0.2 }, w, h, 0.3, 0.7))) < 0.01)
    #expect(stops([0, 1, 2], w, h, 0.5, 0.5) == nil)
}
