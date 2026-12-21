// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The NEF unpacker, the cameras' entries and their layers on files made here: a NEF laid out as docs/specs/NEF.md and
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
    /// The MakerNote's 0x0093, which no uncompressed file verified has.
    var kind: Int?
    /// More fields of the raw image's directory (an ARW's WhiteLevel).
    var extra: [Entry] = []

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
        ] + extra, at: rawAt)
        let exifAt = out.count
        var exif: [Entry] = [Self.short(34855, [1600])]
        if makerNote {
            var inner: [Entry] = [(1, 7, 4, Array("0211".utf8))]
            if let wb { inner.append((0x000C, 5, 4, Self.u32(wb.flatMap { [$0, 2048] }))) }
            if let black { inner.append(Self.short(0x003D, black)) }
            if let kind { inner.append(Self.short(0x0093, [kind])) }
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

    /// An ARW as the owner's ILCE-7RM4 file is laid out, as far as this reads it: no MakerNote of Nikon's, and
    /// DNG's WhiteLevel in the raw image's directory.
    static func arw() -> TestNEF {
        var arw = made()
        (arw.make, arw.model, arw.makerNote) = ("SONY", "TEST-1", false)
        arw.extra = [short(50717, [16383])]
        return arw
    }

    static func made() -> TestNEF {
        var nef = TestNEF()
        var scatter = Scatter(state: 11)
        nef.samples = (0..<(nef.width * nef.height)).map { _ in UInt16(380 + scatter.next() % 16000) }
        return nef
    }
}

/// A DNG a camera's entry is read from: the tests' mosaic DNG with a camera's name and two calibrations.
/// A camera's entries with the visible image of a raw file that is no DNG: the whole of the tests' 16 × 12 by default.
func framed(_ entries: [CameraEntry], rawSize: [Int] = [16, 12], visible: [Int] = [0, 0, 16, 12], file: String = "test.nef") -> [CameraEntry] {
    entries.map { e in
        var e = e
        e.frames = [CameraEntry.Frame(rawSize: rawSize, visible: visible, seenIn: [.init(file: file, by: "a test")])]
        return e
    }
}

func tableDNG(make: String = "NIKON CORPORATION", model: String = "NIKON TEST", unique: String = "Nikon Test", white: Int = 15520, black: [Int] = [390, 390, 390, 390],
              d65: [Double] = [0.92, -0.3522, -0.0992, -0.5755, 1.3803, 0.2117, -0.0753, 0.1486, 0.6338], illuminants: [Int] = [17, 21],
              software: String = "Adobe DNG Converter 19.1 (Macintosh)", size: Int = 8) -> Data {
    var t = TestTIFF.mosaic(width: size, height: size)
    t.fields.removeAll { [271, 272, 50717, 50721, 50778].contains($0.tag) }
    t.ascii(271, make); t.ascii(272, model); t.ascii(305, software); t.ascii(306, "2026:12:20 10:00:00")
    t.ascii(50708, unique); t.long(50717, [white]); t.short(50713, [2, 2]); t.short(50714, black)
    t.rational(50721, [0.9792, -0.4494, -0.0473, -0.561, 1.3249, 0.2619, -0.0441, 0.1014, 0.729], signed: true)
    t.rational(50722, d65, signed: true)
    t.rational(50964, [0.5205, 0.3063, 0.1375, 0.308, 0.6484, 0.0436, 0.1342, 0.0012, 0.6897], signed: true)
    t.rational(50727, [1, 1, 1])
    t.short(50778, [illuminants[0]]); t.short(50779, [illuminants[1]])
    // What a profile's tables would be (ProfileHueSatMapDims, ProfileToneCurve): never read into the table.
    t.long(50937, [1, 1, 1]); t.rational(50940, [0, 0, 1, 1])
    t.ascii(50931, "com.adobe")
    t.strip([UInt16](repeating: 500, count: size * size), rows: size)
    return t.data()
}

@Suite struct CameraEntryTests {
    @Test func oneEntryACameraFromDNGsThatAgree() throws {
        let entries = try CameraEntry.entries(from: [("b.dng", tableDNG()), ("a.dng", tableDNG()), ("c.dng", tableDNG(model: "NIKON OTHER", unique: "Nikon Other", white: 16383))])
        #expect(entries.map(\.path) == ["Nikon/Other.json", "Nikon/Test.json"])
        let c = entries[1]
        #expect(c.problems == [] && c.schema == 1)
        #expect((c.make, c.model, c.uniqueCameraModel) == ("Nikon", "Test", "Nikon Test"))
        #expect(c.aliases == [CameraEntry.Name(make: "NIKON CORPORATION", model: "NIKON TEST")])
        #expect(c.sources.map(\.file) == ["a.dng", "b.dng"])
        #expect(c.sources[0].software == "Adobe DNG Converter 19.1 (Macintosh)" && c.sources[0].dateTime == "2026:12:20 10:00:00")
        #expect(c.sources[0].dngVersion == "1.4.0.0" && c.sources[0].calibrationSignature == "com.adobe")
        // One value seen in both sources: one set of levels, seen where both were.
        let seen = CameraEntry.Seen(iso: nil, imageSize: [8, 8])
        #expect(c.levels == [CameraEntry.Levels(blackRepeat: [2, 2], black: [390, 390, 390, 390], white: [15520], seenAt: [seen])])
        #expect(c.typicalGeometry == [CameraEntry.Geometry(activeArea: [0, 0, 8, 8], defaultCropOrigin: [0, 0], defaultCropSize: [8, 8], seenAt: [seen])])
        #expect(c.varies == [] && c.baselineExposure == nil)
        #expect(c.cfa == CameraEntry.FilterArray(repeat: [2, 2], pattern: [0, 1, 1, 2]) && c.samplesPerPixel == 1)
        #expect(c.calibrations?.map(\.illuminant) == [17, 21])
        #expect(c.calibrations?[1].colorMatrix == [0.92, -0.3522, -0.0992, -0.5755, 1.3803, 0.2117, -0.0753, 0.1486, 0.6338])
        #expect(c.calibrations?[0].forwardMatrix?.first == 0.5205 && c.calibrations?[1].forwardMatrix == nil && c.analogBalance == [1, 1, 1])
        // The matrix a file of another format gets: the one under D65, alone, at 6504 K, in single precision.
        let d65 = try #require(c.d65Calibration)
        #expect(d65.temperatureK == 6504 && d65.xyzToCamera[0] == [Double(Float(0.92)), Double(Float(-0.3522)), Double(Float(-0.0992))])
    }

    @Test func theSameDNGsGiveTheSameFiles() throws {
        let files = [("b.dng", tableDNG()), ("a.dng", tableDNG(white: 16000)), ("c.dng", tableDNG(model: "NIKON OTHER", unique: "Nikon Other"))]
        let one = try CameraEntry.entries(from: files).map { try $0.json() }, other = try CameraEntry.entries(from: files.reversed()).map { try $0.json() }
        #expect(one == other)
        #expect(try CameraEntry.decode(one[1]) == CameraEntry.entries(from: files)[1])
        // Only the calibration numbers: nothing of a profile's tables.
        let text = String(decoding: one[1], as: UTF8.self).lowercased()
        for word in ["huesat", "looktable", "tonecurve", "profile"] { #expect(!text.contains(word)) }
    }

    /// What is the camera's must be the same in every source; what may vary is kept apart with where it was seen.
    @Test func theCamerasMustAgreeAndWhatVariesIsKeptApart() throws {
        #expect {
            try CameraEntry.entries(from: [("a.dng", tableDNG()), ("b.dng", tableDNG(d65: [1, 0, 0, 0, 1, 0, 0, 0, 1]))])
        } throws: { "\($0)".contains("calibrations") && "\($0)".contains("a.dng") && "\($0)".contains("b.dng") }
        let c = try CameraEntry.entries(from: [("a.dng", tableDNG()), ("b.dng", tableDNG(white: 16000, size: 16))])[0]
        #expect(c.varies == ["levels", "typicalGeometry"] && c.problems == [])
        #expect(c.levels?.map(\.white) == [[15520], [16000]])
        #expect(c.levels?.map(\.seenAt) == [[.init(iso: nil, imageSize: [8, 8])], [.init(iso: nil, imageSize: [16, 16])]])
        // What is not an entry is refused: a NEF, a schema this does not read, a matrix of eight numbers.
        #expect(throws: CameraEntry.Failure.self) { try CameraEntry(dng: TestNEF.made().data(), name: "a.nef") }
        var odd = c
        odd.schema = 2
        #expect(throws: CameraEntry.Failure.self) { try CameraEntry.decode(odd.json()) }
        odd = c
        odd.calibrations?[0].colorMatrix.removeLast()
        #expect(odd.problems.count == 1)
    }

    /// Every file the package carries is a valid entry of the schema, at the path its names give.
    @Test func everyFileThePackageCarriesIsValid() throws {
        let folder = try #require(Bundle.module.url(forResource: "Cameras", withExtension: nil, subdirectory: nil) ?? CameraEntryTests.shippedFolder)
        let read = CameraLibrary.load(folder)
        #expect(read.problems == [])
        #expect(read.entries.map(\.path) == ["Canon/EOS 5D Mark IV.json", "Fujifilm/X-T3.json", "Nikon/D3.json", "Nikon/D5.json", "Sony/ILCE-7M3.json", "Sony/ILCE-7RM4.json"])
        for e in read.entries {
            #expect(e.problems == [], "\(e.path)")
            #expect(e.sources.allSatisfy { CameraLibrary.isAdobes($0.software) }, "\(e.path): a source that is not Adobe's")
            #expect(try e.json() == Data(contentsOf: folder.appendingPathComponent(e.path)), "\(e.path) is not as the tool writes it")
        }
        #expect(read.names.makes == ["Canon": ["Canon"], "Fujifilm": ["FUJIFILM"], "Nikon": ["NIKON CORPORATION"], "Sony": ["SONY"]])
        #expect(CameraLibrary.shipped.shipped == read.entries && CameraLibrary.shipped.learned.isEmpty)
    }

    /// The package's `Cameras` folder, by this file's place in the checkout (a test target has no way to another
    /// target's bundle).
    static let shippedFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/RawDecode/Resources/Cameras")

    /// The Nikon D5's entry, moved from the one table to its own file: the same numbers (the owner's three Lightroom
    /// DNGs, and Adobe DNG Converter's of one of the shots). LibRaw's output for the camera's NEF shows the same
    /// matrix (docs/TESTING.md).
    @Test func theD5sEntryIsWhatTheTableHad() throws {
        let found = CameraLibrary.shipped.entries(make: "NIKON CORPORATION", model: "NIKON D5")
        #expect(found.count == 1 && found.first?.layer == .shipped)
        let c = try #require(found.first?.entry)
        #expect(c.uniqueCameraModel == "Nikon D5" && c.aliases == [.init(make: "NIKON CORPORATION", model: "NIKON D5")])
        #expect(c.sources.map(\.file) == ["_D5N8479.dng", "_D5N8517-2.dng", "_D5N8587-converter.dng", "_D5N8587.dng"])
        #expect(c.levels?.count == 1 && c.levels?[0].white == [15520] && c.levels?[0].black == [400, 400, 400, 400] && c.levels?[0].blackRepeat == [2, 2])
        #expect(c.calibrations?.map(\.illuminant) == [17, 21] && c.analogBalance == [1, 1, 1])
        #expect(c.calibrations?[0].colorMatrix == [0.9792, -0.4494, -0.0473, -0.561, 1.3249, 0.2619, -0.0441, 0.1014, 0.729])
        #expect(c.calibrations?[1].colorMatrix == [0.92, -0.3522, -0.0992, -0.5755, 1.3803, 0.2117, -0.0753, 0.1486, 0.6338])
        #expect(c.calibrations?[0].forwardMatrix == [0.5205, 0.3063, 0.1375, 0.308, 0.6484, 0.0436, 0.1342, 0.0012, 0.6897])
        #expect(c.calibrations?[1].forwardMatrix == [0.4625, 0.339, 0.1627, 0.2599, 0.6905, 0.0496, 0.0975, 0.0011, 0.7265])
        #expect(c.calibrations?.allSatisfy { $0.cameraCalibration == [1, 0, 0, 0, 1, 0, 0, 0, 1] } == true)
        #expect(c.d65Calibration?.temperatureK == 6504 && c.varies == [])
    }

    /// An entry made again from its sources is the file the package carries, byte for byte. The sources are photos
    /// (the owner's, the server's test files) and not in the repository: TONALITE_CAMERA_SOURCES names a folder they
    /// are somewhere under, and an entry whose sources are not all there is passed over.
    @Test func anEntryMadeAgainFromItsSourcesIsTheFile() throws {
        guard let root = ProcessInfo.processInfo.environment["TONALITE_CAMERA_SOURCES"] else { return }
        var paths: [String: URL] = [:]
        let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walk?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { paths[url.lastPathComponent] = url }
        }
        let read = CameraLibrary.load(Self.shippedFolder)
        var made = 0
        for e in read.entries {
            let sources = e.sources.compactMap { paths[$0.file] }
            guard sources.count == e.sources.count else { print("camera entry \(e.path): its sources are not under \(root)"); continue }
            var again = try CameraEntry.entries(from: sources.map { ($0.lastPathComponent, try Data(contentsOf: $0, options: .mappedIfSafe)) }, names: read.names)
            // Its frames, from the raw files they were read of and the server's reading beside each.
            let files = (e.frames ?? []).flatMap(\.seenIn).map(\.file)
            let raws = files.compactMap { paths[$0] }
            guard raws.count == files.count else { print("camera entry \(e.path): the raw files of its frames are not under \(root)"); continue }
            again = try CameraEntry.adding(frames: raws.map { url in
                let file = try Data(contentsOf: url, options: .mappedIfSafe)
                let facts = try #require(try RawFile.unpacker(for: file)?.facts(file))
                let reading = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent("server.libraw.json"))
                return (facts.make, facts.model, try CameraEntry.frame(reading: reading, of: url.lastPathComponent, size: (facts.width, facts.height)))
            }, to: again, names: read.names)
            #expect(again.count == 1 && again.first == e, "\(e.path) is not what its sources give")
            #expect(try again.first?.json() == Data(contentsOf: Self.shippedFolder.appendingPathComponent(e.path)))
            made += 1
        }
        print("camera entries made again from their sources: \(made) of \(read.entries.count)")
    }
}

@Suite struct CameraLibraryTests {
    static func entry(white: Int = 15520, black: [Int] = [390, 390, 390, 390], software: String = "Adobe DNG Converter 19.1 (Macintosh)", name: String = "test.dng") throws -> CameraEntry {
        try CameraEntry(dng: tableDNG(white: white, black: black, software: software), name: name)
    }

    static func facts(black: [Float]? = nil, iso: Int? = 1600, size: Int = 16) -> RawFacts {
        RawFacts(make: "NIKON CORPORATION", model: "NIKON TEST", iso: iso, width: size, height: size, pattern: RawMosaic.bayerPattern([0, 1, 3, 2]), period: 2,
                 black: black, asShotMul: [2, 1, 1.5])
    }

    @Test func aCameraIsFoundByItsMakerAndModelHoweverTheFileSpellsThem() throws {
        let cameras = CameraLibrary.shipped
        for (make, model, unique) in [("NIKON CORPORATION", "NIKON D5", "Nikon D5"), ("Nikon", "D5", "Nikon D5"), ("nikon  corporation ", " nikon d5", "Nikon D5"),
                                      ("SONY", "ILCE-7M3", "Sony ILCE-7M3"), ("Canon", "Canon EOS 5D Mark IV", "Canon EOS 5D Mark IV"),
                                      ("Canon", "EOS 5D Mark IV", "Canon EOS 5D Mark IV"), ("FUJIFILM", "X-T3", "Fujifilm X-T3")] {
            #expect(cameras.entries(make: make, model: model).map(\.entry.uniqueCameraModel) == [unique], "\(make) / \(model)")
        }
        // No match: nothing, and the file stays on Apple's decode.
        #expect(cameras.entries(make: "NIKON CORPORATION", model: "NIKON D6").isEmpty)
        #expect(cameras.entries(make: "SONY", model: "D5").isEmpty)
        let names = cameras.names
        #expect(names.make("NIKON CORPORATION") == "Nikon" && names.make("Leica Camera AG") == "Leica Camera AG")
        #expect(names.model("NIKON D5", make: "Nikon") == "D5" && names.model("ILCE-7M3", make: "Sony") == "ILCE-7M3")
        #expect(names.named(unique: "Pentax K-1", make: "RICOH IMAGING COMPANY, LTD.") == ("Pentax", "K-1"))
    }

    /// The file's own value, then a learned entry's, then the package's; and where each came from.
    @Test func theLayersInTheirOrder() throws {
        let shipped = try Self.entry(white: 15520, name: "shipped.dng"), learned = try Self.entry(white: 16000, black: [380, 380, 380, 380], name: "learned.dng")
        // The package's alone: everything the file lacks is its.
        var r = try CameraLibrary(shipped: [shipped]).resolve(Self.facts())
        #expect(r.white == 15520 && r.black == [390, 390, 390, 390] && r.calibrations.count == 1 && r.calibrations[0].temperatureK == 6504)
        #expect(r.origins["white"]?.layer == .shipped && r.origins["black"]?.layer == .shipped && r.origins["matrix"]?.layer == .shipped)
        #expect(r.origins["white"]?.description == "shipped: Nikon Test (shipped.dng)" && r.origins["whiteBalance"]?.description == "the file")
        // A learned entry before the package's.
        let both = CameraLibrary(learned: [learned], shipped: [shipped])
        r = try both.resolve(Self.facts())
        #expect(r.white == 16000 && r.black == [380, 380, 380, 380])
        #expect(r.origins["white"] == .init(layer: .learned, camera: "Nikon Test", sources: ["learned.dng"]))
        // The file's own before either.
        r = try both.resolve(Self.facts(black: [400, 400, 400, 400]))
        #expect(r.black == [400, 400, 400, 400] && r.white == 16000 && r.asShotMul == [2, 1, 1.5])
        #expect(r.origins["black"]?.layer == .file && r.origins["white"]?.layer == .learned)
        // A learned entry that lacks a value leaves it to the package's.
        var bare = learned
        bare.calibrations = nil
        r = try CameraLibrary(learned: [bare], shipped: [shipped]).resolve(Self.facts())
        #expect(r.white == 16000 && r.origins["matrix"]?.layer == .shipped)
        // No layer has it: refused, never invented. The white balance is a photo's and no entry's.
        #expect(throws: UnpackFailure.self) { try CameraLibrary().resolve(Self.facts(black: [400, 400, 400, 400])) }
        var noBalance = Self.facts()
        noBalance.asShotMul = nil
        #expect(throws: UnpackFailure.self) { try both.resolve(noBalance) }
    }

    /// Values that differ between a camera's DNGs: the one seen where the file is, or none; never a mean.
    @Test func aValueThatVariesIsUsedOnlyWhereItWasSeen() throws {
        var entry = try Self.entry(white: 15520).merged(with: try Self.entry(white: 16000, name: "other.dng"))
        #expect(entry.varies == ["levels"])
        entry.levels?[0].seenAt = [.init(iso: 100, imageSize: [16, 16]), .init(iso: 200, imageSize: [16, 16])]
        entry.levels?[1].seenAt = [.init(iso: 1600, imageSize: [16, 16])]
        let cameras = CameraLibrary(shipped: [entry])
        #expect(try cameras.resolve(Self.facts(iso: 1600)).white == 16000)
        #expect(try cameras.resolve(Self.facts(iso: 200)).white == 15520)
        // Another sensitivity, another size, none stated: the entry declines, and with no other layer the file is refused.
        for facts in [Self.facts(iso: 800), Self.facts(iso: 1600, size: 12), Self.facts(iso: nil)] {
            #expect {
                try cameras.resolve(facts)
            } throws: { "\($0)".contains("level for this file") }
        }
        // The file's own black level does not need the entry's, but its white does.
        #expect(throws: UnpackFailure.self) { try cameras.resolve(Self.facts(black: [400, 400, 400, 400], iso: 800)) }
        // A filter array that is not the entry's: its levels are not this file's.
        var other = Self.facts(iso: 1600)
        other.pattern = RawMosaic.bayerPattern([2, 1, 3, 0])
        #expect(throws: UnpackFailure.self) { try cameras.resolve(other) }
        // Levels that differ within the repeat are no one level: declined.
        #expect(throws: UnpackFailure.self) { try CameraLibrary(shipped: [try Self.entry(black: [390, 391, 390, 390])]).resolve(Self.facts()) }
    }

    /// An Adobe DNG the user opens becomes an entry of the learned layer, in a folder of the same files.
    @Test func anAdobeDNGIsLearned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-cameras-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(CameraLibrary.withLearned(in: folder).learned.isEmpty)
        let nef = TestNEF.made().data()
        #expect(throws: UnpackFailure.self) { try RawFile.unpack(nef, cameras: .withLearned(in: folder)) }

        let learned = try #require(CameraLibrary.learn(fromDNG: tableDNG(white: 15000), name: "opened.dng", in: folder))
        #expect(learned.path == "Nikon/Test.json" && FileManager.default.fileExists(atPath: folder.appendingPathComponent("Nikon/Test.json").path))
        #expect(CameraLibrary.load(folder).problems == [] && CameraLibrary.load(folder).names.makes["Nikon"] == ["NIKON CORPORATION"])
        // What was learned is a DNG's: the matrix. Which part of a NEF's raw image is the picture's is not in any DNG,
        // so the learned entry alone does not open the camera's NEF; with a frame from the package's it does.
        let known = CameraLibrary.withLearned(in: folder)
        #expect { try RawFile.unpack(nef, cameras: known) } throws: { "\($0)".contains("visible image") }
        var holder = learned
        (holder.calibrations, holder.levels) = (nil, nil)
        let raw = try RawFile.unpack(nef, cameras: CameraLibrary(names: known.names, learned: known.learned, shipped: framed([holder])))
        #expect(raw.origins["frame"] == "shipped: Nikon Test (test.nef)")
        #expect(raw.origins["matrix"] == "learned: Nikon Test (opened.dng)" && raw.origins["black"] == "the file" && raw.origins["white"] == "the file")

        // The same DNG again changes nothing; another of the camera joins its sources, and what differs is kept apart.
        #expect(CameraLibrary.learn(fromDNG: tableDNG(white: 15000), name: "opened.dng", in: folder) == learned)
        let more = try #require(CameraLibrary.learn(fromDNG: tableDNG(white: 15100, size: 16), name: "second.dng", in: folder))
        #expect(more.sources.map(\.file) == ["opened.dng", "second.dng"] && more.varies == ["levels", "typicalGeometry"])
        // Not learned: a DNG that is not Adobe's, one at odds with what was learned (which stays), a file that is no DNG.
        #expect(CameraLibrary.learn(fromDNG: tableDNG(model: "NIKON OTHER", unique: "Nikon Other", software: "A camera 1.0"), name: "own.dng", in: folder) == nil)
        #expect(CameraLibrary.learn(fromDNG: tableDNG(d65: [1, 0, 0, 0, 1, 0, 0, 0, 1]), name: "odd.dng", in: folder) == nil)
        #expect(CameraLibrary.learn(fromDNG: nef, name: "a.nef", in: folder) == nil)
        #expect(CameraLibrary.withLearned(in: folder).learned == [more])
    }
}

@Suite struct NEFUnpackTests {
    static let cameras = CameraLibrary(shipped: framed(try! CameraEntry.entries(from: [("test.dng", tableDNG())])))

    @Test func theFormatsArePlugIns() throws {
        #expect(RawFile.unpackers.map(\.name) == ["DNG", "NEF", "ARW"])
        #expect(RawFile.unpacker(for: TestNEF.made().data())?.name == "NEF" && RawFile.unpacker(for: tableDNG())?.name == "DNG")
        #expect(RawFile.unpacker(for: Data([1, 2, 3])) == nil)
        // A DNG states everything itself: no entry is asked, and the unpack is `DNGFile`'s own.
        let dng = tableDNG()
        let (viaFile, own) = (try RawFile.unpack(dng, cameras: CameraLibrary()), try DNGFile.unpack(dng))
        #expect(viaFile.mosaic == own.mosaic && viaFile.camera == own.camera)
        #expect(Set(viaFile.origins.values) == ["the file"])
        // What a NEF states (its white level is its 14 bits all set, as the server has it), and what it leaves to the
        // camera's entry.
        let facts = try NEFUnpacker().facts(TestNEF.made().data())
        #expect(facts.iso == 1600 && facts.black == [400, 400, 400, 400] && facts.white == 16383 && facts.calibrations == nil && facts.crop == nil)
        // A NEF states its raw image, not which part of it is developed; a DNG's image is the one.
        #expect(!facts.statesItsImage)
        #expect(try DNGUnpacker().facts(dng).statesItsImage)
    }

    @Test func anUncompressedNEFIsItsWordsItsOwnLevelsAndTheEntrysMatrix() throws {
        let nef = TestNEF.made()
        let file = nef.data()
        #expect(NEFFile.isNEF(file) && !DNGFile.isDNG(file))
        #expect(RawFile.mosaicSize(file, cameras: Self.cameras)! == (16, 12))
        let raw = try RawFile.unpack(file, cameras: Self.cameras)
        let m = raw.mosaic
        #expect((m.width, m.height, m.period) == (16, 12, 2))
        #expect(m.data == nef.samples)
        #expect(m.pattern == RawMosaic.bayerPattern([0, 1, 3, 2]))
        // The file's own black level before the entry's (390); the white level the 14 bits all set, as the server's
        // LibRaw has a NEF's (docs/specs/NEF.md, "The white level"), not the entry's 15520, which is a DNG's.
        #expect(m.black == [400, 400, 400, 400] && m.white == 16383)
        #expect(raw.origins == ["black": "the file", "whiteBalance": "the file", "white": "the file", "matrix": "shipped: Nikon Test (test.dng)", "frame": "shipped: Nikon Test (test.nef)"])
        // Orientation 8 is LibRaw's flip 5; no crop, as the server gives a file that is not a DNG none.
        #expect(m.flip == 5 && m.crop == nil)
        // Typed apart: inside #expect, the literals take xcodebuild's type checker too long.
        let mul: [Double] = [3342.0 / 2048, 1, 4221.0 / 2048]
        let wb: [Float] = [Float(3342.0 / 2048), 1, Float(4221.0 / 2048)]
        #expect(raw.camera.asShotMul == mul)
        #expect(raw.wb == wb)
        // One calibration, the entry's under D65: nothing of the one under illuminant A, no baseline exposure.
        #expect(raw.camera.calibrations.count == 1 && raw.camera.calibrations[0].temperatureK == 6504)
        #expect(raw.camera.calibrations[0].xyzToCamera[2] == [Double(Float(-0.0753)), Double(Float(0.1486)), Double(Float(0.6338))])
        #expect(raw.camera.baselineExposure == nil)
        #expect((raw.make, raw.model) == ("NIKON CORPORATION", "NIKON TEST"))
    }

    @Test func theEntrysBlackLevelWhereTheFileHasNone() throws {
        var nef = TestNEF.made()
        nef.black = nil
        let raw = try RawFile.unpack(nef.data(), cameras: Self.cameras)
        #expect(raw.mosaic.black == [390, 390, 390, 390] && raw.origins["black"] == "shipped: Nikon Test (test.dng)")
    }

    /// What was not verified against the owner's files and the oracle is refused, so that the file stays on Apple's
    /// decode: nothing is guessed.
    @Test func whatWasNotVerifiedIsRefused() throws {
        func refused(_ why: String, cameras: CameraLibrary = Self.cameras, _ change: (inout TestNEF) -> Void) {
            var nef = TestNEF.made()
            change(&nef)
            let file = nef.data()
            #expect(RawFile.mosaicSize(file, cameras: cameras) == nil, "\(why)")
            do {
                _ = try RawFile.unpack(file, cameras: cameras)
                Issue.record("unpacked: \(why)")
            } catch let failure as UnpackFailure {
                guard case .unsupported = failure else { Issue.record("\(why): \(failure)"); return }
            } catch { Issue.record("\(why): \(error)") }
        }
        refused("a camera without an entry") { $0.model = "NIKON D6" }
        refused("no entries at all", cameras: CameraLibrary()) { _ in }
        refused("an entry without a matrix under D65", cameras: CameraLibrary(shipped: framed(try CameraEntry.entries(from: [("t.dng", tableDNG(illuminants: [17, 23]))])))) { _ in }
        refused("an entry that does not say which part of the raw image is developed", cameras: CameraLibrary(shipped: try CameraEntry.entries(from: [("t.dng", tableDNG())]))) { _ in }
        refused("a raw image of another size than the entry's frame is of") { $0.height = 10; $0.samples.removeLast(32) }
        refused("a MakerNote that names a compression") { $0.kind = 2 }
        refused("the camera's compressed NEF") { $0.compression = 34713 }
        refused("12 bits a sample") { $0.bits = 12 }
        refused("14 bits packed, not in words") { $0.samples.removeLast($0.width * $0.height / 8) }
        refused("black levels that differ") { $0.black = [400, 401, 400, 400] }
        refused("a white balance entry whose greens are not 1") { $0.wb = [3342, 4221, 1024, 2048] }
        refused("no white balance entry") { $0.wb = nil }
        refused("no MakerNote") { $0.makerNote = false }
        // A DNG is not a NEF, whoever made the camera; another maker's TIFF is no format this unpacks.
        #expect(!NEFFile.isNEF(tableDNG()))
        var other = TestNEF.made()
        other.make = "Tonalite"
        #expect(!NEFFile.isNEF(other.data()))
        #expect(throws: UnpackFailure.self) { try RawFile.unpack(other.data(), cameras: Self.cameras) }
    }
}

@Suite struct FrameTests {
    /// A raw file that is no DNG is developed from the visible image the server holds of it, which the camera's
    /// entry has: a Nikon D3's 4284 of 4288 columns, from column 2 (docs/specs/NEF.md, "The visible image").
    @Test func theVisibleImageIsTheEntrys() throws {
        let nef = TestNEF.made()
        let entries = try CameraEntry.entries(from: [("test.dng", tableDNG())])
        var raw = try RawFile.unpack(nef.data(), cameras: CameraLibrary(shipped: framed(entries, visible: [2, 0, 12, 12])))
        #expect((raw.mosaic.width, raw.mosaic.height) == (12, 12) && raw.mosaic.crop == nil)
        #expect(raw.mosaic.data == (0..<12).flatMap { y in (2..<14).map { x in nef.samples[y * 16 + x] } })
        // An even corner keeps the filter array; an odd one starts it a sensel on.
        #expect(raw.mosaic.pattern == RawMosaic.bayerPattern([0, 1, 3, 2]))
        #expect(RawFile.mosaicSize(nef.data(), cameras: CameraLibrary(shipped: framed(entries, visible: [2, 0, 12, 12])))! == (12, 12))
        // The entry's filter array is the visible image's: an odd corner here makes it another, and the entry's
        // black level is then not asked (the file's own is used), but the picture's pattern is the shifted one.
        raw = try RawFile.unpack(nef.data(), cameras: CameraLibrary(shipped: framed(entries, visible: [1, 1, 14, 10])))
        #expect((raw.mosaic.width, raw.mosaic.height) == (14, 10) && raw.mosaic.data[0] == nef.samples[17])
        #expect(raw.mosaic.pattern == RawMosaic.bayerPattern([2, 3, 1, 0]))
    }

    @Test func aFrameIsTheServersReadingOfAFile() throws {
        let reading = Data(#"{"raw_width": 16, "raw_height": 12, "left_margin": 2, "top_margin": 0, "width": 12, "height": 12, "libraw_version": "0.22.2-Release", "maximum": 16383}"#.utf8)
        let frame = try CameraEntry.frame(reading: reading, of: "a.nef", size: (16, 12))
        #expect(frame == CameraEntry.Frame(rawSize: [16, 12], visible: [2, 0, 12, 12], seenIn: [.init(file: "a.nef", by: "LibRaw 0.22.2-Release, as the server builds it")]))
        // A reading of another raw image than the file's is not the file's.
        #expect(throws: CameraEntry.Failure.self) { try CameraEntry.frame(reading: reading, of: "a.nef", size: (16, 10)) }
        #expect(throws: CameraEntry.Failure.self) { try CameraEntry.frame(reading: Data("{}".utf8), of: "a.nef", size: (16, 12)) }

        let entries = try CameraEntry.entries(from: [("test.dng", tableDNG()), ("other.dng", tableDNG(model: "NIKON OTHER", unique: "Nikon Other"))])
        var other = frame
        other.seenIn = [.init(file: "b.nef", by: "LibRaw 0.22.2-Release, as the server builds it")]
        let made = try CameraEntry.adding(frames: [("NIKON CORPORATION", "NIKON TEST", other), ("NIKON CORPORATION", "NIKON TEST", frame)], to: entries)
        // Kept in the file's camera's entry alone; two files that agree are one frame, seen in both; valid, and the
        // same from the same files.
        #expect(made[0].frames == nil && made[1].frames?.count == 1 && made[1].frames?[0].seenIn.map(\.file) == ["a.nef", "b.nef"])
        #expect(made[1].problems == [] && made[1].sources == entries[1].sources && made[1].levels == entries[1].levels)
        #expect(try CameraEntry.decode(made[1].json()) == made[1])
        // Two readings of one raw size that disagree, a camera without an entry: refused.
        var odd = frame
        (odd.visible, odd.seenIn[0].file) = ([0, 0, 16, 12], "c.nef")
        #expect(throws: CameraEntry.Failure.self) { try CameraEntry.adding(frames: [("NIKON CORPORATION", "NIKON TEST", odd)], to: made) }
        #expect(throws: CameraEntry.Failure.self) { try CameraEntry.adding(frames: [("NIKON CORPORATION", "NIKON D6", frame)], to: entries) }
        odd.visible = [8, 0, 12, 12]
        var bad = entries[1]
        bad.frames = [odd]
        #expect(bad.problems.count == 1)
    }
}

@Suite struct ARWUnpackTests {
    static let cameras = CameraLibrary(shipped: framed(try! CameraEntry.entries(from: [("test.dng", tableDNG(make: "SONY", model: "TEST-1", unique: "Sony TEST-1", white: 16000))]), file: "test.arw"))

    /// An uncompressed 14-bit ARW (docs/specs/ARW.md): its words, its WhiteLevel, the entry's black level, matrix and
    /// visible image. Its white balance is in Sony's private tags alone, so the phone refuses it; with the
    /// multipliers the server read of the same file, the unpack is whole.
    @Test func anUncompressedARWIsReadUpToItsWhiteBalance() throws {
        let arw = TestNEF.arw()
        let file = arw.data()
        #expect(ARWFile.isARW(file) && !NEFFile.isNEF(file) && RawFile.unpacker(for: file)?.name == "ARW")
        let facts = try ARWUnpacker().facts(file)
        #expect(facts.white == 16383 && facts.black == nil && facts.asShotMul == nil && facts.crop == nil && !facts.statesItsImage && facts.iso == 1600)
        #expect { try RawFile.unpack(file, cameras: Self.cameras) } throws: { "\($0)".contains("white balance") }
        #expect(RawFile.mosaicSize(file, cameras: Self.cameras) == nil)

        let raw = try RawFile.unpack(file, cameras: Self.cameras, whiteBalance: [2.5, 1, 1.5])
        #expect(raw.mosaic.data == arw.samples && (raw.mosaic.width, raw.mosaic.height, raw.mosaic.flip) == (16, 12, 5))
        #expect(raw.mosaic.white == 16383 && raw.mosaic.black == [390, 390, 390, 390] && raw.camera.asShotMul == [2.5, 1, 1.5])
        #expect(raw.origins["whiteBalance"] == "given, not the file's" && raw.origins["white"] == "the file")
        #expect(raw.origins["black"] == "shipped: Sony TEST-1 (test.dng)" && raw.origins["frame"] == "shipped: Sony TEST-1 (test.arw)")
        #expect(raw.camera.calibrations.count == 1 && raw.camera.calibrations[0].temperatureK == 6504)
        // A file that states its white balance keeps it: nothing given replaces a file's own.
        let nef = try RawFile.unpack(TestNEF.made().data(), cameras: NEFUnpackTests.cameras, whiteBalance: [9, 1, 9])
        #expect(nef.camera.asShotMul[0] == 3342.0 / 2048 && nef.origins["whiteBalance"] == "the file")
        // Without a WhiteLevel of its own, the entry's.
        var bare = arw
        bare.extra = []
        #expect(try RawFile.unpack(bare.data(), cameras: Self.cameras, whiteBalance: [2.5, 1, 1.5]).mosaic.white == 16000)
    }

    @Test func whatWasNotVerifiedIsRefused() throws {
        for (why, change) in [("Sony's compression", { $0.compression = 32767 }), ("12 bits a sample", { $0.bits = 12 }),
                              ("14 bits packed", { $0.samples.removeLast(24) })] as [(String, (inout TestNEF) -> Void)] {
            var arw = TestNEF.arw()
            change(&arw)
            #expect(throws: UnpackFailure.self, "\(why)") { try RawFile.unpack(arw.data(), cameras: Self.cameras, whiteBalance: [2.5, 1, 1.5]) }
        }
        // A camera without an entry, and one whose entry has no frame for the file.
        #expect(throws: UnpackFailure.self) { try RawFile.unpack(TestNEF.arw().data(), cameras: NEFUnpackTests.cameras, whiteBalance: [2.5, 1, 1.5]) }
        var plain = Self.cameras
        plain.shipped[0].frames = nil
        #expect(throws: UnpackFailure.self) { try RawFile.unpack(TestNEF.arw().data(), cameras: plain, whiteBalance: [2.5, 1, 1.5]) }
    }
}

@Suite struct SeveralSamplesTests {
    /// A dual-pixel sensor's DNG (SamplesPerPixel 2): the first sample of each sensel is the mosaic, with the first
    /// black level of each pair and the first white level, which is the mosaic LibRaw gives of a Canon EOS 5D Mark
    /// IV's (docs/TESTING.md, "The oracle's answers").
    @Test func theFirstSampleOfEachSenselIsRead() throws {
        let (w, h) = (8, 6)
        var scatter = Scatter(state: 5)
        let first = (0..<(w * h)).map { _ in UInt16(600 + scatter.next() % 3000) }, second = first.map { $0 / 2 + 7 }
        var t = TestTIFF.mosaic(width: w, height: h)
        t.fields.removeAll { [277, 258, 50717].contains($0.tag) }
        t.short(277, [2]); t.short(258, [16, 16]); t.short(50717, [4000, 3000]); t.short(50713, [2, 2])
        t.short(50714, [512, 100, 512, 101, 512, 102, 512, 103])
        t.strip(zip(first, second).flatMap { [$0, $1] }, rows: h)
        let m = try DNGFile.unpack(t.data()).mosaic
        #expect((m.width, m.height) == (w, h) && m.data == first)
        #expect(m.black == [512, 512, 512, 512] && m.white == 4000)
        let stored = try DNGFile.stored(t.data())
        #expect(stored.planes == 2 && stored.samples == zip(first, second).flatMap { [$0, $1] })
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
        // The white levels are not the same: a NEF's is its bits all set, as the server has it, the DNG's its WhiteLevel.
        #expect(nef.mosaic.black == dng.mosaic.black && nef.mosaic.white == 16383)
        #expect(nef.mosaic.pattern == dng.mosaic.pattern && nef.mosaic.flip == dng.mosaic.flip)
        // The NEF's multipliers are the camera's own fractions; the DNG's the reciprocals of Lightroom's six decimals.
        for c in 0..<3 { #expect(abs(nef.camera.asShotMul[c] - dng.camera.asShotMul[c]) < 2e-6 * dng.camera.asShotMul[c]) }
        // The NEF's one matrix is the DNG's under D65, to the bit.
        let dngD65 = try #require(dng.camera.calibrations.first { $0.temperatureK == 6504 })
        #expect(nef.camera.calibrations == [dngD65])

        let crop = try #require(dng.mosaic.crop)
        // The pictures are compared at one white level, the DNG's, so that they speak for the unpack; what the two
        // levels do to the picture is the server's difference between the formats, said in docs/TESTING.md.
        var alike = nef.mosaic
        alike.white = dng.mosaic.white
        let fromNEF = try Ingest.demosaic(alike, wb: nef.wb).cropped(crop)
        let fromDNG = try Ingest.demosaic(dng.mosaic, wb: dng.wb)
        #expect((fromNEF.width, fromNEF.height) == (fromDNG.width, fromDNG.height))

        // The pictures, both through the DNG's colour: what the multipliers' last digits do to the ingest.
        let own = dng.camera.proxyMatrix(developed: false)
        let picture = Self.difference(fromNEF, own, fromDNG, own, every: 3)
        print(String(format: "nef, %@: the ingest's picture against the DNG's, one colour for both: ΔE2000 max %.4f, mean %.5f, p99 %.4f", name, picture.max, picture.mean, picture.p99))
        #expect(picture.p99 < 0.05 && picture.mean < 0.001, "the NEF's picture is not the DNG's")
        // Not held to a limit: the NEF at its own white level, which is the server's difference between the formats.
        let atOwnWhite = Self.difference(try Ingest.demosaic(nef.mosaic, wb: nef.wb).cropped(crop), own, fromDNG, own, every: 3)
        print(String(format: "nef, %@: at its own white level (%.0f against the DNG's %.0f): ΔE2000 max %.4f, mean %.5f, p99 %.4f", name,
                     nef.mosaic.white, dng.mosaic.white, atOwnWhite.max, atOwnWhite.mean, atOwnWhite.p99))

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
