// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The lossless mode of JPEG, decoded: what a DNG's tiles hold under Compression 7, and what several makers' RAW
// files wrap their samples in. Written from the standard itself, ITU-T Recommendation T.81 (09/92) | ISO/IEC
// 10918-1 ("Digital compression and coding of continuous-tone still images: requirements and guidelines"): Annex B
// (the markers and headers), Annex C (Huffman tables from their lists of code lengths), Annex F.2.2 (decoding a
// Huffman code and extending the bits after it) and Annex H (the lossless mode: the seven predictors, the point
// transform, the difference categories). Each constant below names its clause. Nothing here is a translation of
// another decoder (docs/CLEAN-ROOM.md). Plain Swift, tested on Linux.

import Foundation

public enum LosslessJPEG {
    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// What the frame header states (T.81, B.2.2): `width` samples a line for each of `components`, `height` lines,
    /// `precision` bits a sample.
    public struct Frame: Sendable, Equatable {
        public var width, height, components, precision: Int
    }

    // Marker codes (T.81, table B.1), each after a 0xFF byte.
    static let soi: UInt8 = 0xD8        // start of image
    static let eoi: UInt8 = 0xD9        // end of image
    static let sof3: UInt8 = 0xC3       // start of frame: lossless, Huffman coding
    static let dht: UInt8 = 0xC4        // define Huffman tables
    static let sos: UInt8 = 0xDA        // start of scan
    static let dri: UInt8 = 0xDD        // define restart interval
    static let rst0: UInt8 = 0xD0       // restart, modulo 8: 0xD0 to 0xD7

    /// A Huffman table as the decoding procedure of T.81 F.2.2.3 uses one (figures F.15 and F.16: the smallest and
    /// largest code of each length and where its values start), with a table of every `lookBits`-bit prefix in front
    /// so that most codes take one read.
    final class Table {
        static let lookBits = 10
        /// For each prefix of `lookBits` bits: the code's length << 8 | its value, or 0 when the code is longer.
        let look: UnsafeMutablePointer<UInt16>
        var minCode = [Int](repeating: 0, count: 18)
        var maxCode = [Int](repeating: -1, count: 18)
        var firstValue = [Int](repeating: 0, count: 18)
        var values: [UInt8]

        /// From the two lists a DHT segment holds (T.81 B.2.4.2): how many codes there are of each length 1 to 16,
        /// and the values in order of increasing code. The codes are those of Annex C (figures C.1 and C.2): counted
        /// upward within a length, doubled when the length grows.
        init(counts: [Int], values: [UInt8]) throws {
            self.values = values
            look = .allocate(capacity: 1 << Self.lookBits)
            look.initialize(repeating: 0, count: 1 << Self.lookBits)
            var code = 0, at = 0
            for length in 1...16 {
                firstValue[length] = at
                minCode[length] = code
                for _ in 0..<counts[length - 1] {
                    guard at < values.count, code < 1 << length else { throw Failure("a Huffman table that is no prefix code") }
                    if length <= Self.lookBits {
                        let first = code << (Self.lookBits - length)
                        let entry = UInt16(length << 8) | UInt16(values[at])
                        for i in 0..<(1 << (Self.lookBits - length)) { look[first + i] = entry }
                    }
                    code += 1
                    at += 1
                }
                maxCode[length] = counts[length - 1] > 0 ? code - 1 : -1
                code <<= 1
            }
            // A difference's category is 0 to 16 (T.81 H.1.2.2, table H.2).
            guard values.allSatisfy({ $0 <= 16 }) else { throw Failure("a Huffman table with a category above 16") }
        }

        deinit { look.deallocate() }
    }

    /// The entropy-coded bytes as a run of bits, most significant first (T.81 F.2.2.5, figure F.18): a 0xFF data
    /// byte is followed by a stuffed zero byte, which is dropped (B.1.1.5); a 0xFF followed by anything else is a
    /// marker, where the bits end and zeros are handed out instead.
    struct Bits {
        let bytes: UnsafePointer<UInt8>
        let end: Int
        var at: Int
        var held: UInt64 = 0
        var count = 0
        /// Bits handed out past the data's end, were they all used: a segment cut short.
        var invented = 0

        @inline(__always) mutating func fill() {
            while count <= 48 {
                var byte: UInt64 = 0
                if at < end {
                    let b = bytes[at]
                    if b != 0xFF {
                        byte = UInt64(b)
                        at += 1
                    } else if at + 1 < end, bytes[at + 1] == 0 {
                        byte = 0xFF
                        at += 2
                    } else {
                        invented += 8
                    }
                } else {
                    invented += 8
                }
                held = held << 8 | byte
                count += 8
            }
        }

        @inline(__always) func peek(_ n: Int) -> Int { Int(truncatingIfNeeded: held >> UInt64(count - n)) & ((1 << n) - 1) }
        @inline(__always) mutating func skip(_ n: Int) { count -= n }

        /// One difference: its category by the table (T.81 F.2.2.3), then that many more bits, read as H.1.2.2 and
        /// F.2.2.1 (figure F.12, EXTEND) say: a value under half the category's range is negative. Category 16 is
        /// 32768 with no bits after it (H.1.2.2). Nil for a code the table doesn't have.
        @inline(__always) mutating func difference(_ t: Table) -> Int? {
            fill()
            let entry = Int(t.look[peek(Table.lookBits)])
            var category: Int
            if entry != 0 {
                skip(entry >> 8)
                category = entry & 0xFF
            } else {
                var length = Table.lookBits + 1
                while length <= 16, peek(length) > t.maxCode[length] { length += 1 }
                guard length <= 16 else { return nil }
                category = Int(t.values[t.firstValue[length] + peek(length) - t.minCode[length]])
                skip(length)
            }
            if category == 0 { return 0 }
            if category == 16 { return 32768 }
            let v = peek(category)
            skip(category)
            return v < 1 << (category - 1) ? v - (1 << category) + 1 : v
        }

        /// At the end of a restart interval: the bits left of the last byte are padding (T.81 F.1.2.3), then comes
        /// the marker RSTm (B.2.1, E.2.4), which is stepped over. False when it isn't there.
        mutating func restart() -> Bool {
            guard invented <= count else { return false }
            (held, count, invented) = (0, 0, 0)
            while at + 1 < end, bytes[at] == 0xFF, bytes[at + 1] == 0xFF { at += 1 }   // fill bytes before a marker (B.1.1.2)
            guard at + 1 < end, bytes[at] == 0xFF, bytes[at + 1] & 0xF8 == LosslessJPEG.rst0 else { return false }
            at += 2
            return true
        }
    }

    struct Headers {
        var frame = Frame(width: 0, height: 0, components: 0, precision: 0)
        var componentIDs: [Int] = []
        var tables: [Int: Table] = [:]
        var restartInterval = 0
        /// For each of the scan's components, in its order: the Huffman table it uses.
        var scanTables: [Table] = []
        var predictor = 0
        var pointTransform = 0
        /// Where the scan's entropy-coded bytes start.
        var dataStart = 0
    }

    /// The segments before the entropy-coded bytes (T.81 B.2: a marker, then a 16-bit big-endian length that counts
    /// itself and what follows it).
    static func headers(_ b: UnsafeRawBufferPointer) throws -> Headers {
        guard b.count >= 4, b[0] == 0xFF, b[1] == soi else { throw Failure("no start of image") }
        var h = Headers()
        var at = 2
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        while true {
            guard at + 4 <= b.count, b[at] == 0xFF else { throw Failure("a marker is missing at byte \(at)") }
            let marker = b[at + 1]
            if marker == 0xFF { at += 1; continue }          // a fill byte (B.1.1.2)
            let length = u16(at + 2), body = at + 4, next = at + 2 + length
            guard length >= 2, next <= b.count else { throw Failure("a segment runs past the data") }
            switch marker {
            case sof3:
                // B.2.2: P, Y, X, Nf, then for each component its identifier, its sampling factors (H << 4 | V) and
                // a quantisation table selector, which the lossless mode leaves at 0.
                guard length >= 8 else { throw Failure("a frame header cut short") }
                h.frame = Frame(width: u16(body + 3), height: u16(body + 1), components: Int(b[body + 5]), precision: Int(b[body]))
                guard length >= 8 + 3 * h.frame.components else { throw Failure("a frame header cut short") }
                // H.1.1 (and table B.2): a lossless frame's precision is 2 to 16 bits.
                guard (2...16).contains(h.frame.precision), h.frame.width > 0, h.frame.height > 0, (1...4).contains(h.frame.components) else {
                    throw Failure("a frame of \(h.frame.width) × \(h.frame.height), \(h.frame.components) components, \(h.frame.precision) bits")
                }
                for i in 0..<h.frame.components {
                    h.componentIDs.append(Int(b[body + 6 + 3 * i]))
                    guard b[body + 7 + 3 * i] == 0x11 else { throw Failure("components sampled apart, which this decoder doesn't read") }
                }
            case dht:
                // B.2.4.2: for each table, its class (0 in the lossless mode) << 4 | its number, sixteen counts, the values.
                var i = body
                while i < next {
                    guard i + 17 <= next else { throw Failure("a Huffman table cut short") }
                    let counts = (0..<16).map { Int(b[i + 1 + $0]) }
                    let n = counts.reduce(0, +)
                    guard i + 17 + n <= next else { throw Failure("a Huffman table cut short") }
                    if b[i] >> 4 == 0 {
                        h.tables[Int(b[i] & 0x0F)] = try Table(counts: counts, values: (0..<n).map { b[i + 17 + $0] })
                    }
                    i += 17 + n
                }
            case dri:
                // B.2.4.4: the restart interval, in minimum coded units.
                guard length >= 4 else { throw Failure("a restart interval cut short") }
                h.restartInterval = u16(body)
            case sos:
                // B.2.3: Ns, for each component its identifier and its table selectors (the first of the two nibbles
                // in the lossless mode), then Ss (the predictor, table H.1), Se (0), Ah << 4 | Al (Al the point transform).
                guard h.frame.components > 0 else { throw Failure("a scan before its frame, or a frame that isn't lossless Huffman (SOF3)") }
                let n = Int(b[body])
                guard length >= 6 + 2 * n else { throw Failure("a scan header cut short") }
                guard n == h.frame.components else { throw Failure("components in scans of their own, which this decoder doesn't read") }
                for i in 0..<n {
                    guard Int(b[body + 1 + 2 * i]) == h.componentIDs[i] else { throw Failure("a scan's components out of the frame's order") }
                    guard let t = h.tables[Int(b[body + 2 + 2 * i] >> 4)] else { throw Failure("a scan names a Huffman table that was not defined") }
                    h.scanTables.append(t)
                }
                h.predictor = Int(b[body + 1 + 2 * n])
                h.pointTransform = Int(b[body + 3 + 2 * n] & 0x0F)
                // Table H.1: selection values 1 to 7 (0 is for the differential frames of the hierarchical mode).
                guard (1...7).contains(h.predictor), h.pointTransform < h.frame.precision else {
                    throw Failure("predictor \(h.predictor), point transform \(h.pointTransform)")
                }
                h.dataStart = next
                return h
            case eoi:
                throw Failure("no scan")
            case 0xC0, 0xC1, 0xC2, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF:
                throw Failure("not a lossless Huffman frame (SOF\(marker & 0x0F))")   // table B.1: the other frame types
            default:
                break   // application data, comments: stepped over by their length
            }
            at = next
        }
    }

    /// The frame header alone.
    public static func frame(_ jpeg: UnsafeRawBufferPointer) throws -> Frame { try headers(jpeg).frame }

    /// One image, decoded: `frame.height` lines of `frame.width` × `frame.components` samples, the components of a
    /// pixel side by side as the scan interleaves them (T.81 A.2.3).
    public static func decode(_ jpeg: UnsafeRawBufferPointer) throws -> (frame: Frame, samples: [UInt16]) {
        let h = try headers(jpeg)
        let f = h.frame
        let (nc, line) = (f.components, f.width * f.components)
        var samples = [UInt16](repeating: 0, count: line * f.height)
        var bits = Bits(bytes: jpeg.baseAddress!.assumingMemoryBound(to: UInt8.self), end: jpeg.count, at: h.dataStart)
        // H.1.2.1: at the start of the scan and of each restart interval the prediction is 2^(P − Pt − 1).
        let origin = 1 << (f.precision - h.pointTransform - 1)
        let tables = h.scanTables, predictor = h.predictor
        var failed: String?
        samples.withUnsafeMutableBufferPointer { out in
            var untilRestart = h.restartInterval
            var firstLine = true
            rows: for y in 0..<f.height {
                let row = out.baseAddress! + y * line
                let above = row - line
                if h.restartInterval > 0, y > 0, untilRestart <= 0 {
                    // B.2.1 and E.2.4 (H.2.1 for this mode): after each restart interval but the last, a restart marker; the decoder starts over.
                    guard untilRestart == 0 else { failed = "a restart interval that ends within a line, which this decoder doesn't read"; break rows }
                    guard bits.restart() else { failed = "a restart marker is missing at line \(y)"; break rows }
                    untilRestart = h.restartInterval
                    firstLine = true
                }
                // H.1.2.1: the first line (of the scan, of a restart interval) predicts each sample from the one to its
                // left, Ra; every other line starts from the sample above, Rb, and goes on with the scan's predictor.
                for c in 0..<nc {
                    guard let d = bits.difference(tables[c]) else { failed = "a code no Huffman table has, at line \(y)"; break rows }
                    row[c] = UInt16(truncatingIfNeeded: (firstLine ? origin : Int(above[c])) + d)
                }
                let selected = firstLine ? 1 : predictor
                var i = nc
                while i < line {
                    for c in 0..<nc {
                        guard let d = bits.difference(tables[c]) else { failed = "a code no Huffman table has, at line \(y)"; break rows }
                        let ra = Int(row[i - nc])
                        let p: Int
                        // Table H.1, with Ra the sample to the left, Rb the one above, Rc the one above Ra.
                        switch selected {
                        case 1: p = ra
                        case 2: p = Int(above[i])
                        case 3: p = Int(above[i - nc])
                        case 4: p = ra + Int(above[i]) - Int(above[i - nc])
                        case 5: p = ra + (Int(above[i]) - Int(above[i - nc])) >> 1
                        case 6: p = Int(above[i]) + (ra - Int(above[i - nc])) >> 1
                        default: p = (ra + Int(above[i])) >> 1
                        }
                        // H.1.2.1: the difference is taken modulo 65536, so the sum is too.
                        row[i] = UInt16(truncatingIfNeeded: p + d)
                        i += 1
                    }
                }
                untilRestart -= f.width
                firstLine = false
            }
            // H.2.2 (and A.4): the point transform divided the input by 2^Pt; the output is multiplied back.
            if failed == nil, h.pointTransform > 0 {
                for i in 0..<out.count { out[i] <<= UInt16(h.pointTransform) }
            }
        }
        if let failed { throw Failure(failed) }
        guard bits.invented <= bits.count else { throw Failure("the entropy-coded data is cut short") }
        return (f, samples)
    }
}
