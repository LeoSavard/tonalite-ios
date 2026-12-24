// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the brightness and colour fits read (docs/PANORAMA.md, "Exposure"): each frame's colours on a small picture,
// and the places two frames both see, with what each has there and how far that is to be believed: less, the darker
// it is. Plain Swift, tested on Linux.

import Foundation
import Still

/// A frame's colours, smaller: each pixel the mean of `scale` × `scale` of the picture's.
struct Colours: Sendable {
    let width: Int
    let height: Int
    /// Its pixels' size against the picture's: 1, or a power of two.
    let scale: Double
    /// Red, green and blue a pixel, row-major.
    let values: [Float]

    /// The picture halved until at most `largest` on the long side: for a frame of the phone's, each pixel the mean
    /// of 32 × 32, which two frames a few pixels apart still share, and whose noise is a thirtieth of a pixel's: what is
    /// thousands of times under white can still be compared.
    init(_ p: Picture, largest: Int = 200) {
        var f = 1
        while max(p.width, p.height) / f > largest { f *= 2 }
        let w = max(1, p.width / f), h = max(1, p.height / f)
        var v = [Float](repeating: 0, count: w * h * 3)
        let s = p.pixels, sw = p.width
        let k = 1 / Float(f * f)
        v.withUnsafeMutableBufferPointer { o in
            Parallel.each(h) { y in
                for x in 0..<w {
                    var sum: (Float, Float, Float) = (0, 0, 0)
                    for dy in 0..<f {
                        var i = ((y * f + dy) * sw + x * f) * 3
                        for _ in 0..<f {
                            sum.0 += Picture.value(s[i]); sum.1 += Picture.value(s[i + 1]); sum.2 += Picture.value(s[i + 2])
                            i += 3
                        }
                    }
                    let j = (y * w + x) * 3
                    o[j] = sum.0 * k; o[j + 1] = sum.1 * k; o[j + 2] = sum.2 * k
                }
            }
        }
        (width, height, scale, values) = (w, h, Double(f), v)
    }

    /// Bilinear at (x, y) in the picture's own pixels; nil outside.
    @inline(__always)
    func sample(_ px: Double, _ py: Double) -> (Float, Float, Float)? {
        let x = (px + 0.5) / scale - 0.5, y = (py + 0.5) / scale - 0.5
        guard width >= 2, height >= 2, x >= 0, y >= 0, x <= Double(width - 1), y <= Double(height - 1) else { return nil }
        let x0 = min(Int(x), width - 2), y0 = min(Int(y), height - 2)
        let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
        let i = (y0 * width + x0) * 3, j = i + width * 3
        @inline(__always) func c(_ k: Int) -> Float {
            let upper: Float = values[i + k] + (values[i + 3 + k] - values[i + k]) * fx
            let lower: Float = values[j + k] + (values[j + 3 + k] - values[j + k]) * fx
            return upper + (lower - upper) * fy
        }
        return (c(0), c(1), c(2))
    }
}

/// One place two frames both see: where it is in each (their own pixels), and what each has there.
struct Sight: Sendable {
    var a: Int
    var b: Int
    var pa: (Double, Double)
    var pb: (Double, Double)
    var va: (Float, Float, Float)
    var vb: (Float, Float, Float)

    /// What `a` and `b` have, of red (0), green (1), blue (2) or the luminance (3).
    @inline(__always)
    func pair(_ c: Int) -> (Double, Double) {
        @inline(__always) func value(_ v: (Float, Float, Float)) -> Double {
            let (r, g, b) = (Double(v.0), Double(v.1), Double(v.2))
            return switch c {
            case 0: r
            case 1: g
            case 2: b
            default: Double(Picture.luma.0) * r + Double(Picture.luma.1) * g + Double(Picture.luma.2) * b
            }
        }
        return (max(value(va), Self.least), max(value(vb), Self.least))
    }

    /// The log of what `a` has over what `b` has.
    @inline(__always)
    func apart(_ c: Int) -> Double {
        let (x, y) = pair(c)
        return Steady.log(x) - Steady.log(y)
    }

    /// How far the two's log is to be believed, up to 1: by half where the noise and what the sensor's black is off
    /// by are as large as what two frames of a brighter place differ by anyway. By the two together, never by each:
    /// a limit each must pass keeps, of the places near it, those where chance made both bright, and a frame known
    /// by such places alone is given a gain that is chance's (the owner's captures of 2026-12-24: 4 places in
    /// 700 passed, and frames of one exposure were given gains two stops apart: patches).
    @inline(__always)
    func weight(_ c: Int) -> Double {
        let (x, y) = pair(c)
        let level = x * y
        return level / (level + Self.faint * Self.faint)
    }

    /// The level of half belief, of white 1.
    static let faint = 8e-4
    /// The least a value is taken for: a log needs one.
    static let least = 1e-5
}

extension Photometric {
    /// Not near white in any of the three, where a value is no longer the light's.
    @inline(__always)
    static func usable(_ v: (Float, Float, Float)) -> Bool { max(v.0, v.1, v.2) < 0.8 }

    /// The places frames share: for every two frames, about `each` points over the first's small picture, kept where
    /// the second sees them too and there is light to tell anything by. In the frames' order, then row by row.
    static func sights(_ frames: [Frame], each: Int = 2500) -> [Sight] {
        let colours = frames.map { Colours($0.picture) }
        var out: [Sight] = []
        for i in frames.indices {
            for j in frames.indices where j > i {
                let a = frames[i], b = frames[j], ca = colours[i], cb = colours[j]
                let step = max(1, Int((Double(ca.width * ca.height) / Double(each)).squareRoot()))
                for y in stride(from: step / 2, to: ca.height, by: step) {
                    for x in stride(from: step / 2, to: ca.width, by: step) {
                        let px = (Double(x) + 0.5) * ca.scale - 0.5, py = (Double(y) + 0.5) * ca.scale - 0.5
                        guard let q = b.project(a.direction(px, py)), let vb = cb.sample(q.0, q.1) else { continue }
                        let k = (y * ca.width + x) * 3
                        let va = (ca.values[k], ca.values[k + 1], ca.values[k + 2])
                        guard usable(va), usable(vb) else { continue }
                        let sight = Sight(a: i, b: j, pa: (px, py), pb: q, va: va, vb: vb)
                        if sight.weight(3) > 0.004 { out.append(sight) }
                    }
                }
            }
        }
        return out
    }
}
