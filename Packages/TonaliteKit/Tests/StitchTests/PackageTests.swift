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

/// How far the merge's luminance is from the mean of its neighbours two pixels to each side, over its middle: the
/// median of their logs' difference. The sensor's noise and what the world itself does over two pixels, the same
/// world in every merge of it. (Measured against the world itself before: a merge a row larger or smaller than
/// another, as its frames were adjusted, is a pixel off the world somewhere, and that was most of what it measured.)
private func noise(_ out: Merge.Outcome) throws -> Double {
    func light(_ x: Int, _ y: Int) throws -> Double? {
        let rgb = try LinearDNGWriter.pixel(out.url, x: x, y: y).map(Double.init)
        let v = 0.2627 * rgb[0] + 0.6780 * rgb[1] + 0.0593 * rgb[2]
        return v > 0 ? log(v) : nil
    }
    var apart: [Double] = []
    for y in stride(from: out.result.height / 4, to: out.result.height * 3 / 4, by: 3) {
        for x in stride(from: out.result.width / 8, to: out.result.width * 7 / 8, by: 3) {
            guard let here = try light(x, y), let left = try light(x - 2, y), let right = try light(x + 2, y) else { continue }
            apart.append(abs(here - (left + right) / 2))
        }
    }
    apart.sort()
    return apart.isEmpty ? 0 : apart[apart.count / 2]
}

@Test func aPackageWhoseBurstsWereKeptIsMergedFromThemWithLessNoise() throws {
    let (single, _, _) = try package(burst: 1, sigma: 60)
    let (bursts, _, _) = try package(burst: 6, sigma: 60)
    let (clean, _, _) = try package(burst: 1, sigma: 0)
    defer { for d in [single, bursts, clean] { try? FileManager.default.removeItem(at: d) } }
    let one = try Merge.panorama(single)
    let six = try Merge.panorama(bursts)
    print(six.notes.joined(separator: "\n"))
    #expect(six.notes.contains { $0.contains("3 directions merged from 18 of the sensor's frames") }, "\(six.notes)")
    // What is measured also holds what is not noise (the world's own texture), the same with no noise at all:
    // measured so, and taken out as things that add in squares do.
    let (a, b, still) = (try noise(one), try noise(six), try noise(try Merge.panorama(clean)))
    let (alone, together) = (max(0, a * a - still * still).squareRoot(), max(0, b * b - still * still).squareRoot())
    #expect(a > still * 2, "the noise added shows too little to measure: \(a) with it, \(still) without")
    // Six frames' light is 0.41 of one's noise, and five's (what the merge kept of them) 0.45.
    #expect(together < alone * 0.6, "noise \(together) from six frames a direction, \(alone) from one (\(b) and \(a) with the world's own, \(still))")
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
    // Drawn whole, its frames have nothing more to give a server.
    #expect(try #require(Merge.Decided.read(dir)).larger == nil)
    // A sixth of the pixels (written over the first merge): the frames halved before they are drawn.
    let small = try Merge.panorama(dir, maxPixels: full.result.width * full.result.height / 6)
    #expect(small.result.width < full.result.width * 45 / 100)
    // What it decided says how many times larger its frames allow: √6 a side.
    var decided = try #require(Merge.Decided.read(dir))
    let times = try #require(decided.larger)
    #expect(abs(times - 6.0.squareRoot()) < 0.02, "\(times)")
    decided.method = "Tonalité stitch 0"
    #expect(decided.larger == nil, "another method's is decided again by the server: there is no larger of it")
    // The same place of the small one, within what a blur of a few pixels changes.
    let url = small.url
    let b = try LinearDNGWriter.pixel(url, x: small.result.width / 2, y: small.result.height / 2)
    let (la, lb) = (Double(a[1]) * pow(2, Double(full.result.baselineExposure)), Double(b[1]) * pow(2, Double(small.result.baselineExposure)))
    #expect(abs(log(la / lb)) < 0.5, "green \(la) at full size, \(lb) small")
}
