// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The linear picture the develop takes: camera-native linear RGB, 1 at the sensor's saturation, alpha the fraction
// of the pixel that clipped there. Its reductions and its orientation are Tonalité's server's (tonality-editor,
// crates/engine/src/lib.rs: `RgbaF32::downsampled`, `oriented`; crates/engine/src/ingest.rs: `downsample`, with
// shaders/ingest/downsample.wgsl and resample.wgsl), translated: a proxy made here is the proxy the server sends.

import Foundation

/// RGBA in single precision, row-major from the top left.
public struct LinearPicture: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var data: [Float]

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height * 4)
        (self.width, self.height, self.data) = (width, height, data)
    }

    /// The rectangle of the picture, clamped to it.
    public func cropped(_ r: RawMosaic.Rect) -> LinearPicture {
        let x = min(max(r.x, 0), width), y = min(max(r.y, 0), height)
        let w = min(r.width, width - x), h = min(r.height, height - y)
        if (x, y, w, h) == (0, 0, width, height) { return self }
        var out = [Float](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            let from = ((y + row) * width + x) * 4
            out.replaceSubrange((row * w * 4)..<((row + 1) * w * 4), with: data[from..<(from + w * 4)])
        }
        return LinearPicture(width: w, height: h, data: out)
    }

    /// Oriented by the server's `flip` (`Orientation`).
    public func oriented(_ flip: Int) -> LinearPicture {
        let flip = flip & 7
        if flip == 0 { return self }
        let (nw, nh) = Orientation.size(width: width, height: height, flip: flip)
        var out = [Float](repeating: 0, count: data.count)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for ny in 0..<nh {
                    for nx in 0..<nw {
                        let s = Orientation.source(x: nx, y: ny, width: width, height: height, flip: flip)
                        let i = (s.y * width + s.x) * 4, o = (ny * nw + nx) * 4
                        dst[o] = src[i]; dst[o + 1] = src[i + 1]; dst[o + 2] = src[i + 2]; dst[o + 3] = src[i + 3]
                    }
                }
            }
        }
        return LinearPicture(width: nw, height: nh, data: out)
    }

    /// Every value as a texture of half floats stores it (`Half.Storage`).
    public func stored(_ storage: Half.Storage) -> LinearPicture {
        var out = self
        out.data.withUnsafeMutableBufferPointer { d in for i in 0..<d.count { d[i] = Half.value(Half.bits(d[i], storage)) } }
        return out
    }

    /// The server's GPU reduction to a long edge of at most `longEdge` (never enlarged): halved by 2 × 2 boxes while
    /// both sides stay at least twice the target, then resampled bilinearly to the exact size. Every step stores half
    /// floats, as the server's textures do.
    public func reduced(longEdge: Int, storage: Half.Storage = .reference) -> LinearPicture {
        let (tw, th) = Self.reducedSize(width: width, height: height, longEdge: longEdge)
        return reduced(to: tw, th, storage)
    }

    /// The size `reduced` gives a picture of `width` × `height`: the server's `downsample`, in double precision as
    /// there (`long_edge as f64 / sw.max(sh) as f64`, `.min(1.0)`; `(sw as f64 * scale).round() as u32`, `.max(1)`;
    /// Rust's `round` is half away from zero, as `rounded()` is).
    public static func reducedSize(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let scale = min(Double(longEdge) / Double(max(width, height)), 1.0)
        return (max(Int((Double(width) * scale).rounded()), 1), max(Int((Double(height) * scale).rounded()), 1))
    }

    func reduced(to tw: Int, _ th: Int, _ storage: Half.Storage) -> LinearPicture {
        var cur = self
        while cur.width >= tw * 2, cur.height >= th * 2 { cur = cur.halved().stored(storage) }
        if cur.width != tw || cur.height != th { cur = cur.resampled(width: tw, height: th).stored(storage) }
        return cur
    }

    /// A picture from a texture's half floats: `width` × `height` RGBA, `rowValues` values from one row's start to
    /// the next's (at least 4 × `width`).
    public init(halves: UnsafeBufferPointer<UInt16>, width: Int, height: Int, rowValues: Int? = nil) {
        let row = rowValues ?? width * 4
        precondition(row >= width * 4 && halves.count >= row * (height - 1) + width * 4)
        var data = [Float](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBufferPointer { d in
            for y in 0..<height { for i in 0..<(width * 4) { d[y * width * 4 + i] = Half.value(halves[y * row + i]) } }
        }
        self.init(width: width, height: height, data: data)
    }

    /// `reduced`, from a texture's half floats: the first halving reads them as they are, so that a sensor's whole
    /// picture is never held as single precision (four times the mosaic's bytes).
    public static func reduced(halves: UnsafeBufferPointer<UInt16>, width: Int, height: Int, rowValues: Int? = nil,
                               longEdge: Int, storage: Half.Storage = .reference) -> LinearPicture {
        let (tw, th) = reducedSize(width: width, height: height, longEdge: longEdge)
        guard width >= tw * 2, height >= th * 2 else {
            return LinearPicture(halves: halves, width: width, height: height, rowValues: rowValues).reduced(to: tw, th, storage)
        }
        let row = rowValues ?? width * 4
        let (nw, nh) = ((width + 1) / 2, (height + 1) / 2)
        var out = [Float](repeating: 0, count: nw * nh * 4)
        out.withUnsafeMutableBufferPointer { dst in
            for y in 0..<nh {
                let r0 = 2 * y * row, r1 = min(2 * y + 1, height - 1) * row
                for x in 0..<nw {
                    let x0 = 2 * x * 4, x1 = min(2 * x + 1, width - 1) * 4
                    for c in 0..<4 {
                        // `halved`, value for value.
                        var acc = Half.value(halves[r0 + x0 + c])
                        acc += Half.value(halves[r0 + x1 + c])
                        acc += Half.value(halves[r1 + x0 + c])
                        acc += Half.value(halves[r1 + x1 + c])
                        dst[(y * nw + x) * 4 + c] = Half.value(Half.bits(acc * 0.25, storage))
                    }
                }
            }
        }
        return LinearPicture(width: nw, height: nh, data: out).reduced(to: tw, th, storage)
    }

    /// `ingest/downsample.wgsl`: each pixel the mean of a 2 × 2 box, reads past the edge clamped to it.
    func halved() -> LinearPicture {
        let (nw, nh) = ((width + 1) / 2, (height + 1) / 2)
        var out = [Float](repeating: 0, count: nw * nh * 4)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<nh {
                    let y0 = 2 * y, y1 = min(2 * y + 1, height - 1)
                    for x in 0..<nw {
                        let x0 = 2 * x, x1 = min(2 * x + 1, width - 1)
                        for c in 0..<4 {
                            // The shader's order: (0,0), (1,0), (0,1), (1,1), then a quarter.
                            var acc = src[(y0 * width + x0) * 4 + c]
                            acc += src[(y0 * width + x1) * 4 + c]
                            acc += src[(y1 * width + x0) * 4 + c]
                            acc += src[(y1 * width + x1) * 4 + c]
                            dst[(y * nw + x) * 4 + c] = acc * 0.25
                        }
                    }
                }
            }
        }
        return LinearPicture(width: nw, height: nh, data: out)
    }

    /// `ingest/resample.wgsl` (tonality-editor, branch `resample-explicit`, INGEST_GENERATION 9; its docs/PEER.md,
    /// S-71): a bilinear read at each output pixel's centre, the edge clamped, written out in plain arithmetic as the
    /// shader now is, so that every GPU and this CPU compute the same values (read through a hardware sampler, whose
    /// weights are fixed point of the vendor's choosing, the same proxy came out different on each GPU). Output pixel
    /// `i` of `out` is centred at source position ((2i + 1)·in − out) / (2·out) in each direction: the texel at its
    /// floor and the next, each clamped into the picture, blended by the fraction as `a + (b − a)·t`, single
    /// precision throughout; the floor and the fraction are found in integers, never from a float. The same expression
    /// in the same order as the shader and the server's twin on the CPU, `RgbaF32::resampled` (crates/engine/src/lib.rs).
    /// Never enlarges, as the server's asserts: `in ≥ out`, so `num` is never negative (were it, Swift's `/` truncates
    /// toward zero as WGSL's signed division does). The half-float store that follows is the caller's (`stored`).
    func resampled(width tw: Int, height th: Int) -> LinearPicture {
        precondition(tw > 0 && th > 0 && tw <= width && th <= height, "the resample never enlarges")
        // Each output coordinate's two source texels and its fraction, once per column and once per row.
        func places(_ out: Int, _ size: Int) -> [(Int, Int, Float)] {
            let twoOut = 2 * out
            return (0..<out).map { i in
                let num = (2 * i + 1) * size - out
                let base = num / twoOut
                let t = Float(num - base * twoOut) / Float(twoOut)
                return (min(max(base, 0), size - 1), min(max(base + 1, 0), size - 1), t)
            }
        }
        let xs = places(tw, width), ys = places(th, height)
        var out = [Float](repeating: 0, count: tw * th * 4)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for (y, (y0, y1, ty)) in ys.enumerated() {
                    for (x, (x0, x1, tx)) in xs.enumerated() {
                        for c in 0..<4 {
                            let c00 = src[(y0 * width + x0) * 4 + c], c10 = src[(y0 * width + x1) * 4 + c]
                            let c01 = src[(y1 * width + x0) * 4 + c], c11 = src[(y1 * width + x1) * 4 + c]
                            let top = c00 + (c10 - c00) * tx
                            let bottom = c01 + (c11 - c01) * tx
                            dst[(y * tw + x) * 4 + c] = top + (bottom - top) * ty
                        }
                    }
                }
            }
        }
        return LinearPicture(width: tw, height: th, data: out)
    }

    /// The server's area-weighted reduction on the CPU (`RgbaF32::downsampled`): what makes a smaller proxy from the
    /// largest one asked for. Never enlarges.
    public func areaReduced(longEdge: Int) -> LinearPicture {
        let scale = min(Double(longEdge) / Double(max(width, height)), 1)
        if scale >= 1 { return self }
        let dw = max(Int((Double(width) * scale).rounded()), 1), dh = max(Int((Double(height) * scale).rounded()), 1)
        let wx = Self.areaWeights(width, dw), wy = Self.areaWeights(height, dh)
        var tmp = [Float](repeating: 0, count: dw * height * 4)
        for y in 0..<height {
            for (x, taps) in wx.enumerated() {
                for (s, w) in taps { for c in 0..<4 { tmp[(y * dw + x) * 4 + c] += data[(y * width + s) * 4 + c] * w } }
            }
        }
        var out = [Float](repeating: 0, count: dw * dh * 4)
        for (y, taps) in wy.enumerated() {
            for (s, w) in taps { for x in 0..<dw { for c in 0..<4 { out[(y * dw + x) * 4 + c] += tmp[(s * dw + x) * 4 + c] * w } } }
        }
        return LinearPicture(width: dw, height: dh, data: out)
    }

    /// For each of `dst` cells over `src` samples: the samples it covers and the share of the cell each is (the
    /// server's `area_weights`).
    static func areaWeights(_ src: Int, _ dst: Int) -> [[(Int, Float)]] {
        let ratio = Double(src) / Double(dst)
        return (0..<dst).map { d in
            let start = Double(d) * ratio, end = Double(d + 1) * ratio
            var taps: [(Int, Float)] = []
            var s = Int(start.rounded(.down))
            while s < src, Double(s) < end {
                let cover = min(end, Double(s + 1)) - max(start, Double(s))
                if cover > 0 { taps.append((s, Float(cover / ratio))) }
                s += 1
            }
            return taps
        }
    }
}

/// IEEE 754 half floats by their bits (`Float16` is not on every platform this builds for).
public enum Half {
    /// How a GPU turns a value into the half float its texture holds. WebGPU and Metal leave the choice to the
    /// GPU: the reference vectors' Mac cuts the value off toward zero (measured 2026-12-20 on an Intel MacBook Pro,
    /// AMD Radeon Pro 5500M, through wgpu and through Metal: every value of the server's ingest came out at or one
    /// step under the nearest), and so do the server's own NVIDIA under Vulkan and its software renderer (the
    /// server's PEER.md, S-38, 2026-12-22); others may round to the nearest. One step is 1/1024 of the value at
    /// most. A reference vector made since 2026-12-26 says which its GPU did (`halfRounding`, measured by
    /// dev/reference's probe; docs/TESTING.md, "The RAW decode"); the phone's own GPU is not measured yet.
    public enum Storage: Sendable {
        case nearest
        case towardZero
        /// What the Mac that makes the reference vectors does, and what a vector that doesn't say is taken as.
        public static let reference = Storage.towardZero

        /// A vector's `halfRounding`: "towardZero" or "nearest"; anything else is nil.
        public static func named(_ name: String) -> Storage? {
            switch name {
            case "towardZero": return .towardZero
            case "nearest": return .nearest
            default: return nil
            }
        }
    }

    /// The half float's bits for `value`: the nearest (ties to even; beyond its range, infinity), or the next toward
    /// zero (beyond its range, the largest).
    @inline(__always) public static func bits(_ value: Float, _ storage: Storage = .nearest) -> UInt16 {
        let b = value.bitPattern
        let sign = UInt16((b >> 16) & 0x8000)
        let exponent = Int((b >> 23) & 0xFF)
        var mantissa = b & 0x7F_FFFF
        let up = storage == .nearest
        if exponent == 255 { return sign | 0x7C00 | (mantissa != 0 ? 0x200 : 0) }
        let e = exponent - 127 + 15
        if e >= 31 { return up ? sign | 0x7C00 : sign | 0x7BFF }
        if e <= 0 {
            if e < -10 { return sign }
            mantissa |= 0x80_0000
            let shift = UInt32(14 - e)
            var half = mantissa >> shift
            let rest = mantissa & ((1 << shift) - 1), midpoint = UInt32(1) << (shift - 1)
            if up, rest > midpoint || (rest == midpoint && half & 1 == 1) { half += 1 }
            return sign | UInt16(half)
        }
        var half = UInt32(e) << 10 | mantissa >> 13
        let rest = mantissa & 0x1FFF
        if up, rest > 0x1000 || (rest == 0x1000 && half & 1 == 1) { half += 1 }  // a carry rolls into the exponent, rightly
        return sign | UInt16(half)
    }

    @inline(__always) public static func value(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let e = UInt32(bits >> 10) & 0x1F, m = UInt32(bits & 0x3FF)
        if e == 0 {
            if m == 0 { return Float(bitPattern: sign) }
            return (sign != 0 ? -1 : 1) * Float(m) * 0x1p-24
        }
        if e == 31 { return Float(bitPattern: sign | 0x7F80_0000 | m << 13) }
        return Float(bitPattern: sign | (e + 112) << 23 | m << 13)
    }
}
