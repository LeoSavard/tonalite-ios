// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where a frame of little light lies beside its reference (docs/MERGES.md, "Low light"): by phase correlation
// (Kuglin and Hines, "The phase correlation image alignment method", 1975), which adds up every sensel's say and
// finds a shift under noise that leaves no corner to match. The whole frame's shift first, then each tile's beside
// it, the tiles that disagree with their neighbours taken to them. Plain Swift, tested on Linux.

import Foundation
import Still

enum PhaseShift {
    /// A Fourier transform down the columns of a `w` × `h` picture in place, `h` a power of two (Cooley and Tukey's,
    /// radix two): every column at once, a row beside a row, eight values at a time.
    static func columns(_ r: UnsafeMutablePointer<Float>, _ i: UnsafeMutablePointer<Float>, _ w: Int, _ h: Int, inverse: Bool) {
        let cosines = (0..<max(h / 2, 1)).map { Float(cos(2 * Double.pi * Double($0) / Double(h))) }
        let sines = (0..<max(h / 2, 1)).map { Float(sin(2 * Double.pi * Double($0) / Double(h))) * (inverse ? 1 : -1) }
        var j = 0
        for y in 1..<max(h, 1) {
            var bit = h >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if y < j {
                let (a, b, c, d) = (r + y * w, r + j * w, i + y * w, i + j * w)
                for x in 0..<w { (a[x], b[x]) = (b[x], a[x]); (c[x], d[x]) = (d[x], c[x]) }
            }
        }
        var len = 2
        while len <= h {
            let half = len / 2, step = h / len
            var y = 0
            while y < h {
                for k in 0..<half {
                    let c = cosines[k * step], s = sines[k * step]
                    let (ar, ai, br, bi) = (r + (y + k) * w, i + (y + k) * w, r + (y + k + half) * w, i + (y + k + half) * w)
                    var x = 0
                    let (cs, ss) = (SIMD8<Float>(repeating: c), SIMD8<Float>(repeating: s))
                    while x + 8 <= w {
                        let (pa, pb, pc, pd) = (UnsafeMutableRawPointer(ar + x), UnsafeMutableRawPointer(ai + x), UnsafeMutableRawPointer(br + x), UnsafeMutableRawPointer(bi + x))
                        let (zr, zi) = (pc.loadUnaligned(as: SIMD8<Float>.self), pd.loadUnaligned(as: SIMD8<Float>.self))
                        let (xr, xi) = (zr * cs - zi * ss, zr * ss + zi * cs), (ur, ui) = (pa.loadUnaligned(as: SIMD8<Float>.self), pb.loadUnaligned(as: SIMD8<Float>.self))
                        pc.storeBytes(of: ur - xr, as: SIMD8<Float>.self); pd.storeBytes(of: ui - xi, as: SIMD8<Float>.self)
                        pa.storeBytes(of: ur + xr, as: SIMD8<Float>.self); pb.storeBytes(of: ui + xi, as: SIMD8<Float>.self)
                        x += 8
                    }
                    while x < w {
                        let (xr, xi) = (br[x] * c - bi[x] * s, br[x] * s + bi[x] * c)
                        (br[x], bi[x]) = (ar[x] - xr, ai[x] - xi)
                        (ar[x], ai[x]) = (ar[x] + xr, ai[x] + xi)
                        x += 1
                    }
                }
                y += len
            }
            len <<= 1
        }
    }

    /// The same along one row of `n` values, a power of two, in place.
    static func row(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>, _ n: Int, cosines: UnsafePointer<Float>, sines: UnsafePointer<Float>) {
        var j = 0
        for i in 1..<max(n, 1) {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { (re[i], re[j]) = (re[j], re[i]); (im[i], im[j]) = (im[j], im[i]) }
        }
        var len = 2
        while len <= n {
            let half = len / 2, step = n / len
            var i = 0
            while i < n {
                for k in 0..<half {
                    let c = cosines[k * step], s = sines[k * step], (a, b) = (i + k, i + k + half)
                    let (xr, xi) = (re[b] * c - im[b] * s, re[b] * s + im[b] * c)
                    (re[b], im[b]) = (re[a] - xr, im[a] - xi)
                    (re[a], im[a]) = (re[a] + xr, im[a] + xi)
                }
                i += len
            }
            len <<= 1
        }
    }

    /// The transform of a `w` × `h` picture in place, both powers of two.
    static func transform(_ re: inout [Float], _ im: inout [Float], _ w: Int, _ h: Int, inverse: Bool) {
        let cosines = (0..<max(w / 2, 1)).map { Float(cos(2 * Double.pi * Double($0) / Double(w))) }
        let sines = (0..<max(w / 2, 1)).map { Float(sin(2 * Double.pi * Double($0) / Double(w))) * (inverse ? 1 : -1) }
        re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
            for y in 0..<h { row(re.baseAddress! + y * w, im.baseAddress! + y * w, w, cosines: cosines, sines: sines) }
            columns(re.baseAddress!, im.baseAddress!, w, h, inverse: inverse)
        } }
    }

    /// The largest power of two that is at most `n`.
    static func power(_ n: Int) -> Int {
        var p = 1
        while p * 2 <= n { p *= 2 }
        return p
    }

    /// Where `b`'s picture lies beside `a`'s: `b` at (x + dx, y + dy) shows what `a` shows at (x, y). Both `w` × `h`,
    /// powers of two. `cut`: the frequencies that count, cycles a pixel (finer ones are noise). `peak`: how far the
    /// best shift stands above the others, in their spread.
    static func shift(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int, cut: Float) -> (dx: Float, dy: Float, peak: Float) {
        // Both at once, one the real part and the other the imaginary: a real picture's transform at −f is its
        // own at f, turned over, so the two come apart again.
        func bell(_ n: Int) -> [Float] { (0..<n).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(max(n - 1, 1))) } }
        let (wx, wy) = (bell(w), bell(h)), n = Float(w * h)
        let (ma, mb) = (Float(a.reduce(0.0) { $0 + Double($1) }) / n, Float(b.reduce(0.0) { $0 + Double($1) }) / n)
        var (ar, ai) = ([Float](repeating: 0, count: w * h), [Float](repeating: 0, count: w * h))
        for y in 0..<h { for x in 0..<w { ar[y * w + x] = (a[y * w + x] - ma) * wy[y] * wx[x]; ai[y * w + x] = (b[y * w + x] - mb) * wy[y] * wx[x] } }
        transform(&ar, &ai, w, h, inverse: false)
        // a's transform times b's turned over, each frequency by its size (the phase alone is left), the fine
        // ones (noise) and the very coarsest (the light's fall across the frame) left out.
        func kept(_ n: Int) -> [Float] { (0..<n).map { let f = Float($0 <= n / 2 ? $0 : $0 - n) / Float(n); return exp(-(f / cut) * (f / cut)) } }
        let (kx, ky) = (kept(w), kept(h)), low = 1.5 / Float(min(w, h))
        var most: Float = 0
        for pass in 0..<2 {
            for y in 0...(h / 2) {
                let v = (h - y) % h, fy = Float(y) / Float(h)
                for x in 0..<w {
                    let u = (w - x) % w, i = y * w + x, j = v * w + u
                    if j < i { continue }
                    if pass == 0 {
                        let (fr, fi, gr, gi) = (ar[i], ai[i], ar[j], ai[j])
                        let (pr, pi, qr, qi) = ((fr + gr) / 2, (fi - gi) / 2, (fi + gi) / 2, (gr - fr) / 2)
                        let (xr, xi) = (pr * qr + pi * qi, pi * qr - pr * qi)
                        (ar[i], ai[i]) = (xr, xi); (ar[j], ai[j]) = (xr, -xi)
                        most = max(most, (xr * xr + xi * xi).squareRoot())
                    } else {
                        let fx = Float(x <= w / 2 ? x : x - w) / Float(w), r = (fx * fx + fy * fy).squareRoot()
                        let k = r > low ? kx[x] * ky[y] / ((ar[i] * ar[i] + ai[i] * ai[i]).squareRoot() + 1e-3 * most + 1e-30) : 0
                        ar[i] *= k; ai[i] *= k
                        if j != i { ar[j] *= k; ai[j] *= k }
                    }
                }
            }
        }
        transform(&ar, &ai, w, h, inverse: true)
        var (best, at) = (-Float.infinity, 0)
        var (sum, squares) = (0.0, 0.0)
        for i in 0..<(w * h) {
            if ar[i] > best { (best, at) = (ar[i], i) }
            sum += Double(ar[i]); squares += Double(ar[i]) * Double(ar[i])
        }
        let mean = sum / Double(w * h), spread = max(squares / Double(w * h) - mean * mean, 1e-30).squareRoot()
        let (px, py) = (at % w, at / w)
        // The top of the parabola through the best and the two beside it.
        func top(_ m: Float, _ z: Float, _ p: Float) -> Float {
            let d = m - 2 * z + p
            return d == 0 ? 0 : 0.5 * (m - p) / d
        }
        var sx = Float(px) + top(ar[py * w + (px + w - 1) % w], best, ar[py * w + (px + 1) % w])
        var sy = Float(py) + top(ar[((py + h - 1) % h) * w + px], best, ar[((py + 1) % h) * w + px])
        if sx > Float(w) / 2 { sx -= Float(w) }
        if sy > Float(h) / 2 { sy -= Float(h) }
        return (-sx, -sy, Float((Double(best) - mean) / spread))
    }

    /// A frame's place beside the reference: the whole's shift, and each tile's beside it on a grid `across` × `down`.
    struct Place {
        var dx: Float = 0
        var dy: Float = 0
        var across = 1
        var down = 1
        /// Each tile's shift less the whole's, x then y.
        var tiles: [Float] = [0, 0]
        /// Whether the whole's shift stood out: a frame that shows something else has none.
        var found = false

        /// The shift at (`x`, `y`) of a picture `w` × `h`.
        @inline(__always)
        func at(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ t: UnsafeBufferPointer<Float>) -> (dx: Float, dy: Float) {
            if across == 1 && down == 1 { return (dx + t[0], dy + t[1]) }
            let fx = min(max((Float(x) + 0.5) * Float(across) / Float(w) - 0.5, 0), Float(across - 1))
            let fy = min(max((Float(y) + 0.5) * Float(down) / Float(h) - 0.5, 0), Float(down - 1))
            let x0 = min(Int(fx), max(across - 2, 0)), y0 = min(Int(fy), max(down - 2, 0)), x1 = min(x0 + 1, across - 1), y1 = min(y0 + 1, down - 1)
            let (u, v) = (fx - Float(x0), fy - Float(y0))
            func mix(_ k: Int) -> Float {
                (t[(y0 * across + x0) * 2 + k] * (1 - u) + t[(y0 * across + x1) * 2 + k] * u) * (1 - v)
                    + (t[(y1 * across + x0) * 2 + k] * (1 - u) + t[(y1 * across + x1) * 2 + k] * u) * v
            }
            return (dx + mix(0), dy + mix(1))
        }
    }

    /// How far the whole's best shift must stand above the others to be believed, in their spread (noise alone
    /// reaches about 5).
    static let believed: Float = 9
    /// The tiles' spacing, and the most a tile may lie from the whole's shift.
    static let tile = 256
    static let most: Float = 6

    /// Where `frame`'s picture lies beside `reference`'s, both `w` × `h` (a mosaic's greys, one a 2 × 2).
    static func place(_ reference: [Float], _ frame: [Float], _ w: Int, _ h: Int) -> Place {
        // The whole: on the middle, at half the size when that leaves enough.
        let f = min(w, h) >= 1024 ? 2 : 1
        let (sw, sh) = (w / f, h / f), (pw, ph) = (power(sw), power(sh)), (x0, y0) = ((sw - pw) / 2, (sh - ph) / 2)
        func middle(_ g: [Float]) -> [Float] {
            var out = [Float](repeating: 0, count: pw * ph)
            for y in 0..<ph { for x in 0..<pw {
                var s: Float = 0
                for v in 0..<f { for u in 0..<f { s += g[((y + y0) * f + v) * w + (x + x0) * f + u] } }
                out[y * pw + x] = s
            } }
            return out
        }
        guard pw >= 32, ph >= 32 else { return Place() }
        let whole = shift(middle(reference), middle(frame), pw, ph, cut: 0.08 * Float(f))
        guard whole.peak >= believed else { return Place() }
        var place = Place(dx: whole.dx * Float(f), dy: whole.dy * Float(f), found: true)
        let win = min(2 * tile, power(min(w, h)))
        guard win >= 64 else { return place }
        let (across, down) = (max(w / tile, 1), max(h / tile, 1)), (ix, iy) = (Int(place.dx.rounded()), Int(place.dy.rounded()))
        var tiles = [Float](repeating: 0, count: across * down * 2)
        reference.withUnsafeBufferPointer { r in frame.withUnsafeBufferPointer { g in tiles.withUnsafeMutableBufferPointer { tiles in
            Parallel.each(across * down) { k in
                let (i, j) = (k % across, k / across)
                let ax = min(max(Int((Float(i) + 0.5) * Float(w) / Float(across)) - win / 2, 0), w - win)
                let ay = min(max(Int((Float(j) + 0.5) * Float(h) / Float(down)) - win / 2, 0), h - win)
                let bx = min(max(ax + ix, 0), w - win), by = min(max(ay + iy, 0), h - win)
                var (a, b) = ([Float](repeating: 0, count: win * win), [Float](repeating: 0, count: win * win))
                for y in 0..<win { for x in 0..<win { a[y * win + x] = r[(ay + y) * w + ax + x]; b[y * win + x] = g[(by + y) * w + bx + x] } }
                let s = shift(a, b, win, win, cut: 0.12)
                let (dx, dy) = (Float(bx - ax) + s.dx - place.dx, Float(by - ay) + s.dy - place.dy)
                if (dx * dx + dy * dy).squareRoot() < most { (tiles[k * 2], tiles[k * 2 + 1]) = (dx, dy) }
            }
        } } }
        if across >= 3, down >= 3 {
            // A tile far from the middle of the nine around it is taken to it; then the grid is smoothed a little.
            var kept = tiles
            for j in 0..<down { for i in 0..<across {
                var near: [[Float]] = [[], []]
                for v in -1...1 { for u in -1...1 {
                    let k = (min(max(j + v, 0), down - 1) * across + min(max(i + u, 0), across - 1)) * 2
                    near[0].append(tiles[k]); near[1].append(tiles[k + 1])
                } }
                let (mx, my) = (Planes.median(&near[0]), Planes.median(&near[1])), k = (j * across + i) * 2
                if ((tiles[k] - mx) * (tiles[k] - mx) + (tiles[k + 1] - my) * (tiles[k + 1] - my)).squareRoot() > 1 { (kept[k], kept[k + 1]) = (mx, my) }
            } }
            let g = Planes.gaussian(0.6), r = g.count / 2
            for c in 0..<2 {
                var mid = [Float](repeating: 0, count: across * down)
                for j in 0..<down { for i in 0..<across { for t in 0..<g.count { mid[j * across + i] += g[t] * kept[(j * across + min(max(i + t - r, 0), across - 1)) * 2 + c] } } }
                for j in 0..<down { for i in 0..<across {
                    var s: Float = 0
                    for t in 0..<g.count { s += g[t] * mid[min(max(j + t - r, 0), down - 1) * across + i] }
                    tiles[(j * across + i) * 2 + c] = s
                } }
            }
        }
        (place.across, place.down, place.tiles) = (across, down, tiles)
        return place
    }
}
