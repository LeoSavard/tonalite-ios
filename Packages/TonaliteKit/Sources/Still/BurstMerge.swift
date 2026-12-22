// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Several of the sensor's frames of one exposure into one, still a mosaic (docs/PANORAMA.md, "Each direction's frames"):
// the noise of one frame over the square root of their number where nothing moved, and the sharpest frame alone where
// something did. It works on the sensor's own values, before any demosaic, white balance or tone curve: the merged
// frame is developed exactly as a single frame is, and its noise is still the sensor's (lower), so frames merged
// this way blend with each other as single frames do. Plain Swift, tested on Linux; the server has the same merge
// (tonality-editor, crates/merge/src/burst.rs).
//
// Written from the papers, nothing ported:
//
// - Hasinoff, Sharlet, Geiss, Adams, Barron, Kainz, Chen and Levoy, "Burst photography for high dynamic range and
//   low-light imaging on mobile cameras", SIGGRAPH Asia 2016 (HDR+), §4: the sharpest frame is the reference; each
//   other frame is aligned to it tile by tile, coarse to fine, on a grey picture of half the mosaic's size (each 2 × 2
//   block's mean), so that a tile moves by whole blocks and every sensel stays on its own colour; each finer tile starts
//   from the best of three coarser tiles' moves. As read with Monod, Delon and Veit, "An analysis and implementation of
//   the HDR+ burst denoising method", IPOL 2021, which gives the pyramid's sizes (factors 2, 4, 4; tiles of 16, 16, 16
//   and 8; a search of ±1 on the finest level by absolute differences, ±4 by squares on the others) and the
//   raised-cosine window that joins half-overlapped tiles.
// - Wronski, Garcia-Dorado, Ernst, Kelly, Krainin, Liang, Levoy and Milanfar, "Handheld multi-frame
//   super-resolution", SIGGRAPH 2019, §5.2: the merge itself, in place of HDR+'s Wiener filter of each tile's Fourier
//   transform. How much a frame counts at a place is decided there: its local difference from the reference (a 3 × 3
//   mean on the grey picture) against what the sensor's noise alone would give, 1 where they agree, 0 where they do
//   not, with the least of the 5 × 5 around. Where nothing moved a frame counts fully (the Wiener filter never quite
//   lets it), and where something moved it does not count at all (the Wiener filter leaves a faint ghost).
// - The noise: a sensel's variance is a · x + b at level x above black (photons, then the read-out), as DNG's
//   NoiseProfile writes it. The phone's frames carry none, so it is measured from the burst: the differences between
//   the reference and each aligned frame, by brightness, their lower quartile (what moved or was misaligned is in the
//   upper part).
//
// A frame is moved by whole 2 × 2 blocks only, never resampled: an edge that falls between is left to the reference
// (the difference there is more than noise), and stays as sharp as one frame has it.

import Foundation

public enum BurstMerge {
    /// The sensor's noise: a sensel's variance is `a` · x + `b`, x its level above black, in the sensor's levels.
    public struct Noise: Sendable, Equatable {
        public var a: Double
        public var b: Double

        public init(a: Double, b: Double) { (self.a, self.b) = (a, b) }
    }

    public struct Result: Sendable {
        public let width: Int
        public let height: Int
        /// The merged mosaic, `BurstMerge.levels` times the sensor's levels (as Stack's long exposures are): the bits
        /// under the sensor's own are what the merge adds.
        public var sensels: [UInt16]
        /// The frame the others were brought to.
        public var reference: Int
        /// The frames' worth of light held, on average over the picture: the count of frames where nothing moved.
        public var effective: Double
        public var noise: Noise
        /// Where each frame's picture is against the reference's, sensels across and down (its tiles' middle move: what
        /// the reference has at (x, y) the frame has at (x, y) + its move), and the share of it that was merged (1 for
        /// the reference).
        public var moved: [(x: Int, y: Int)]
        public var merged: [Double]
    }

    public static let levels: Float = 16

    /// A picture of one value a pixel.
    struct Plane {
        let w: Int, h: Int
        var v: [Float]
    }

    /// Each tile's move, for tiles of `tile` pixels at `xs` × `ys`.
    struct Grid {
        var xs: [Int], ys: [Int]
        var tile: Int
        var dx: [Int32], dy: [Int32]
    }

    // MARK: The merge

    /// Merges `frames` (each `width` × `height` sensels of one exposure, `black` and `white` the sensor's levels).
    /// `reference`: the frame to keep where the others disagree; nil, the sharpest. `noise`: the sensor's, when it is
    /// known; nil, measured from the frames.
    public static func merge(_ frames: [[UInt16]], width: Int, height: Int, black: Float, white: Float,
                             reference: Int? = nil, noise known: Noise? = nil) -> Result {
        precondition(!frames.isEmpty && width >= 2 && height >= 2 && width % 2 == 0 && height % 2 == 0, "a mosaic of whole blocks")
        precondition(frames.allSatisfy { $0.count == width * height }, "frames of \(width) × \(height)")
        let count = frames.count
        guard count > 1 else {
            let only = frames[0].map { UInt16(min(65535, Float($0) * levels)) }
            return Result(width: width, height: height, sensels: only, reference: 0, effective: 1,
                          noise: known ?? Noise(a: 0, b: 0.1), moved: [(0, 0)], merged: [1])
        }
        let clip = white - max(2, (white - black) * 0.01)
        let greys = frames.map { grey($0, width: width, height: height, black: black, clip: clip) }
        let ref = reference.map { min(max($0, 0), count - 1) }
            ?? greys.indices.max { sharpness(greys[$0].plane) < sharpness(greys[$1].plane) }!
        let gw = width / 2, gh = height / 2

        // Each other frame's tiles, placed against the reference: coarse to fine.
        func pyramid(_ g: Plane) -> [Plane] {
            var out = [g]
            for f in [2, 4, 4] {
                let next = reduced(out.last!, by: f)
                guard min(next.w, next.h) >= 8 else { break }
                out.append(next)
            }
            return out
        }
        let refPyramid = pyramid(greys[ref].plane)
        var grids = [Grid?](repeating: nil, count: count)
        var gains = [Float](repeating: 1, count: count)
        let refLight = light(greys[ref].plane)
        for z in 0..<count where z != ref {
            let altPyramid = pyramid(greys[z].plane)
            var coarse: (grid: Grid, factor: Int)?
            for level in stride(from: refPyramid.count - 1, through: 0, by: -1) {
                let (tile, step, search, squared) = level == 0 ? (16, 8, 1, false) : level == 3 ? (8, 8, 4, true) : (16, 16, 4, true)
                let grid = align(refPyramid[level], altPyramid[level], tile: tile, step: step, search: search,
                                 squared: squared, from: coarse)
                coarse = (grid, level == 1 ? 2 : 4)
            }
            grids[z] = coarse!.grid
            // A frame a little brighter or darker overall (a lamp's flicker) is brought to the reference's light.
            let own = light(greys[z].plane)
            gains[z] = own > 1e-3 && refLight > 1e-3 ? Float(min(1.25, max(0.8, refLight / own))) : 1
        }
        let others = (0..<count).filter { $0 != ref }
        let noise = known ?? estimate(ref: greys[ref].plane, others: others.map { (greys[$0].plane, grids[$0]!, gains[$0]) },
                                      range: white - black)

        // The merge, tile by tile: half-overlapped, joined by a raised-cosine window.
        let xs = grids[others[0]]!.xs, ys = grids[others[0]]!.ys
        let tw = min(16, gw), th = min(16, gh)
        let refMean = box3(greys[ref].plane)
        var num = [Float](repeating: 0, count: width * height), den = [Float](repeating: 0, count: width * height)
        var held = [Double](repeating: 0, count: ys.count), weighed = [Double](repeating: 0, count: ys.count)
        var share = [Double](repeating: 0, count: ys.count * count)
        func window(_ n: Int) -> [Float] { (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * (Double($0) + 0.5) / Double(n))) } }
        let winX = window(2 * tw), winY = window(2 * th)
        let (a, b) = (Float(noise.a), Float(max(noise.b, 1e-4)))
        let refFlags = greys[ref].clipped
        // Rows of tiles that share no sensel are merged at once: every other row, then the rows between, then a last
        // row that was moved up to end at the picture's edge.
        var groups: [[Int]] = [[], [], []]
        for j in ys.indices {
            let regular = ys[j] % 8 == 0 && (j == 0 || ys[j] - ys[j - 1] == 8)
            groups[regular ? j % 2 : 2].append(j)
        }
        frames[ref].withUnsafeBufferPointer { refS in
          refMean.v.withUnsafeBufferPointer { mean in
            greys[ref].plane.v.withUnsafeBufferPointer { gref in
              num.withUnsafeMutableBufferPointer { num in
                den.withUnsafeMutableBufferPointer { den in
                  held.withUnsafeMutableBufferPointer { held in
                    weighed.withUnsafeMutableBufferPointer { weighed in
                      share.withUnsafeMutableBufferPointer { share in
                        for group in groups {
                            Parallel.each(group.count) { g in
                                let j = group[g]
                                let gy0 = ys[j]
                                let dw = tw + 6, dh = th + 6, mw = tw + 4, mh = th + 4
                                // The reference around the tile, each of the block's four sensels on its own, and
                                // the noise of a 3 × 3 mean of differences there: twice a sensel's variance over 9.
                                var refV = [Float](repeating: 0, count: 4 * dw * dh)
                                var variance = [Float](repeating: 0, count: 4 * mw * mh)
                                var diff = [Float](repeating: 0, count: 4 * dw * dh)
                                var raw = [Float](repeating: 0, count: mw * mh)
                                var rows = [Float](repeating: 0, count: tw * mh)
                                var sumV = [Float](repeating: 0, count: 4 * tw * th), sumW = [Float](repeating: 0, count: 4 * tw * th)
                                for i in xs.indices {
                                    let gx0 = xs[i]
                                    for k in 0..<(4 * tw * th) { sumV[k] = 0; sumW[k] = 0 }
                                    for yy in 0..<dh {
                                        let gy = min(max(gy0 - 3 + yy, 0), gh - 1)
                                        for xx in 0..<dw {
                                            let gx = min(max(gx0 - 3 + xx, 0), gw - 1)
                                            let at = 2 * gy * width + 2 * gx, o = 4 * (yy * dw + xx)
                                            refV[o] = Float(refS[at]) - black
                                            refV[o + 1] = Float(refS[at + 1]) - black
                                            refV[o + 2] = Float(refS[at + width]) - black
                                            refV[o + 3] = Float(refS[at + width + 1]) - black
                                        }
                                    }
                                    for yy in 0..<mh {
                                        for xx in 0..<mw {
                                            for k in 0..<4 {
                                                var m: Float = 0
                                                for v in 0..<3 { for u in 0..<3 { m += refV[4 * ((yy + v) * dw + xx + u) + k] } }
                                                variance[4 * (yy * mw + xx) + k] = (a * max(m / 9, 0) + b) * 2 / 9
                                            }
                                        }
                                    }
                                    for z in others {
                                        let grid = grids[z]!
                                        let dx = Int(grid.dx[j * xs.count + i]), dy = Int(grid.dy[j * xs.count + i])
                                        let gain = gains[z]
                                        let altFlags = greys[z].clipped
                                        var counted: Float = 0
                                        frames[z].withUnsafeBufferPointer { altS in
                                            // The difference from the reference around the tile, each colour's own.
                                            for yy in 0..<dh {
                                                let gy = min(max(gy0 - 3 + yy, 0), gh - 1), ay = min(max(gy0 - 3 + yy + dy, 0), gh - 1)
                                                for xx in 0..<dw {
                                                    let gx = min(max(gx0 - 3 + xx, 0), gw - 1), ax = min(max(gx0 - 3 + xx + dx, 0), gw - 1)
                                                    let at = 2 * ay * width + 2 * ax, o = 4 * (yy * dw + xx)
                                                    // Without end where only one of the two clipped.
                                                    if refFlags[gy * gw + gx] != altFlags[ay * gw + ax] {
                                                        diff[o] = .infinity; diff[o + 1] = .infinity; diff[o + 2] = .infinity; diff[o + 3] = .infinity
                                                    } else {
                                                        diff[o] = refV[o] - gain * (Float(altS[at]) - black)
                                                        diff[o + 1] = refV[o + 1] - gain * (Float(altS[at + 1]) - black)
                                                        diff[o + 2] = refV[o + 2] - gain * (Float(altS[at + width]) - black)
                                                        diff[o + 3] = refV[o + 3] - gain * (Float(altS[at + width + 1]) - black)
                                                    }
                                                }
                                            }
                                            // Their 3 × 3 means against the noise's: how much the frame counts at each
                                            // place. The four colours together (their mean: what is brighter or darker)
                                            // and each alone (what changed colour).
                                            for yy in 0..<mh {
                                                for xx in 0..<mw {
                                                    var all: Float = 0, allVariance: Float = 0, most: Float = 0
                                                    for k in 0..<4 {
                                                        var d: Float = 0
                                                        for v in 0..<3 { for u in 0..<3 { d += diff[4 * ((yy + v) * dw + xx + u) + k] } }
                                                        d /= 9
                                                        let own = variance[4 * (yy * mw + xx) + k]
                                                        most = max(most, d * d / (5 * own))
                                                        all += d
                                                        allVariance += own
                                                    }
                                                    most = max(most, all * all / (4 * allVariance))
                                                    raw[yy * mw + xx] = most.isFinite ? min(1, max(0, 12 * exp(-most) - 0.12)) : 0
                                                }
                                            }
                                        // The least of the 5 × 5 around: across, then down.
                                        for yy in 0..<mh {
                                            for x in 0..<tw {
                                                var least = raw[yy * mw + x]
                                                for u in 1..<5 { least = min(least, raw[yy * mw + x + u]) }
                                                rows[yy * tw + x] = least
                                            }
                                        }
                                            for y in 0..<th {
                                                let sy = min(max(gy0 + y + dy, 0), gh - 1)
                                                for x in 0..<tw {
                                                    var r = rows[y * tw + x]
                                                    for v in 1..<5 { r = min(r, rows[(y + v) * tw + x]) }
                                                    guard r > 0 else { continue }
                                                    counted += r
                                                    let sx = min(max(gx0 + x + dx, 0), gw - 1)
                                                    for k in 0..<4 {
                                                        let value = Float(altS[(2 * sy + k / 2) * width + 2 * sx + k % 2])
                                                        let o = (2 * y + k / 2) * 2 * tw + 2 * x + k % 2
                                                        sumV[o] += r * (black + gain * (value - black))
                                                        sumW[o] += r
                                                    }
                                                }
                                            }
                                        }
                                        share[j * count + z] += Double(counted) / Double(tw * th)
                                    }
                                    var light = 0.0, weight = 0.0
                                    for y in 0..<(2 * th) {
                                        let row = (2 * gy0 + y) * width + 2 * gx0
                                        for x in 0..<(2 * tw) {
                                            let o = y * 2 * tw + x
                                            let value = (Float(refS[row + x]) + sumV[o]) / (1 + sumW[o])
                                            let w = winY[y] * winX[x]
                                            num[row + x] += w * value
                                            den[row + x] += w
                                            light += Double(w * (1 + sumW[o]))
                                            weight += Double(w)
                                        }
                                    }
                                    held[j] += light
                                    weighed[j] += weight
                                }
                            }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        var sensels = [UInt16](repeating: 0, count: width * height)
        num.withUnsafeBufferPointer { num in
            den.withUnsafeBufferPointer { den in
                frames[ref].withUnsafeBufferPointer { refS in
                    sensels.withUnsafeMutableBufferPointer { out in
                        Parallel.each(height) { y in
                            for i in (y * width)..<((y + 1) * width) {
                                let value = den[i] > 1e-6 ? num[i] / den[i] : Float(refS[i])
                                out[i] = UInt16(min(65535, max(0, value * levels + 0.5)))
                            }
                        }
                    }
                }
            }
        }
        let tiles = Double(xs.count * ys.count)
        var moved = [(x: Int, y: Int)](repeating: (0, 0), count: count), merged = [Double](repeating: 1, count: count)
        for z in others {
            let g = grids[z]!
            moved[z] = (2 * Int(g.dx.sorted()[g.dx.count / 2]), 2 * Int(g.dy.sorted()[g.dy.count / 2]))
            merged[z] = ys.indices.reduce(0) { $0 + share[$1 * count + z] } / tiles
        }
        return Result(width: width, height: height, sensels: sensels, reference: ref,
                      effective: held.reduce(0, +) / max(weighed.reduce(0, +), 1e-9), noise: noise, moved: moved, merged: merged)
    }

    /// Frames as the camera's DNGs (one size, pattern and levels) into one: the reference's DNG with the merged
    /// sensels, its levels 16 times the sensor's.
    public static func merge(_ frames: [MosaicDNG], reference: Int? = nil, noise: Noise? = nil) throws -> (dng: MosaicDNG, result: Result) {
        guard let first = frames.first else { throw MosaicDNG.Failure.shape("a merge needs a frame") }
        guard frames.allSatisfy({ $0.width == first.width && $0.height == first.height && $0.pattern == first.pattern
            && $0.black == first.black && $0.white == first.white }) else {
            throw MosaicDNG.Failure.shape("the frames of a burst are one size, one pattern and one sensor's levels")
        }
        guard first.width % 2 == 0, first.height % 2 == 0, first.white * levels <= 65535.5 else {
            throw MosaicDNG.Failure.shape("a burst's frames are whole blocks of at most 12 bits")
        }
        let result = merge(frames.map(\.sensels), width: first.width, height: first.height, black: first.black,
                           white: first.white, reference: reference, noise: noise)
        var dng = frames[result.reference]
        dng.sensels = result.sensels
        dng.black = first.black * levels
        dng.white = min(first.white * levels, 65535)
        return (dng, result)
    }

    // MARK: The grey pictures

    /// Each 2 × 2 block's mean above black, and whether any of its sensels is at white.
    static func grey(_ s: [UInt16], width: Int, height: Int, black: Float, clip: Float) -> (plane: Plane, clipped: [UInt8]) {
        let gw = width / 2, gh = height / 2
        var out = [Float](repeating: 0, count: gw * gh)
        var flags = [UInt8](repeating: 0, count: gw * gh)
        s.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                flags.withUnsafeMutableBufferPointer { f in
                    Parallel.each(gh) { y in
                        let r0 = 2 * y * width, r1 = r0 + width
                        for x in 0..<gw {
                            let a = p[r0 + 2 * x], b = p[r0 + 2 * x + 1], c = p[r1 + 2 * x], d = p[r1 + 2 * x + 1]
                            o[y * gw + x] = Float(UInt32(a) + UInt32(b) + UInt32(c) + UInt32(d)) * 0.25 - black
                            f[y * gw + x] = Float(max(max(a, b), max(c, d))) >= clip ? 1 : 0
                        }
                    }
                }
            }
        }
        return (Plane(w: gw, h: gh, v: out), flags)
    }

    /// Each `f` × `f` block's mean.
    static func reduced(_ p: Plane, by f: Int) -> Plane {
        let w = p.w / f, h = p.h / f
        guard w > 0, h > 0 else { return Plane(w: 0, h: 0, v: []) }
        var out = [Float](repeating: 0, count: w * h)
        let k = 1 / Float(f * f)
        p.v.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                Parallel.each(h) { y in
                    for x in 0..<w {
                        var sum: Float = 0
                        for dy in 0..<f {
                            let row = (y * f + dy) * p.w + x * f
                            for dx in 0..<f { sum += s[row + dx] }
                        }
                        o[y * w + x] = sum * k
                    }
                }
            }
        }
        return Plane(w: w, h: h, v: out)
    }

    /// Each pixel's mean with its eight neighbours, the edge's repeated.
    static func box3(_ p: Plane) -> Plane {
        var out = [Float](repeating: 0, count: p.w * p.h)
        p.v.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                Parallel.each(p.h) { y in
                    for x in 0..<p.w {
                        var sum: Float = 0
                        for dy in -1...1 {
                            let row = min(max(y + dy, 0), p.h - 1) * p.w
                            for dx in -1...1 { sum += s[row + min(max(x + dx, 0), p.w - 1)] }
                        }
                        o[y * p.w + x] = sum / 9
                    }
                }
            }
        }
        return Plane(w: p.w, h: p.h, v: out)
    }

    /// How sharp a grey picture is: its neighbours' differences, summed over every other pixel.
    static func sharpness(_ p: Plane) -> Double {
        var sum = 0.0
        for y in stride(from: 0, to: p.h - 1, by: 2) {
            for x in stride(from: 0, to: p.w - 1, by: 2) {
                let i = y * p.w + x
                sum += Double(abs(p.v[i + 1] - p.v[i]) + abs(p.v[i + p.w] - p.v[i]))
            }
        }
        return sum
    }

    /// A grey picture's light: its mean above black, over every fourth pixel each way.
    static func light(_ p: Plane) -> Double {
        var sum = 0.0, n = 0.0
        for y in stride(from: 0, to: p.h, by: 4) {
            for x in stride(from: 0, to: p.w, by: 4) { sum += Double(max(p.v[y * p.w + x], 0)); n += 1 }
        }
        return n > 0 ? sum / n : 0
    }

    // MARK: Alignment

    /// Where tiles of `tile` begin along a side of `size`, `step` apart, the last one ending at the side's end.
    static func origins(_ size: Int, tile: Int, step: Int) -> [Int] {
        guard size > tile else { return [0] }
        var out = Array(stride(from: 0, through: size - tile, by: step))
        if out.last != size - tile { out.append(size - tile) }
        return out
    }

    /// How much the reference's tile at (x0, y0) differs from the other picture's moved by (dx, dy): absolute
    /// differences or their squares, summed; given up once past `stop`. Past an edge, the edge's pixel.
    @inline(__always)
    static func cost(_ r: UnsafeBufferPointer<Float>, _ a: UnsafeBufferPointer<Float>, w: Int, h: Int, x0: Int, y0: Int,
                     tw: Int, th: Int, dx: Int, dy: Int, squared: Bool, stop: Float) -> Float {
        var sum: Float = 0
        let inside = x0 + dx >= 0 && y0 + dy >= 0 && x0 + dx + tw <= w && y0 + dy + th <= h
        for y in 0..<th {
            let rr = (y0 + y) * w + x0
            if inside {
                let ar = (y0 + y + dy) * w + x0 + dx
                if squared {
                    for x in 0..<tw { let d = r[rr + x] - a[ar + x]; sum += d * d }
                } else {
                    for x in 0..<tw { sum += abs(r[rr + x] - a[ar + x]) }
                }
            } else {
                let ay = min(max(y0 + y + dy, 0), h - 1) * w
                for x in 0..<tw {
                    let d = r[rr + x] - a[ay + min(max(x0 + x + dx, 0), w - 1)]
                    sum += squared ? d * d : abs(d)
                }
            }
            if sum > stop { return sum }
        }
        return sum
    }

    /// The tile of `origins` (of size `tile`) whose middle is nearest `at`.
    static func nearest(_ origins: [Int], tile: Int, at: Double) -> Int {
        var best = 0, least = Double.infinity
        for (i, o) in origins.enumerated() {
            let d = abs(Double(o) + Double(tile) / 2 - at)
            if d < least { (best, least) = (i, d) }
        }
        return best
    }

    /// Each tile of `ref` placed in `alt`: from the best of three coarser tiles' moves (the one over it and its
    /// nearest neighbours across and down), then every move within `search` of it. A move is taken only when it is
    /// better than noise alone could make it: a tile of n pixels of noise differs from the same tile elsewhere by a
    /// sum whose deviation is about 0.75 / √n of itself (absolute differences) or √(2 / n) (squares), and the least of
    /// many such sums is well under their mean. Taken freely, each tile of a plain wall went where its noise was most
    /// like the reference's, and eight frames merged held a quarter less than eight frames' light.
    static func align(_ ref: Plane, _ alt: Plane, tile: Int, step: Int, search: Int, squared: Bool,
                      from coarse: (grid: Grid, factor: Int)?) -> Grid {
        let xs = origins(ref.w, tile: tile, step: step), ys = origins(ref.h, tile: tile, step: step)
        let tw = min(tile, ref.w), th = min(tile, ref.h)
        var dxs = [Int32](repeating: 0, count: xs.count * ys.count), dys = dxs
        let (w, h) = (ref.w, ref.h)
        ref.v.withUnsafeBufferPointer { r in
            alt.v.withUnsafeBufferPointer { a in
                dxs.withUnsafeMutableBufferPointer { ox in
                    dys.withUnsafeMutableBufferPointer { oy in
                        Parallel.each(ys.count) { j in
                            for i in xs.indices {
                                let x0 = xs[i], y0 = ys[j]
                                var start = (0, 0)
                                let pixels = Float(tw * th).squareRoot()
                                // Three deviations of the difference of two such sums.
                                let needs = 1 - min(0.5, (squared ? 6 : 3.2) / pixels), needsFirst = 1 - min(0.5, 3.2 / pixels)
                                if let c = coarse {
                                    let fx = (Double(x0) + Double(tw) / 2) / Double(c.factor)
                                    let fy = (Double(y0) + Double(th) / 2) / Double(c.factor)
                                    let ci = nearest(c.grid.xs, tile: c.grid.tile, at: fx), cj = nearest(c.grid.ys, tile: c.grid.tile, at: fy)
                                    let nx = c.grid.xs.count, ny = c.grid.ys.count
                                    let sideX = fx >= Double(c.grid.xs[ci]) + Double(c.grid.tile) / 2 ? 1 : -1
                                    let sideY = fy >= Double(c.grid.ys[cj]) + Double(c.grid.tile) / 2 ? 1 : -1
                                    // The tile's own coarser tile, unless a neighbour's move is clearly better.
                                    var least = Float.infinity
                                    for (n, (u, v)) in [(ci, cj), (min(max(ci + sideX, 0), nx - 1), cj), (ci, min(max(cj + sideY, 0), ny - 1))].enumerated() {
                                        let move = (Int(c.grid.dx[v * nx + u]) * c.factor, Int(c.grid.dy[v * nx + u]) * c.factor)
                                        if n > 0, move == start { continue }
                                        let value = cost(r, a, w: w, h: h, x0: x0, y0: y0, tw: tw, th: th, dx: move.0, dy: move.1,
                                                         squared: false, stop: least)
                                        if n == 0 { (least, start) = (value * needsFirst, move) } else if value < least { (least, start) = (value, move) }
                                    }
                                }
                                var best = start
                                var least = cost(r, a, w: w, h: h, x0: x0, y0: y0, tw: tw, th: th, dx: start.0, dy: start.1,
                                                 squared: squared, stop: .infinity) * needs
                                for v in -search...search {
                                    for u in -search...search where u != 0 || v != 0 {
                                        let value = cost(r, a, w: w, h: h, x0: x0, y0: y0, tw: tw, th: th, dx: start.0 + u, dy: start.1 + v,
                                                         squared: squared, stop: least)
                                        if value < least { (least, best) = (value, (start.0 + u, start.1 + v)) }
                                    }
                                }
                                ox[j * xs.count + i] = Int32(best.0)
                                oy[j * xs.count + i] = Int32(best.1)
                            }
                        }
                    }
                }
            }
        }
        return Grid(xs: xs, ys: ys, tile: tile, dx: dxs, dy: dys)
    }

    // MARK: The noise

    /// The sensor's noise from the frames themselves: at each brightness, the lower quartile of the differences
    /// between the reference's grey picture and each aligned frame's (a quarter of a normal value's size is under
    /// 0.3186 of its deviation); a grey pixel's difference has half a sensel's variance; a line through the
    /// brightnesses, neither part under nothing.
    static func estimate(ref: Plane, others: [(plane: Plane, grid: Grid, gain: Float)], range: Float) -> Noise {
        let bins = 24, cells = 1024
        var histogram = [Int](repeating: 0, count: bins * cells)
        var total = [Int](repeating: 0, count: bins), light = [Double](repeating: 0, count: bins)
        let (w, h) = (ref.w, ref.h)
        for (alt, grid, gain) in others {
            let tw = min(grid.tile, w), th = min(grid.tile, h)
            // Every other tile each way: each place once.
            for j in stride(from: 0, to: grid.ys.count, by: 2) {
                for i in stride(from: 0, to: grid.xs.count, by: 2) {
                    let dx = Int(grid.dx[j * grid.xs.count + i]), dy = Int(grid.dy[j * grid.xs.count + i])
                    for y in stride(from: 0, to: th, by: 2) {
                        let gy = grid.ys[j] + y, ay = min(max(gy + dy, 0), h - 1)
                        for x in stride(from: 0, to: tw, by: 2) {
                            let gx = grid.xs[i] + x, ax = min(max(gx + dx, 0), w - 1)
                            let r = ref.v[gy * w + gx], a = gain * alt.v[ay * w + ax]
                            let m = max(0, (r + a) / 2)
                            let bin = min(bins - 1, Int((m / max(range, 1)).squareRoot() * Float(bins)))
                            histogram[bin * cells + min(cells - 1, Int(abs(r - a) * 8))] += 1
                            total[bin] += 1
                            light[bin] += Double(m)
                        }
                    }
                }
            }
        }
        var points: [(x: Double, v: Double, weight: Double)] = []
        for bin in 0..<bins where total[bin] >= 400 {
            let x = light[bin] / Double(total[bin])
            guard x < 0.85 * Double(range) else { continue }
            var left = total[bin] / 4, cell = 0
            while cell < cells - 1, histogram[bin * cells + cell] <= left { left -= histogram[bin * cells + cell]; cell += 1 }
            let within = Double(left) / Double(max(histogram[bin * cells + cell], 1))
            let quartile = (Double(cell) + within) / 8
            let deviation = quartile / 0.31864
            let variance = 2 * deviation * deviation
            points.append((x, variance, Double(total[bin]) / (variance * variance + 1e-6)))
        }
        let floor = 0.1
        guard !points.isEmpty else { return Noise(a: 0, b: floor) }
        let sw = points.reduce(0) { $0 + $1.weight }, sx = points.reduce(0) { $0 + $1.weight * $1.x }
        let sxx = points.reduce(0) { $0 + $1.weight * $1.x * $1.x }
        let sv = points.reduce(0) { $0 + $1.weight * $1.v }, sxv = points.reduce(0) { $0 + $1.weight * $1.x * $1.v }
        let det = sxx * sw - sx * sx
        var a = 0.0, b = sv / sw
        if points.count >= 2, det > 1e-9 * sxx * sw {
            a = (sxv * sw - sx * sv) / det
            b = (sxx * sv - sx * sxv) / det
        }
        if a < 0 { (a, b) = (0, sv / sw) }
        if b < floor {
            b = floor
            a = sxx > 0 ? max(0, (sxv - b * sx) / sxx) : 0
        }
        return Noise(a: a, b: b)
    }
}
