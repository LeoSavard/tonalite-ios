// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The test of tonality-editor's crates/merge/src/blend.rs, translated, and the phone's own of what it does in place.

import Foundation
import Testing
@testable import MultiFrame

private func noise(_ w: Int, _ h: Int, _ c: Int) -> Plane {
    var p = Plane(w: w, h: h, c: c)
    for k in p.data.indices { p.data[k] = Float((k * 7919) % 101) / 101 }
    return p
}

/// One frame with a full mask comes back exactly: the bands sum to what they were cut from.
@Test func aSingleFrameReconstructsExactly() {
    let (w, h) = (64, 32)
    let img = noise(w, h, 3)
    var mask = Plane(w: w, h: h, c: 1)
    for k in mask.data.indices { mask.data[k] = 1 }
    var bands = Bands(w: w, h: h, levels: 3, wrap: false)
    var filled = img
    bands.add(x0: 0, y0: 0, filled: &filled, mask: mask, wrap: false)
    let out = bands.finish()
    for (a, o) in zip(img.data, out.data) { #expect(abs(a - o) < 1e-5) }
}

/// REDUCE and EXPAND as Burt and Adelson define them, a pixel at a time, against the row-at-a-time ones.
@Test func reduceAndExpandAreBurtAndAdelsons() {
    let k5: [Float] = [0.0625, 0.25, 0.375, 0.25, 0.0625]
    for wrap in [false, true] {
        let p = noise(16, 12, 2)
        func at(_ x: Int, _ y: Int, _ ch: Int) -> Float {
            let xx = wrap ? ((x % p.w) + p.w) % p.w : min(max(x, 0), p.w - 1)
            return p.data[(min(max(y, 0), p.h - 1) * p.w + xx) * p.c + ch]
        }
        let r = Blend.reduce(p, wrap: wrap)
        #expect(r.w == 8 && r.h == 6 && r.c == 2)
        for y in 0..<r.h {
            for x in 0..<r.w {
                for ch in 0..<2 {
                    var want: Float = 0
                    for j in 0..<5 { for i in 0..<5 { want += k5[j] * k5[i] * at(2 * x + i - 2, 2 * y + j - 2, ch) } }
                    #expect(abs(r.data[(y * r.w + x) * 2 + ch] - want) < 1e-5)
                }
            }
        }
        // EXPAND: even places (m − 1, m, m + 1) / (1, 6, 1) / 8, odd ones the mean of m and m + 1.
        let e = Blend.expand(p, wrap: wrap)
        #expect(e.w == 32 && e.h == 24)
        func taps(_ v: Int) -> [(Int, Float)] {
            let m = v / 2
            let even: [(Int, Float)] = [(m - 1, 0.125), (m, 0.75), (m + 1, 0.125)]
            let odd: [(Int, Float)] = [(m, 0.5), (m + 1, 0.5)]
            return v % 2 == 0 ? even : odd
        }
        for y in 0..<e.h {
            for x in 0..<e.w {
                var want: Float = 0
                for (yy, wy) in taps(y) { for (xx, wx) in taps(x) { want += wy * wx * at(xx, yy, 1) } }
                #expect(abs(e.data[(y * e.w + x) * 2 + 1] - want) < 1e-5)
            }
        }
    }
}

/// Push–pull leaves what a frame sees as it is and fills the rest from around it, with nothing of the hole's own
/// values and no edge at its border.
@Test func whatAFrameDoesNotSeeIsFilledFromAround() {
    let (w, h) = (64, 64)
    var val = Plane(w: w, h: h, c: 3)
    var alpha = Plane(w: w, h: h, c: 1)
    for y in 0..<h {
        for x in 0..<w where !(20..<40).contains(x) || !(24..<44).contains(y) {
            // A smooth picture: a slope across.
            for c in 0..<3 { val.data[(y * w + x) * 3 + c] = 0.2 + 0.01 * Float(x) + 0.1 * Float(c) }
            alpha.data[y * w + x] = 1
        }
    }
    let seen = val
    Blend.fill(&val, alpha: alpha, levels: 4, wrap: false)
    for y in 0..<h {
        for x in 0..<w {
            let v = val.data[(y * w + x) * 3 + 1]
            if alpha.data[y * w + x] == 1 {
                #expect(v == seen.data[(y * w + x) * 3 + 1], "a seen pixel changed")
            } else {
                // Within what is around the hole: the slope from x = 19 to 40.
                #expect(v > 0.3 + 0.19 - 0.05 && v < 0.3 + 0.40 + 0.05, "(\(x), \(y)) filled with \(v)")
            }
        }
    }
}

/// Two frames, each seeing a little more than half, blend into the whole: each its own away from the join, and
/// across it the picture still (what a frame has there of its own; beyond, what was filled in weighs little).
@Test func twoHalvesBlendIntoTheWhole() {
    let (w, h) = (64, 32)
    let img = noise(w, h, 3)
    var bands = Bands(w: w, h: h, levels: 3, wrap: false)
    for left in [true, false] {
        var val = Plane(w: w, h: h, c: 3)
        var alpha = Plane(w: w, h: h, c: 1)
        for y in 0..<h {
            for x in (left ? 0..<40 : 24..<w) {
                for c in 0..<3 { val.data[(y * w + x) * 3 + c] = img.data[(y * w + x) * 3 + c] }
                alpha.data[y * w + x] = 1
            }
        }
        Blend.fill(&val, alpha: alpha, levels: 3, wrap: false)
        // Each frame's weight: all of it on its own side of the middle, where it sees.
        var mask = Plane(w: w, h: h, c: 1)
        for y in 0..<h { for x in 0..<w where (x < 32) == left { mask.data[y * w + x] = 1 } }
        bands.add(x0: 0, y0: 0, filled: &val, mask: mask, wrap: false)
    }
    let out = bands.finish()
    var worst: Float = 0
    for y in 0..<h {
        for x in 0..<w {
            for c in 0..<3 {
                let e = abs(out.data[(y * w + x) * 3 + c] - img.data[(y * w + x) * 3 + c])
                worst = max(worst, e)
                // Farther from the join than the coarsest band's weights reach, only its own frame counts.
                if x < 8 || x >= 56 { #expect(e < 1e-4, "(\(x), \(y)): \(e)") }
            }
        }
    }
    #expect(worst < 0.01, "the worst is \(worst) off")
}
