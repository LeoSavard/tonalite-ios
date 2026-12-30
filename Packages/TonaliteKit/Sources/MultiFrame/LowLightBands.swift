// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The low light merge's picture and its noise reduction (docs/MERGES.md, "Low light"). The merged mosaic is made a
// picture by a demosaic that only adds and subtracts, each colour from its own sensels (the four-point cubic rule:
// R. G. Keys, "Cubic convolution interpolation for digital image processing", IEEE Transactions on Acoustics, Speech,
// and Signal Processing 29(6), 1981), so values under black stay what they are. The noise is then taken out band by
// band (the à trous transform with B3's weights: Starck, Murtagh and Bijaoui, "Image Processing and Data Analysis",
// 1998), each band by Wiener's gain from its power around each place, the light and two colours apart. The two
// finest bands are worked at full size, the coarser ones at half: a band that coarse holds nothing finer. Plain
// Swift, tested on Linux.

import Foundation
import Still

enum LowLightBands {
    // MARK: The picture

    /// The mosaic `m` (`w` × `h`, `colours` of its 2 × 2) as red, green and blue planes. Each colour is drawn from its
    /// own sensels alone, by the four-point rule between them (−1, 9, 9, −1 over 16: the cubic through four values,
    /// at the middle): along rows and columns for red and blue, along the two diagonals for green, whose sensels
    /// lie in rows that way. Sums and differences only.
    static func demosaic(_ m: [Float], _ w: Int, _ h: Int, colours: [Int]) -> [[Float]] {
        var (red, green, blue) = ([Float](repeating: 0, count: w * h), [Float](repeating: 0, count: w * h), [Float](repeating: 0, count: w * h))
        m.withUnsafeBufferPointer { m in
            red.withUnsafeMutableBufferPointer { r in green.withUnsafeMutableBufferPointer { g in blue.withUnsafeMutableBufferPointer { b in
                Parallel.each(h) { y in
                    let inside = y >= 3 && y < h - 3
                    for x in 0..<w {
                        let i = y * w + x, safe = inside && x >= 3 && x < w - 3
                        @inline(__always) func at(_ u: Int, _ v: Int) -> Float {
                            safe ? m[i + v * w + u] : m[Planes.fold(y + v, h, reflect: false) * w + Planes.fold(x + u, w, reflect: false)]
                        }
                        // Between four of a colour in a row or a column, and between sixteen where neither is its own.
                        @inline(__always) func along(_ v: Int) -> Float { (9 * (at(-1, v) + at(1, v)) - at(-3, v) - at(3, v)) / 16 }
                        @inline(__always) func down() -> Float { (9 * (at(0, -1) + at(0, 1)) - at(0, -3) - at(0, 3)) / 16 }
                        @inline(__always) func across() -> Float { (9 * (along(-1) + along(1)) - along(-3) - along(3)) / 16 }
                        let c = colours[(y & 1) * 2 + (x & 1)], z = m[i]
                        if c == 1 {
                            // Green: one of red and blue is in its row, the other in its column.
                            g[i] = z
                            if colours[(y & 1) * 2 + ((x + 1) & 1)] == 0 { r[i] = along(0); b[i] = down() } else { r[i] = down(); b[i] = along(0) }
                        } else {
                            let near = at(-1, 0) + at(1, 0) + at(0, -1) + at(0, 1), far = at(-3, 0) + at(3, 0) + at(0, -3) + at(0, 3)
                            let knight = at(-1, -2) + at(1, -2) + at(-2, -1) + at(2, -1) + at(-2, 1) + at(2, 1) + at(-1, 2) + at(1, 2)
                            g[i] = (81 * near - 9 * knight + far) / 256
                            if c == 0 { r[i] = z; b[i] = across() } else { b[i] = z; r[i] = across() }
                        }
                    }
                }
            } } }
        }
        return [red, green, blue]
    }

    // MARK: Bands

    /// A plane's bands, the finest first: the two finest at the plane's size, the others at half.
    struct Split {
        private var smooth: [Float]
        private(set) var w: Int
        private(set) var h: Int
        private(set) var level = 0

        init(_ plane: [Float], _ w: Int, _ h: Int) { (smooth, self.w, self.h) = (plane, w, h) }

        /// The next band and its size.
        mutating func next() -> (band: [Float], w: Int, h: Int) {
            let c = Planes.filtered(smooth, w, h, kernel: Planes.b3, spacing: level < 2 ? 1 << level : 1 << (level - 1), reflect: false)
            var band = smooth
            smooth = []
            let n = w * h
            band.withUnsafeMutableBufferPointer { b in c.withUnsafeBufferPointer { c in Parallel.each(h) { y in for i in (y * w)..<min((y + 1) * w, n) { b[i] -= c[i] } } } }
            let size = (w, h)
            if level == 1 {
                let (hw, hh) = ((w + 1) / 2, (h + 1) / 2)
                let across = w
                (smooth, w, h) = (c.withUnsafeBufferPointer { c in Planes.made(hw * hh) { c[2 * ($0 / hw) * across + 2 * ($0 % hw)] } }, hw, hh)
            } else {
                smooth = c
            }
            level += 1
            return (band, size.0, size.1)
        }

        /// What is left under the bands taken, at half size.
        var rest: [Float] { smooth }
    }

    /// A value around each place: `a`'s means over `s` × `s`, blurred by `sigma` of them.
    struct Around {
        let v: [Float]
        let w: Int
        let h: Int
        let s: Int

        /// `a` is taken where it is worked at its own size: it comes back empty.
        init(_ a: inout [Float], _ w: Int, _ h: Int, by s: Int, sigma: Float) {
            var b: (v: [Float], w: Int, h: Int)
            if s == 1 {
                b = (a, w, h)
                a = []
            } else {
                b = Planes.blocks(a, w, h, by: s)
            }
            Planes.filter(&b.v, b.w, b.h, kernel: Planes.gaussian(sigma), reflect: false)
            (v, self.w, self.h, self.s) = (b.v, b.w, b.h, s)
        }
    }

    /// The blocks a band's power is taken over (a band holds nothing finer than half its scale), and the blur's
    /// sigma in them for a window of `window` times the band's scale.
    static func grid(_ level: Int, window: Float) -> (s: Int, sigma: Float) {
        level < 2 ? (1, window * Float(1 << level)) : (1 << (level - 2), 2 * window)
    }

    /// How many more frames' worth of noise a place has where fewer frames were summed: 0 where all were, 1 where one.
    struct Fewer {
        var u: [Float] = []
        var w = 0
        var h = 0

        /// At (`x`, `y`) of a band, `full` size or half.
        @inline(__always)
        func at(_ x: Int, _ y: Int, full: Bool, _ u: UnsafeBufferPointer<Float>) -> Float {
            w == 0 ? 0 : u[min(full ? y / 2 : y, h - 1) * w + min(full ? x / 2 : x, w - 1)]
        }
    }

    /// What the 15th centile of a band's power around each place is of its mean, for noise alone: measured once on
    /// white noise (`measure`), band by band.
    static let plainest: [Float] = [0.719, 0.719, 0.701, 0.697, 0.695, 0.694, 0.685, 0.66]
    static let centile: Float = 0.15
    /// The camera's noise falls from a band to the next coarser one, to this of its spread at most, in the light and
    /// in colour (measured in the plainest tiles of the phone's bursts merged, through this demosaic): a coarse band's plainest places hold the
    /// scene too, and what is measured there is held under the finer band's.
    static let fallLight: [Float] = [0.75, 0.75, 0.66, 0.66, 0.66, 0.66, 0.66]
    static let fallColour: [Float] = [0.68, 0.68, 0.78, 0.70, 0.62, 0.56, 0.56]
    static let levels = 8
    /// The light's bands that are cleaned; its coarser ones are kept.
    static let lightLevels = 6

    /// A band's noise variance, measured on it: what its plainest places hold. `ratio`: one frame's noise over the
    /// merge's, for the places with fewer frames (`fewer`).
    static func noise(_ d: [Float], _ w: Int, _ h: Int, level: Int, full: Bool, ratio: Float = 1, fewer: Fewer = Fewer()) -> Float {
        var d2 = [Float](repeating: 0, count: w * h)
        d.withUnsafeBufferPointer { d in d2.withUnsafeMutableBufferPointer { d2 in fewer.u.withUnsafeBufferPointer { u in
            Parallel.each(h) { y in for x in 0..<w { let i = y * w + x; d2[i] = d[i] * d[i] / (1 + (ratio - 1) * fewer.at(x, y, full: full, u)) } }
        } } }
        let g = grid(level, window: 1.5), p = Around(&d2, w, h, by: g.s, sigma: g.sigma)
        let step = max(1, Int((Double(p.v.count) / 400_000).squareRoot()))
        var some: [Float] = []
        some.reserveCapacity((p.h / step + 1) * (p.w / step + 1))
        p.v.withUnsafeBufferPointer { v in for y in stride(from: 0, to: p.h, by: step) { for x in stride(from: 0, to: p.w, by: step) { some.append(v[y * p.w + x]) } } }
        return Planes.centile(&some, centile) / plainest[level]
    }

    /// Every band's noise of a plane, each held under the finer one's.
    static func noises(_ plane: [Float], _ w: Int, _ h: Int, fall: (Int) -> Float) -> [Float] {
        var split = Split(plane, w, h), out: [Float] = []
        for j in 0..<levels {
            let b = split.next()
            var v = noise(b.band, b.w, b.h, level: j, full: j < 2)
            if j >= 2 { v = min(v, out[j - 1] * fall(j) * fall(j)) }
            out.append(v)
        }
        return out
    }

    /// `plainest`, measured: white noise through the bands.
    static func measure(size n: Int = 2048, seed: UInt64 = 3) -> [Float] {
        var s = seed
        // SplitMix64 (Steele, Lea and Flood, 2014), in (0, 1).
        func uniform() -> Double {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return (Double((z ^ (z >> 31)) >> 11) + 0.5) / 9_007_199_254_740_992
        }
        var split = Split((0..<(n * n)).map { _ in Float((-2 * log(uniform())).squareRoot() * cos(2 * Double.pi * uniform())) }, n, n), out: [Float] = []
        for j in 0..<levels {
            let b = split.next(), g = grid(j, window: 1.5)
            var d2 = b.band.map { $0 * $0 }
            let mean = Float(d2.reduce(0.0) { $0 + Double($1) } / Double(d2.count))
            var p = Around(&d2, b.w, b.h, by: g.s, sigma: g.sigma).v
            out.append(Planes.centile(&p, centile) / mean)
        }
        return out
    }

    // MARK: The gain

    /// A spot standing this many times over the noise is a lamp, and kept; under it, a spot a few sensels wide with
    /// nothing around it is the camera's noise (two bursts of one scene share none of them).
    /// Colour is smoothed this many times as much as the light: against the owner's long exposures (bursts made from
    /// them, docs/MERGES.md) 3 leaves a fifth to a third less colour noise at 8 to 60 sensels than 2 did, on the
    /// telephoto; on a bright scene by the main lens it costs 5 % in red.
    static let colourSmoothing: Float = 3
    /// Where the light is under this many times its fine noise, a band's power must pass a higher bar to be kept: as
    /// many times higher as the light is under, up to `darkMost` times. At the bar a bright picture takes, a dark one
    /// keeps the bands' values wherever their power around passes the noise's by chance, which the phone's noise,
    /// heavy-tailed and in clumps, does often: seen brighter, pits. Over the bar a value keeps the gain it had, so
    /// an edge in the dark is not smoothed more (docs/MERGES.md, "The pits").
    static let darkAt: Float = 50
    static let darkMost: Float = 2
    /// In the light, the bands it holds for: the pits are 8 to 32 sensels wide, and coarser bands held to a higher
    /// bar lose more of the scene than of the noise.
    static let darkLevels = 3
    static let lamp: Float = 30
    static let loneLevels = 3
    /// The grain given back is held within this many times the noise's spread: grain, not specks.
    static let grainWithin: Float = 1.5
    /// The middle's own share of a window of 1.5 at the finest band.
    static let centre: Float = 1 / (2 * Float.pi * 1.5 * 1.5)

    /// Wiener's gain on a band in place: each value times S / (S + k V), S the band's power around it less k V.
    /// `v`: the band's noise where all frames were summed. `more`: how many times higher the bar is at a place, less
    /// one. `lone`: the light's rule for spots. `within`: a value far out by itself counts for this share of its
    /// square. `taken`: what was taken off, kept for the grain.
    static func shrink(_ d: inout [Float], _ w: Int, _ h: Int, level j: Int, full: Bool, v: Float, ratio: Float, fewer: Fewer, k: Float, more: Fewer = Fewer(), window: Float,
                       lone: Bool, within: Float, taken: UnsafeMutableBufferPointer<Int16>? = nil) {
        var d2 = d.withUnsafeBufferPointer { d in Planes.made(w * h) { d[$0] * d[$0] } }
        let g = grid(j, window: window)
        // The ring around: a window three times as wide, on blocks twice as coarse.
        let rs = 2 * g.s, ring = lone && j <= loneLevels ? Around(&d2, w, h, by: rs, sigma: 3 * g.sigma * Float(g.s) / Float(rs)) : nil
        let p = Around(&d2, w, h, by: g.s, sigma: g.sigma)
        d.withUnsafeMutableBufferPointer { d in p.v.withUnsafeBufferPointer { pv in fewer.u.withUnsafeBufferPointer { u in more.u.withUnsafeBufferPointer { mu in
            let rv = ring?.v ?? []
            rv.withUnsafeBufferPointer { rv in
                Parallel.each(h) { y in
                    for x in 0..<w {
                        let i = y * w + x, own = d[i] * d[i], noise = v * (1 + (ratio - 1) * fewer.at(x, y, full: full, u))
                        var power = Planes.between(pv, p.w, p.h, x, y, by: p.s)
                        // One sensel far out with nothing around it is no detail.
                        if j == 0 { power = min(power, (power - centre * own) / (1 - centre) * 1.2 + 0.3 * noise) }
                        if let ring, power <= lamp * noise {
                            let wide = Planes.between(rv, ring.w, ring.h, x, y, by: ring.s)
                            power = min(power, max((9 * wide - power) / 8, 0) + 0.2 * noise)
                        }
                        if within > 0 { power = max(power, within * own) }
                        // Under the bar nothing is kept; over it, the gain is the one the plain bar gives.
                        let bar = k * (1 + more.at(x, y, full: full, mu))
                        let signal = max(power - bar * noise, 0), gain = signal > 0 ? (signal + (bar - k) * noise) / (signal + bar * noise + 1e-20) : 0
                        if let taken {
                            let most = grainWithin * noise.squareRoot(), t = min(max(d[i] * (1 - gain), -most), most)
                            if t.isFinite { taken[i] = Int16(min(max(Float(taken[i]) + (t * grainUnit).rounded(), -32767), 32767)) }
                        }
                        d[i] *= gain
                    }
                }
            }
        } } } }
    }

    /// What the grain is kept in: 1/1024 of a level.
    static let grainUnit: Float = 1024

    /// What the noise reduction found, for the notes.
    struct Report {
        var weights: [Float] = [1 / 3, 1 / 3, 1 / 3]
        /// The noise's spread by band, levels: the light, red less it, blue less it.
        var noise: [[Float]] = []
    }

    /// The middle of a picture, where one frame's noise is measured beside the merge's: half of each side (256 at
    /// least), beginning on an even sensel.
    static func core(_ w: Int, _ h: Int) -> (x: Int, y: Int, w: Int, h: Int) {
        let (cw, ch) = (min(w, max(w / 2, 256)) / 2 * 2, min(h, max(h / 2, 256)) / 2 * 2)
        return ((w - cw) / 4 * 2, (h - ch) / 4 * 2, cw, ch)
    }

    /// The noise reduction, on red, green and blue planes `w` × `h` in place (levels above black; values under it
    /// kept). `smoothing`: how many times a band's noise its power must pass to count (colour: `colourSmoothing` times that).
    /// `grain`: the share of what was taken off the light's finest band that is given back. `frames`: how many
    /// frames each 2 × 2 had, of `count`; `one`: the reference alone, the middle of it (`core`), to measure one frame's
    /// noise. Both are taken (they come back empty), and both are empty for one frame alone.
    static func reduce(_ rgb: inout [[Float]], _ w: Int, _ h: Int, smoothing k: Float, grain: Float, frames: inout [Float], count: Int = 1, one: inout [[Float]]) -> Report {
        var report = Report()
        // The light: the three colours weighted by how little noise each has. Its noise, taken as white, from its
        // finest band's middle (plain places outnumber edges).
        var fine = [Float](repeating: 0, count: 3)
        let (qw, qh) = ((w + 1) / 2, (h + 1) / 2)
        for c in 0..<3 {
            let q = rgb[c].withUnsafeBufferPointer { p in Planes.made(qw * qh) { p[2 * ($0 / qw) * w + 2 * ($0 % qw)] } }
            let s = Planes.filtered(q, qw, qh, kernel: Planes.b3, reflect: false)
            var some: [Float] = []
            some.reserveCapacity(q.count / 3 + 1)
            for i in stride(from: 0, to: q.count, by: 3) { some.append(abs(q[i] - s[i])) }
            let m = Planes.median(&some)
            fine[c] = max(m * m, 1e-12)
        }
        let total = fine.reduce(0) { $0 + 1 / $1 }, weights = fine.map { 1 / $0 / total }
        report.weights = weights
        func apart(_ p: inout [[Float]], _ n: Int) {
            var (red, green, blue) = (p[0], p[1], p[2])
            p = []
            defer { p = [red, green, blue] }
            red.withUnsafeMutableBufferPointer { r in green.withUnsafeMutableBufferPointer { g in blue.withUnsafeMutableBufferPointer { b in
                Parallel.each(max(n / 4096, 1)) { part in
                    for i in (part * 4096)..<(part == max(n / 4096, 1) - 1 ? n : (part + 1) * 4096) {
                        let y = weights[0] * r[i] + weights[1] * g[i] + weights[2] * b[i]
                        (r[i], g[i], b[i]) = (r[i] - y, y, b[i] - y)
                    }
                }
            } } }
        }
        apart(&rgb, w * h)
        // Where the light is small against its noise, a higher bar (`darkAt`).
        let (mw, mh) = (w / 2, h / 2), spread = (1 / total).squareRoot()
        var dim = rgb[1].withUnsafeBufferPointer { p in
            Planes.made(mw * mh) { let (x, y) = (2 * ($0 % mw), 2 * ($0 / mw)); return 0.25 * (p[y * w + x] + p[y * w + x + 1] + p[(y + 1) * w + x] + p[(y + 1) * w + x + 1]) }
        }
        dim = Planes.blurred(dim, mw, mh, sigma: 4)
        for i in dim.indices { dim[i] = min(max(darkAt * spread / max(dim[i], spread), 1), darkMost) - 1 }
        let more = Fewer(u: dim, w: mw, h: mh)
        dim = []
        // One frame's noise over the merge's, band by band, on the middle of the picture: where fewer frames were
        // summed, the noise left is between the two.
        var ratios = [[Float]](repeating: [Float](repeating: 1, count: levels), count: 3), fewer = Fewer()
        if !one.isEmpty, !frames.isEmpty, count > 1 {
            let (x0, y0, cw, ch) = core(w, h)
            apart(&one, cw * ch)
            func cut(_ p: [Float]) -> [Float] {
                p.withUnsafeBufferPointer { p in Planes.made(cw * ch) { p[($0 / cw + y0) * w + $0 % cw + x0] } }
            }
            for (c, at) in [1, 0, 2].enumerated() {
                let fall: (Int) -> Float = c == 0 ? { fallLight[$0 - 1] } : { fallColour[$0 - 1] }
                let alone = noises(one[at], cw, ch, fall: fall), merged = noises(cut(rgb[at]), cw, ch, fall: fall)
                ratios[c] = zip(alone, merged).map { max($0 / max($1, 1e-20), 1) }
            }
            let (uw, uh) = (w / 2, h / 2)
            Planes.filter(&frames, uw, uh, kernel: Planes.gaussian(0.5))
            for i in frames.indices { frames[i] = min(max((Float(count) / max(frames[i], 1) - 1) / Float(count - 1), 0), 1) }
            fewer = Fewer(u: frames, w: uw, h: uh)
        }
        (one, frames) = ([], [])
        let (hw, hh) = ((w + 1) / 2, (h + 1) / 2)

        // The two finest bands, at the picture's size: the light's, then each colour's on the light's cleaned ones.
        // A colour's band: what goes with the light is kept as it is, the rest judged on its own power.
        var lightNoise: [Float] = [], colourNoise: [[Float]] = [[], []], taken = [Int16](repeating: 0, count: w * h)
        func lightBand(_ b: inout [Float], _ bw: Int, _ bh: Int, _ j: Int) {
            let full = j < 2
            var v = noise(b, bw, bh, level: j, full: full, ratio: ratios[0][j], fewer: fewer)
            if j >= 2 { v = min(v, lightNoise[j - 1] * fallLight[j - 1] * fallLight[j - 1]) }
            lightNoise.append(v)
            guard j < lightLevels else { return }
            taken.withUnsafeMutableBufferPointer { t in
                shrink(&b, bw, bh, level: j, full: full, v: v, ratio: ratios[0][j], fewer: fewer, k: k, more: j <= darkLevels ? more : Fewer(), window: 1.5, lone: true, within: 0, taken: j == 0 ? t : nil)
            }
        }
        func colourBand(_ b: inout [Float], _ bw: Int, _ bh: Int, _ j: Int, _ c: Int, on yd: [Float]) {
            let full = j < 2, ratio = ratios[c + 1][j]
            var v = noise(b, bw, bh, level: j, full: full, ratio: ratio, fewer: fewer)
            if j >= 2 { v = min(v, colourNoise[c][j - 1] * fallColour[j - 1] * fallColour[j - 1]) }
            colourNoise[c].append(v)
            // How the colour goes with the light here: the slope of this band on the light's cleaned band, over
            // six sensels at least (a slope fitted to one speck would follow it).
            let follow = max(1, 6 / Float(1 << j)), g = full ? (s: 4, sigma: Float(1.5)) : (s: 1 << (j - 2), sigma: 2 * follow)
            var both = b.withUnsafeBufferPointer { d in yd.withUnsafeBufferPointer { yd in Planes.blocks(bw, bh, by: g.s) { d[$0] * yd[$0] } } }
            var own = yd.withUnsafeBufferPointer { yd in Planes.blocks(bw, bh, by: g.s) { yd[$0] * yd[$0] } }
            Planes.filter(&both.v, both.w, both.h, kernel: Planes.gaussian(g.sigma), reflect: false)
            Planes.filter(&own.v, own.w, own.h, kernel: Planes.gaussian(g.sigma), reflect: false)
            let floor = 0.25 * lightNoise[j], slope = both.v.withUnsafeBufferPointer { a in own.v.withUnsafeBufferPointer { b in Planes.made(a.count) { a[$0] / (b[$0] + floor + 1e-20) } } }
            func with(_ sign: Float) {
                b.withUnsafeMutableBufferPointer { d in yd.withUnsafeBufferPointer { yd in slope.withUnsafeBufferPointer { slope in
                    Parallel.each(bh) { y in for x in 0..<bw { let i = y * bw + x; d[i] += sign * Planes.between(slope, both.w, both.h, x, y, by: g.s) * yd[i] } }
                } } }
            }
            with(-1)
            shrink(&b, bw, bh, level: j, full: full, v: v, ratio: ratio, fewer: fewer, k: colourSmoothing * k, more: more, window: 1, lone: false, within: 0.5)
            with(1)
        }
        func add(_ b: [Float], to o: inout [Float]) {
            let n = b.count
            b.withUnsafeBufferPointer { b in o.withUnsafeMutableBufferPointer { o in
                Parallel.each((n + 65535) / 65536) { part in Planes.addScaled(o.baseAddress! + part * 65536, b.baseAddress! + part * 65536, 1, min(65536, n - part * 65536)) }
            } }
        }
        var lightSplit = Split(rgb[1], w, h)
        rgb[1] = []
        var light: [[Float]] = []
        for j in 0..<2 {
            var b = lightSplit.next()
            lightBand(&b.band, b.w, b.h, j)
            light.append(b.band)
        }
        var splits: [Split] = []
        for (c, at) in [0, 2].enumerated() {
            var split = Split(rgb[at], w, h)
            rgb[at] = []
            var out = split.next().band
            colourBand(&out, w, h, 0, c, on: light[0])
            var b = split.next()
            colourBand(&b.band, w, h, 1, c, on: light[1])
            add(b.band, to: &out)
            rgb[at] = out
            splits.append(split)
        }

        // The coarser bands, at half the size: the three planes together a band at a time, so the light's band is
        // held only while the colours need it.
        var lightHalf = [Float](repeating: 0, count: hw * hh), halves = [[Float]](repeating: [Float](repeating: 0, count: hw * hh), count: 2)
        for j in 2..<levels {
            var b = lightSplit.next()
            lightBand(&b.band, b.w, b.h, j)
            for c in 0..<2 {
                var d = splits[c].next()
                colourBand(&d.band, d.w, d.h, j, c, on: b.band)
                add(d.band, to: &halves[c])
            }
            add(b.band, to: &lightHalf)
        }
        add(lightSplit.rest, to: &lightHalf)
        for c in 0..<2 { add(splits[c].rest, to: &halves[c]) }
        splits = []
        report.noise = [lightNoise.map { $0.squareRoot() }] + colourNoise.map { $0.map { $0.squareRoot() } }

        // Together again: the light, with some of its grain, and the two colours.
        var y = light[0]
        let finer = light[1]
        light = []
        y.withUnsafeMutableBufferPointer { y in finer.withUnsafeBufferPointer { finer in taken.withUnsafeBufferPointer { taken in
            lightHalf.withUnsafeBufferPointer { lightHalf in
                Parallel.each(h) { row in for x in 0..<w { let i = row * w + x; y[i] += finer[i] + grain * Float(taken[i]) / grainUnit + up(lightHalf, hw, hh, x, row) } }
            }
        } } }
        var (red, blue) = (rgb[0], rgb[2])
        rgb = []
        red.withUnsafeMutableBufferPointer { r in y.withUnsafeMutableBufferPointer { g in blue.withUnsafeMutableBufferPointer { b in
            halves[0].withUnsafeBufferPointer { h0 in halves[1].withUnsafeBufferPointer { h1 in
                Parallel.each(h) { row in
                    for x in 0..<w {
                        let i = row * w + x, y = g[i], red = y + r[i] + up(h0, hw, hh, x, row), blue = y + b[i] + up(h1, hw, hh, x, row)
                        (r[i], g[i], b[i]) = (red, (y - weights[0] * red - weights[2] * blue) / weights[1], blue)
                    }
                }
            } }
        } } }
        rgb = [red, y, blue]
        return report
    }

    /// A half-size plane at (`x`, `y`) of the full one: its own value where it has one, else from the four in line
    /// (−1, 9, 9, −1 over 16).
    @inline(__always)
    static func up(_ a: UnsafeBufferPointer<Float>, _ w: Int, _ h: Int, _ x: Int, _ y: Int) -> Float {
        @inline(__always) func row(_ j: Int) -> Float {
            let r = min(max(j, 0), h - 1) * w, i = x / 2
            if x & 1 == 0 { return a[r + min(i, w - 1)] }
            return (9 * (a[r + min(i, w - 1)] + a[r + min(i + 1, w - 1)]) - a[r + max(i - 1, 0)] - a[r + min(i + 2, w - 1)]) / 16
        }
        let j = y / 2
        if y & 1 == 0 { return row(j) }
        return (9 * (row(j) + row(j + 1)) - row(j - 1) - row(j + 2)) / 16
    }
}
