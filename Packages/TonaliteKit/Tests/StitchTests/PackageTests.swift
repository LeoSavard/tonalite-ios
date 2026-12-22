// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

/// A generator that gives the same numbers every run.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// About normal: twelve uniform numbers' sum.
    mutating func normal() -> Double {
        (0..<12).reduce(-6.0) { sum, _ in sum + Double(next() >> 11) / Double(1 << 53) }
    }
}

/// The frame's mosaic with the sensor's noise added: `sigma` of its levels.
private func noisy(_ dng: MosaicDNG, sigma: Double, dice: inout Dice) -> MosaicDNG {
    var out = dng
    for i in out.sensels.indices {
        out.sensels[i] = UInt16(max(0, min(Double(dng.white), Double(dng.sensels[i]) + sigma * dice.normal())).rounded())
    }
    return out
}

/// A panorama's folder of three directions: each one frame, or (`burst` > 1) that many of the sensor's frames, noisy,
/// the hand a block of sensels off between them, kept unmerged.
private func package(burst: Int, sigma: Double) throws -> (URL, [Rotation], Intrinsics) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("package-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 24 * deg, pitch: 0.03), .camera(yaw: 0, pitch: 0.05), .camera(yaw: -24 * deg, pitch: 0.02)]
    var pano = Panorama(taken: "2026-12-22T12:00:00Z", lens: "main", exposureHeld: true)
    var dice = Dice(state: 7)
    for i in 0..<3 {
        var frame = Panorama.Frame(file: Panorama.fileName(i + 1, lens: "main"), width: 320, height: 240, time: Double(i), rotation: truth[i])
        frame.intrinsics = [k.focal, 0, k.cx, 0, k.focal, k.cy, 0, 0, 1]
        var kept: [Panorama.BurstFrame] = []
        for b in 0..<burst {
            // The hand between the sensor's frames: two sensels across or down (a block of the mosaic).
            let hand = Rotation.turn((Double(b / 2 % 2) * 2 / k.focal, Double(b % 2) * -2 / k.focal, 0)) * truth[i]
            let f = TestWorld.frame(name: "main", rotation: hand, camera: k, width: 320, height: 240, exposure: 0.5)
            let dng = noisy(ShotWriter.dng(f, orientation: 1, date: Date()), sigma: sigma, dice: &dice)
            if burst == 1 {
                try dng.write(to: dir.appendingPathComponent(frame.file))
            } else {
                let name = Panorama.fileName(i + 1, lens: "main", burst: b + 1)
                try dng.write(to: dir.appendingPathComponent(name))
                var one = Panorama.BurstFrame(file: name, time: Double(i) + Double(b) / 30)
                one.rotation = hand
                kept.append(one)
            }
        }
        if burst > 1 { frame.burst = kept }
        pano.frames.append(frame)
    }
    try pano.write(dir)
    return (dir, truth, k)
}

/// How far the merge's luminance is from the world's, over its middle: the root of the mean square of their ratio's
/// log, after the mean (the merge's exposure) is taken out.
private func noise(_ out: Merge.Outcome, truth: [Rotation], camera k: Intrinsics) throws -> Double {
    var frames = truth.enumerated().map { i, r in
        Frame(name: "\(i)", lens: "main", picture: Picture(width: 320, height: 240, rgb: [UInt16](repeating: 0, count: 320 * 240 * 3)),
              rotation: r, camera: k)
    }
    frames[0].priority = 1
    let (projection, middle) = Merge.panoramaShape(frames)
    let plan = Plan.covering(frames, projection: projection, middle: middle, focal: k.focal)
    var logs: [Double] = []
    for y in stride(from: plan.height / 4, to: plan.height * 3 / 4, by: 3) {
        for x in stride(from: plan.width / 8, to: plan.width * 7 / 8, by: 3) {
            // The merge's own picture is a pixel or two another size (its frames were adjusted): by its share of it.
            let (mx, my) = (x * out.result.width / plan.width, y * out.result.height / plan.height)
            guard let d = plan.direction(x, y) else { continue }
            let c = TestWorld.colour(d)
            let world = 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
            let rgb = try LinearDNGWriter.pixel(out.url, x: mx, y: my).map(Double.init)
            let seen = 0.2627 * rgb[0] + 0.6780 * rgb[1] + 0.0593 * rgb[2]
            guard world > 0.2, seen > 0 else { continue }
            logs.append(log(seen / world))
        }
    }
    let mean = logs.reduce(0, +) / Double(logs.count)
    // The middle half of the differences: lines and edges a pixel off are not the sensor's noise.
    let sorted = logs.map { abs($0 - mean) }.sorted()
    return sorted[sorted.count / 2]
}

@Test func aPackageWhoseBurstsWereKeptIsMergedFromThemWithLessNoise() throws {
    let (single, truth, k) = try package(burst: 1, sigma: 60)
    let (bursts, _, _) = try package(burst: 6, sigma: 60)
    defer { for d in [single, bursts] { try? FileManager.default.removeItem(at: d) } }
    let one = try Merge.panorama(single)
    let six = try Merge.panorama(bursts)
    print(six.notes.joined(separator: "\n"))
    #expect(six.notes.contains { $0.contains("3 directions merged from 18 of the sensor's frames") }, "\(six.notes)")
    let (a, b) = (try noise(one, truth: truth, camera: k), try noise(six, truth: truth, camera: k))
    // Six frames' light would be 0.41 of one's noise; what is measured also holds what is not noise (a line a
    // fraction of a pixel off), the same in both.
    #expect(b < a * 0.7, "noise \(b) from six frames a direction, \(a) from one")
}

@Test func aPanoramaLargerThanTheBudgetIsMergedFromMappedFilesToTheSamePicture() throws {
    let (dir, _, _) = try package(burst: 1, sigma: 0)
    defer { try? FileManager.default.removeItem(at: dir) }
    let inMemory = try Merge.panorama(dir)
    let kept = try Data(contentsOf: inMemory.url)
    let mapped = try Merge.panorama(dir, budget: 1000)
    #expect(mapped.notes.contains { $0.contains("mapped") })
    #expect(!inMemory.notes.contains { $0.contains("mapped") })
    #expect(mapped.result.width == inMemory.result.width && mapped.result.height == inMemory.result.height)
    // The same pixels: the notes in the file differ (they say where the frames were kept), the picture does not.
    for (x, y) in [(10, 10), (mapped.result.width / 2, mapped.result.height / 2), (mapped.result.width - 30, mapped.result.height / 3)] {
        let a = try LinearDNGWriter.pixel(mapped.url, x: x, y: y)
        let url = dir.appendingPathComponent("kept.dng")
        try kept.write(to: url)
        let b = try LinearDNGWriter.pixel(url, x: x, y: y)
        #expect(a == b, "(\(x), \(y)): \(a) mapped, \(b) in memory")
    }
}

@Test func aMergeWrittenSmallerThanItsFramesIsDrawnFromThemMadeSmaller() throws {
    let (dir, _, _) = try package(burst: 1, sigma: 0)
    defer { try? FileManager.default.removeItem(at: dir) }
    let full = try Merge.panorama(dir)
    let a = try LinearDNGWriter.pixel(full.url, x: full.result.width / 2, y: full.result.height / 2)
    // A sixth of the pixels (written over the first merge): the frames halved before they are drawn.
    let small = try Merge.panorama(dir, maxPixels: full.result.width * full.result.height / 6)
    #expect(small.result.width < full.result.width * 45 / 100)
    // The same place of the small one, within what a blur of a few pixels changes.
    let url = small.url
    let b = try LinearDNGWriter.pixel(url, x: small.result.width / 2, y: small.result.height / 2)
    let (la, lb) = (Double(a[1]) * pow(2, Double(full.result.baselineExposure)), Double(b[1]) * pow(2, Double(small.result.baselineExposure)))
    #expect(abs(log(la / lb)) < 0.5, "green \(la) at full size, \(lb) small")
}
