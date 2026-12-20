// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The NEF unpacker and the per-camera table on files made here: a NEF laid out as docs/specs/NEF.md and
// specs/nikon-makernote.md describe a Nikon D5's (the directories, the MakerNote's container and its two entries),
// written by the tests' own writer so that every value is known, and DNGs of the tests' TIFF writer for the table.
// A real NEF beside the same shot's DNG runs when TONALITE_NEF_FILE and TONALITE_NEF_DNG name them (the owner's
// photos: nothing of them is kept here), with the server's ingest of that DNG's mosaic too when TONALITE_RAW_VECTORS
// names the harness's answer for it. Runs on Linux.

import ColorScience
import Foundation
import Testing
@testable import RawDecode

/// A NEF as the owner's D5 files are laid out, little-endian: the strip, the raw image's directory (a SubIFD), the
/// Exif directory with its MakerNote, then IFD 0, which the header points at.
struct TestNEF {
    var width = 16, height = 12
    var samples: [UInt16] = []
    var make = "NIKON CORPORATION", model = "NIKON TEST"
    var orientation = 8
    var compression = 1, bits = 14
    /// The MakerNote's 0x000c (numerators over 2048) and 0x003d; nil leaves the entry out.
    var wb: [Int]? = [3342, 4221, 2048, 2048]
    var black: [Int]? = [400, 400, 400, 400]
    var makerNote = true

    typealias Entry = (tag: Int, type: Int, count: Int, bytes: [UInt8])
    static func u16(_ v: [Int]) -> [UInt8] { v.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8 & 0xFF)] } }
    static func u32(_ v: [Int]) -> [UInt8] { v.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8 & 0xFF), UInt8($0 >> 16 & 0xFF), UInt8($0 >> 24 & 0xFF)] } }
    static func short(_ tag: Int, _ v: [Int]) -> Entry { (tag, 3, v.count, u16(v)) }
    static func long(_ tag: Int, _ v: [Int]) -> Entry { (tag, 4, v.count, u32(v)) }
    static func ascii(_ tag: Int, _ s: String) -> Entry { (tag, 2, s.utf8.count + 1, Array(s.utf8) + [0]) }

    /// A directory that starts at `at`, the values that don't fit its entries right after it.
    static func directory(_ entries: [Entry], at: Int) -> [UInt8] {
        let sorted = entries.sorted { $0.tag < $1.tag }
        var out = u16([sorted.count]), values: [UInt8] = []
        let valuesAt = at + 2 + sorted.count * 12 + 4
        for e in sorted {
            out += u16([e.tag, e.type]) + u32([e.count])
            if e.bytes.count <= 4 {
                out += e.bytes + [UInt8](repeating: 0, count: 4 - e.bytes.count)
            } else {
                out += u32([valuesAt + values.count])
                values += e.bytes + (e.bytes.count % 2 == 1 ? [0] : [])
            }
        }
        return out + u32([0]) + values
    }

    func data() -> Data {
        var out: [UInt8] = [0x49, 0x49] + Self.u16([42]) + Self.u32([0])
        let stripAt = out.count
        let strip = Self.u16(samples.map { Int($0) })
        out += strip
        let rawAt = out.count
        out += Self.directory([
            Self.long(254, [0]), Self.long(256, [width]), Self.long(257, [height]), Self.short(258, [bits]), Self.short(259, [compression]),
            Self.short(262, [32803]), Self.long(273, [stripAt]), Self.short(277, [1]), Self.long(278, [height]), Self.long(279, [strip.count]),
            Self.short(33421, [2, 2]), (33422, 1, 4, [0, 1, 1, 2]),
        ], at: rawAt)
        let exifAt = out.count
        var exif: [Entry] = [Self.short(34855, [1600])]
        if makerNote {
            var inner: [Entry] = [(1, 7, 4, Array("0211".utf8))]
            if let wb { inner.append((0x000C, 5, 4, Self.u32(wb.flatMap { [$0, 2048] }))) }
            if let black { inner.append(Self.short(0x003D, black)) }
            let note = Array("Nikon".utf8) + [0, 2, 0x11, 0, 0] + [0x49, 0x49] + Self.u16([42]) + Self.u32([8]) + Self.directory(inner, at: 8)
            exif.append((37500, 7, note.count, note))
        }
        out += Self.directory(exif, at: exifAt)
        let ifd0At = out.count
        out += Self.directory([
            Self.long(254, [1]), Self.long(256, [4]), Self.long(257, [3]), Self.short(262, [2]), Self.ascii(271, make), Self.ascii(272, model),
            Self.short(274, [orientation]), Self.long(330, [rawAt]), Self.long(34665, [exifAt]),
        ], at: ifd0At)
        out.replaceSubrange(4..<8, with: Self.u32([ifd0At]))
        return Data(out)
    }

    static func made() -> TestNEF {
        var nef = TestNEF()
        var scatter = Scatter(state: 11)
        nef.samples = (0..<(nef.width * nef.height)).map { _ in UInt16(380 + scatter.next() % 16000) }
        return nef
    }
}

/// A DNG a table's entry is read from: the tests' mosaic DNG with a camera's name and two calibrations.
func tableDNG(model: String = "NIKON TEST", unique: String = "Nikon Test", white: Int = 15520, black: [Int] = [390, 390, 390, 390],
              d65: [Double] = [0.92, -0.3522, -0.0992, -0.5755, 1.3803, 0.2117, -0.0753, 0.1486, 0.6338], illuminants: [Int] = [17, 21]) -> Data {
    var t = TestTIFF.mosaic(width: 8, height: 8)
    t.fields.removeAll { [271, 272, 50717, 50721, 50778].contains($0.tag) }
    t.ascii(271, "NIKON CORPORATION"); t.ascii(272, model); t.ascii(305, "A converter 1.0"); t.ascii(306, "2026:12:20 10:00:00")
    t.ascii(50708, unique); t.long(50717, [white]); t.short(50713, [2, 2]); t.short(50714, black)
    t.rational(50721, [0.9792, -0.4494, -0.0473, -0.561, 1.3249, 0.2619, -0.0441, 0.1014, 0.729], signed: true)
    t.rational(50722, d65, signed: true)
    t.rational(50964, [0.5205, 0.3063, 0.1375, 0.308, 0.6484, 0.0436, 0.1342, 0.0012, 0.6897], signed: true)
    t.rational(50727, [1, 1, 1])
    t.short(50778, [illuminants[0]]); t.short(50779, [illuminants[1]])
    // What a profile's tables would be (ProfileHueSatMapDims, ProfileToneCurve): never read into the table.
    t.long(50937, [1, 1, 1]); t.rational(50940, [0, 0, 1, 1])
    t.strip([UInt16](repeating: 500, count: 64), rows: 8)
    return t.data()
}

@Suite struct CameraTableTests {
    @Test func oneEntryACameraFromDNGsThatAgree() throws {
        let table = try CameraTable.make(from: [("b.dng", tableDNG()), ("a.dng", tableDNG()), ("c.dng", tableDNG(model: "NIKON OTHER", unique: "Nikon Other", white: 16383))])
        #expect(table.cameras.map(\.uniqueCameraModel) == ["Nikon Other", "Nikon Test"])
        let c = try #require(table.camera(make: "nikon corporation ", model: "NIKON TEST"))
        #expect(c.sources.map(\.file) == ["a.dng", "b.dng"])
        #expect(c.sources[0].software == "A converter 1.0" && c.sources[0].dateTime == "2026:12:20 10:00:00" && c.sources[0].dngVersion == "1.4.0.0")
        #expect(c.whiteLevel == 15520 && c.blackLevel == [390, 390, 390, 390] && c.blackLevelRepeatDim == [2, 2])
        #expect(c.calibrationIlluminant1 == 17 && c.calibrationIlluminant2 == 21)
        #expect(c.colorMatrix2 == [0.92, -0.3522, -0.0992, -0.5755, 1.3803, 0.2117, -0.0753, 0.1486, 0.6338])
        #expect(c.forwardMatrix1?.first == 0.5205 && c.forwardMatrix2 == nil && c.cameraCalibration1 == nil && c.analogBalance == [1, 1, 1])
        // The matrix a file of another format gets: the one under D65, alone, at 6504 K, in single precision.
        let d65 = try #require(c.d65Calibration)
        #expect(d65.temperatureK == 6504 && d65.xyzToCamera[0] == [Double(Float(0.92)), Double(Float(-0.3522)), Double(Float(-0.0992))])
        #expect(table.camera(make: "NIKON CORPORATION", model: "NIKON D6") == nil)
    }

    @Test func theSameDNGsGiveTheSameFile() throws {
        let files = [("b.dng", tableDNG()), ("a.dng", tableDNG()), ("c.dng", tableDNG(model: "NIKON OTHER", unique: "Nikon Other"))]
        let one = try CameraTable.make(from: files).json(), other = try CameraTable.make(from: files.reversed()).json()
        #expect(one == other)
        #expect(try JSONDecoder().decode(CameraTable.self, from: one) == CameraTable.make(from: files))
        // Only the calibration numbers: nothing of a profile's tables.
        let text = String(decoding: one, as: UTF8.self).lowercased()
        for word in ["huesat", "looktable", "tonecurve", "profile"] { #expect(!text.contains(word)) }
    }

    @Test func dngsOfOneCameraThatDisagreeAreRefused() throws {
        #expect {
            try CameraTable.make(from: [("a.dng", tableDNG()), ("b.dng", tableDNG(white: 16383))])
        } throws: { "\($0)".contains("whiteLevel") && "\($0)".contains("a.dng") && "\($0)".contains("b.dng") }
        #expect(throws: CameraTable.Failure.self) { try CameraTable.camera(fromDNG: TestNEF.made().data(), name: "a.nef") }
    }

    /// The table the package carries: the Nikon D5's, from the owner's three Lightroom DNGs. The numbers here are
    /// those the DNGs state; LibRaw's output for the camera's NEF shows the same matrix (docs/TESTING.md).
    @Test func thePackagesTableHasTheD5() throws {
        let c = try #require(CameraTable.shipped.camera(make: "NIKON CORPORATION", model: "NIKON D5"))
        #expect(c.uniqueCameraModel == "Nikon D5" && c.sources.count == 3)
        #expect(c.whiteLevel == 15520 && c.blackLevel == [400, 400, 400, 400])
        #expect(c.calibrationIlluminant2 == 21)
        #expect(c.colorMatrix2 == [0.92, -0.3522, -0.0992, -0.5755, 1.3803, 0.2117, -0.0753, 0.1486, 0.6338])
        #expect(c.d65Calibration?.temperatureK == 6504)
    }
}

@Suite struct NEFUnpackTests {
    static let table = try! CameraTable.make(from: [("test.dng", tableDNG())])

    @Test func anUncompressedNEFIsItsWordsItsOwnLevelsAndTheTablesMatrix() throws {
        let nef = TestNEF.made()
        let file = nef.data()
        #expect(NEFFile.isNEF(file) && !DNGFile.isDNG(file))
        #expect(NEFFile.mosaicSize(file, table: Self.table)! == (16, 12))
        let raw = try RawFile.unpack(file, table: Self.table)
        let m = raw.mosaic
        #expect((m.width, m.height, m.period) == (16, 12, 2))
        #expect(m.data == nef.samples)
        #expect(m.pattern == RawMosaic.bayerPattern([0, 1, 3, 2]))
        // The file's own black level before the table's (390); the white level, which the file has none of, the table's.
        #expect(m.black == [400, 400, 400, 400] && m.white == 15520)
        // Orientation 8 is LibRaw's flip 5; no crop, as the server gives a file that is not a DNG none.
        #expect(m.flip == 5 && m.crop == nil)
        #expect(raw.camera.asShotMul == [3342.0 / 2048, 1, 4221.0 / 2048])
        #expect(raw.wb == [Float(3342.0 / 2048), 1, Float(4221.0 / 2048)])
        // One calibration, the table's under D65: nothing of the one under illuminant A, no baseline exposure.
        #expect(raw.camera.calibrations.count == 1 && raw.camera.calibrations[0].temperatureK == 6504)
        #expect(raw.camera.calibrations[0].xyzToCamera[2] == [Double(Float(-0.0753)), Double(Float(0.1486)), Double(Float(0.6338))])
        #expect(raw.camera.baselineExposure == nil)
        #expect((raw.make, raw.model) == ("NIKON CORPORATION", "NIKON TEST"))
    }

    @Test func theTablesBlackLevelWhereTheFileHasNone() throws {
        var nef = TestNEF.made()
        nef.black = nil
        #expect(try NEFFile.unpack(nef.data(), table: Self.table).mosaic.black == [390, 390, 390, 390])
    }

    /// What was not verified against the owner's files and the oracle is refused, so that the file stays on Apple's
    /// decode: nothing is guessed.
    @Test func whatWasNotVerifiedIsRefused() throws {
        func refused(_ why: String, table: CameraTable = Self.table, _ change: (inout TestNEF) -> Void) {
            var nef = TestNEF.made()
            change(&nef)
            let file = nef.data()
            #expect(NEFFile.mosaicSize(file, table: table) == nil, "\(why)")
            do {
                _ = try NEFFile.unpack(file, table: table)
                Issue.record("unpacked: \(why)")
            } catch let failure as UnpackFailure {
                guard case .unsupported = failure else { Issue.record("\(why): \(failure)"); return }
            } catch { Issue.record("\(why): \(error)") }
        }
        refused("a camera without an entry") { $0.model = "NIKON D6" }
        refused("an empty table", table: CameraTable(cameras: [])) { _ in }
        refused("an entry without a matrix under D65", table: try CameraTable.make(from: [("t.dng", tableDNG(illuminants: [17, 23]))])) { _ in }
        refused("the camera's compressed NEF") { $0.compression = 34713 }
        refused("12 bits a sample") { $0.bits = 12 }
        refused("14 bits packed, not in words") { $0.samples.removeLast($0.width * $0.height / 8) }
        refused("black levels that differ") { $0.black = [400, 401, 400, 400] }
        refused("a white balance entry whose greens are not 1") { $0.wb = [3342, 4221, 1024, 2048] }
        refused("no white balance entry") { $0.wb = nil }
        refused("no MakerNote") { $0.makerNote = false }
        // A DNG is not a NEF, whoever made the camera; another maker's TIFF neither.
        #expect(!NEFFile.isNEF(tableDNG()))
        var other = TestNEF.made()
        other.make = "Tonalite"
        #expect(!NEFFile.isNEF(other.data()))
        #expect(throws: UnpackFailure.self) { try RawFile.unpack(other.data(), table: Self.table) }
    }
}

@Suite struct NEFFileTests {
    /// ΔE2000 between two pictures of one size, each through its own matrix (camera RGB to linear Rec. 2020).
    static func difference(_ a: LinearPicture, _ ma: Matrix3, _ b: LinearPicture, _ mb: Matrix3, every stride: Int) -> (max: Double, mean: Double, p99: Double) {
        precondition(a.width == b.width && a.height == b.height)
        let (ta, tb) = (RGBColorSpace.rec2020.toXYZ * ma, RGBColorSpace.rec2020.toXYZ * mb)
        var all: [Double] = []
        for y in Swift.stride(from: 0, to: a.height, by: stride) {
            for x in Swift.stride(from: 0, to: a.width, by: stride) {
                let i = (y * a.width + x) * 4
                let pa = SIMD3(Double(a.data[i]), Double(a.data[i + 1]), Double(a.data[i + 2]))
                let pb = SIMD3(Double(b.data[i]), Double(b.data[i + 1]), Double(b.data[i + 2]))
                all.append(DeltaE.ciede2000(Lab(xyz: tb * pb), Lab(xyz: ta * pa)))
            }
        }
        all.sort()
        return (all.last ?? 0, all.reduce(0, +) / Double(max(all.count, 1)), all.isEmpty ? 0 : all[min(all.count - 1, Int(Double(all.count) * 0.99))])
    }

    /// A NEF against the same shot's Lightroom DNG, through the plain Swift path: the same mosaic and levels; the same
    /// picture from the ingest; and the same colour as the DNG's under its D65 matrix alone, which is how the server
    /// gives a NEF its colour. How far that is from the DNG's own colour (two illuminants, interpolated) is printed:
    /// it is the server's difference between the two formats, not the phone's.
    @Test func aNEFsColourAgainstTheSameShotsDNG() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let nefPath = environment["TONALITE_NEF_FILE"], let dngPath = environment["TONALITE_NEF_DNG"] else { return }
        let nef = try RawFile.unpack(Data(contentsOf: URL(fileURLWithPath: nefPath), options: .mappedIfSafe))
        let dng = try DNGFile.unpack(Data(contentsOf: URL(fileURLWithPath: dngPath), options: .mappedIfSafe))
        let name = URL(fileURLWithPath: nefPath).lastPathComponent
        #expect(nef.mosaic.data == dng.mosaic.data, "the two mosaics' samples differ")
        #expect(nef.mosaic.black == dng.mosaic.black && nef.mosaic.white == dng.mosaic.white)
        #expect(nef.mosaic.pattern == dng.mosaic.pattern && nef.mosaic.flip == dng.mosaic.flip)
        // The NEF's multipliers are the camera's own fractions; the DNG's the reciprocals of Lightroom's six decimals.
        for c in 0..<3 { #expect(abs(nef.camera.asShotMul[c] - dng.camera.asShotMul[c]) < 2e-6 * dng.camera.asShotMul[c]) }
        // The NEF's one matrix is the DNG's under D65, to the bit.
        let dngD65 = try #require(dng.camera.calibrations.first { $0.temperatureK == 6504 })
        #expect(nef.camera.calibrations == [dngD65])

        let crop = try #require(dng.mosaic.crop)
        let fromNEF = try Ingest.demosaic(nef.mosaic, wb: nef.wb).cropped(crop)
        let fromDNG = try Ingest.demosaic(dng.mosaic, wb: dng.wb)
        #expect((fromNEF.width, fromNEF.height) == (fromDNG.width, fromDNG.height))

        // The pictures, both through the DNG's colour: what the multipliers' last digits do to the ingest.
        let own = dng.camera.proxyMatrix(developed: false)
        let picture = Self.difference(fromNEF, own, fromDNG, own, every: 3)
        print(String(format: "nef, %@: the ingest's picture against the DNG's, one colour for both: ΔE2000 max %.4f, mean %.5f, p99 %.4f", name, picture.max, picture.mean, picture.p99))
        #expect(picture.p99 < 0.05 && picture.mean < 0.001, "the NEF's picture is not the DNG's")

        // The colour: the NEF's own against the DNG's with its D65 matrix alone.
        let alone = CameraColor(asShotMul: dng.camera.asShotMul, calibrations: [dngD65])
        let colour = Self.difference(fromNEF, nef.camera.proxyMatrix(developed: false), fromDNG, alone.proxyMatrix(developed: false), every: 3)
        print(String(format: "nef, %@: its colour against the DNG's under ColorMatrix2 alone: ΔE2000 max %.4f, mean %.5f, p99 %.4f", name, colour.max, colour.mean, colour.p99))
        #expect(colour.p99 < 0.05 && colour.mean < 0.001, "the NEF's colour is not the DNG's under its D65 matrix")

        // Not held to a limit: the DNG's own colour interpolates its two calibrations at the shot's white.
        let server = Self.difference(fromNEF, nef.camera.proxyMatrix(developed: false), fromDNG, own, every: 3)
        let white = WhiteBalance(dng.camera.asShot)
        print(String(format: "nef, %@: its colour against the DNG's own (both calibrations, as shot %.0f K): ΔE2000 max %.4f, mean %.5f, p99 %.4f", name, white.temperature, server.max, server.mean, server.p99))

        // With the server's own ingest of the DNG's mosaic (TONALITE_RAW_VECTORS, as RawFileTests takes it): the NEF's
        // picture against the server's, through the NEF's colour. The same limits as a DNG's there, for the same reason.
        if let vectors = environment["TONALITE_RAW_VECTORS"] {
            let url = URL(fileURLWithPath: vectors)
            let v = try IngestVectors.read(url)
            let d = PictureDifference(fromNEF, try v.picture(v.full, beside: url), matrix: nef.camera.proxyMatrix(developed: false))
            print("nef, \(name): the ingest's picture against the server's of the DNG's mosaic (\(v.name)): \(d)")
            #expect(d.p99 < 0.05 && d.mean < 0.001 && d.above * 1_000_000 <= d.count, "\(name) against the server's ingest: \(d)")
        }
    }
}
