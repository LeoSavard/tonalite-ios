// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A mosaic as a file, for the tools that compare the phone's decode with the server's (docs/TESTING.md, "The RAW
// decode"): `raw-unpack` writes one from a RAW file, the reference harness (dev/reference/src/ingest.rs) reads it and
// runs the server's ingest on it, and the LibRaw oracle's dumps are brought to the same form.
//
// Little-endian: "TNLMOSA1"; u32 width, height, period; i32 flip; i32 crop x, y, width, height (width 0: none);
// f32 black × 4; f32 white; f32 as-shot multipliers × 3; u8 pattern × 36 (6 × 6, row-major); then the samples, u16.

import Foundation

public enum MosaicFile {
    static let magic = Array("TNLMOSA1".utf8)
    static let header = 8 + 16 + 16 + 16 + 4 + 12 + 36

    public static func write(_ m: RawMosaic, wb: [Float], to url: URL) throws {
        precondition(wb.count == 3)
        var out = Data(capacity: header + m.data.count * 2)
        out.append(contentsOf: magic)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func f32(_ v: Float) { u32(v.bitPattern) }
        u32(UInt32(m.width)); u32(UInt32(m.height)); u32(UInt32(m.period)); u32(UInt32(bitPattern: Int32(m.flip)))
        let c = m.crop ?? RawMosaic.Rect(x: 0, y: 0, width: 0, height: 0)
        u32(UInt32(c.x)); u32(UInt32(c.y)); u32(UInt32(c.width)); u32(UInt32(c.height))
        m.black.forEach(f32)
        f32(m.white)
        wb.forEach(f32)
        out.append(contentsOf: m.pattern)
        m.data.withUnsafeBufferPointer { p in
            if 1.littleEndian == 1 {
                out.append(UnsafeBufferPointer(start: UnsafeRawPointer(p.baseAddress!).assumingMemoryBound(to: UInt8.self), count: p.count * 2))
            } else {
                for v in p { out.append(UInt8(v & 0xFF)); out.append(UInt8(v >> 8)) }
            }
        }
        try out.write(to: url, options: .atomic)
    }

    public static func read(_ url: URL) throws -> (mosaic: RawMosaic, wb: [Float]) {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        guard d.count >= header, Array(d.prefix(8)) == magic else { throw Ingest.Failure("\(url.lastPathComponent) is not a mosaic file") }
        return try d.withUnsafeBytes { b -> (RawMosaic, [Float]) in
            func u32(_ at: Int) -> UInt32 { UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24 }
            func f32(_ at: Int) -> Float { Float(bitPattern: u32(at)) }
            let (w, h) = (Int(u32(8)), Int(u32(12)))
            guard b.count == header + w * h * 2 else { throw Ingest.Failure("\(url.lastPathComponent): \(b.count) bytes for \(w) × \(h)") }
            let crop = RawMosaic.Rect(x: Int(u32(24)), y: Int(u32(28)), width: Int(u32(32)), height: Int(u32(36)))
            var data = [UInt16](repeating: 0, count: w * h)
            for i in 0..<(w * h) { data[i] = UInt16(b[header + 2 * i]) | UInt16(b[header + 2 * i + 1]) << 8 }
            let m = RawMosaic(
                width: w, height: h, data: data, black: (0..<4).map { f32(40 + 4 * $0) }, white: f32(56),
                pattern: (0..<36).map { b[72 + $0] }, period: Int(u32(16)), flip: Int(Int32(bitPattern: u32(20))),
                crop: crop.width > 0 ? crop : nil)
            return (m, (0..<3).map { f32(60 + 4 * $0) })
        }
    }
}
