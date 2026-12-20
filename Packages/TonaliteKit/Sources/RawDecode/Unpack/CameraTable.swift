// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The per-camera table (the owner's decision of 2026-12-20): for a RAW file that is not a DNG, what the file itself
// does not state (the colour matrices, the white level; the black level where the file has none) comes from the
// owner's own Lightroom DNGs of the same camera, one entry a camera, kept in the package as
// `Resources/CameraTable.json`. `raw-unpack camera-table <dng>…` makes that file from the DNGs, and the same DNGs
// give the same file. No other program's table of cameras is a source of it.
//
// Each field of an entry is a DNG tag, read as the Digital Negative (DNG) Specification, version 1.7.1.0 (Adobe,
// September 2023), chapter 4 ("DNG Tags"), defines it; the tag's number and section are beside each below. Only the
// calibration numbers are read: the DNG's profile tables (ProfileHueSatMapData, ProfileLookTableData,
// ProfileToneCurve) are left where they are (the owner, 2026-12-20). Written from the specification alone
// (docs/CLEAN-ROOM.md). Plain Swift, tested on Linux.

import ColorScience
import Foundation

public struct CameraTable: Codable, Sendable, Equatable {
    /// Where an entry's numbers were read: the DNG's name, and what the file says of itself.
    public struct Source: Codable, Sendable, Equatable {
        public var file: String
        /// TIFF 6.0, section 8, "Software" (tag 305): the program that wrote the DNG.
        public var software: String
        /// TIFF 6.0, section 8, "DateTime" (tag 306), as the file states it.
        public var dateTime: String
        /// DNG 1.7.1, chapter 4, "DNGVersion" (tag 50706), dotted.
        public var dngVersion: String
    }

    public struct Camera: Codable, Sendable, Equatable {
        /// "UniqueCameraModel" (tag 50708, IFD 0): the entry's key.
        public var uniqueCameraModel: String
        /// TIFF 6.0, section 8, "Make" (271) and "Model" (272) of IFD 0: what a file of another format is matched by.
        public var make: String
        public var model: String
        /// "CalibrationIlluminant1" and "2" (tags 50778, 50779, IFD 0): Exif LightSource codes; nil where absent.
        public var calibrationIlluminant1: Int?
        public var calibrationIlluminant2: Int?
        /// "ColorMatrix1" and "2" (tags 50721, 50722, IFD 0): XYZ to the camera's colour, nine numbers by rows.
        public var colorMatrix1: [Double]?
        public var colorMatrix2: [Double]?
        /// "ForwardMatrix1" and "2" (tags 50964, 50965, IFD 0): white-balanced camera colour to XYZ D50. Kept, unused.
        public var forwardMatrix1: [Double]?
        public var forwardMatrix2: [Double]?
        /// "CameraCalibration1" and "2" (tags 50723, 50724, IFD 0). Kept, unused.
        public var cameraCalibration1: [Double]?
        public var cameraCalibration2: [Double]?
        /// "AnalogBalance" (tag 50727, IFD 0). Kept, unused.
        public var analogBalance: [Double]?
        /// "BlackLevelRepeatDim" (tag 50713, raw IFD): rows, columns; and "BlackLevel" (tag 50714, raw IFD): that
        /// many levels in reading order from the ActiveArea's corner. The specification's defaults (1 × 1, 0) where
        /// the DNG has neither.
        public var blackLevelRepeatDim: [Int]
        public var blackLevel: [Double]
        /// "WhiteLevel" (tag 50717, raw IFD); 2^BitsPerSample − 1, the specification's default, where absent.
        public var whiteLevel: Double
        public var sources: [Source]

        /// The entry without where it came from: what must be equal between two DNGs of one camera.
        var calibration: Camera {
            var c = self
            c.sources = []
            return c
        }
    }

    /// What this file is, for a person who opens it.
    public var about: String
    public var cameras: [Camera]

    static let aboutText = "Tonalité for iPhone: calibration numbers for RAW files that are not DNG, read from the owner's own "
        + "Lightroom DNGs by `raw-unpack camera-table` (docs/TESTING.md, \"The RAW decode\"). Each field is the DNG tag of "
        + "that name (DNG 1.7.1, chapter 4). Made by the tool: do not edit by hand."

    public init(cameras: [Camera]) {
        about = Self.aboutText
        self.cameras = cameras
    }

    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// The table the package carries; empty if the resource is missing or unreadable, so that every file of another
    /// format stays on Apple's decode.
    public static let shipped: CameraTable = {
        guard let url = Bundle.module.url(forResource: "CameraTable", withExtension: "json"), let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode(CameraTable.self, from: data) else { return CameraTable(cameras: []) }
        return table
    }()

    /// The entry for a camera as a file of another format names it: its Make and Model, compared without case or
    /// the spaces around them.
    public func camera(make: String, model: String) -> Camera? {
        func plain(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces).lowercased() }
        return cameras.first { plain($0.make) == plain(make) && plain($0.model) == plain(model) }
    }

    /// The table as the file the package carries: keys in order, so that the same DNGs give the same bytes.
    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    /// A table from DNGs: one entry a UniqueCameraModel, in the order of the models' names. Several DNGs of one camera
    /// must state the same calibration, or this throws and names what differs; each is kept as a source, in the
    /// order of the files' names.
    public static func make(from dngs: [(name: String, file: Data)]) throws -> CameraTable {
        var cameras: [String: Camera] = [:]
        for (name, file) in dngs.sorted(by: { $0.name < $1.name }) {
            let entry = try camera(fromDNG: file, name: name)
            guard var known = cameras[entry.uniqueCameraModel] else {
                cameras[entry.uniqueCameraModel] = entry
                continue
            }
            if known.calibration != entry.calibration {
                let differing = zip(Mirror(reflecting: known.calibration).children, Mirror(reflecting: entry.calibration).children)
                    .filter { "\($0.value)" != "\($1.value)" }.compactMap(\.0.label)
                throw Failure("\(name) and \(known.sources[0].file) are both of \"\(entry.uniqueCameraModel)\" and disagree on: \(differing.joined(separator: ", "))")
            }
            known.sources += entry.sources
            cameras[entry.uniqueCameraModel] = known
        }
        return CameraTable(cameras: cameras.values.sorted { $0.uniqueCameraModel < $1.uniqueCameraModel })
    }

    /// One DNG's calibration numbers. A rational is kept as its quotient in double precision, which a JSON number
    /// holds exactly: the same file gives the same digits.
    public static func camera(fromDNG file: Data, name: String) throws -> Camera {
        let tiff: TIFFReader
        let ifd0: TIFFReader.Directory
        do {
            tiff = try TIFFReader(file)
            ifd0 = try tiff.directory(at: tiff.first)
        } catch { throw Failure("\(name): \(error)") }
        guard let version = tiff.integers(ifd0, DNGFile.dngVersion) else { throw Failure("\(name): not a DNG (no DNGVersion)") }
        guard let unique = tiff.text(ifd0, DNGFile.uniqueCameraModel), !unique.isEmpty else {
            throw Failure("\(name): a DNG without a UniqueCameraModel")
        }
        guard let raw = DNGFile.rawDirectory(tiff), tiff.integer(raw, DNGFile.photometric) == 32803 else {
            throw Failure("\(name): a DNG without a mosaic (the levels of a linear DNG are not a sensor's)")
        }
        func matrix(_ tag: Int) -> [Double]? {
            guard let v = tiff.numbers(ifd0, tag), v.count == 9 else { return nil }
            return v
        }
        var dim = [1, 1]
        if let d = tiff.integers(raw, DNGFile.blackLevelRepeatDim), d.count == 2, d[0] > 0, d[1] > 0 { dim = d }
        var black = [Double](repeating: 0, count: dim[0] * dim[1])
        if let stated = tiff.numbers(raw, DNGFile.blackLevel) {
            guard stated.count >= black.count else { throw Failure("\(name): \(stated.count) black levels for a pattern of \(dim[0]) × \(dim[1])") }
            black = Array(stated.prefix(black.count))
        }
        // "BlackLevelDeltaH" and "BlackLevelDeltaV" (tags 50715, 50716) belong to one photo's rows and columns, not
        // to a camera: a DNG that has them is no source for a table of levels.
        guard tiff.numbers(raw, DNGFile.blackLevelDeltaH)?.contains(where: { $0 != 0 }) != true,
              tiff.numbers(raw, DNGFile.blackLevelDeltaV)?.contains(where: { $0 != 0 }) != true else {
            throw Failure("\(name): its black level varies by row or column (BlackLevelDeltaH, BlackLevelDeltaV), which a table can't hold")
        }
        // "LinearizationTable" (tag 50712): its levels would then be of the table's output, not of the camera's file.
        guard raw.fields[DNGFile.linearizationTable] == nil else {
            throw Failure("\(name): it has a LinearizationTable, so its levels are not those of the camera's own samples")
        }
        let bits = tiff.integer(raw, DNGFile.bitsPerSample) ?? 16
        return Camera(
            uniqueCameraModel: unique, make: tiff.text(ifd0, DNGFile.make) ?? "", model: tiff.text(ifd0, DNGFile.model) ?? "",
            calibrationIlluminant1: tiff.integer(ifd0, DNGFile.calibrationIlluminant1),
            calibrationIlluminant2: tiff.integer(ifd0, DNGFile.calibrationIlluminant1 + 1),
            colorMatrix1: matrix(DNGFile.colorMatrix1), colorMatrix2: matrix(DNGFile.colorMatrix1 + 1),
            forwardMatrix1: matrix(DNGFile.forwardMatrix1), forwardMatrix2: matrix(DNGFile.forwardMatrix1 + 1),
            cameraCalibration1: matrix(DNGFile.cameraCalibration1), cameraCalibration2: matrix(DNGFile.cameraCalibration1 + 1),
            analogBalance: tiff.numbers(ifd0, DNGFile.analogBalance),
            blackLevelRepeatDim: dim, blackLevel: black,
            whiteLevel: tiff.numbers(raw, DNGFile.whiteLevel)?.first ?? Double((1 << min(bits, 32)) - 1),
            sources: [Source(
                file: name, software: tiff.text(ifd0, DNGFile.software) ?? "", dateTime: tiff.text(ifd0, DNGFile.dateTime) ?? "",
                dngVersion: version.map(String.init).joined(separator: "."))])
    }
}

extension CameraTable.Camera {
    /// The Exif LightSource code of D65 (Exif 3.1, CIPA DC-008-2026, 4.6.6.7.20).
    static let d65 = 21

    /// The camera's colour for a file that is not a DNG, as the server gives such a file its colour: one matrix,
    /// at 6504 K, no interpolation between illuminants and no baseline exposure (the server's stand-in applies). The
    /// server takes LibRaw's matrix for the model; this takes the entry's ColorMatrix under D65 (the brief of
    /// 2026-12-20; for the D5 the two are the same nine numbers: docs/TESTING.md, "The oracle's answers"). Single
    /// precision first, as the server holds a matrix LibRaw read. Nil for an entry without a D65 calibration.
    public var d65Calibration: CameraColor.Calibration? {
        let sets = [(calibrationIlluminant1, colorMatrix1), (calibrationIlluminant2, colorMatrix2)]
        guard let m = sets.first(where: { $0.0 == Self.d65 && $0.1?.count == 9 })?.1 else { return nil }
        let rows = (0..<3).map { r in (0..<3).map { c in Double(Float(m[r * 3 + c])) } }
        guard rows.contains(where: { $0.contains { abs($0) > 1e-9 } }) else { return nil }
        return .init(temperatureK: 6504, xyzToCamera: rows)
    }
}
