// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A frame of the phone's own as the merges of one view read it (docs/MERGES.md, "From the sensels"): first as any
// photo, demosaicked by the editor's own ingest, then sensel by sensel (Refine.swift). In the camera's own red, green
// and blue, the sensor's white at 1, as the sensor lies: the matrix and the turn are applied to the merge. Plain
// Swift, tested on Linux.

import Foundation
import RawDecode
import Still

/// A frame as the sensor gave it: one value a sensel, its colour by its place.
struct Mosaic: Sendable {
    let w: Int
    let h: Int
    let sensels: [UInt16]
    let black: Float
    /// What brings a level above black to the sensor's white at 1.
    let unit: Float
    /// The colour (0 red, 1 green, 2 blue) of each of the first 2 × 2 sensels.
    let colours: (Int, Int, Int, Int)
    /// The level from which a sensel is saturated.
    let clip: UInt16
    /// The ISO it was taken at, which its noise goes with.
    let iso: Double

    init(_ d: MosaicDNG, clip: Float, iso: Double) {
        self.iso = iso
        (w, h, sensels, black) = (d.width, d.height, d.sensels, d.black)
        unit = 1 / max(d.white - d.black, 1)
        colours = (Int(d.pattern[0]), Int(d.pattern[1]), Int(d.pattern[2]), Int(d.pattern[3]))
        self.clip = UInt16(min(65535, max(0, d.black + clip * (d.white - d.black))))
    }

    /// How much the plainest places of each brightness vary, the sensor's white at 1: in each tile, how far a sensel
    /// is from the mean of the two of its colour beside it; of the tiles of one brightness, the plainest.
    func plain() -> [(x: Double, v: Double)] {
        let tile = 16, across = w / tile, down = h / tile
        guard across > 0, down > 0 else { return [] }
        var level = [Float](repeating: 0, count: across * down), spread = level
        sensels.withUnsafeBufferPointer { s in level.withUnsafeMutableBufferPointer { level in spread.withUnsafeMutableBufferPointer { spread in
            Parallel.each(down) { j in
                for i in 0..<across {
                    var (sum, sq, n, most): (Float, Float, Float, UInt16) = (0, 0, 0, 0)
                    for y in (j * tile)..<((j + 1) * tile) {
                        for x in (i * tile + 2)..<((i + 1) * tile - 2) {
                            let k = y * w + x, d = Float(s[k]) - 0.5 * (Float(s[k - 2]) + Float(s[k + 2]))
                            sum += Float(s[k]); sq += d * d; n += 1; most = max(most, s[k])
                        }
                    }
                    level[j * across + i] = most < clip ? max(sum / n - black, 0) * unit : -1
                    spread[j * across + i] = sq / n / 1.5 * unit * unit
                }
            }
        } } }
        var bins = [[(l: Float, v: Float)]](repeating: [], count: 24)
        for k in level.indices where level[k] > 0 && level[k] < 0.6 { bins[min(23, max(0, Int(24 + 2 * log2(level[k]))))].append((level[k], spread[k])) }
        var points: [(x: Double, v: Double)] = []
        for b in bins where b.count >= 40 {
            // The plainest of many tiles read a little under the noise they all have, by this much.
            let some = b.sorted { $0.v < $1.v }.prefix(max(b.count / 25, 2)), mid = some[some.count / 2]
            points.append((Double(some.reduce(0) { $0 + $1.l }) / Double(some.count), Double(mid.v) / 0.75))
        }
        return points
    }

    /// The sensor's noise at ISO 1, σ² = gain · v + read with its white at 1, from what its frames' plainest places
    /// vary by. An ISO is a gain: photons' part of the variance goes with it, the read-out's with its square.
    /// Texture only ever adds to it, so the noise is the highest straight line that passes under the points.
    static func noise(_ plain: [(iso: Double, points: [(x: Double, v: Double)])]) -> (gain: Double, read: Double)? {
        let points = plain.flatMap { f in f.points.map { (x: $0.x / f.iso, v: $0.v / (f.iso * f.iso)) } }
        guard let least = points.map(\.v).min() else { return nil }
        let floor = least / 16
        var best = (gain: 0.0, read: floor), highest = -Double.infinity
        func consider(_ a: Double, _ b: Double) {
            guard a >= 0, b >= floor, points.allSatisfy({ $0.v >= 0.8 * (a * $0.x + b) }) else { return }
            let height = points.reduce(0) { $0 + log(a * $1.x + b) }
            if height > highest { (best, highest) = ((a, b), height) }
        }
        for p in points {
            consider(0, p.v)
            consider((p.v - floor) / p.x, floor)
            for q in points where q.x > p.x * 1.4 { let a = (q.v - p.v) / (q.x - p.x); consider(a, p.v - a * p.x) }
        }
        return best
    }
}

extension Photo {
    /// A mosaic's ingest: camera-native linear RGB, 1 at the sensor's white, for the mosaic on its phase
    /// (`Ingest.demosaic`, or the same on the GPU: RawIngest's MosaicIngest).
    public typealias Ingester = @Sendable (RawMosaic, _ wb: [Float], _ clip: Float) throws -> LinearPicture

    /// One of the phone's own frames, from its sensels, in the camera's own red, green and blue, the sensor's white at
    /// 1, as the sensor lies. `iso`: what it was taken at. `clip`: the share of white its sensels are clipped from.
    /// `ingest`: the ingest to use (the app's, on the GPU); nil, `Ingest.demosaic`. `sensor` reads it, as often as asked.
    public init(name: String, light: Double?, iso: Double = 100, clip: Float = 0.985, ingest: Ingester? = nil, sensor: @escaping () throws -> MosaicDNG) {
        self.init(name: name, light: light, white: 1, nearWhite: HDR.nearWhite, size: { edge in
            let d = try sensor()
            let f = Photo.step(max(d.width, d.height), edge)
            return (d.width / f, d.height / f)
        }, read: { edge, begin, band in
            let d = try sensor()
            let f = Photo.step(max(d.width, d.height), edge)
            f == 1 ? try Photo.whole(d, clip: clip, ingest: ingest, begin, band) : Photo.blocks(d, by: f, clip: clip, begin, band)
        })
        mosaic = { Mosaic(try sensor(), clip: clip, iso: iso) }
    }

    /// By what power of two a side of `long` is divided to be at most `edge`.
    static func step(_ long: Int, _ edge: Int) -> Int {
        var f = 1
        while long / f > edge { f *= 2 }
        return f
    }

    /// All of it, through the ingest.
    private static func whole(_ d: MosaicDNG, clip: Float, ingest: Ingester?, _ begin: (Int, Int) -> Void,
                              _ band: (Int, Int, UnsafeRawBufferPointer) -> Void) throws {
        let raw = RawMosaic(width: d.width, height: d.height, data: d.sensels, black: [d.black, d.black, d.black, d.black],
                            white: d.white, pattern: RawMosaic.bayerPattern(d.pattern), period: 2)
        let phase = try Ingest.phase(width: d.width, height: d.height, pattern: raw.pattern, period: 2)
        let p = try (ingest ?? { try Ingest.demosaic($0, wb: $1, clip: $2) })(raw, [1, 1, 1], clip)
        let (w, h) = (d.width, d.height)
        begin(w, h)
        var rows = [UInt16](repeating: 0, count: w * 4 * 64)
        p.data.withUnsafeBufferPointer { s in
            for y in stride(from: 0, to: h, by: 64) {
                let n = min(64, h - y)
                rows.withUnsafeMutableBufferPointer { o in
                    Parallel.each(n) { r in
                        let sy = min(max(y + r - phase.y, 0), p.height - 1)
                        for x in 0..<w {
                            let i = (sy * p.width + min(max(x - phase.x, 0), p.width - 1)) * 4, j = (r * w + x) * 4
                            o[j] = Half.bits(s[i]); o[j + 1] = Half.bits(s[i + 1]); o[j + 2] = Half.bits(s[i + 2])
                            o[j + 3] = s[i + 3] > 0 ? 0 : 0x3C00
                        }
                    }
                }
                rows.withUnsafeBytes { band(y, n, UnsafeRawBufferPointer(rebasing: $0[0..<(w * 8 * n)])) }
            }
        }
    }

    /// Each `f` × `f` sensels' means, colour by colour.
    private static func blocks(_ d: MosaicDNG, by f: Int, clip: Float, _ begin: (Int, Int) -> Void,
                               _ band: (Int, Int, UnsafeRawBufferPointer) -> Void) {
        let (w, h) = (d.width / f, d.height / f), k = 1 / max(d.white - d.black, 1)
        begin(w, h)
        var out = [UInt16](repeating: 0, count: w * h * 4)
        let pattern = d.pattern.map(Int.init), level = d.black + clip * (d.white - d.black)
        d.sensels.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                Parallel.each(h) { y in
                    for x in 0..<w {
                        var sum: (Float, Float, Float) = (0, 0, 0), n: (Float, Float, Float) = (0, 0, 0), clipped = false
                        for v in 0..<f { for u in 0..<f {
                            let raw = Float(s[(y * f + v) * d.width + x * f + u])
                            if raw >= level { clipped = true }
                            let c = pattern[(v & 1) * 2 + (u & 1)], l = raw - d.black
                            if c == 0 { sum.0 += l; n.0 += 1 } else if c == 1 { sum.1 += l; n.1 += 1 } else { sum.2 += l; n.2 += 1 }
                        } }
                        let j = (y * w + x) * 4
                        o[j] = Half.bits(sum.0 / n.0 * k); o[j + 1] = Half.bits(sum.1 / n.1 * k); o[j + 2] = Half.bits(sum.2 / n.2 * k)
                        o[j + 3] = clipped ? 0 : 0x3C00
                    }
                }
            }
        }
        out.withUnsafeBytes { band(0, h, $0) }
    }
}
