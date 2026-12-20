// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A TIFF file's directories, read: the container of a DNG and of most makers' RAW files. Written from the TIFF
// specification, Revision 6.0 (Adobe, 1992), section 2 ("TIFF Structure": the header, the image file directory, the
// twelve field types) and from "TIFF Technical Note 1: TIFF Trees" (Adobe PageMaker 6.0 TIFF Technical Notes, 1995:
// the SubIFDs field, tag 330, and the IFD type, 13; the note was not among the documents the citations were checked
// against on 2026-12-20, and DNG 1.7.1, chapter 2, "SubIFD Trees", names the field without its number). Nothing here is a translation of another reader
// (docs/CLEAN-ROOM.md). Plain Swift, tested on Linux.

import Foundation

public struct TIFFReader: Sendable {
    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// One 12-byte directory entry (TIFF 6.0, section 2, "IFD Entry"): its tag, its type, how many values, and where
    /// their bytes are in the file (the entry's own last four bytes when they fit there).
    public struct Field: Sendable, Equatable {
        public var tag: Int
        public var type: Int
        public var count: Int
        public var at: Int
    }

    public struct Directory: Sendable {
        public var fields: [Int: Field]
        /// The offset of the next directory in this chain, 0 at its end.
        public var next: Int
    }

    public let data: Data
    public let littleEndian: Bool
    /// The offset of the first directory.
    public let first: Int

    /// The bytes one value of each field type takes (TIFF 6.0, section 2, "Types": 1 BYTE, 2 ASCII, 3 SHORT, 4 LONG,
    /// 5 RATIONAL, 6 SBYTE, 7 UNDEFINED, 8 SSHORT, 9 SLONG, 10 SRATIONAL, 11 FLOAT, 12 DOUBLE; 13 IFD, a LONG that is
    /// a directory's offset, from Technical Note 1).
    static let sizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4]

    /// TIFF 6.0, section 2, "Image File Header": bytes 0–1 "II" (little-endian) or "MM" (big-endian), bytes 2–3 the
    /// number 42, bytes 4–7 the first directory's offset.
    public init(_ file: Data) throws {
        let d = file.startIndex == 0 ? file : Data(file)
        guard d.count >= 8, d[0] == d[1], d[0] == 0x49 || d[0] == 0x4D else { throw Failure("not a TIFF file") }
        (data, littleEndian) = (d, d[0] == 0x49)
        var header = (magic: 0, first: 0)
        d.withUnsafeBytes { b in
            header = (Self.integer(b, 2, 2, d[0] == 0x49), Self.integer(b, 4, 4, d[0] == 0x49))
        }
        guard header.magic == 42 else { throw Failure("not a TIFF file (\(header.magic) where 42 is expected)") }
        first = header.first
    }

    @inline(__always) static func integer(_ b: UnsafeRawBufferPointer, _ at: Int, _ size: Int, _ little: Bool) -> Int {
        var v = 0
        for i in 0..<size { v = v << 8 | Int(b[little ? at + size - 1 - i : at + i]) }
        return v
    }

    /// The directory at `offset` (TIFF 6.0, section 2, "Image File Directory": a 2-byte count of entries, the
    /// 12-byte entries, then the 4-byte offset of the next directory).
    public func directory(at offset: Int) throws -> Directory {
        try data.withUnsafeBytes { b -> Directory in
            guard offset > 0, offset + 2 <= b.count else { throw Failure("a directory outside the file (\(offset))") }
            let n = Self.integer(b, offset, 2, littleEndian)
            guard offset + 2 + n * 12 + 4 <= b.count else { throw Failure("a directory cut short (\(n) entries at \(offset))") }
            var fields: [Int: Field] = [:]
            for i in 0..<n {
                let e = offset + 2 + i * 12
                let type = Self.integer(b, e + 2, 2, littleEndian), count = Self.integer(b, e + 4, 4, littleEndian)
                guard type >= 1, type < Self.sizes.count else { continue }   // a type this reader doesn't know: skipped, as section 2 asks
                let bytes = Self.sizes[type] * count
                let at = bytes <= 4 ? e + 8 : Self.integer(b, e + 8, 4, littleEndian)
                guard at >= 0, at + bytes <= b.count else { continue }
                let tag = Self.integer(b, e, 2, littleEndian)
                if fields[tag] == nil { fields[tag] = Field(tag: tag, type: type, count: count, at: at) }
            }
            return Directory(fields: fields, next: Self.integer(b, offset + 2 + n * 12, 4, littleEndian))
        }
    }

    /// Every directory of the file: the main chain from the header, and the trees under each one's SubIFDs (tag
    /// 330), each with its own chain. At most `limit`, and none twice.
    public func directories(limit: Int = 64) -> [Directory] {
        var todo = [first], seen = Set<Int>(), found: [Directory] = []
        while let at = todo.popLast(), found.count < limit {
            guard at != 0, seen.insert(at).inserted, let d = try? directory(at: at) else { continue }
            found.append(d)
            // Last in, first out: this directory's own subdirectories before the next of its chain.
            todo.append(d.next)
            if let subs = integers(d, 330) { todo.append(contentsOf: subs.reversed()) }
        }
        return found
    }

    /// A field's values as numbers; nil when the directory has no such field or its type holds no numbers (ASCII).
    /// A rational is its quotient, 0 over 0 being 0. At most `limit` of them.
    public func numbers(_ d: Directory, _ tag: Int, limit: Int = .max) -> [Double]? {
        guard let f = d.fields[tag], f.type != 2, f.count > 0 else { return nil }
        let size = Self.sizes[f.type], little = littleEndian
        return data.withUnsafeBytes { b in
            (0..<min(f.count, limit)).map { i -> Double in
                let at = f.at + i * size
                func u(_ at: Int, _ n: Int) -> Int { Self.integer(b, at, n, little) }
                switch f.type {
                case 1, 7: return Double(b[at])
                case 6: return Double(Int8(bitPattern: b[at]))
                case 3: return Double(u(at, 2))
                case 8: return Double(Int16(truncatingIfNeeded: u(at, 2)))
                case 4, 13: return Double(u(at, 4))
                case 9: return Double(Int32(truncatingIfNeeded: u(at, 4)))
                case 5:
                    let den = u(at + 4, 4)
                    return den == 0 ? 0 : Double(u(at, 4)) / Double(den)
                case 10:
                    let den = Int32(truncatingIfNeeded: u(at + 4, 4))
                    return den == 0 ? 0 : Double(Int32(truncatingIfNeeded: u(at, 4))) / Double(den)
                case 11: return Double(Float(bitPattern: UInt32(truncatingIfNeeded: u(at, 4))))
                default:
                    let (a, c) = (UInt64(u(at, 4)), UInt64(u(at + 4, 4)))
                    return Double(bitPattern: little ? a | c << 32 : a << 32 | c)
                }
            }
        }
    }

    public func integers(_ d: Directory, _ tag: Int) -> [Int]? {
        numbers(d, tag)?.map { $0.isFinite ? Int($0.rounded()) : 0 }
    }

    public func integer(_ d: Directory, _ tag: Int) -> Int? { integers(d, tag)?.first }

    /// An ASCII field's text, to its first NUL (TIFF 6.0, section 2: "8-bit byte that contains a 7-bit ASCII code;
    /// the last byte must be NUL").
    public func text(_ d: Directory, _ tag: Int) -> String? {
        guard let f = d.fields[tag], f.type == 2, f.count > 0 else { return nil }
        let bytes = data.subdata(in: f.at..<(f.at + f.count)).prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
