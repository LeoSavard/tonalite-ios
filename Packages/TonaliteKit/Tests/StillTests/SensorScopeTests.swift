// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode's histogram and waveform (Still's SensorScope), on packed frames made up here.

import Foundation
import Still
import Testing

/// A packed frame whose sensel at (x, y) is `value`.
private func packed(_ w: Int, _ h: Int, _ value: (Int, Int) -> Int) -> Data {
    var d = Data(count: w * 3 / 2 * h)
    for y in 0..<h {
        for x in stride(from: 0, to: w, by: 2) {
            let (a, b) = (value(x, y), value(x + 1, y)), at = y * w * 3 / 2 + x / 2 * 3
            (d[at], d[at + 1], d[at + 2]) = (UInt8(a >> 4), UInt8(b >> 4), UInt8(b & 15) << 4 | UInt8(a & 15))
        }
    }
    return d
}

private func scope(_ d: Data, _ w: Int, _ h: Int, pattern: [UInt8] = [2, 1, 1, 0], turn: Int = 0) throws -> SensorScope {
    try #require(d.withUnsafeBytes { SensorScope($0, width: w, height: h, bytesPerRow: w * 3 / 2, pattern: pattern, black: 256, white: 4095, gain: 2, turn: turn, every: 1) })
}

@Test func theScopeReadsWhatThePackingHolds() throws {
    let d = packed(64, 32) { x, y in 300 + x * 7 + y }
    let sensels = d.withUnsafeBytes { Btp2.unpack($0, width: 64, height: 32, bytesPerRow: 96) }
    #expect(sensels[0] == 300 && sensels[64 * 5 + 9] == 300 + 63 + 5, "packed here as the camera packs")
    let s = try scope(d, 64, 32)
    #expect(s.red.reduce(0, +) == 16 * 32 && s.clipped == 0)
    #expect(abs(s.grey - (log2(0.09) + 10) / 10) < 1e-9)
}

@Test func eachColourIsFoundWhicheverTheLens() throws {
    // Red a stop under the clip, green three, blue five.
    let value = [0: 0.5, 1: 0.125, 2: 0.03125]
    for pattern in [[2, 1, 1, 0], [0, 1, 1, 2]] as [[UInt8]] {
        let s = try scope(packed(64, 32) { x, y in 256 + Int(value[Int(pattern[y % 2 * 2 + x % 2])]! * 3839) }, 64, 32, pattern: pattern)
        func peak(_ h: [UInt32]) -> Double { Double(h.firstIndex(of: h.max()!)!) / Double(SensorScope.levels) }
        #expect(abs(peak(s.red) - 0.9) < 0.02 && abs(peak(s.green) - 0.7) < 0.02 && abs(peak(s.blue) - 0.5) < 0.02)
    }
}

@Test func theWaveformsLeftIsThePicturesAsItIsHeld() throws {
    // The sensor's top half bright, its bottom dark. Upright (a quarter turn clockwise), its top is the right.
    let d = packed(64, 32) { _, y in y < 16 ? 4095 : 300 }
    func bright(_ s: SensorScope) -> [Int] {
        let top = (SensorScope.levels - 1) * SensorScope.columns
        return (0..<SensorScope.columns).filter { s.wave[top + $0] > 0 }
    }
    let upright = try scope(d, 64, 32, turn: 90)
    #expect(bright(upright).min()! >= SensorScope.columns / 2 && abs(upright.clipped - 0.5) < 1e-9)
    let other = try scope(d, 64, 32, turn: 270), flat = try scope(d, 64, 32)
    #expect(bright(other).max()! < SensorScope.columns / 2)
    #expect(bright(flat).min()! == 0 && bright(flat).max()! > SensorScope.columns / 2)
}
