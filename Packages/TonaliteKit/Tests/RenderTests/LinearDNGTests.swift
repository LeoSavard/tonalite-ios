// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Which DNGs keep their own BaselineExposure: the linear ones Tonalité's server decodes itself (LinearDNG).

#if canImport(Metal)
@testable import Decode
import Foundation
import Still
import Stitch
import Testing

@Suite("Linear DNGs")
struct LinearDNGTests {
    /// A DNG's IFDs and nothing else: IFD0 with DNGVersion, BaselineExposure when given, and one SubIFD holding the
    /// full-resolution image's photometric interpretation and compression.
    func dng(littleEndian: Bool, photometric: UInt16, compression: UInt16, baseline: (Int32, Int32)?) throws -> URL {
        var d = [UInt8]()
        func u16(_ v: UInt16) { d += littleEndian ? [UInt8(v & 0xFF), UInt8(v >> 8)] : [UInt8(v >> 8), UInt8(v & 0xFF)] }
        func u32(_ v: UInt32) { for k in littleEndian ? [0, 8, 16, 24] : [24, 16, 8, 0] { d.append(UInt8((v >> k) & 0xFF)) } }
        d += littleEndian ? [0x49, 0x49] : [0x4D, 0x4D]
        u16(42)
        u32(8)
        // IFD0 at 8: 2 or 3 entries, then the next-IFD offset; the SubIFD and the rational follow it.
        let entries = baseline == nil ? 2 : 3
        let sub = 8 + 2 + 12 * entries + 4
        let rational = sub + 2 + 12 * 3 + 4
        u16(UInt16(entries))
        u16(330); u16(4); u32(1); u32(UInt32(sub))                  // SubIFDs
        u16(50706); u16(1); u32(4); d += [1, 6, 0, 0]               // DNGVersion 1.6
        if baseline != nil { u16(50730); u16(10); u32(1); u32(UInt32(rational)) }  // BaselineExposure
        u32(0)
        u16(3)
        u16(254); u16(4); u32(1); u32(0)                            // NewSubfileType: full resolution
        u16(259); u16(3); u32(1); u16(compression); u16(0)
        u16(262); u16(3); u32(1); u16(photometric); u16(0)
        u32(0)
        if let (n, q) = baseline { u32(UInt32(bitPattern: n)); u32(UInt32(bitPattern: q)) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("linear-\(UUID()).dng")
        try Data(d).write(to: url)
        return url
    }

    @Test("A ProRAW's own BaselineExposure, in either byte order", arguments: [true, false])
    func proRAW(littleEndian: Bool) throws {
        let url = try dng(littleEndian: littleEndian, photometric: 34892, compression: 52546, baseline: (83, 100))
        #expect(LinearDNG.baselineExposure(url) == 0.83)
        let negative = try dng(littleEndian: littleEndian, photometric: 34892, compression: 52546, baseline: (-1, 2))
        #expect(LinearDNG.baselineExposure(negative) == -0.5)
    }

    @Test("A merge's DNG keeps its own BaselineExposure: half floats in Deflate tiles, as Tonalité writes")
    func merges() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("m-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try LinearDNGWriter(url: url, width: 300, height: 300, baselineExposure: 3.9)
        let rows = [Float](repeating: 0.01, count: 300 * 300 * 3)
        try rows.withUnsafeBufferPointer { try writer.append($0, rows: 300) }
        try writer.finish()
        #expect(abs((LinearDNG.baselineExposure(url) ?? 0) - 3.9) < 1e-6)
    }

    @Test("A camera's merge opens at the exposure the editor shows its frames at: the stand-in")
    func mergesMatchTheEditor() {
        #expect(Merge.editorExposure == Float(ImageDecoder.standInBaselineEV))
    }

    @Test("A mosaic DNG, a linear one stating none, or one out of range: Tonalité's stand-in instead")
    func others() throws {
        #expect(LinearDNG.baselineExposure(try dng(littleEndian: true, photometric: 32803, compression: 7, baseline: (35, 100))) == nil)
        #expect(LinearDNG.baselineExposure(try dng(littleEndian: true, photometric: 34892, compression: 52546, baseline: nil)) == nil)
        #expect(LinearDNG.baselineExposure(try dng(littleEndian: true, photometric: 34892, compression: 52546, baseline: (9, 1))) == nil)
        // Linear, but stored as the server doesn't decode it (uncompressed): LibRaw's, so the stand-in.
        #expect(LinearDNG.baselineExposure(try dng(littleEndian: true, photometric: 34892, compression: 1, baseline: (35, 100))) == nil)
    }
}
#endif
