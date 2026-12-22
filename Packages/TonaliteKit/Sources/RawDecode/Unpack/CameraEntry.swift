// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// One camera's calibration numbers, as a file: `Resources/Cameras/<Make>/<Model>.json`, schema 1 (the owner's
// decisions of 2026-12-20: a per-camera table made from Adobe's DNGs of the camera's files, Lightroom's or DNG
// Converter's, and never from another program's table; then "generic and modular"). A RAW file that is not a DNG
// states some of what its decode needs and leaves the rest to whoever reads it: an entry holds the rest, read tag by
// tag from DNGs of the same camera, with where each came from. Adding a camera is adding a file
// (`raw-unpack camera-table`); CameraLibrary.swift finds the files and resolves a value among the layers.
//
// Every field but one (`frames`, below) is a DNG tag, read as the Digital Negative (DNG) Specification, version 1.7.1.0 (Adobe, September
// 2023), chapter 4 ("DNG Tags"), defines it; the tag's number is beside each below. Only calibration numbers are
// read: the camera profile's tables in those DNGs (ProfileHueSatMapData, ProfileLookTableData, ProfileToneCurve) are
// left where they are (the owner, 2026-12-20). Written from the specification alone (docs/CLEAN-ROOM.md). Plain
// Swift, tested on Linux.
//
// What may differ between two photos of one camera (the levels with the sensitivity, the geometry with the image's
// size, the baseline exposure) is kept as it was seen, with the sensitivity and the size it was seen at, never
// averaged: one value seen in every source is the camera's as far as the sources go; several are each used only for
// a file that matches where one was seen (CameraLibrary's `resolve`). What belongs to the camera (its matrices, its
// filter array) must be the same in every source, or the tool refuses them.

import Foundation

public struct CameraEntry: Codable, Sendable, Equatable {
    public static let schema = 1

    /// A Make and Model as a file states them (TIFF 6.0, section 8, tags 271 and 272).
    public struct Name: Codable, Sendable, Hashable {
        public var make: String
        public var model: String
    }

    /// One calibration (DNG 1.7.1, chapter 6, "One, Two, or Three Color Calibrations": two since the first version,
    /// a third since DNG 1.6.0.0).
    public struct Calibration: Codable, Sendable, Equatable {
        /// "CalibrationIlluminant1", "2", "3" (tags 50778, 50779, 52529): an Exif LightSource code (Exif 3.1, CIPA
        /// DC-008-2026, 4.6.6.7.20).
        public var illuminant: Int
        /// "ColorMatrix1", "2", "3" (tags 50721, 50722, 52531): XYZ to the camera's colour, by rows.
        public var colorMatrix: [Double]
        /// "ForwardMatrix1", "2", "3" (tags 50964, 50965, 52532): white-balanced camera colour to XYZ D50. Unused.
        public var forwardMatrix: [Double]?
        /// "CameraCalibration1", "2", "3" (tags 50723, 50724, 52530). Unused.
        public var cameraCalibration: [Double]?
    }

    /// Where a value was seen: the photo's sensitivity (Exif 3.1, 4.6.6.7.5, "PhotographicSensitivity", tag 34855;
    /// nil where the DNG has none) and its raw image's size (ImageWidth, ImageLength).
    public struct Seen: Codable, Sendable, Hashable, Comparable {
        public var iso: Int?
        public var imageSize: [Int]

        public static func < (a: Seen, b: Seen) -> Bool {
            (a.iso ?? -1, a.imageSize.first ?? 0, a.imageSize.last ?? 0) < (b.iso ?? -1, b.imageSize.first ?? 0, b.imageSize.last ?? 0)
        }
    }

    /// The levels of the raw samples.
    public struct Levels: Codable, Sendable, Equatable {
        /// "BlackLevelRepeatDim" (tag 50713): rows, columns; 1, 1 by default.
        public var blackRepeat: [Int]
        /// "BlackLevel" (tag 50714): rows × columns × SamplesPerPixel levels, "in row-column-sample scan order" from
        /// the ActiveArea's corner; 0 by default.
        public var black: [Double]
        /// "WhiteLevel" (tag 50717): one for each sample of a sensel; 2^BitsPerSample − 1 by default.
        public var white: [Double]
        public var seenAt: [Seen]
    }

    /// Where the picture lies in the raw image. A file's own statement of these wins over an entry's, always.
    public struct Geometry: Codable, Sendable, Equatable {
        /// "ActiveArea" (tag 50829): top, left, bottom, right; the whole image by default.
        public var activeArea: [Int]
        /// "DefaultCropOrigin" and "DefaultCropSize" (tags 50719, 50720): horizontal then vertical, from the
        /// ActiveArea's corner; the whole active area by default.
        public var defaultCropOrigin: [Double]
        public var defaultCropSize: [Double]
        public var seenAt: [Seen]
    }

    /// "BaselineExposure" (tag 50730), in stops. Unused: a file that is not a DNG gets the server's stand-in.
    public struct Exposure: Codable, Sendable, Equatable {
        public var value: Double
        public var seenAt: [Seen]
    }

    /// The colour filter array, for checking a file against its entry: TIFF/EP's CFARepeatPatternDim (tag 33421:
    /// rows, columns) and CFAPattern (tag 33422: 0 red, 1 green, 2 blue, in reading order).
    public struct FilterArray: Codable, Sendable, Equatable {
        public var `repeat`: [Int]
        public var pattern: [Int]
    }

    /// Where the image the server develops lies in a raw file of the camera that is not a DNG. Such a file states
    /// its raw image's size and nothing of which part is the picture's; the server's LibRaw holds a visible image
    /// that may be narrower (a Nikon D3's 4284 of 4288 columns, from column 2), and the phone renders as the server
    /// does. So this is the one value of an entry that is not a DNG's tag: the server's own reading of one of the
    /// camera's files (`server.libraw.json`, docs/PEER.md, S-22; the brief of 2026-12-21), kept with the file it was
    /// read of. A raw file of another size than any seen here has no frame, and is refused.
    public struct Frame: Codable, Sendable, Equatable {
        /// The raw image as the file's directory states it: ImageWidth, ImageLength (TIFF 6.0, section 8).
        public var rawSize: [Int]
        /// The visible image within it: left, top, width, height.
        public var visible: [Int]
        public var seenIn: [Reading]

        public init(rawSize: [Int], visible: [Int], seenIn: [Reading]) { (self.rawSize, self.visible, self.seenIn) = (rawSize, visible, seenIn) }
    }

    /// A raw file a frame was read of, and what read it ("LibRaw 0.22.2-Release, as the server builds it").
    public struct Reading: Codable, Sendable, Hashable {
        public var file: String
        public var by: String

        public init(file: String, by: String) { (self.file, self.by) = (file, by) }
    }

    /// A DNG an entry was read from.
    public struct Source: Codable, Sendable, Equatable {
        public var file: String
        /// TIFF 6.0, section 8, "Software" (tag 305) and "DateTime" (tag 306), as the DNG states them.
        public var software: String
        public var dateTime: String
        /// "DNGVersion" (tag 50706), dotted.
        public var dngVersion: String
        /// "CameraCalibrationSignature" (tag 50931); empty where absent.
        public var calibrationSignature: String
        public var seen: Seen
    }

    public var schema: Int
    /// The maker and the model in one spelling (CameraLibrary's `CameraNames`), which name the entry's file.
    public var make: String
    public var model: String
    /// "UniqueCameraModel" (tag 50708).
    public var uniqueCameraModel: String
    /// The Make and Model of each source, as files of the camera state them.
    public var aliases: [Name]
    public var cfa: FilterArray?
    /// TIFF 6.0, section 8, "SamplesPerPixel" (tag 277) of the raw image: 2 for a dual-pixel sensor's DNG.
    public var samplesPerPixel: Int?
    public var calibrations: [Calibration]?
    /// "AnalogBalance" (tag 50727). Unused.
    public var analogBalance: [Double]?
    public var levels: [Levels]?
    public var typicalGeometry: [Geometry]?
    public var baselineExposure: [Exposure]?
    /// Not a DNG's: see `Frame`.
    public var frames: [Frame]?
    /// Which of the three above were seen with more than one value: written by the tool, for a person.
    public var varies: [String]?
    public var sources: [Source]

    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// The Exif LightSource code of D65.
    public static let d65 = 21

    /// The entry's file within a `Cameras` folder: `<Make>/<Model>.json`, a path's separators out of the names.
    public var path: String { "\(Self.fileName(make))/\(Self.fileName(model)).json" }

    static func fileName(_ s: String) -> String {
        String(s.map { "/\\:".contains($0) ? "-" : $0 })
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    public static func decode(_ data: Data) throws -> CameraEntry {
        let entry = try JSONDecoder().decode(CameraEntry.self, from: data)
        if let first = entry.problems.first { throw Failure(first) }
        return entry
    }

    /// What is wrong with the entry as schema 1 states it; empty for a valid one.
    public var problems: [String] {
        var out: [String] = []
        if schema != Self.schema { out.append("schema \(schema), where this reads \(Self.schema)") }
        if make.isEmpty || model.isEmpty { out.append("no make or model") }
        if sources.isEmpty { out.append("no source") }
        let planes = samplesPerPixel ?? 1
        if !(1...4).contains(planes) { out.append("\(planes) samples a sensel") }
        for c in calibrations ?? [] {
            if c.colorMatrix.count != 9 || [c.forwardMatrix, c.cameraCalibration].contains(where: { $0 != nil && $0?.count != 9 }) {
                out.append("a matrix of illuminant \(c.illuminant) is not nine numbers")
            }
            if !(0...255).contains(c.illuminant) { out.append("an illuminant of \(c.illuminant)") }
        }
        if (calibrations ?? []).count > 3 { out.append("more than three calibrations") }
        if let a = analogBalance, a.count != 3 { out.append("an analog balance of \(a.count) numbers") }
        if let f = cfa, f.repeat.count != 2 || f.repeat.contains(where: { $0 < 1 }) || f.pattern.count != f.repeat.reduce(1, *) {
            out.append("a filter array whose pattern is not its repeat's size")
        }
        for l in levels ?? [] {
            if l.blackRepeat.count != 2 || l.blackRepeat.contains(where: { $0 < 1 }) || l.black.count != l.blackRepeat.reduce(1, *) * planes {
                out.append("\(l.black.count) black levels for a repeat of \(l.blackRepeat) and \(planes) samples a sensel")
            }
            if l.white.count != planes { out.append("\(l.white.count) white levels for \(planes) samples a sensel") }
            if l.seenAt.isEmpty { out.append("levels seen nowhere") }
        }
        for g in typicalGeometry ?? [] where g.activeArea.count != 4 || g.defaultCropOrigin.count != 2 || g.defaultCropSize.count != 2 || g.seenAt.isEmpty {
            out.append("a geometry that is not an area of four, an origin and a size of two, seen somewhere")
        }
        for f in frames ?? [] {
            let ok = f.rawSize.count == 2 && f.visible.count == 4 && f.visible.allSatisfy({ $0 >= 0 }) && f.visible[2] > 0 && f.visible[3] > 0
                && f.visible[0] + f.visible[2] <= f.rawSize[0] && f.visible[1] + f.visible[3] <= f.rawSize[1] && !f.seenIn.isEmpty
            if !ok { out.append("a frame that is not a visible image within a raw image, seen in a file") }
        }
        if Set((frames ?? []).map(\.rawSize)).count != (frames ?? []).count { out.append("two frames for one raw size") }
        for seen in (levels ?? []).flatMap(\.seenAt) + (typicalGeometry ?? []).flatMap(\.seenAt) + sources.map(\.seen) where seen.imageSize.count != 2 {
            out.append("an image size that is not two numbers")
        }
        let varying = [("levels", levels?.count ?? 0), ("typicalGeometry", typicalGeometry?.count ?? 0), ("baselineExposure", baselineExposure?.count ?? 0)]
            .filter { $0.1 > 1 }.map(\.0)
        if (varies ?? []) != varying { out.append("`varies` says \(varies ?? []) where \(varying) vary") }
        return out
    }

    /// One DNG's entry. `names` gives the maker's one spelling. A rational is kept as its quotient in double
    /// precision, which a JSON number holds exactly: the same file gives the same digits.
    public init(dng file: Data, name: String, names: CameraNames = CameraNames()) throws {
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
        // "BlackLevelDeltaH" and "BlackLevelDeltaV" (tags 50715, 50716) belong to one photo's rows and columns, and
        // a "LinearizationTable" (tag 50712) makes the levels those of its output: neither DNG is a camera's source.
        guard tiff.numbers(raw, DNGFile.blackLevelDeltaH)?.contains(where: { $0 != 0 }) != true,
              tiff.numbers(raw, DNGFile.blackLevelDeltaV)?.contains(where: { $0 != 0 }) != true else {
            throw Failure("\(name): its black level varies by row or column (BlackLevelDeltaH, BlackLevelDeltaV), which an entry can't hold")
        }
        guard raw.fields[DNGFile.linearizationTable] == nil else {
            throw Failure("\(name): it has a LinearizationTable, so its levels are not those of the camera's own samples")
        }
        let (fileMake, fileModel) = (tiff.text(ifd0, DNGFile.make) ?? "", tiff.text(ifd0, DNGFile.model) ?? "")
        let (width, height) = (tiff.integer(raw, DNGFile.imageWidth) ?? 0, tiff.integer(raw, DNGFile.imageLength) ?? 0)
        let planes = tiff.integer(raw, DNGFile.samplesPerPixel) ?? 1
        var iso: Int?
        if let at = tiff.integer(ifd0, NEFFile.exifIFD), let exif = try? tiff.directory(at: at) { iso = tiff.integer(exif, CameraEntry.sensitivity) }
        let seen = Seen(iso: iso, imageSize: [width, height])

        func matrix(_ tag: Int) -> [Double]? {
            guard let v = tiff.numbers(ifd0, tag), v.count == 9 else { return nil }
            return v
        }
        // The three sets' tags: illuminant, colour matrix, forward matrix, camera calibration.
        let sets = [(50778, 50721, 50964, 50723), (50779, 50722, 50965, 50724), (52529, 52531, 52532, 52530)]
        let calibrations = sets.compactMap { set -> Calibration? in
            guard let illuminant = tiff.integer(ifd0, set.0), let colour = matrix(set.1) else { return nil }
            return Calibration(illuminant: illuminant, colorMatrix: colour, forwardMatrix: matrix(set.2), cameraCalibration: matrix(set.3))
        }

        var dim = [1, 1]
        if let d = tiff.integers(raw, DNGFile.blackLevelRepeatDim), d.count == 2, d[0] > 0, d[1] > 0 { dim = d }
        var black = [Double](repeating: 0, count: dim[0] * dim[1] * planes)
        if let stated = tiff.numbers(raw, DNGFile.blackLevel) {
            guard stated.count >= black.count else { throw Failure("\(name): \(stated.count) black levels for a pattern of \(dim[0]) × \(dim[1]) and \(planes) samples a sensel") }
            black = Array(stated.prefix(black.count))
        }
        let bits = tiff.integer(raw, DNGFile.bitsPerSample) ?? 16
        var white = [Double](repeating: Double((1 << min(bits, 32)) - 1), count: planes)
        if let stated = tiff.numbers(raw, DNGFile.whiteLevel), !stated.isEmpty { white = (0..<planes).map { stated[min($0, stated.count - 1)] } }

        let area = tiff.integers(raw, DNGFile.activeArea).flatMap { $0.count == 4 ? $0 : nil } ?? [0, 0, height, width]
        let origin = tiff.numbers(raw, DNGFile.defaultCropOrigin).flatMap { $0.count == 2 ? $0 : nil } ?? [0, 0]
        let size = tiff.numbers(raw, DNGFile.defaultCropSize).flatMap { $0.count == 2 ? $0 : nil } ?? [Double(area[3] - area[1]), Double(area[2] - area[0])]

        var filter: FilterArray?
        if let d = tiff.integers(raw, DNGFile.cfaRepeatPatternDim), d.count == 2, let p = tiff.integers(raw, DNGFile.cfaPattern), p.count == d[0] * d[1] {
            filter = FilterArray(repeat: d, pattern: p)
        }

        let named = names.named(unique: unique, make: fileMake)
        schema = Self.schema
        (make, model, uniqueCameraModel) = (named.make, named.model, unique)
        aliases = [Name(make: fileMake, model: fileModel)]
        cfa = filter
        samplesPerPixel = planes
        self.calibrations = calibrations.isEmpty ? nil : calibrations
        analogBalance = tiff.numbers(ifd0, DNGFile.analogBalance).flatMap { $0.count == 3 ? $0 : nil }
        levels = [Levels(blackRepeat: dim, black: black, white: white, seenAt: [seen])]
        typicalGeometry = [Geometry(activeArea: area, defaultCropOrigin: origin, defaultCropSize: size, seenAt: [seen])]
        baselineExposure = tiff.numbers(ifd0, CameraEntry.baselineExposureTag)?.first.map { [Exposure(value: $0, seenAt: [seen])] }
        varies = []
        sources = [Source(
            file: name, software: tiff.text(ifd0, DNGFile.software) ?? "", dateTime: tiff.text(ifd0, DNGFile.dateTime) ?? "",
            dngVersion: version.map(String.init).joined(separator: "."),
            calibrationSignature: tiff.text(ifd0, CameraEntry.calibrationSignatureTag) ?? "", seen: seen)]
    }

    // Exif 3.1, 4.6.6.7.5; DNG 1.7.1, chapter 4, "BaselineExposure" and "CameraCalibrationSignature".
    static let sensitivity = 34855, baselineExposureTag = 50730, calibrationSignatureTag = 50931

    /// This entry and another of the same camera, as one. What is the camera's must be equal, or this throws and
    /// names it; what may vary is kept apart, each value with where it was seen. The result does not depend on the
    /// order the sources come in.
    public func merged(with other: CameraEntry) throws -> CameraEntry {
        var differing: [String] = []
        if uniqueCameraModel != other.uniqueCameraModel || make != other.make || model != other.model { differing.append("the camera") }
        if calibrations != other.calibrations { differing.append("calibrations") }
        if analogBalance != other.analogBalance { differing.append("analogBalance") }
        if cfa != other.cfa { differing.append("cfa") }
        if samplesPerPixel != other.samplesPerPixel { differing.append("samplesPerPixel") }
        guard differing.isEmpty else {
            throw Failure("\(other.sources.map(\.file).joined(separator: ", ")) and \(sources.map(\.file).joined(separator: ", ")) are both of \"\(uniqueCameraModel)\" and disagree on: \(differing.joined(separator: ", "))")
        }
        var out = self
        out.aliases = Array(Set(aliases + other.aliases)).sorted { ($0.make, $0.model) < ($1.make, $1.model) }
        out.sources = (sources + other.sources.filter { !sources.contains($0) }).sorted { ($0.file, $0.dateTime) < ($1.file, $1.dateTime) }

        func seen(_ a: [Seen], _ b: [Seen]) -> [Seen] { Array(Set(a + b)).sorted() }
        var levels = self.levels ?? []
        for l in other.levels ?? [] {
            if let i = levels.firstIndex(where: { ($0.blackRepeat, $0.black, $0.white) == (l.blackRepeat, l.black, l.white) }) {
                levels[i].seenAt = seen(levels[i].seenAt, l.seenAt)
            } else { levels.append(l) }
        }
        var geometry = typicalGeometry ?? []
        for g in other.typicalGeometry ?? [] {
            if let i = geometry.firstIndex(where: { ($0.activeArea, $0.defaultCropOrigin, $0.defaultCropSize) == (g.activeArea, g.defaultCropOrigin, g.defaultCropSize) }) {
                geometry[i].seenAt = seen(geometry[i].seenAt, g.seenAt)
            } else { geometry.append(g) }
        }
        var exposure = baselineExposure ?? []
        for e in other.baselineExposure ?? [] {
            if let i = exposure.firstIndex(where: { $0.value == e.value }) {
                exposure[i].seenAt = seen(exposure[i].seenAt, e.seenAt)
            } else { exposure.append(e) }
        }
        var frames = self.frames ?? []
        for f in other.frames ?? [] {
            if let i = frames.firstIndex(where: { $0.rawSize == f.rawSize }) {
                guard frames[i].visible == f.visible else {
                    throw Failure("\(f.seenIn.map(\.file).joined(separator: ", ")) and \(frames[i].seenIn.map(\.file).joined(separator: ", ")) are both of \"\(uniqueCameraModel)\" and disagree on the visible image of a raw image of \(f.rawSize)")
                }
                frames[i].seenIn = Array(Set(frames[i].seenIn + f.seenIn)).sorted { ($0.file, $0.by) < ($1.file, $1.by) }
            } else { frames.append(f) }
        }
        out.frames = frames.isEmpty ? nil : frames.sorted { ($0.rawSize[0], $0.rawSize[1]) < ($1.rawSize[0], $1.rawSize[1]) }
        out.levels = levels.isEmpty ? nil : levels.sorted { $0.seenAt[0] < $1.seenAt[0] }
        out.typicalGeometry = geometry.isEmpty ? nil : geometry.sorted { $0.seenAt[0] < $1.seenAt[0] }
        out.baselineExposure = exposure.isEmpty ? nil : exposure.sorted { $0.seenAt[0] < $1.seenAt[0] }
        out.varies = [("levels", levels.count), ("typicalGeometry", geometry.count), ("baselineExposure", exposure.count)].filter { $0.1 > 1 }.map(\.0)
        return out
    }

    /// Entries from DNGs: one a UniqueCameraModel, in the order of their paths; the sources of each merged in the
    /// order of the files' names, so that the same DNGs give the same entries.
    public static func entries(from dngs: [(name: String, file: Data)], names: CameraNames = CameraNames()) throws -> [CameraEntry] {
        var byCamera: [String: CameraEntry] = [:]
        for (name, file) in dngs.sorted(by: { $0.name < $1.name }) {
            let entry = try CameraEntry(dng: file, name: name, names: names)
            byCamera[entry.uniqueCameraModel] = try byCamera[entry.uniqueCameraModel].map { try $0.merged(with: entry) } ?? entry
        }
        return byCamera.values.sorted { $0.path < $1.path }
    }

    /// The frame the server's reading of a raw file gives: `reading` is `server.libraw.json`'s bytes (its
    /// `raw_width`, `raw_height`, `left_margin`, `top_margin`, `width`, `height` and `libraw_version`), `size` the
    /// raw image as the file's own directory states it, which must be the reading's.
    public static func frame(reading: Data, of name: String, size: (width: Int, height: Int)) throws -> Frame {
        guard let json = (try? JSONSerialization.jsonObject(with: reading)) as? [String: Any] else { throw Failure("\(name): its reading is not JSON") }
        func int(_ key: String) -> Int? { (json[key] as? NSNumber)?.intValue }
        guard let rw = int("raw_width"), let rh = int("raw_height"), let left = int("left_margin"), let top = int("top_margin"),
              let w = int("width"), let h = int("height") else { throw Failure("\(name): its reading lacks the sizes and the margins") }
        guard (rw, rh) == size else { throw Failure("\(name): its raw image is \(size.width) × \(size.height) and its reading's \(rw) × \(rh)") }
        let by = "LibRaw \(json["libraw_version"] as? String ?? "of a version not stated"), as the server builds it"
        return Frame(rawSize: [rw, rh], visible: [left, top, w, h], seenIn: [Reading(file: name, by: by)])
    }

    /// The entries with the frames of raw files that are not DNGs, each given to the entry of the file's camera
    /// (matched as a file is at lookup). A file of a camera without an entry here is refused.
    public static func adding(frames: [(make: String, model: String, frame: Frame)], to entries: [CameraEntry], names: CameraNames = CameraNames()) throws -> [CameraEntry] {
        var out = entries
        let library = CameraLibrary(names: names, shipped: entries)
        for (make, model, frame) in frames.sorted(by: { ($0.frame.seenIn.first?.file ?? "") < ($1.frame.seenIn.first?.file ?? "") }) {
            guard let found = library.entries(make: make, model: model).first?.entry, let i = out.firstIndex(where: { $0.uniqueCameraModel == found.uniqueCameraModel }) else {
                throw Failure("\(frame.seenIn.first?.file ?? ""): no DNG of \(make) \(model) among the sources, so no entry to keep its frame in")
            }
            var holder = out[i]
            holder.frames = [frame]
            holder.levels = nil; holder.typicalGeometry = nil; holder.baselineExposure = nil
            var merged = try out[i].merged(with: holder)
            merged.sources = out[i].sources
            out[i] = merged
        }
        return out
    }

    /// Of several values, the one for a file of this sensitivity and size: the only one seen, or the one seen at
    /// both; nil where several were seen and none there (never the nearest, never a mean).
    static func choose<T>(_ values: [T], seenAt: (T) -> [Seen], iso: Int?, imageSize: [Int]) -> T? {
        if values.count == 1 { return values[0] }
        return values.first { seenAt($0).contains(Seen(iso: iso, imageSize: imageSize)) }
    }
}
