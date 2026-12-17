// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the merges' tests are made of: test cards, blurs and warps (those of tonality-editor's crates/merge tests,
// translated), and a linear DNG read back whole.

import Foundation
@testable import MultiFrame
@testable import Still

/// The tests' random numbers: xorshift, as the server's tests draw them.
struct Rng {
    var s: UInt64

    mutating func next() -> UInt64 {
        s ^= s << 13
        s ^= s >> 7
        s ^= s << 17
        return s
    }

    /// In (0, 1).
    mutating func u() -> Double { Double(next() % 1_000_000) / 1_000_000 + 5e-7 }

    /// A normal deviate (Box and Muller).
    mutating func n() -> Double {
        let a = u()
        return (-2 * log(a)).squareRoot() * cos(2 * Double.pi * u())
    }
}

/// A textured test card: random discs and bars of different light, so corners are many and distinct (the server's
/// `card` of align.rs). Linear values, one a pixel.
func card(_ w: Int, _ h: Int, seed: UInt64, count: Int = 400, radius: (Double, Double) = (3, 25)) -> [Float] {
    var rng = Rng(s: seed)
    func r() -> Double { Double(rng.next() % 10_000) / 10_000 }
    var lin = [Float](repeating: 0.05, count: w * h)
    for _ in 0..<count {
        let cx = r() * Double(w), cy = r() * Double(h), rad = radius.0 + r() * radius.1, v = 0.02 + r() * 0.9
        let square = r() < 0.5
        for y in Int(max(cy - rad, 0))..<max(Int(max(cy - rad, 0)), min(Int(cy + rad), h)) {
            for x in Int(max(cx - rad, 0))..<max(Int(max(cx - rad, 0)), min(Int(cx + rad), w)) {
                let (dx, dy) = (Double(x) - cx, Double(y) - cy)
                if square || dx * dx + dy * dy < rad * rad { lin[y * w + x] = Float(v) }
            }
        }
    }
    return lin
}

/// A Gaussian blur, separable, edges clamped (the server's `gauss` of focus.rs).
func gauss(_ src: [Float], _ w: Int, _ h: Int, sigma: Float) -> [Float] {
    if sigma < 0.3 { return src }
    let r = Int((3 * sigma).rounded(.up))
    let k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
    let s = k.reduce(0, +)
    func pass(_ src: [Float], horizontal: Bool) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum: Float = 0
                for (j, kv) in k.enumerated() {
                    let d = j - r
                    let xx = horizontal ? min(max(x + d, 0), w - 1) : x
                    let yy = horizontal ? y : min(max(y + d, 0), h - 1)
                    sum += kv * src[yy * w + xx]
                }
                out[y * w + x] = sum / s
            }
        }
        return out
    }
    return pass(pass(src, horizontal: true), horizontal: false)
}

/// Bilinear at (x, y) of a one-channel picture, the edges repeated.
func bilinear(_ img: [Float], _ w: Int, _ h: Int, _ x: Double, _ y: Double) -> Float {
    let xc = min(max(x, 0), Double(w - 1)), yc = min(max(y, 0), Double(h - 1))
    let x0 = min(Int(xc), w - 2), y0 = min(Int(yc), h - 2)
    let fx = Float(xc - Double(x0)), fy = Float(yc - Double(y0))
    let top = img[y0 * w + x0] * (1 - fx) + img[y0 * w + x0 + 1] * fx
    let bottom = img[(y0 + 1) * w + x0] * (1 - fx) + img[(y0 + 1) * w + x0 + 1] * fx
    return top * (1 - fy) + bottom * fy
}

/// A frame of `w × h` looking at a scene drawn `fine` times finer (`scene`, `w·fine × h·fine`): each pixel the
/// mean of the scene under it, the frame's pixel (x, y) lying at `view`(x, y) in a frame not moved. So a frame that
/// moved by less than a pixel is as sharp as one that did not.
func frame(of scene: [Float], fine: Int, w: Int, h: Int, view: Homography = .identity) -> [Float] {
    let (sw, sh) = (w * fine, h * fine)
    var out = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        for x in 0..<w {
            let p = view.apply(Double(x), Double(y))
            var sum: Float = 0
            // The pixel's parts: the scene's pixels under it, `fine` each way.
            for j in 0..<fine {
                for i in 0..<fine {
                    sum += bilinear(scene, sw, sh, p.x * Double(fine) + Double(i), p.y * Double(fine) + Double(j))
                }
            }
            out[y * w + x] = sum / Float(fine * fine)
        }
    }
    return out
}

/// One channel as three.
func grey3(_ v: [Float]) -> [Float] {
    var out = [Float](repeating: 0, count: v.count * 3)
    for (i, x) in v.enumerated() { (out[i * 3], out[i * 3 + 1], out[i * 3 + 2]) = (x, x, x) }
    return out
}

/// A linear DNG as `LinearDNGWriter` writes it, read back whole: its values (1.0 its white), its BaselineExposure
/// and its notes.
func readLinearDNG(_ url: URL) throws -> (w: Int, h: Int, rgb: [Float], baselineExposure: Float, notes: String) {
    let r = try TIFF.Reader(Data(contentsOf: url))
    let ifd0 = try r.directory(r.first)
    let w = Int(r.numbers(ifd0[256]).first ?? 0), h = Int(r.numbers(ifd0[257]).first ?? 0)
    let edge = Int(r.numbers(ifd0[322]).first ?? 0)
    let offsets = r.numbers(ifd0[324]).map { Int($0) }, counts = r.numbers(ifd0[325]).map { Int($0) }
    guard w > 0, h > 0, edge > 0 else { throw MosaicDNG.Failure.shape("not one of this writer's DNGs") }
    let across = (w + edge - 1) / edge
    var rgb = [Float](repeating: 0, count: w * h * 3)
    for (k, (at, count)) in zip(offsets, counts).enumerated() {
        guard let tile = FloatTiles.read(Array(r.data[(r.data.startIndex + at)..<(r.data.startIndex + at + count)]), edge: edge) else {
            throw MosaicDNG.Failure.shape("tile \(k) unreadable")
        }
        let (tx, ty) = (k % across * edge, k / across * edge)
        for y in 0..<edge where ty + y < h {
            for x in 0..<edge where tx + x < w {
                for c in 0..<3 { rgb[((ty + y) * w + tx + x) * 3 + c] = tile[(y * edge + x) * 3 + c] }
            }
        }
    }
    var notes = ""
    if let e = ifd0[270] {
        notes = String(decoding: r.data[(r.data.startIndex + e.at)..<(r.data.startIndex + e.at + max(e.count - 1, 0))], as: UTF8.self)
    }
    return (w, h, rgb, Float(r.numbers(ifd0[50730]).first ?? 0), notes)
}

/// A fresh folder for a test's files.
func scratch(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}
