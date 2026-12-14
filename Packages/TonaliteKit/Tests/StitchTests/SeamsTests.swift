// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

@Test func theMaximumFlowIsTheCheapestCutOfEveryGraphTried() {
    // Random graphs of up to 10 nodes: the flow equals the cheapest of all 2^n cuts, and the cut found costs it.
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func random(_ n: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(n))
    }
    for trial in 0..<300 {
        let n = 2 + random(9)
        var g = MaxFlow(nodes: n)
        var source = [Int64](repeating: 0, count: n), sink = [Int64](repeating: 0, count: n)
        var edges: [(Int, Int, Int64, Int64)] = []
        for p in 0..<n {
            source[p] = Int64(random(3) == 0 ? 0 : random(20))
            sink[p] = Int64(random(3) == 0 ? 0 : random(20))
            g.setTerminals(p, source: source[p], sink: sink[p])
        }
        for _ in 0..<random(3 * n) {
            let a = random(n), b = random(n)
            guard a != b else { continue }
            let e = (a, b, Int64(random(15)), Int64(random(15)))
            edges.append(e)
            g.addEdge(e.0, e.1, e.2, e.3)
        }
        let flow = g.solve()
        func cost(_ inSource: (Int) -> Bool) -> Int64 {
            var c: Int64 = 0
            for p in 0..<n { c += inSource(p) ? sink[p] : source[p] }
            for (a, b, ab, ba) in edges {
                if inSource(a) && !inSource(b) { c += ab }
                if inSource(b) && !inSource(a) { c += ba }
            }
            return c
        }
        var best = Int64.max
        for mask in 0..<(1 << n) { best = min(best, cost { mask & (1 << $0) != 0 }) }
        #expect(flow == best, "graph \(trial): flow \(flow), cheapest cut \(best)")
        #expect(cost { g.onSourceSide($0) } == best, "graph \(trial): the cut found isn't the cheapest")
    }
}

@Test func aGridsCutGoesWhereItsSidesAgree() {
    // 40 × 20 cells: the left column tied to the source, the right to the sink; crossing costs 1 everywhere but a
    // cheap column at x = 27. The cut takes it.
    let w = 40, h = 20
    var g = MaxFlow(nodes: w * h)
    for y in 0..<h {
        g.setTerminals(y * w, source: 1_000_000, sink: 0)
        g.setTerminals(y * w + w - 1, source: 0, sink: 1_000_000)
        for x in 0..<w {
            if x + 1 < w { let c: Int64 = x == 27 ? 1 : 100; g.addEdge(y * w + x, y * w + x + 1, c, c) }
            if y + 1 < h { g.addEdge(y * w + x, (y + 1) * w + x, 100, 100) }
        }
    }
    #expect(g.solve() == Int64(h))
    for y in 0..<h {
        #expect(g.onSourceSide(y * w + 27) && !g.onSourceSide(y * w + 28))
    }
}

/// Two photos overlapping, a bright thing (a branch in the sun) moved between them: blended, it shows twice at half
/// strength (ghosts); with the seams, each place shows it wholly or not at all.
@Test func aThingThatMovedBetweenTwoPhotosIsNoGhostAcrossTheSeam() throws {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 0.3, pitch: 0.05), .camera(yaw: 0.3 - 25 * deg, pitch: 0.05)]
    var frames = (0..<2).map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240, exposure: 0.6)
        return Frame(name: "\(i)", lens: "test", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: truth[i], camera: k)
    }
    let clean = frames
    // The thing: where frame 0 sees it, at (250, 110); frame 1 sees it 20 pixels of frame 0 to the left.
    let seen = [frames[0].direction(250, 110), frames[0].direction(230, 110)]
    for i in 0..<2 {
        guard let p = frames[i].project(seen[i]) else { Issue.record("frame \(i) doesn't see it"); return }
        var rgb = frames[i].picture.rgb
        for y in Int(p.1) - 6...Int(p.1) + 6 {
            for x in Int(p.0) - 6...Int(p.0) + 6 { for c in 0..<3 { rgb[(y * 320 + x) * 3 + c] = Picture.code(4) } }
        }
        frames[i].picture = Picture(width: 320, height: 240, rgb: rgb)
        frames[i].levels = Luminance.levels(frames[i].picture)
    }
    let (projection, middle) = Merge.panoramaShape(frames)
    let plan = Plan.covering(frames, projection: projection, middle: middle, focal: k.focal)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seams-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let none = Photometric.none(2)
    let blended = dir.appendingPathComponent("blended.dng"), cut = dir.appendingPathComponent("cut.dng")
    let world = dir.appendingPathComponent("world.dng")
    let w = try Stitcher.render(clean, plan: plan, photometric: none, baselineExposure: 0, to: world)
    let b = try Stitcher.render(frames, plan: plan, photometric: none, baselineExposure: 0, to: blended)
    let seams = Seams.cut(frames, plan: plan, photometric: none, cells: 200_000)
    print(seams.notes)
    let c = try Stitcher.render(frames, plan: plan, photometric: none, baselineExposure: 0, to: cut, seams: seams)
    /// How much of the thing shows at a direction: 0 the world, 1 the thing.
    func strength(_ url: URL, _ result: Stitcher.Result, _ d: (Double, Double, Double)) throws -> Double {
        let q = plan.projection.place(plan.middle.apply(d))!
        let x = Int(q.0 * plan.focal + plan.origin.x), y = Int(q.1 * plan.focal + plan.origin.y)
        let v = try LinearDNGWriter.pixel(url, x: x, y: y)[1] * pow(2, result.baselineExposure)
        let bare = try LinearDNGWriter.pixel(world, x: x, y: y)[1] * pow(2, w.baselineExposure)
        return Double((v - bare) / (4 - bare))
    }
    let ghosts = try seen.map { try strength(blended, b, $0) }
    let cuts = try seen.map { try strength(cut, c, $0) }
    print("blended: \(ghosts), cut: \(cuts)")
    #expect(ghosts.allSatisfy { $0 > 0.15 && $0 < 0.85 }, "blending should show ghosts: \(ghosts)")
    #expect(cuts.allSatisfy { $0 < 0.1 || $0 > 0.9 }, "a ghost across the seam: \(cuts)")
}

@Test(arguments: [0, 1]) func whereTwoPhotosOverlapTheSharpOneIsTaken(blurred: Int) throws {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let truth = [Rotation.camera(yaw: 0.3, pitch: 0.05), .camera(yaw: 0.3 - 15 * deg, pitch: 0.05)]
    var frames = (0..<2).map { i in
        let f = TestWorld.frame(name: "main", rotation: truth[i], camera: k, width: 320, height: 240, exposure: 0.6)
        return Frame(name: "\(i)", lens: "test", picture: Picture.develop(ShotWriter.dng(f, orientation: 1, date: Date())),
                     rotation: truth[i], camera: k)
    }
    // One photo shaken: each pixel the mean of the nine it moved across, sideways.
    let source = frames[blurred].picture.rgb
    var rgb = source
    for y in 0..<240 {
        for x in 0..<320 {
            for c in 0..<3 {
                var sum: Float = 0
                for d in -4...4 { sum += Picture.value(source[(y * 320 + min(319, max(0, x + d))) * 3 + c]) }
                rgb[(y * 320 + x) * 3 + c] = Picture.code(sum / 9)
            }
        }
    }
    frames[blurred].picture = Picture(width: 320, height: 240, rgb: rgb)
    frames[blurred].levels = Luminance.levels(frames[blurred].picture)
    let (projection, middle) = Merge.panoramaShape(frames)
    let plan = Plan.covering(frames, projection: projection, middle: middle, focal: k.focal)
    let seams = Seams.cut(frames, plan: plan, photometric: Photometric.none(2), cells: 200_000)
    // Where both see well (a tenth in from either's edges), the sharp one's share.
    var sum = 0.0, count = 0.0
    for y in stride(from: 0, to: plan.height, by: 4) {
        for x in stride(from: 0, to: plan.width, by: 4) {
            guard let d = plan.direction(x, y) else { continue }
            let inside = frames.allSatisfy { f in
                guard let p = f.project(d) else { return false }
                return p.0 > 32 && p.0 < 288 && p.1 > 24 && p.1 < 216
            }
            guard inside else { continue }
            sum += Double(seams.share(1 - blurred, x: x, y: y)); count += 1
        }
    }
    #expect(count > 100)
    print("the sharp photo's share where both see: \(sum / count)")
    // Without the sharpness, about half (0.46 and 0.54 the two ways round); with it, about 0.8: the seam runs near
    // the sharp one's edge, a little inside where this measures, and a few flat places go either way.
    #expect(sum / count > 0.7)
}
