// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A little-endian classic TIFF, from TIFF 6.0: directories and their values first, after the 8-byte header, then each
// directory's pixels as one strip, as Tonalité's DNG writer lays its file out (tonality-editor,
// crates/raw/src/dng_write.rs) so that readers looking for the directories near the start find them. A directory's
// size doesn't depend on the offsets it holds, so they are placed in a second pass.

import Foundation

enum TIFF {
    struct Entry: Equatable {
        let tag: UInt16
        let kind: UInt16
        let count: UInt32
        let bytes: [UInt8]

        static func short(_ tag: UInt16, _ v: [UInt16]) -> Entry {
            Entry(tag: tag, kind: 3, count: UInt32(v.count), bytes: v.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        }

        static func long(_ tag: UInt16, _ v: [UInt32]) -> Entry {
            Entry(tag: tag, kind: 4, count: UInt32(v.count), bytes: v.flatMap(le32))
        }

        static func bytes(_ tag: UInt16, _ v: [UInt8]) -> Entry {
            Entry(tag: tag, kind: 1, count: UInt32(v.count), bytes: v)
        }

        static func ascii(_ tag: UInt16, _ s: String) -> Entry {
            let b = Array(s.utf8.filter { $0 < 0x80 && $0 != 0 }) + [0]
            return Entry(tag: tag, kind: 2, count: UInt32(b.count), bytes: b)
        }

        /// Rationals over 10⁶, six decimals, as Tonalité writes its matrices.
        static func rational(_ tag: UInt16, _ v: [Double]) -> Entry {
            Entry(tag: tag, kind: 5, count: UInt32(v.count),
                  bytes: v.flatMap { le32(UInt32(max(0, min(Double(UInt32.max), ($0 * 1e6).rounded())))) + le32(1_000_000) })
        }

        static func srational(_ tag: UInt16, _ v: [Double]) -> Entry {
            Entry(tag: tag, kind: 10, count: UInt32(v.count),
                  bytes: v.flatMap { le32(UInt32(bitPattern: Int32(max(-2e9, min(2e9, ($0 * 1e6).rounded()))))) + le32(1_000_000) })
        }
    }

    struct IFD {
        var entries: [Entry]
        /// The directory's one strip: StripOffsets (273) is pointed at it.
        var pixels: Data
    }

    static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }

    /// The file: `ifds` in order (the first is IFD0, the only one in the chain), each directory's strip after all
    /// the directories. `links` gives, from every directory's offset, entries to put in place (SubIFDs).
    static func file(_ ifds: [IFD], links: ([Int]) -> [Int: [Entry]]) -> Data {
        var ifds = ifds
        for i in ifds.indices { ifds[i].entries.sort { $0.tag < $1.tag } }
        func size(_ e: [Entry]) -> Int {
            2 + 12 * e.count + 4 + e.reduce(0) { $0 + ($1.bytes.count > 4 ? $1.bytes.count + $1.bytes.count % 2 : 0) }
        }
        // Where each directory goes, then each strip.
        var at = 8
        var dirs: [Int] = []
        for ifd in ifds { dirs.append(at); at += size(ifd.entries); at += at % 2 }
        var strips: [Int] = []
        for ifd in ifds { at += at % 2; strips.append(at); at += ifd.pixels.count }
        // The offsets, in place: none changes a directory's size.
        let linked = links(dirs)
        for i in ifds.indices {
            var entries = ifds[i].entries.map { $0.tag == 273 ? Entry.long(273, [UInt32(strips[i])]) : $0 }
            for l in linked[i] ?? [] {
                if let k = entries.firstIndex(where: { $0.tag == l.tag }) { entries[k] = l }
            }
            ifds[i].entries = entries
        }
        var out = Data(capacity: at)
        out += [0x49, 0x49, 42, 0] + le32(8)
        for (i, ifd) in ifds.enumerated() {
            out.count = dirs[i]
            var values = Data()
            var valuesAt = dirs[i] + 2 + 12 * ifd.entries.count + 4
            out += [UInt8(ifd.entries.count & 0xFF), UInt8(ifd.entries.count >> 8)]
            for e in ifd.entries {
                out += [UInt8(e.tag & 0xFF), UInt8(e.tag >> 8), UInt8(e.kind & 0xFF), UInt8(e.kind >> 8)] + le32(e.count)
                if e.bytes.count <= 4 {
                    out += e.bytes + [UInt8](repeating: 0, count: 4 - e.bytes.count)
                } else {
                    out += le32(UInt32(valuesAt))
                    values += e.bytes
                    valuesAt += e.bytes.count
                    if e.bytes.count % 2 == 1 { values.append(0); valuesAt += 1 }
                }
            }
            out += le32(0)                         // no next directory: the others are SubIFDs
            out += values
        }
        for (i, ifd) in ifds.enumerated() {
            out.count = strips[i]
            out += ifd.pixels
        }
        return out
    }
}
