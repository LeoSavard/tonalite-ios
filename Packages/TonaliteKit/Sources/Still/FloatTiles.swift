// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a floating-point DNG's tiles are made of (DNG 1.7.1, "Floating Point Image Data", "Compression",
// "Predictor"), as Tonalité writes them (tonality-editor, crates/raw/src/dng_write.rs, the owner's: 16-bit IEEE
// floats, 256² tiles, Deflate with the floating-point predictor of Adobe's TIFF Technical Note 3): half floats,
// the predictor, and a zlib stream (RFC 1950) around Deflate (RFC 1951). Deflate is Apple's where it is (the
// Compression framework); elsewhere stored blocks, which every zlib reader inflates. Plain Swift otherwise.

import Foundation
#if canImport(Compression)
import Compression
#endif

enum FloatTiles {
    static let edge = 256

    /// An IEEE half float's bits, rounded to the nearest (ties to even); beyond the largest half, infinity.
    static func half(_ f: Float) -> UInt16 {
        let bits = f.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xFF), mant = bits & 0x7F_FFFF
        if exp == 0xFF { return sign | 0x7C00 | (mant != 0 ? 0x200 : 0) }   // infinity, NaN
        let e = exp - 127 + 15
        if e >= 31 { return sign | 0x7C00 }
        if e <= 0 {
            // A subnormal half, or zero.
            guard e >= -10 else { return sign }
            let m = mant | 0x80_0000
            let shift = UInt32(14 - e)
            var h = m >> shift
            let rest = m & ((1 << shift) - 1), halfway = UInt32(1) << (shift - 1)
            if rest > halfway || (rest == halfway && h & 1 == 1) { h += 1 }
            return sign | UInt16(h)
        }
        var h = UInt32(e) << 10 | mant >> 13
        let rest = mant & 0x1FFF
        if rest > 0x1000 || (rest == 0x1000 && h & 1 == 1) { h += 1 }       // may carry into the exponent: right
        return sign | UInt16(h)
    }

    /// TIFF Technical Note 3's floating-point predictor on one row of `samples` little-endian values of two bytes:
    /// the bytes regrouped most significant first across the row, then differenced with a stride of `spp`.
    static func predict(_ row: inout [UInt8], samples: Int, spp: Int) {
        var shuffled = [UInt8](repeating: 0, count: row.count)
        for i in 0..<samples {
            shuffled[i] = row[i * 2 + 1]
            shuffled[samples + i] = row[i * 2]
        }
        var j = shuffled.count - 1
        while j >= spp { shuffled[j] = shuffled[j] &- shuffled[j - spp]; j -= 1 }
        row = shuffled
    }

    /// The inverse of `predict`: for reading back.
    static func unpredict(_ row: inout [UInt8], samples: Int, spp: Int) {
        for j in spp..<row.count { row[j] = row[j] &+ row[j - spp] }
        var out = [UInt8](repeating: 0, count: row.count)
        for i in 0..<samples {
            out[i * 2 + 1] = row[i]
            out[i * 2] = row[samples + i]
        }
        row = out
    }

    /// A zlib stream of `data`: Deflate where the platform has it, stored blocks where not.
    static func zlib(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x9C]
        #if canImport(Compression)
        if let raw = deflate(data) { out += raw } else { out += stored(data) }
        #else
        out += stored(data)
        #endif
        let a = adler32(data)
        out += [UInt8(a >> 24), UInt8(a >> 16 & 0xFF), UInt8(a >> 8 & 0xFF), UInt8(a & 0xFF)]
        return out
    }

    /// Deflate's stored blocks: the bytes as they are, in blocks of at most 65 535.
    static func stored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(data.count + data.count / 65535 * 5 + 5)
        var i = 0
        repeat {
            let n = min(65535, data.count - i)
            let last: UInt8 = i + n >= data.count ? 1 : 0
            out += [last, UInt8(n & 0xFF), UInt8(n >> 8), UInt8(~n & 0xFF), UInt8((~n >> 8) & 0xFF)]
            out += data[i..<(i + n)]
            i += n
        } while i < data.count
        return out
    }

    static func adler32(_ data: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        var i = 0
        while i < data.count {
            let end = min(data.count, i + 5552)
            while i < end { a += UInt32(data[i]); b += a; i += 1 }
            a %= 65521; b %= 65521
        }
        return b << 16 | a
    }

    /// A half float's value.
    static func float(_ h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let e = Int(h >> 10 & 0x1F), m = Float(h & 0x3FF)
        if e == 0 { return sign * m * pow(2, -24) }
        if e == 31 { return m == 0 ? sign * .infinity : .nan }
        return sign * (1 + m / 1024) * pow(2, Float(e - 15))
    }

    /// One tile read back: `count` half floats' values, through Deflate and the predictor, `spp` to a pixel.
    static func read(_ z: [UInt8], edge: Int = edge, spp: Int = 3) -> [Float]? {
        let size = edge * edge * spp * 2
        #if canImport(Compression)
        guard var raw = inflate(z, count: size) else { return nil }
        #else
        guard var raw = unstored(z), raw.count == size else { return nil }
        #endif
        var out: [Float] = []
        out.reserveCapacity(edge * edge * spp)
        for y in 0..<edge {
            var row = Array(raw[(y * edge * spp * 2)..<((y + 1) * edge * spp * 2)])
            unpredict(&row, samples: edge * spp, spp: spp)
            for i in 0..<(edge * spp) { out.append(float(UInt16(row[i * 2]) | UInt16(row[i * 2 + 1]) << 8)) }
        }
        raw = []
        return out
    }

    /// A zlib stream of stored blocks, unwrapped (what `zlib` makes without Apple's Deflate).
    static func unstored(_ z: [UInt8]) -> [UInt8]? {
        var i = 2, out: [UInt8] = []
        while i + 5 <= z.count {
            let last = z[i] & 1, n = Int(z[i + 1]) | Int(z[i + 2]) << 8
            guard z[i] & 0b110 == 0, i + 5 + n <= z.count else { return nil }
            out += z[(i + 5)..<(i + 5 + n)]
            i += 5 + n
            if last == 1 { return out }
        }
        return nil
    }

    #if canImport(Compression)
    /// Raw Deflate (RFC 1951): what Apple's zlib encoder makes.
    static func deflate(_ data: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: data.count + data.count / 8 + 1024)
        let n = data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? Array(out[0..<n]) : nil
    }

    /// A zlib stream inflated: for reading back.
    static func inflate(_ z: [UInt8], count: Int) -> [UInt8]? {
        guard z.count > 6 else { return nil }
        let raw = Array(z[2..<(z.count - 4)])
        var out = [UInt8](repeating: 0, count: count)
        let n = raw.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == count ? out : nil
    }
    #endif
}
