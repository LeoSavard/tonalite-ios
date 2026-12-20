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
    public func reduced(longEdge: Int, storage: Half.Storage = .apple) -> LinearPicture {
        let scale = min(Double(longEdge) / Double(max(width, height)), 1)
        let tw = max(Int((Double(width) * scale).rounded()), 1), th = max(Int((Double(height) * scale).rounded()), 1)
        var cur = self
        while cur.width >= tw * 2, cur.height >= th * 2 { cur = cur.halved().stored(storage) }
        if cur.width != tw || cur.height != th { cur = cur.resampled(width: tw, height: th).stored(storage) }
        return cur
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

    /// `ingest/resample.wgsl`: a bilinear read at each output pixel's centre, the edge clamped (WebGPU's sampling
    /// rule). A GPU weights the four texels in fixed point: in steps of 1/256 on Apple's (measured 2026-12-20 through
    /// wgpu on an M-series Mac: with the weights rounded so, 4,316 of a proxy's 4,320 values are the GPU's to the bit;
    /// exact weights, 3,125), which is the least Vulkan and Metal promise and what most GPUs do.
    func resampled(width tw: Int, height th: Int) -> LinearPicture {
        @inline(__always) func q(_ w: Float) -> Float { (w * 256).rounded() / 256 }
        var out = [Float](repeating: 0, count: tw * th * 4)
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<th {
                    let v = (Float(y) + 0.5) / Float(th) * Float(height) - 0.5
                    let fy = v.rounded(.down), wy = q(v - fy)
                    let y0 = min(max(Int(fy), 0), height - 1), y1 = min(max(Int(fy) + 1, 0), height - 1)
                    for x in 0..<tw {
                        let u = (Float(x) + 0.5) / Float(tw) * Float(width) - 0.5
                        let fx = u.rounded(.down), wx = q(u - fx)
                        let x0 = min(max(Int(fx), 0), width - 1), x1 = min(max(Int(fx) + 1, 0), width - 1)
                        for c in 0..<4 {
                            let top = src[(y0 * width + x0) * 4 + c] * (1 - wx) + src[(y0 * width + x1) * 4 + c] * wx
                            let bottom = src[(y1 * width + x0) * 4 + c] * (1 - wx) + src[(y1 * width + x1) * 4 + c] * wx
                            dst[(y * tw + x) * 4 + c] = top * (1 - wy) + bottom * wy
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
    /// GPU: Apple's cut the value off toward zero (measured 2026-12-20 on an M-series Mac through wgpu and through
    /// Metal: every value of the server's ingest came out at or one step under the nearest), others round to the
    /// nearest. One step is 1/1024 of the value at most.
    public enum Storage: Sendable {
        case nearest
        case towardZero
        /// What an Apple GPU does: the phone's, and the Mac that makes the reference vectors.
        public static let apple = Storage.towardZero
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
