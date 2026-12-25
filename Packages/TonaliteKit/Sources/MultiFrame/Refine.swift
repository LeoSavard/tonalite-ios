// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The second half of the merge of the phone's own frames (docs/MERGES.md, "From the sensels"). A frame demosaicked and
// then resampled onto the reference is softened twice, and what its demosaic guessed wrong (a fine line's colour) is
// averaged in with the rest. The hand's shake puts each frame's red, green and blue sensels somewhere else on the
// scene, so together the frames measured what each one had to guess. So the first merge is only the start: every
// sensel of every frame is held against it where that sensel falls, and what the picture is off by there is gathered,
// colour by colour, into the pixels around. Twice.
//
// Written from the papers, no code of theirs or anyone's: correcting a picture by how far the frames are from it
// (Irani and Peleg, "Improving resolution by image registration", 1991), samples gathered where they fall with a kernel
// that is narrow where there is detail (Takeda, Farsiu and Milanfar, "Kernel regression for image processing and
// reconstruction", 2007; for a phone's burst, Wronski et al., "Handheld multi-frame super-resolution", 2019, whose
// robustness, what disagrees left out by place, is the same thought as `HDR.agreement`), a frame's place refined on
// the picture's slopes (Lucas and Kanade, 1981), and an estimate that lets go of what is far off (Geman and McClure).
//
// The picture is worked on a band at a time, each band from every frame, so that what is held is the picture before
// and after (6 bytes a pixel each) and the frames as the sensor gave them (2 bytes a sensel each). Plain Swift, tested
// on Linux.

import Foundation
import Still

struct Refine {
    /// A frame, and what the first merge found of it.
    struct Frame {
        var mosaic: Mosaic
        /// What multiplies its values (its white at 1) into the reference's radiance.
        var scale: Float
        /// The share of its white from which it measured nothing.
        var nearWhite: Float
        /// Its noise in the reference's radiance: σ² = gain · v + read.
        var noise: (gain: Float, read: Float)
        /// Reference pixel → its own, between pixel centres.
        var fromRef: Homography
        /// How it is placed beside that; nil for the reference.
        var moves: HDR.Moves?
    }

    /// How often the picture is corrected. A third time gained nothing.
    static let rounds = 2
    /// How often each frame's place is refined before each.
    static let steps = 2
    /// The kernel's width (σ, in pixels) where there is detail, and where it is plain.
    static let narrow: Float = 0.4, wide: Float = 0.85
    /// How far the kernel reaches, in sensels.
    static let reach = 2
    /// How much the wider kernel's word counts, in sensels a frame, where few sensels fall near a pixel's middle.
    static let prior: Float = 0.06
    /// How much of nothing at all counts beside the wider kernel's.
    static let low: Float = 0.02
    /// How much what the three colours say together counts for each, in sensels. Of four sensels one is blue and one
    /// red: a pixel's blue may be one sensel of one other frame, and that one a part of a pixel off drew blue dots along the edges
    /// of the owner's brackets. Colours nearly always change together.
    static let joint: Float = 1
    /// How far outside its neighbours' range a pixel may be put in one round, as a share of that range; nor
    /// darker than 0.7 of the darkest of them, beside a lamp twenty times brighter. Either less the noise. Detail a demosaic lost is no
    /// further out: on the made-up series the bound costs nothing, and it is what keeps dots out.
    static let beyond: Float = 0.1
    /// What a sensel may be off by for its picture being off a little, not the scene: this share of how much the
    /// picture varies around it. Lenient, and what moves in a wind comes out as coloured dots; strict, and nothing sharp
    /// is ever added to.
    static let contrast: Float = 0.15
    /// How far, in pixels, what a frame shows of a place may lie beside the picture before it counts for less; at
    /// twice that, not at all.
    static let beside: Float = 0.1
    /// The part of the variation around a sensel that is an error of its own however little noise it has (its place, the
    /// lens, the hand): with it a frame of six times the light counts six times in a plain dark place, and once at an
    /// edge.
    static let placed: Float = 0.05

    /// How far under the most its frame can hold the picture must be at a sensel for it to count whole, as a share of
    /// how much the picture varies around it. At an edge against a sky a brighter frame lost, what reads bright is
    /// not there, and what is left, a part of a pixel off, would draw the edge dark.
    static let headroom: Float = 0.5

    let w: Int
    let h: Int
    private(set) var picture: [UInt16]
    private(set) var frames: [Frame]
    private let unit: (gain: Float, read: Float)
    /// What the reference cannot hold.
    private let lost: Float
    /// The picture's noise as a share of the reference's.
    private let made: Float
    /// How far the last refining moved each frame, for the notes: the middle, and the most.
    private(set) var moved: [(middle: Float, most: Float)]

    /// `picture`: the first merge, three half floats a pixel, in the frames' own colours. `reference`: which of
    /// `frames` it lies on.
    init(w: Int, h: Int, picture: [UInt16], frames: [Frame], reference: Int) {
        (self.w, self.h, self.picture, self.frames) = (w, h, picture, frames)
        let unit = frames[reference].noise
        self.unit = unit
        lost = 0.9 * frames[reference].nearWhite * frames[reference].scale
        moved = [(Float, Float)](repeating: (0, 0), count: frames.count)
        var some: [Float] = []
        for i in stride(from: 1, to: picture.count, by: 3 * 997) { some.append(Half.float(picture[i])) }
        some.sort()
        let middle = some.isEmpty ? 0 : max(some[some.count / 2], 0)
        made = 1 / max(frames.reduce(0) { $0 + (unit.gain * middle + unit.read) / ($1.noise.gain * middle + $1.noise.read) }, 1)
    }

    /// One correction.
    mutating func round() {
        for i in frames.indices where frames[i].moves != nil {
            for _ in 0..<Refine.steps { moved[i] = place(&frames[i]) }
        }
        var next = picture
        let band = 96, bands = (h + band - 1) / band
        next.withUnsafeMutableBufferPointer { out in
            Parallel.each(bands) { b in correct(b * band, min((b + 1) * band, h), into: out) }
        }
        picture = next
    }

    /// Where the middle of the picture's pixel (x, y) falls in `f`, in sensels from the middle of its first.
    @inline(__always)
    private func forth(_ f: Frame, _ x: Double, _ y: Double) -> (x: Double, y: Double) {
        let q = f.fromRef.apply(x + 0.5, y + 0.5)
        guard let moves = f.moves else { return (q.x - 0.5, q.y - 0.5) }
        let m = moves.at(min(max(Int(x.rounded()), 0), w - 1), min(max(Int(y.rounded()), 0), h - 1))
        return (q.x + Double(m.x) - 0.5, q.y + Double(m.y) - 0.5)
    }

    // MARK: The correction

    /// The kernels by the distance squared, 32 steps a pixel².
    private static let kernels: [(narrow: Float, wide: Float)] = (0...(13 * 32)).map {
        let d = (Float($0) + 0.5) / 32
        return (exp(-0.5 * d / (narrow * narrow)), exp(-0.5 * d / (wide * wide)))
    }

    /// What one frame says of the rows of its own that a band needs, a value a sensel.
    private struct Said {
        var from: Int
        /// How far the sensel is from the picture where it falls; not a number where it says nothing.
        var rest: [Float]
        /// The picture there, how much it varies around, and its slope.
        var light: [Float]
        var rough: [Float]
        var slopeX: [Float]
        var slopeY: [Float]
        /// What the sensel counts for, against one of the reference's.
        var weight: [Float]
    }

    /// The rows from `y0` to `y1` of the next picture.
    private func correct(_ y0: Int, _ y1: Int, into out: UnsafeMutableBufferPointer<UInt16>) {
        let w = w, n = (y1 - y0) * w * 3, reach = Refine.reach
        // By the narrow kernel and the wide one: what was gathered, and its weight.
        var sums = [SIMD4<Float>](repeating: .zero, count: n)
        for f in frames {
            guard let said = said(f, y0, y1) else { continue }
            let m = f.mosaic, mw = m.w, mh = m.h
            let colours = [m.colours.0, m.colours.1, m.colours.2, m.colours.3]
            said.rest.withUnsafeBufferPointer { rest in said.weight.withUnsafeBufferPointer { weight in
                Refine.kernels.withUnsafeBufferPointer { kernels in colours.withUnsafeBufferPointer { colours in
                    sums.withUnsafeMutableBufferPointer { sums in
                        for y in y0..<y1 {
                            for x in 0..<w {
                                let q = forth(f, Double(x), Double(y))
                                guard q.x >= Double(reach), q.y >= Double(reach), q.x < Double(mw - reach - 1), q.y < Double(mh - reach - 1) else { continue }
                                let (qx, qy) = (Int(q.x + 0.5), Int(q.y + 0.5)), at = ((y - y0) * w + x) * 3
                                let (ox, oy) = (Float(Double(qx) - q.x), Float(Double(qy) - q.y))
                                for v in -reach...reach {
                                    let dy = oy + Float(v), row = (qy + v - said.from) * mw + qx
                                    for u in -reach...reach {
                                        let g = weight[row + u]
                                        guard g > 0 else { continue }
                                        let dx = ox + Float(u), k = kernels[Int((dx * dx + dy * dy) * 32)], r = rest[row + u]
                                        sums[at + colours[((qy + v) & 1) * 2 + ((qx + u) & 1)]] += SIMD4(k.narrow * r, k.narrow, k.wide * r, k.wide) * g
                                    }
                                }
                            }
                        }
                    }
                } }
            } }
        }
        let prior = Refine.prior * Float(frames.count), low = Refine.low * Float(frames.count), joint = Refine.joint
        picture.withUnsafeBufferPointer { pic in Half.values.withUnsafeBufferPointer { values in
            for y in y0..<y1 {
                for x in 0..<w {
                    let at = (y * w + x) * 3
                    // The demosaic's outermost pixels are guesses with nothing beside them.
                    guard x > 1, y > 1, x < w - 2, y < h - 2 else { continue }
                    @inline(__always) func value(_ u: Int, _ v: Int, _ c: Int) -> Float { values[Int(pic[at + (v * w + u) * 3 + c])] }
                    var least = SIMD3<Float>(repeating: .infinity), most = -least
                    for v in -1...1 { for u in -1...1 {
                        let p = SIMD3(value(u, v, 0), value(u, v, 1), value(u, v, 2))
                        least = pointwiseMin(least, p); most = pointwiseMax(most, p)
                    } }
                    // Beside a light the reference lost, the colours stopped at different places, and what a sensel is off by
                    // says nothing: the first merge stands.
                    guard most.max() < lost else { continue }
                    // How much detail there is here: the green's slopes around, against its noise.
                    var e: Float = 0
                    for v in -1...1 { for u in -1...1 { let a = value(u + 1, v, 1) - value(u - 1, v, 1), b = value(u, v + 1, 1) - value(u, v - 1, 1); e += a * a + b * b } }
                    let l = max(value(0, 0, 1), 0), noise = unit.gain * l + unit.read
                    let detail = min(max(e / 36 / (noise + 1e-4 * l * l) / 0.3 - 1, 0), 1)
                    let beyond = Refine.beyond * (most - least), grain = 2 * noise.squareRoot()
                    let floor = pointwiseMax(least - beyond, least * 0.7) - grain, top = most + beyond + grain
                    // What the sensels of every colour say together.
                    let here = at - y0 * w * 3, together = sums[here] + sums[here + 1] + sums[here + 2]
                    let shared = (together.x + prior * together.z / (together.w + low)) / (together.y + prior)
                    for c in 0..<3 {
                        let s = sums[here + c]
                        guard s.w > 0 else { continue }
                        let sum = s.x * detail + s.z * (1 - detail), weight = s.y * detail + s.w * (1 - detail)
                        let v = values[Int(pic[at + c])] + (sum + prior * s.z / (s.w + low) + joint * shared) / (weight + prior + joint)
                        out[at + c] = Half.bits(min(max(v, floor[c]), top[c]))
                    }
                }
            }
        } }
    }

    /// What `f` says beside the picture's rows from `y0` to `y1`; nil where it saw none of them.
    private func said(_ f: Frame, _ y0: Int, _ y1: Int) -> Said? {
        let m = f.mosaic, mw = m.w, mh = m.h
        // The rows of the frame these fall in, with what the kernel and the windows reach beyond them.
        var (least, most) = (Double.infinity, -Double.infinity)
        for y in [y0, y1 - 1] { for x in stride(from: 0, through: w - 1 + 31, by: 32) {
            let q = forth(f, Double(min(x, w - 1)), Double(y))
            (least, most) = (min(least, q.y), max(most, q.y))
        } }
        guard least.isFinite, most.isFinite, most > -4, least < Double(mh + 4) else { return nil }
        let inner = (max(0, Int(least.rounded(.down)) - Refine.reach - 2), min(mh, Int(most.rounded(.up)) + Refine.reach + 3))
        let (a, b) = (max(0, inner.0 - 3), min(mh, inner.1 + 3))
        guard inner.0 < inner.1 else { return nil }
        let count = (b - a) * mw
        let none = [Float](repeating: 0, count: count)
        var said = Said(from: a, rest: [Float](repeating: .nan, count: count), light: none, rough: none, slopeX: none, slopeY: none, weight: none)
        let near = min(Float(m.clip), m.black + f.nearWhite / m.unit), toRef = f.fromRef.inverse ?? .identity
        let colours = m.colours, toLight = m.unit * f.scale, black = m.black, beside = f.moves != nil
        picture.withUnsafeBufferPointer { pic in Half.values.withUnsafeBufferPointer { values in m.sensels.withUnsafeBufferPointer { s in
        said.rest.withUnsafeMutableBufferPointer { rest in said.light.withUnsafeMutableBufferPointer { light in said.rough.withUnsafeMutableBufferPointer { rough in
        said.slopeX.withUnsafeMutableBufferPointer { slopeX in said.slopeY.withUnsafeMutableBufferPointer { slopeY in
            for y in a..<b {
                for x in 0..<mw {
                    let raw = Float(s[y * mw + x])
                    guard raw < near else { continue }
                    // Where in the picture it falls: the way back from the frame, met by two steps.
                    var p = toRef.apply(Double(x) + 0.5, Double(y) + 0.5)
                    p = (p.x - 0.5, p.y - 0.5)
                    if beside { for _ in 0..<2 { let q = forth(f, p.x, p.y); p = (p.x + Double(x) - q.x, p.y + Double(y) - q.y) } }
                    guard p.x >= 2, p.y >= 2, p.x < Double(w - 3), p.y < Double(h - 3) else { continue }
                    let (px, py) = (Int(p.x), Int(p.y)), c = y & 1 == 0 ? (x & 1 == 0 ? colours.0 : colours.1) : (x & 1 == 0 ? colours.2 : colours.3)
                    let wx = Refine.cubic(Float(p.x - Double(px))), wy = Refine.cubic(Float(p.y - Double(py)))
                    @inline(__always) func row(_ v: Int) -> SIMD4<Float> {
                        let i = ((py + v) * w + px - 1) * 3 + c
                        return SIMD4(values[Int(pic[i])], values[Int(pic[i + 3])], values[Int(pic[i + 6])], values[Int(pic[i + 9])])
                    }
                    let (r0, r1, r2, r3) = (row(-1), row(0), row(1), row(2))
                    let e = ((r0 * wy.x + r1 * wy.y + r2 * wy.z + r3 * wy.w) * wx).sum()
                    let i = (y - a) * mw + x
                    rest[i] = (raw - black) * toLight - e
                    light[i] = max(e, 0)
                    rough[i] = pointwiseMax(pointwiseMax(r0, r1), pointwiseMax(r2, r3)).max() - pointwiseMin(pointwiseMin(r0, r1), pointwiseMin(r2, r3)).min()
                    slopeX[i] = (r1.z - r1.y + r2.z - r2.y) / 2
                    slopeY[i] = (r2.y - r1.y + r2.z - r1.z) / 2
                }
            }
        } } } } } } } }
        weigh(&said, f, rows: inner)
        return said
    }

    /// What each sensel of the frame's `rows` counts for: by its noise, and by how well what is around it agrees with
    /// the picture. Three tests: that it is off by no more than the noise and a little of the detail there explain; that it
    /// is not all off to one side; and that a small move would not explain it.
    private func weigh(_ said: inout Said, _ f: Frame, rows: (Int, Int)) {
        let top = min((Float(f.mosaic.clip) - f.mosaic.black) * f.mosaic.unit, f.nearWhite) * f.scale
        let mw = f.mosaic.w, held = said.light.count / mw, noise = f.noise, unit = unit, made = made
        let rest = said.rest, light = said.light, rough = said.rough, slopeX = said.slopeX, slopeY = said.slopeY
        // Sums down the column, then along the row: over 5 × 5 of (off², off, variance, how many) and over 7 × 7 of the
        // slopes' products with each other and with what is off.
        var near = [SIMD4<Float>](repeating: .zero, count: mw), around = [SIMD8<Float>](repeating: .zero, count: mw)
        rest.withUnsafeBufferPointer { rest in light.withUnsafeBufferPointer { light in rough.withUnsafeBufferPointer { rough in
            slopeX.withUnsafeBufferPointer { slopeX in slopeY.withUnsafeBufferPointer { slopeY in said.weight.withUnsafeMutableBufferPointer { weight in
                for y in (rows.0 - said.from)..<(rows.1 - said.from) {
                    for x in 0..<mw {
                        var (n, a) = (SIMD4<Float>.zero, SIMD8<Float>.zero)
                        for yy in max(0, y - 3)...min(held - 1, y + 3) {
                            let i = yy * mw + x, r = rest[i]
                            guard r == r else { continue }
                            let l = light[i], own = noise.gain * l + noise.read, (gx, gy) = (slopeX[i], slopeY[i])
                            a += SIMD8(gx * gx, gx * gy, gy * gy, -gx * r, -gy * r, own, 1, 0)
                            if abs(yy - y) <= 2 {
                                let k = Refine.contrast * rough[i], t = HDR.tolerance * l
                                let v = own + made * (unit.gain * l + unit.read) + t * t + k * k
                                n += SIMD4(min(r * r / v, 25), r, v, 1)
                            }
                        }
                        (near[x], around[x]) = (n, a)
                    }
                    for x in 0..<mw {
                        let i = y * mw + x
                        guard rest[i] == rest[i] else { continue }
                        var n = SIMD4<Float>.zero
                        for xx in max(0, x - 2)...min(mw - 1, x + 2) { n += near[xx] }
                        guard n.w > 4 else { continue }
                        var share = min(max((4 - n.x / n.w) / 2, 0), 1) * min(max((12 - n.y * n.y / max(n.z, 1e-20)) / 6, 0), 1)
                        guard share > 0 else { continue }
                        var a = SIMD8<Float>.zero
                        for xx in max(0, x - 3)...min(mw - 1, x + 3) { a += around[xx] }
                        // As much against a move as makes the noise alone ask for none.
                        let damp = a[5] / max(a[6], 1) * 20, (p, q) = (a[0] + damp, a[2] + damp), det = p * q - a[1] * a[1]
                        let (mx, my) = ((q * a[3] - a[1] * a[4]) / det, (p * a[4] - a[1] * a[3]) / det)
                        share *= min(max(2 - (mx * mx + my * my).squareRoot() / Refine.beside, 0), 1)
                        // Near what the frame can hold, only the sensels that read low are left to speak.
                        share *= min(max((top - light[i]) / (Refine.headroom * rough[i] + 1e-6), 0), 1)
                        let l = light[i], e = Refine.placed * rough[i]
                        weight[i] = share * (unit.gain * l + unit.read + e * e) / (noise.gain * l + noise.read + e * e)
                    }
                }
            } } }
        } } }
    }

    // MARK: Where each frame lies

    /// Moves `f`'s grid by one step of Gauss and Newton's towards where its sensels agree best with the picture, each
    /// place by what it shows and, where that is little, as its neighbours. How far it went.
    private func place(_ f: inout Frame) -> (middle: Float, most: Float) {
        guard var moves = f.moves else { return (0, 0) }
        let m = f.mosaic, w = w, h = h, half = 48, step = HDR.Moves.step, (across, down) = (moves.across, moves.down)
        let near = min(Float(m.clip), m.black + f.nearWhite / m.unit), colours = [m.colours.0, m.colours.1, m.colours.2, m.colours.3]
        let toLight = m.unit * f.scale, fromRef = f.fromRef, now = moves, unit = unit
        struct Pull { var xx: Float = 0, xy: Float = 0, yy: Float = 0, x: Float = 0, y: Float = 0 }
        var pulls = [Pull](repeating: Pull(), count: across * down)
        picture.withUnsafeBufferPointer { pic in Half.values.withUnsafeBufferPointer { values in m.sensels.withUnsafeBufferPointer { s in
            pulls.withUnsafeMutableBufferPointer { pulls in
                Parallel.each(pulls.count) { node in
                    let (cx, cy) = (min((node % across) * step, w - 1), min((node / across) * step, h - 1))
                    var p = Pull()
                    // Every other pixel of the picture, and the frame's sensel nearest it.
                    for y in stride(from: max(3, cy - half), to: min(h - 3, cy + half), by: 1) {
                        for x in stride(from: max(3, cx - half) + (y & 1), to: min(w - 3, cx + half), by: 2) {
                            let q0 = fromRef.apply(Double(x) + 0.5, Double(y) + 0.5), mv = now.at(x, y)
                            let (qx, qy) = (q0.x + Double(mv.x) - 0.5, q0.y + Double(mv.y) - 0.5)
                            guard qx >= 0, qy >= 0, qx < Double(m.w - 1), qy < Double(m.h - 1) else { continue }
                            let (ix, iy) = (Int(qx + 0.5), Int(qy + 0.5)), raw = Float(s[iy * m.w + ix])
                            guard raw < near else { continue }
                            let c = colours[(iy & 1) * 2 + (ix & 1)]
                            // Where that sensel falls in the picture: over half a pixel the frame's turn is nothing.
                            let (px, py) = (Double(x) + Double(ix) - qx, Double(y) + Double(iy) - qy)
                            let (x0, y0) = (Int(px), Int(py)), fx = Float(px - Double(x0)), fy = Float(py - Double(y0))
                            let wx = Refine.cubic(fx), wy = Refine.cubic(fy), dx = Refine.slope(fx), dy = Refine.slope(fy)
                            @inline(__always) func row(_ v: Int) -> SIMD4<Float> {
                                let i = ((y0 + v) * w + x0 - 1) * 3 + c
                                return SIMD4(values[Int(pic[i])], values[Int(pic[i + 3])], values[Int(pic[i + 6])], values[Int(pic[i + 9])])
                            }
                            let (r0, r1, r2, r3) = (row(-1), row(0), row(1), row(2))
                            let level = r0 * wy.x + r1 * wy.y + r2 * wy.z + r3 * wy.w
                            let e = (level * wx).sum(), gx = (level * dx).sum()
                            let gy = ((r0 * dy.x + r1 * dy.y + r2 * dy.z + r3 * dy.w) * wx).sum()
                            let r = (raw - m.black) * toLight - e, l = max(e, 0), k = 0.3 * (abs(gx) + abs(gy)), t = 0.02 * l
                            let v = (unit.gain * l + unit.read) * 2 + t * t + k * k
                            // What moved, or is off for another reason, counts less the further off it is.
                            let u = 1 / (1 + r * r / (4 * v)), g = u * u / v
                            p.xx += g * gx * gx; p.xy += g * gx * gy; p.yy += g * gy * gy
                            p.x -= g * gx * r; p.y -= g * gy * r
                        }
                    }
                    let k = 1 / Float(half * half * 2)
                    p = Pull(xx: p.xx * k, xy: p.xy * k, yy: p.yy * k, x: p.x * k, y: p.y * k)
                    // More than a pixel is no refining (`HDR.moves` has placed the frame nearer than that): what is here
                    // is something else, or nothing to go by.
                    let (a, b) = (p.xx + 0.02, p.yy + 0.02), det = a * b - p.xy * p.xy
                    let (ax, ay) = ((b * p.x - p.xy * p.y) / det, (a * p.y - p.xy * p.x) / det)
                    guard ax * ax + ay * ay < 1 else { return }
                    let q = min(1, 10 / max(p.xx, p.yy, 1e-9))
                    pulls[node] = Pull(xx: p.xx * q, xy: p.xy * q, yy: p.yy * q, x: p.x * q, y: p.y * q)
                }
            }
        } } }
        let pull: Float = 0.02
        for _ in 0..<200 {
            for j in 0..<down { for i in 0..<across {
                let n = j * across + i
                var (sx, sy, count): (Float, Float, Float) = (0, 0, 0)
                if i > 0 { sx += moves.x[n - 1]; sy += moves.y[n - 1]; count += 1 }
                if i < across - 1 { sx += moves.x[n + 1]; sy += moves.y[n + 1]; count += 1 }
                if j > 0 { sx += moves.x[n - across]; sy += moves.y[n - across]; count += 1 }
                if j < down - 1 { sx += moves.x[n + across]; sy += moves.y[n + across]; count += 1 }
                let p = pulls[n], d = pull * count + 1e-5, (a, c) = (p.xx + d, p.yy + d), det = a * c - p.xy * p.xy
                let u = p.xx * now.x[n] + p.xy * now.y[n] + p.x + pull * sx + 1e-5 * now.x[n]
                let v = p.xy * now.x[n] + p.yy * now.y[n] + p.y + pull * sy + 1e-5 * now.y[n]
                (moves.x[n], moves.y[n]) = ((c * u - p.xy * v) / det, (a * v - p.xy * u) / det)
            } }
        }
        var lengths: [Float] = []
        for i in moves.x.indices {
            let (dx, dy) = (moves.x[i] - now.x[i], moves.y[i] - now.y[i]), length = (dx * dx + dy * dy).squareRoot()
            if !(length < 1) {
                let k = length.isFinite ? 1 / length : 0
                (moves.x[i], moves.y[i]) = k == 0 ? (now.x[i], now.y[i]) : (now.x[i] + dx * k, now.y[i] + dy * k)
            }
            lengths.append(length.isFinite ? min(length, 1) : 0)
        }
        f.moves = moves
        lengths.sort()
        return (lengths[lengths.count / 2], lengths.last ?? 0)
    }

    /// Catmull and Rom's cubic through four values in a row, `t` past the second.
    @inline(__always)
    private static func cubic(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        return SIMD4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2)
    }

    /// Its slope.
    @inline(__always)
    private static func slope(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t
        return SIMD4(-1.5 * t2 + 2 * t - 0.5, 4.5 * t2 - 5 * t, -4.5 * t2 + 4 * t + 0.5, 1.5 * t2 - t)
    }
}
