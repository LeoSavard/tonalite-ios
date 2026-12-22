// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The unpackers on files made here: a lossless JPEG encoder and a TIFF writer of the tests' own (written from the
// same standards as the readers: T.81 annexes B, C and H; TIFF 6.0 section 2), so that every sample's value is known.
// Two cases are the server's own tests of its mosaic's levels and crop (tonality-editor, crates/raw/src/lib.rs:
// `a_dng_black_level_is_taken_out_as_the_file_states_it`, `a_dng_default_crop_is_the_frame`), with their numbers. The
// phone's own DNG (Still's MosaicDNG) is read back too. Runs on Linux.

import ColorScience
import Foundation
import Still
import Testing
@testable import RawDecode

/// A lossless JPEG, written: one scan, the components interleaved, one Huffman table a component.
enum TestJPEG {
    /// Code lengths for the seventeen categories. `flat`: five bits each. `steep`: two of two bits, then one of each
    /// length to 15 and two of 16, so that codes longer than the decoder's lookup are met.
    enum Lengths { case flat, steep
        var counts: [Int] {
            switch self {
            case .flat: return [0, 0, 0, 0, 17] + [Int](repeating: 0, count: 11)
            case .steep: return [0, 2] + [Int](repeating: 1, count: 13) + [2]
            }
        }
    }

    static func encode(_ samples: [UInt16], width: Int, height: Int, components: Int, precision: Int = 16, predictor: Int = 1,
                       lengths: [Lengths]? = nil, restartRows: Int = 0, stuffing: Bool = true) -> [UInt8] {
        let lengths = lengths ?? [Lengths](repeating: .flat, count: components)
        var out: [UInt8] = [0xFF, 0xD8]
        func be(_ v: Int) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
        // The values in order of code: the categories in an order of the test's own, so that a table is no identity.
        let order: [UInt8] = [4, 5, 3, 6, 2, 7, 1, 8, 0, 9, 10, 11, 12, 13, 14, 15, 16]
        var codes: [[(code: Int, length: Int)]] = []
        for (i, l) in lengths.enumerated() {
            out += [0xFF, 0xC4] + be(2 + 17 + 17) + [UInt8(i)] + l.counts.map { UInt8($0) } + order
            var table = [(code: Int, length: Int)](repeating: (0, 0), count: 17)
            var code = 0, at = 0
            for length in 1...16 {
                for _ in 0..<l.counts[length - 1] {
                    table[Int(order[at])] = (code, length)
                    code += 1
                    at += 1
                }
                code <<= 1
            }
            codes.append(table)
        }
        out += [0xFF, 0xC3] + be(8 + 3 * components) + [UInt8(precision)] + be(height) + be(width) + [UInt8(components)]
        for c in 0..<components { out += [UInt8(c + 1), 0x11, 0] }
        if restartRows > 0 { out += [0xFF, 0xDD] + be(4) + be(restartRows * width) }
        out += [0xFF, 0xDA] + be(6 + 2 * components) + [UInt8(components)]
        for c in 0..<components { out += [UInt8(c + 1), UInt8(c << 4)] }
        out += [UInt8(predictor), 0, 0]

        var held = 0, count = 0
        func put(_ value: Int, _ bits: Int) {
            guard bits > 0 else { return }
            held = held << bits | (value & ((1 << bits) - 1))
            count += bits
            while count >= 8 {
                let byte = UInt8((held >> (count - 8)) & 0xFF)
                out.append(byte)
                if byte == 0xFF, stuffing { out.append(0) }
                count -= 8
            }
            held &= (1 << count) - 1
        }
        func pad() { if count > 0 { put((1 << (8 - count)) - 1, 8 - count) } }
        let line = width * components
        var restarts = 0, firstLine = true
        for y in 0..<height {
            if restartRows > 0, y > 0, y % restartRows == 0 {
                pad()
                out += [0xFF, 0xD0 + UInt8(restarts % 8)]
                restarts += 1
                firstLine = true
            }
            for i in 0..<line {
                let c = i % components
                func s(_ dy: Int, _ dx: Int) -> Int { Int(samples[(y - dy) * line + i - dx * components]) }
                let p: Int
                if i < components { p = firstLine ? 1 << (precision - 1) : s(1, 0) }
                else if firstLine { p = s(0, 1) }
                else {
                    switch predictor {
                    case 1: p = s(0, 1)
                    case 2: p = s(1, 0)
                    case 3: p = s(1, 1)
                    case 4: p = s(0, 1) + s(1, 0) - s(1, 1)
                    case 5: p = s(0, 1) + ((s(1, 0) - s(1, 1)) >> 1)
                    case 6: p = s(1, 0) + ((s(0, 1) - s(1, 1)) >> 1)
                    default: p = (s(0, 1) + s(1, 0)) >> 1
                    }
                }
                var d = (Int(samples[y * line + i]) - p) & 0xFFFF
                if d > 32768 { d -= 65536 }
                let category = d == 0 ? 0 : d == 32768 ? 16 : Int.bitWidth - abs(d).leadingZeroBitCount
                put(codes[c][category].code, codes[c][category].length)
                if category > 0, category < 16 { put(d >= 0 ? d : d + (1 << category) - 1, category) }
            }
            firstLine = false
        }
        pad()
        return out + [0xFF, 0xD9]
    }
}

/// A TIFF of one directory, written: the fields, then the image's bytes (one strip or tile after another).
struct TestTIFF {
    var little = true
    var fields: [(tag: Int, type: Int, count: Int, bytes: [UInt8])] = []
    /// The image's blocks, and which pair of tags names their offsets and byte counts (273 and 279, or 324 and 325).
    var blocks: [[UInt8]] = []
    var offsetsTag = 273, countsTag = 279

    func u16(_ v: [Int]) -> [UInt8] { v.flatMap { little ? [UInt8($0 & 0xFF), UInt8($0 >> 8 & 0xFF)] : [UInt8($0 >> 8 & 0xFF), UInt8($0 & 0xFF)] } }
    func u32(_ v: [Int]) -> [UInt8] {
        v.flatMap { x -> [UInt8] in
            let b = [UInt8(x & 0xFF), UInt8(x >> 8 & 0xFF), UInt8(x >> 16 & 0xFF), UInt8(x >> 24 & 0xFF)]
            return little ? b : b.reversed()
        }
    }
    mutating func short(_ tag: Int, _ v: [Int]) { fields.append((tag, 3, v.count, u16(v))) }
    mutating func long(_ tag: Int, _ v: [Int]) { fields.append((tag, 4, v.count, u32(v))) }
    mutating func byte(_ tag: Int, _ v: [UInt8]) { fields.append((tag, 1, v.count, v)) }
    mutating func ascii(_ tag: Int, _ s: String) { fields.append((tag, 2, s.utf8.count + 1, Array(s.utf8) + [0])) }
    /// Ten-thousandths, as the server's test files state their fractions.
    mutating func rational(_ tag: Int, _ v: [Double], signed: Bool = false) {
        fields.append((tag, signed ? 10 : 5, v.count, v.flatMap { u32([Int(($0 * 10000).rounded()) & 0xFFFF_FFFF, 10000]) }))
    }

    func data() -> Data {
        var all = fields
        all.append((offsetsTag, 4, blocks.count, [UInt8](repeating: 0, count: 4 * blocks.count)))   // filled in below
        all.append((countsTag, 4, blocks.count, u32(blocks.map(\.count))))
        all.sort { $0.tag < $1.tag }
        let valuesAt = 8 + 2 + all.count * 12 + 4
        let room = all.reduce(0) { $0 + ($1.bytes.count > 4 ? ($1.bytes.count + 1) / 2 * 2 : 0) }
        var at = valuesAt + room
        let offsets = blocks.map { b -> Int in defer { at += b.count + b.count % 2 }; return at }
        var out = [UInt8](little ? [0x49, 0x49] : [0x4D, 0x4D]) + u16([42]) + u32([8]) + u16([all.count])
        var values: [UInt8] = []
        for f in all {
            let bytes = f.tag == offsetsTag ? u32(offsets) : f.bytes
            out += u16([f.tag, f.type]) + u32([f.count])
            if bytes.count <= 4 {
                out += bytes + [UInt8](repeating: 0, count: 4 - bytes.count)
            } else {
                out += u32([valuesAt + values.count])
                values += bytes + (bytes.count % 2 == 1 ? [0] : [])
            }
        }
        out += u32([0]) + values
        precondition(out.count == valuesAt + room)
        for b in blocks { out += b + (b.count % 2 == 1 ? [0] : []) }
        return Data(out)
    }

    /// The fields of a mosaic's DNG as the server's tests write one (`cfa_dng`): RGGB, white 4095, an identity colour
    /// matrix under D65, a neutral of 0.5, 1, 0.6.
    static func mosaic(width: Int, height: Int, bits: Int = 16, compression: Int = 1, little: Bool = true) -> TestTIFF {
        var t = TestTIFF(little: little)
        t.long(254, [0]); t.long(256, [width]); t.long(257, [height]); t.short(258, [bits]); t.short(259, [compression])
        t.short(262, [32803]); t.ascii(271, "Tonalite"); t.ascii(272, "Test"); t.short(274, [1]); t.short(277, [1])
        t.short(33421, [2, 2]); t.byte(33422, [0, 1, 1, 2]); t.byte(50706, [1, 4, 0, 0]); t.long(50717, [4095])
        t.rational(50721, [1, 0, 0, 0, 1, 0, 0, 0, 1], signed: true); t.rational(50728, [0.5, 1, 0.6], signed: true)
        t.short(50778, [21])
        return t
    }

    /// One strip of 16-bit samples in the file's byte order.
    mutating func strip(_ samples: [UInt16], rows: Int) {
        long(278, [rows])
        blocks = [u16(samples.map { Int($0) })]
    }
}

/// Numbers that look like nothing in particular, the same each run.
struct Scatter {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}

@Suite struct LosslessJPEGTests {
    static func decode(_ bytes: [UInt8]) throws -> (frame: LosslessJPEG.Frame, samples: [UInt16]) {
        try bytes.withUnsafeBytes { try LosslessJPEG.decode($0) }
    }

    /// Every predictor of table H.1, one to three components, both tables: samples that step gently and samples
    /// that jump the whole range (the difference of 32768 among them) come back as they went in.
    @Test func everyPredictorGivesTheSamplesBack() throws {
        var scatter = Scatter(state: 7)
        for predictor in 1...7 {
            for components in 1...3 {
                let (width, height) = (37, 19)
                var samples = [UInt16](repeating: 0, count: width * components * height)
                for i in samples.indices {
                    let r = scatter.next()
                    samples[i] = r % 5 == 0 ? UInt16(truncatingIfNeeded: r >> 3) : UInt16(2000 + Int(r % 64) + i % 300)
                }
                samples[5] = 0; samples[5 + components] = 32768; samples[5 + 2 * components] = 65535
                let lengths: [TestJPEG.Lengths] = (0..<components).map { $0 % 2 == 0 ? .steep : .flat }
                let jpeg = TestJPEG.encode(samples, width: width, height: height, components: components, predictor: predictor, lengths: lengths)
                let got = try Self.decode(jpeg)
                #expect(got.frame == LosslessJPEG.Frame(width: width, height: height, components: components, precision: 16))
                #expect(got.samples == samples, "predictor \(predictor), \(components) components")
            }
        }
    }

    /// A restart interval of whole lines: the prediction starts over after each marker (T.81 H.1.1).
    @Test func restartIntervalsStartThePredictionOver() throws {
        var scatter = Scatter(state: 11)
        let (width, height) = (24, 21)
        let samples = (0..<(width * 2 * height)).map { _ in UInt16(scatter.next() % 16384) }
        for rows in [1, 4] {
            let jpeg = TestJPEG.encode(samples, width: width, height: height, components: 2, precision: 14, predictor: 6, restartRows: rows)
            #expect(try Self.decode(jpeg).samples == samples, "a restart every \(rows) lines")
        }
    }

    /// Twelve-bit samples start their prediction at 2048, half their range.
    @Test func thePrecisionSetsTheFirstPrediction() throws {
        let samples: [UInt16] = [2048, 2049, 4095, 0, 17, 2048]
        let jpeg = TestJPEG.encode(samples, width: 3, height: 2, components: 1, precision: 12, predictor: 7)
        #expect(try Self.decode(jpeg).samples == samples)
        // The same bits read as sixteen-bit samples start at 32768 instead: every sample moves by the difference.
        var as16 = jpeg
        let sof = try #require(as16.indices.first { as16[$0] == 0xFF && as16[$0 + 1] == 0xC3 })
        as16[sof + 4] = 16
        #expect(try Self.decode(as16).samples == samples.map { $0 &+ 30720 })
    }

    @Test func whatIsNotALosslessJPEGIsRefused() throws {
        let samples = [UInt16](repeating: 1000, count: 64)
        let jpeg = TestJPEG.encode(samples, width: 8, height: 8, components: 1)
        #expect(throws: LosslessJPEG.Failure.self) { try Self.decode(Array(jpeg.prefix(40))) }
        #expect(throws: LosslessJPEG.Failure.self) { try Self.decode([0x49, 0x49, 42, 0]) }
        var baseline = jpeg
        let sof = try #require(baseline.indices.first { baseline[$0] == 0xFF && baseline[$0 + 1] == 0xC3 })
        baseline[sof + 1] = 0xC0
        #expect(throws: LosslessJPEG.Failure.self) { try Self.decode(baseline) }
        // The entropy-coded bytes cut short, the end marker kept: no sample is made up.
        let noisy = (0..<64).map { UInt16(($0 * 2654435761) % 60000) }
        let whole = TestJPEG.encode(noisy, width: 8, height: 8, components: 1)
        let cut = Array(whole.prefix(whole.count - 30)) + [0xFF, 0xD9]
        #expect(throws: LosslessJPEG.Failure.self) { try Self.decode(cut) }
    }
}

@Suite struct DNGUnpackTests {
    /// The server's `a_dng_black_level_is_taken_out_as_the_file_states_it`: a fractional level for each place of
    /// the 2 × 2 pattern, a delta a column and a row, a known signal on top. Once the levels are out the signal is
    /// all that is left, to the two roundings' half units; each colour's level is its place's plus the deltas' means.
    @Test func aBlackLevelIsTakenOutAsTheFileStatesIt() throws {
        let signal = 1000.0
        let (w, h) = (64, 48)
        let pattern = [64.25, 65.5, 63.75, 66.0]
        func dh(_ x: Int) -> Double { 3.0 * Double(x) / Double(w - 1) }
        func dv(_ y: Int) -> Double { (y % 2 == 0 ? 0.5 : -0.25) + Double(y) * 0.01 }
        func black(_ x: Int, _ y: Int) -> Double { pattern[(y % 2) * 2 + x % 2] + dh(x) + dv(y) }
        var t = TestTIFF.mosaic(width: w, height: h)
        t.short(50713, [2, 2])
        t.rational(50714, pattern)
        t.rational(50715, (0..<w).map(dh), signed: true)
        t.rational(50716, (0..<h).map(dv), signed: true)
        t.strip((0..<(w * h)).map { UInt16((signal + black($0 % w, $0 / w)).rounded()) }, rows: h)
        let raw = try DNGFile.unpack(t.data())
        let m = raw.mosaic
        #expect((m.width, m.height) == (w, h))
        #expect(Array(m.pattern[0..<2]) == [0, 1] && Array(m.pattern[6..<8]) == [3, 2])
        var worst = 0.0
        for y in 0..<h {
            for x in 0..<w {
                worst = max(worst, abs(Double(m.data[y * w + x]) - Double(m.black[m.colour(row: y, column: x)]) - signal))
            }
        }
        #expect(worst <= 1 + 1e-3, "a sample is \(worst) units off its signal")
        // The fractions are stated in ten-thousandths, so the means are those of the stated values.
        func stated(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
        let meanH = (0..<w).map { stated(dh($0)) }.reduce(0, +) / Double(w), meanV = (0..<h).map { stated(dv($0)) }.reduce(0, +) / Double(h)
        for (c, at) in [(0, 0), (1, 1), (3, 2), (2, 3)] {
            #expect(abs(Double(m.black[c]) - (pattern[at] + meanH + meanV)) < 1e-3, "colour \(c): \(m.black[c])")
        }
        #expect(m.white == 4095 && m.flip == 0 && m.crop == nil)
        // The colour, as the server reads the same fields: multipliers from the neutral, one matrix at D65.
        #expect(raw.camera.asShotMul == [Double(1 / Float(0.5)) / 1, 1, Double(1 / Float(0.6)) / Double(1 / Float(1))])
        #expect(raw.camera.calibrations == [.init(temperatureK: 6504, xyzToCamera: [[1, 0, 0], [0, 1, 0], [0, 0, 1]])])
        #expect(raw.camera.baselineExposure == nil)
        #expect((raw.make, raw.model) == ("Tonalite", "Test"))
    }

    /// The server's `a_dng_default_crop_is_the_frame`: the mosaic stays whole and says what to keep.
    @Test func aDefaultCropIsTheFrame() throws {
        var t = TestTIFF.mosaic(width: 64, height: 48)
        t.long(50719, [4, 6]); t.long(50720, [56, 40])
        var ramp = [UInt16](repeating: 0, count: 64 * 48)
        for i in ramp.indices { ramp[i] = UInt16(100 + i % 64 + i / 64) }
        t.strip(ramp, rows: 48)
        let m = try DNGFile.unpack(t.data()).mosaic
        #expect((m.width, m.height) == (64, 48))
        #expect(m.crop == RawMosaic.Rect(x: 4, y: 6, width: 56, height: 40))
        #expect(m.black == [0, 0, 0, 0])
        // A crop that is the whole image, or that leaves it, is none.
        for (origin, size) in [([0, 0], [64, 48]), ([10, 6], [56, 40])] {
            var t = TestTIFF.mosaic(width: 64, height: 48)
            t.long(50719, origin); t.long(50720, size)
            t.strip([UInt16](repeating: 100, count: 64 * 48), rows: 48)
            #expect(try DNGFile.unpack(t.data()).mosaic.crop == nil)
        }
        // A corner off the filter array's repeat moves up to it and the size is less by as much, as the server's
        // LibRaw has a Nikon D3's DNG from Camera Raw (13, 6 with 4256 × 2832: 14, 6 with 4255 × 2832).
        for (origin, size, kept) in [([13, 6], [40, 32], [14, 6, 39, 32]), ([4, 7], [40, 32], [4, 8, 40, 31]), ([5, 5], [41, 33], [6, 6, 40, 32])] {
            var t = TestTIFF.mosaic(width: 64, height: 48)
            t.long(50719, origin); t.long(50720, size)
            t.strip([UInt16](repeating: 100, count: 64 * 48), rows: 48)
            #expect(try DNGFile.unpack(t.data()).mosaic.crop == RawMosaic.Rect(x: kept[0], y: kept[1], width: kept[2], height: kept[3]))
        }
    }

    /// Tiles of lossless JPEG as a converter writes a mosaic's (two components a tile, half its width), the last
    /// column and row of tiles padded past the image; an active area inside the image, whose corner the crop and the
    /// pattern are measured from; an orientation; a big-endian file.
    @Test func tilesOfLosslessJPEGInsideAnActiveArea() throws {
        let (w, h, tile) = (150, 100, 64)
        var scatter = Scatter(state: 3)
        let samples = (0..<(w * h)).map { _ in UInt16(200 + scatter.next() % 3800) }
        for little in [true, false] {
            var t = TestTIFF.mosaic(width: w, height: h, compression: 7, little: little)
            t.fields.removeAll { $0.tag == 274 }
            t.short(274, [6])
            t.long(322, [tile]); t.long(323, [tile])
            t.long(50829, [2, 4, 98, 148])                    // top, left, bottom, right
            t.long(50719, [6, 2]); t.long(50720, [120, 80])
            t.short(50714, [200])
            (t.offsetsTag, t.countsTag) = (324, 325)
            for ty in stride(from: 0, to: h, by: tile) {
                for tx in stride(from: 0, to: w, by: tile) {
                    var block = [UInt16](repeating: 0, count: tile * tile)
                    for y in 0..<tile { for x in 0..<tile where tx + x < w && ty + y < h { block[y * tile + x] = samples[(ty + y) * w + tx + x] } }
                    t.blocks.append(TestJPEG.encode(block, width: tile / 2, height: tile, components: 2, predictor: 1 + (tx / tile + ty / tile) % 7))
                }
            }
            let m = try DNGFile.unpack(t.data()).mosaic
            #expect((m.width, m.height) == (144, 96))
            var same = true
            for y in 0..<96 { for x in 0..<144 where m.data[y * 144 + x] != samples[(y + 2) * w + x + 4] { same = false } }
            #expect(same, "the active area's samples, \(little ? "little" : "big")-endian")
            #expect(m.crop == RawMosaic.Rect(x: 6, y: 2, width: 120, height: 80))
            #expect(m.black == [200, 200, 200, 200] && m.flip == 6)
        }
    }

    /// Uncompressed samples of 12 bits, packed with the most significant bit first whatever the file's byte order,
    /// each row from a byte's start, in strips of five rows; a linearization table over them.
    @Test func packedBitsAndALinearizationTable() throws {
        let (w, h) = (10, 12)                      // 10 samples of 12 bits: 15 bytes a row
        let samples = (0..<(w * h)).map { UInt16(($0 * 37 + 11) % 4096) }
        func packed(_ rows: Range<Int>) -> [UInt8] {
            var out: [UInt8] = []
            for y in rows {
                var held = 0, count = 0
                for x in 0..<w {
                    held = held << 12 | Int(samples[y * w + x]); count += 12
                    while count >= 8 { out.append(UInt8(held >> (count - 8) & 0xFF)); count -= 8 }
                }
                if count > 0 { out.append(UInt8(held << (8 - count) & 0xFF)) }
            }
            return out
        }
        for little in [true, false] {
            var t = TestTIFF.mosaic(width: w, height: h, bits: 12, little: little)
            t.long(278, [5])
            t.blocks = [packed(0..<5), packed(5..<10), packed(10..<12)]
            #expect(try DNGFile.unpack(t.data()).mosaic.data == samples)
            // A table of 1024 entries, each three times its index: values past its end take the last entry.
            t.short(50712, (0..<1024).map { $0 * 3 })
            t.fields.removeAll { $0.tag == 50717 }
            t.long(50717, [3069])
            let m = try DNGFile.unpack(t.data()).mosaic
            #expect(m.data == samples.map { UInt16(min(Int($0), 1023) * 3) })
            #expect(m.white == 3069)
        }
    }

    /// The phone's own photo (Still's MosaicDNG: the mosaic in a SubIFD beside a preview, uncompressed) comes back.
    @Test func thePhonesOwnDNGComesBack() throws {
        let (w, h) = (32, 24)
        var scatter = Scatter(state: 5)
        let sensels = (0..<(w * h)).map { _ in UInt16(528 + scatter.next() % 3000) }
        var photo = MosaicDNG(width: w, height: h, sensels: sensels, pattern: [2, 1, 1, 0], black: 528, white: 4095,
                              cameraToXYZ: [0.6, 0.3, 0.1, 0.25, 0.7, 0.05, 0.02, 0.1, 0.9])
        photo.asShotNeutral = [0.5, 1, 0.625]
        photo.orientation = 3
        let raw = try DNGFile.unpack(try photo.data())
        let m = raw.mosaic
        #expect((m.width, m.height, m.data) == (w, h, sensels))
        #expect(m.black == [528, 528, 528, 528] && m.white == 4095 && m.flip == 3 && m.period == 2)
        #expect(Array(m.pattern[0..<2]) == [2, 3] && Array(m.pattern[6..<8]) == [1, 0])
        #expect(raw.camera.asShotMul == [2, 1, Double(Float(1.6))])
        #expect(try Ingest.phase(width: w, height: h, pattern: m.pattern, period: 2) == Ingest.Phase(x: 1, y: 1, width: 30, height: 22, sensor: 0))
        #expect(DNGFile.isDNG(try photo.data()))
    }

    @Test func whatThisDoesNotReadSaysSo() throws {
        // A linear DNG (already demosaiced) is another path's.
        var linear = TestTIFF.mosaic(width: 8, height: 8)
        linear.fields.removeAll { $0.tag == 262 }
        linear.short(262, [34892])
        linear.strip([UInt16](repeating: 0, count: 64), rows: 8)
        #expect(throws: UnpackFailure.unsupported("a linear DNG: its image is already demosaiced")) { try DNGFile.unpack(linear.data()) }
        // A lossy mosaic.
        var lossy = TestTIFF.mosaic(width: 8, height: 8, compression: 34892)
        lossy.strip([UInt16](repeating: 0, count: 64), rows: 8)
        #expect(throws: UnpackFailure.unsupported("a mosaic compressed with lossy JPEG")) { try DNGFile.unpack(lossy.data()) }
        // A TIFF that is no DNG, and bytes that are no TIFF.
        var plain = TestTIFF.mosaic(width: 8, height: 8)
        plain.fields.removeAll { $0.tag == 50706 }
        plain.strip([UInt16](repeating: 0, count: 64), rows: 8)
        #expect(!DNGFile.isDNG(plain.data()))
        #expect(throws: UnpackFailure.self) { try DNGFile.unpack(plain.data()) }
        #expect(throws: UnpackFailure.self) { try DNGFile.unpack(Data([1, 2, 3])) }
        // A white level at the black level: nothing to develop.
        var flat = TestTIFF.mosaic(width: 8, height: 8)
        flat.short(50714, [4095])
        flat.strip([UInt16](repeating: 4095, count: 64), rows: 8)
        #expect(throws: UnpackFailure.self) { try DNGFile.unpack(flat.data()) }
        // A strip that lies past the file's end.
        var short = TestTIFF.mosaic(width: 8, height: 8)
        short.strip([UInt16](repeating: 0, count: 64), rows: 8)
        #expect(throws: UnpackFailure.self) { try DNGFile.unpack(short.data().prefix(short.data().count - 20)) }
    }
}
