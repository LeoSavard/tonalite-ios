// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still

/// Numbers that are the same every run.
private struct Random {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    /// A normal value of deviation 1.
    mutating func normal() -> Double {
        (-2 * log(max(next(), 1e-12))).squareRoot() * cos(2 * .pi * next())
    }
}

private let black: Float = 256, white: Float = 4095

/// A scene's light on the sensor, in a green sensel's levels above black: flat on the left, a slope in the middle, fine
/// texture on the right.
private func light(_ x: Int, _ y: Int, width: Int, height: Int) -> Double {
    let u = Double(x) / Double(width), v = Double(y) / Double(height)
    if u > 0.66 { return 900 + 500 * sin(Double(x) * 0.9) * sin(Double(y) * 0.7) }
    if u > 0.33 { return 150 + 2400 * (u - 0.33) / 0.33 * (0.5 + 0.5 * v) }
    return 600
}

/// How much of the light the sensel at (x, y) reads: red and blue less than green (BGGR).
private func colour(_ x: Int, _ y: Int) -> Double { [0.5, 1.0, 1.0, 0.6][(y & 1) * 2 + (x & 1)] }

private func scene(_ x: Int, _ y: Int, width: Int, height: Int) -> Double { light(x, y, width: width, height: height) * colour(x, y) }

/// A frame of the scene, the picture moved by (dx, dy) sensels over the sensor, with the sensor's noise: variance
/// a · level + b. `thing`: something bright, 24 sensels square, at a place of its own.
private func frame(width: Int, height: Int, dx: Int = 0, dy: Int = 0, a: Double = 0.5, b: Double = 9, random: inout Random,
                   thing: (x: Int, y: Int)? = nil) -> [UInt16] {
    var out = [UInt16](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            var level = light(x - dx, y - dy, width: width, height: height) * colour(x, y)
            if let t = thing, abs(x - t.x) < 12, abs(y - t.y) < 12 { level = 2600 * colour(x, y) }
            let noisy = level + random.normal() * (a * level + b).squareRoot()
            out[y * width + x] = UInt16(min(Double(white), max(0, (Double(black) + noisy).rounded())))
        }
    }
    return out
}

/// The variance of `merged` (16 times the sensor's levels) around the scene, over a box of sensels.
private func variance(_ merged: [UInt16], width: Int, height: Int, x: Range<Int>, y: Range<Int>) -> Double {
    var sum = 0.0, n = 0.0
    for yy in y {
        for xx in x {
            let d = Double(merged[yy * width + xx]) / 16 - Double(black) - scene(xx, yy, width: width, height: height)
            sum += d * d
            n += 1
        }
    }
    return sum / n
}

@Test func aBurstOfAStillSceneHasItsNoiseDividedByItsFrames() {
    let (w, h) = (384, 256)
    var random = Random(state: 7)
    let frames = (0..<8).map { _ in frame(width: w, height: h, random: &random) }
    let out = BurstMerge.merge(frames, width: w, height: h, black: black, white: white)
    #expect(out.effective > 7.6, "\(out.effective) frames' worth of 8")
    // The flat part: a sensel's variance is a · level + b there (green 0.5 · 600 + 9 = 309; the others less), and the
    // merge's an eighth of it, within a tenth.
    let flat = variance(out.sensels, width: w, height: h, x: 16..<110, y: 16..<240)
    let one = variance(frames[0].map { $0 * 16 }, width: w, height: h, x: 16..<110, y: 16..<240)
    #expect(abs(flat / (one / 8) - 1) < 0.12, "the merge's variance \(flat), one frame's \(one)")
    // The noise it measured: variance = 0.5 x + 9.
    #expect(abs(out.noise.a - 0.5) < 0.12, "a \(out.noise.a)")
    #expect(out.noise.b < 40, "b \(out.noise.b)")
    // The texture is as it was: no blur from frames that did not move.
    let texture = variance(out.sensels, width: w, height: h, x: 270..<370, y: 16..<240)
    let oneTexture = variance(frames[0].map { $0 * 16 }, width: w, height: h, x: 270..<370, y: 16..<240)
    #expect(texture < oneTexture / 5, "the texture's error \(texture), one frame's \(oneTexture)")
}

@Test func framesThatMovedByWholeBlocksAreBroughtBackAndOthersLeaveTheReferenceSharp() {
    let (w, h) = (384, 256)
    var random = Random(state: 11)
    // The reference, then frames moved by whole blocks (2 sensels a block).
    let moves = [(0, 0), (4, -2), (-6, 2), (2, 8)]
    let frames = moves.map { frame(width: w, height: h, dx: $0.0, dy: $0.1, random: &random) }
    let out = BurstMerge.merge(frames, width: w, height: h, black: black, white: white, reference: 0)
    #expect(out.reference == 0)
    // Across, every part of the scene but the flat third says how far a frame moved; up and down only the texture
    // does (a tile with nothing to say stays where it is), and the texture's error below says it was followed.
    for (i, m) in moves.enumerated().dropFirst() {
        #expect(out.moved[i].x == m.0, "frame \(i) moved \(out.moved[i]), truly \(m)")
    }
    // Less than four frames' worth: along the edges a moved frame has nothing to give.
    #expect(out.effective > 3.1, "\(out.effective) frames' worth of 4")
    let texture = variance(out.sensels, width: w, height: h, x: 270..<360, y: 24..<230)
    let one = variance(frames[0].map { $0 * 16 }, width: w, height: h, x: 270..<360, y: 24..<230)
    #expect(texture < one / 2.5, "the texture's error \(texture), one frame's \(one)")

    // Moved by one sensel, a frame's colours fall on the wrong sensels wherever it is put: where the picture has
    // detail the reference is kept alone, as sharp as it was.
    let odd = [frames[0], frame(width: w, height: h, dx: 1, dy: 0, random: &random), frame(width: w, height: h, dx: 1, dy: 1, random: &random)]
    let kept = BurstMerge.merge(odd, width: w, height: h, black: black, white: white, reference: 0)
    let sharp = variance(kept.sensels, width: w, height: h, x: 270..<360, y: 24..<230)
    #expect(sharp < one * 1.15, "the texture's error \(sharp), the reference's \(one)")
}

@Test func whatMovedBetweenFramesIsTakenFromTheReferenceAlone() {
    let (w, h) = (384, 256)
    var random = Random(state: 23)
    // A bright thing that is somewhere else in every frame; in the reference, at (60, 60).
    let places = [(60, 60), (90, 120), (60, 180), (200, 60), (30, 30), (150, 200)]
    let frames = places.map { frame(width: w, height: h, random: &random, thing: $0) }
    let out = BurstMerge.merge(frames, width: w, height: h, black: black, white: white, reference: 0)
    // Where the thing was in the other frames, the scene alone: no ghost (a sixth of the thing would be 250 levels).
    for p in places.dropFirst() {
        var worst = 0.0
        for y in (p.1 - 8)..<(p.1 + 8) {
            for x in (p.0 - 8)..<(p.0 + 8) where x % 2 == 1 && y % 2 == 0 {
                worst = max(worst, abs(Double(out.sensels[y * w + x]) / 16 - Double(black) - scene(x, y, width: w, height: h)))
            }
        }
        #expect(worst < 90, "a ghost of \(worst) levels at \(p)")
    }
    // In the reference's place, the thing itself.
    let there = Double(out.sensels[60 * w + 61]) / 16 - Double(black)
    #expect(abs(there - 2600) < 150, "the thing reads \(there)")
    // Elsewhere the frames still merge.
    #expect(out.effective > 5, "\(out.effective) frames' worth of 6")
}

@Test func aBurstOfDNGsIsOneDNGOfSixteenTimesTheLevels() throws {
    let (w, h) = (64, 48)
    var random = Random(state: 3)
    let dngs = (0..<3).map { _ in
        MosaicDNG(width: w, height: h, sensels: frame(width: w, height: h, random: &random), pattern: [2, 1, 1, 0],
                  black: black, white: white, cameraToXYZ: [1, 0, 0, 0, 1, 0, 0, 0, 1])
    }
    let (dng, result) = try BurstMerge.merge(dngs)
    #expect(dng.black == black * 16 && dng.white == white * 16 && dng.sensels.count == w * h)
    #expect(result.merged[result.reference] == 1)
    var other = dngs[1]
    other.pattern = [0, 1, 1, 2]
    #expect(throws: MosaicDNG.Failure.self) { try BurstMerge.merge([dngs[0], other]) }
}
