// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The test of tonality-editor's crates/merge/src/focus.rs, translated, and the phone's own of what it adds.

import Foundation
import Testing
@testable import MultiFrame

private func hash(_ seed: UInt64) -> UInt64 {
    var s = (seed &* 0x9E37_79B9_7F4A_7C15) | 1
    for _ in 0..<3 {
        s ^= s << 13
        s ^= s >> 7
        s ^= s << 17
    }
    return s
}

/// A sharp test card: random discs of random greys (the server's `card` of focus.rs).
func discs(_ w: Int, _ h: Int, count: UInt64 = 900) -> [Float] {
    var img = [Float](repeating: 0.2, count: w * h)
    for k in 0..<count {
        func r(_ j: UInt64) -> Double { Double(hash(k * 7 + j) % 10_000) / 10_000 }
        let cx = r(1) * Double(w), cy = r(2) * Double(h), rad = 2 + 10 * r(3), v = 0.02 + 0.9 * r(4)
        let (y0, x0) = (Int(max(cy - rad, 0)), Int(max(cx - rad, 0)))
        for y in y0..<max(y0, min(Int(cy + rad), h)) {
            for x in x0..<max(x0, min(Int(cx + rad), w)) {
                let (dx, dy) = (Double(x) - cx, Double(y) - cy)
                if dx * dx + dy * dy < rad * rad { img[y * w + x] = Float(v) }
            }
        }
    }
    return img
}

/// A scene whose depth runs left to right, with a near square in it, shot at five focus distances (blur growing
/// with the distance from each): the stack is far nearer the sharp scene than any frame.
@Test func aStackIsSharperThanAnyFrame() {
    let (w, h) = (256, 160)
    let sharp = discs(w, h)
    func depth(_ x: Int, _ y: Int) -> Float { (100..<150).contains(x) && (50..<110).contains(y) ? 0.1 : Float(x) / Float(w - 1) }
    let blurred = [Float(0), 1, 2, 3, 4, 5].map { gauss(sharp, w, h, sigma: $0) }
    let n = 5
    let frames: [[Float]] = (0..<n).map { i in
        let focus = Float(i) / Float(n - 1)
        return (0..<(w * h)).map { k in
            let sigma = min(8 * abs(depth(k % w, k / w) - focus), 4.99)
            let lo = Int(sigma)
            let t = sigma - Float(lo)
            return blurred[lo][k] * (1 - t) + blurred[lo + 1][k] * t
        }
    }
    let levels = 4
    var focus = Focus(w: w, h: h)
    let planes = frames.map { Focus.warp(grey3($0), w: w, h: h, fromRef: .identity, ow: w, oh: h) }
    for (i, (v, a)) in planes.enumerated() { focus.add(i, measure: Focus.measure(v, step: 1), alpha: a) }
    let d = focus.depth(levels: levels)
    // The depth map finds the ramp and the square.
    func at(_ x: Int, _ y: Int) -> Float { d[y * w + x] }
    #expect(abs(at(125, 80) - 0.4) < 0.6, "square \(at(125, 80))")
    #expect(at(20, 20) < 1 && at(235, 20) > 3, "ramp \(at(20, 20)) … \(at(235, 20))")
    var bands = Bands(w: w, h: h, levels: levels, wrap: false)
    for i in 0..<n {
        var (v, a) = planes[i]
        let m = Focus.weights(d, i, alpha: a)
        Blend.fill(&v, alpha: a, levels: levels, wrap: false)
        bands.add(x0: 0, y0: 0, filled: &v, mask: m, wrap: false)
    }
    let out = bands.finish()
    func err(_ img: (Int) -> Float) -> Double {
        var (e, c) = (0.0, 0)
        for y in 8..<(h - 8) {
            for x in 8..<(w - 8) {
                e += Double(abs(img(y * w + x) - sharp[y * w + x]))
                c += 1
            }
        }
        return e / Double(c)
    }
    let stacked = err { out.data[$0 * 3 + 1] }
    let bestFrame = frames.map { f in err { f[$0] } }.min()!
    // What a stack can reach: at each pixel, the frame focused nearest it.
    let oracle = err { k in frames[Int((depth(k % w, k / w) * Float(n - 1)).rounded())][k] }
    print(String(format: "mean error: stack %.4f, nearest-focus oracle %.4f, best single frame %.4f", stacked, oracle, bestFrame))
    #expect(stacked < 1.3 * oracle, "stack \(stacked), oracle \(oracle)")
    // Neighbouring frames differ in focus only: their coarse pictures agree. A moved scene doesn't.
    func grey(_ f: [Float]) -> Grey { Grey.logLuminance(w: w, h: h, linear: f) }
    let still = Focus.coarseDifference(grey(frames[1]), grey(frames[2]), .identity)
    let shifted = (0..<(w * h)).map { frames[0][($0 + 60) % (w * h)] }
    let moved = Focus.coarseDifference(grey(frames[0]), grey(shifted), .identity)
    print(String(format: "coarse difference: refocused %.3f, moved %.3f stops", still, moved))
    #expect(still < Focus.moved && moved > Focus.moved, "\(still) \(moved)")
    #expect(stacked < 0.35 * bestFrame, "stack \(stacked), best frame \(bestFrame)")
    // Exposed two thirds of a stop apart, refocused frames still agree once the exposure is taken out.
    let brighter = frames[2].map { $0 * 1.6 }
    #expect(Focus.coarseDifference(grey(frames[1]), grey(brighter), .identity) > Focus.moved)
    #expect(Focus.coarseDifference(grey(frames[1]), grey(brighter), .identity, offset: -log2(1.6)) < Focus.moved)
}

/// The measure from a frame's log luminance alone is the one from its three channels.
@Test func theMeasureFromLogLuminanceIsTheSame() {
    let (w, h) = (96, 64)
    let img = discs(w, h, count: 120)
    let (val, _) = Focus.warp(grey3(img), w: w, h: h, fromRef: .identity, ow: w, oh: h)
    for step in [1, 2] {
        let whole = Focus.measure(val, step: step)
        var lum = img.map { log2(max($0, 1e-4)) }
        let lean = Focus.measure(logLuminance: &lum, w: w, h: h, step: step)
        for k in 0..<(w * h) { #expect(abs(whole[k] - lean[k]) <= 1e-5 * max(1, abs(whole[k]))) }
        // And it is the box mean of the squared modified Laplacian, taken a pixel at a time.
        let l = img.map { log2(max($0, 1e-4)) }
        func at(_ x: Int, _ y: Int) -> Float { l[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)] }
        func ml(_ x: Int, _ y: Int) -> Float {
            let (xx, yy) = (min(max(x, 0), w - 1), min(max(y, 0), h - 1))
            let m = abs(2 * at(xx, yy) - at(xx - step, yy) - at(xx + step, yy)) + abs(2 * at(xx, yy) - at(xx, yy - step) - at(xx, yy + step))
            return m * m
        }
        let r = 4 * step
        for (x, y) in [(0, 0), (40, 30), (95, 63), (3, 60)] {
            var sum: Float = 0
            for dy in -r...r { for dx in -r...r { sum += ml(x + dx, y + dy) } }
            let want = sum / Float((2 * r + 1) * (2 * r + 1))
            #expect(abs(whole[y * w + x] - want) < 1e-3 * max(1, want), "(\(x), \(y)): \(whole[y * w + x]) against \(want)")
        }
    }
}

/// The largest rectangle every frame saw, in whole blocks.
@Test func theLargestRectangleSeenIsFound() {
    let (w, h) = (80, 64)
    var seen = [Bool](repeating: true, count: w * h)
    // A band unseen down the left, a corner unseen at the top right.
    for y in 0..<h { for x in 0..<11 { seen[y * w + x] = false } }
    for y in 0..<20 { for x in 60..<w { seen[y * w + x] = false } }
    let r = Focus.largestRectangle(seen, w: w, h: h, block: 8)
    // Either the full height to x = 56 (40 × 64) or under the corner to the edge (64 × 40): the same area; the
    // first found is kept.
    #expect((r.x1 - r.x0) * (r.y1 - r.y0) == 2560 && r.x0 == 16, "\(r)")
    for y in r.y0..<r.y1 { for x in r.x0..<r.x1 { #expect(seen[y * w + x]) } }
    #expect(Focus.largestRectangle([Bool](repeating: false, count: w * h), w: w, h: h, block: 8) == (0, 0, 0, 0))
    #expect(Focus.largestRectangle([Bool](repeating: true, count: w * h), w: w, h: h, block: 8) == (0, 0, 80, 64))
}
