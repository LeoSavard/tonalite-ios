// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The cameras' entries (CameraEntry.swift) as the decode asks for them: found as files, matched to a RAW file by
// its maker and model, and resolved value by value among three layers, in this order (the owner, 2026-12-20):
//
//   1. what the RAW file itself states (its unpacker's `RawFacts`);
//   2. entries learned on the device, from any Adobe DNG the user opened (a folder of the same files, in the app's
//      Application Support: the table grows without an update of the app);
//   3. entries the app carries (`Resources/Cameras`).
//
// `resolve` is the one function that does it, and it says where each value came from. A value no layer has is not
// invented: the file is refused, and stays on Apple's decode.
//
// The colour an entry gives is the server's for a file that is not a DNG: the matrix under D65 alone, at 6504 K, no
// interpolation toward another illuminant and no baseline exposure (docs/DESIGN.md, "A file that is not a DNG").
// Plain Swift, tested on Linux.

import ColorScience
import Foundation

/// The makers' names: one spelling each (the first word of Adobe's UniqueCameraModel: "Nikon"), and the Make strings
/// files use for it ("NIKON CORPORATION"). `Cameras/makes.json`, written by the tool.
public struct CameraNames: Codable, Sendable, Equatable {
    public var schema = CameraEntry.schema
    public var makes: [String: [String]] = [:]

    public init(makes: [String: [String]] = [:]) { self.makes = makes }

    /// Without case, with one space where there are several.
    static func fold(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    /// The maker's one spelling for a Make as a file states it; the Make itself, trimmed, for one not known.
    public func make(_ stated: String) -> String {
        let folded = Self.fold(stated)
        for (name, aliases) in makes.sorted(by: { $0.key < $1.key }) where Self.fold(name) == folded || aliases.contains(where: { Self.fold($0) == folded }) {
            return name
        }
        return stated.trimmingCharacters(in: .whitespaces)
    }

    /// A model without its maker's name in front ("NIKON D5" is "D5", "Canon EOS 5D Mark IV" is "EOS 5D Mark IV").
    public func model(_ stated: String, make name: String) -> String {
        let words = stated.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let prefix = Self.fold(name).split(separator: " ")
        if words.count > prefix.count, zip(words, prefix).allSatisfy({ $0.lowercased() == $1 }) {
            return words.dropFirst(prefix.count).joined(separator: " ")
        }
        return words.joined(separator: " ")
    }

    /// What a camera is matched by: its maker's one spelling and its model, folded.
    public func key(make stated: String, model: String) -> String {
        let name = make(stated)
        return Self.fold(name) + "|" + Self.fold(self.model(model, make: name))
    }

    /// The names of an entry made from a DNG: the maker as already known for the file's Make, or the first word of
    /// the UniqueCameraModel; the model, the rest of it.
    public func named(unique: String, make stated: String) -> (make: String, model: String) {
        var name = make(stated)
        if !makes.keys.contains(name) { name = unique.split(separator: " ").first.map(String.init) ?? name }
        return (name, model(unique, make: name))
    }

    /// With the entries' makers and their files' Make strings added.
    public func adding(_ entries: [CameraEntry]) -> CameraNames {
        var out = self
        for e in entries {
            let stated = e.aliases.map(\.make).filter { !$0.isEmpty }
            out.makes[e.make] = Array(Set((out.makes[e.make] ?? []) + stated)).sorted()
        }
        return out
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self) + Data("\n".utf8)
    }
}

public struct CameraLibrary: Sendable {
    public enum Layer: String, Sendable, Codable { case file, learned, shipped }

    /// Where a resolved value came from: the layer, and for an entry's its camera and the DNGs it was read from.
    public struct Origin: Sendable, Equatable, CustomStringConvertible {
        public var layer: Layer
        public var camera: String
        public var sources: [String]

        static let file = Origin(layer: .file, camera: "", sources: [])

        public var description: String {
            layer == .file ? "the file" : "\(layer.rawValue): \(camera) (\(sources.joined(separator: ", ")))"
        }
    }

    /// What the decode needs, each value with its origin (`origins`: "black", "white", "whiteBalance", "matrix", and
    /// "frame" for a file that is not a DNG).
    public struct Resolved: Sendable {
        /// A level for each colour index, as `RawMosaic.black`.
        public var black: [Float]
        public var white: Float
        public var asShotMul: [Double]
        public var calibrations: [CameraColor.Calibration]
        /// The visible image within the raw image the file states, for a file that does not state it itself (an
        /// entry's `frames`); nil where the file's image is the one developed.
        public var frame: RawMosaic.Rect?
        public var origins: [String: Origin]
    }

    public var names: CameraNames
    public var learned: [CameraEntry]
    public var shipped: [CameraEntry]

    public init(names: CameraNames = CameraNames(), learned: [CameraEntry] = [], shipped: [CameraEntry] = []) {
        (self.names, self.learned, self.shipped) = (names.adding(shipped).adding(learned), learned, shipped)
    }

    /// The entries the package carries, alone.
    public static let shipped: CameraLibrary = {
        guard let folder = Bundle.module.url(forResource: "Cameras", withExtension: nil) else { return CameraLibrary() }
        let read = load(folder)
        return CameraLibrary(names: read.names, shipped: read.entries)
    }()

    /// The package's entries under those learned on this device, kept in `folder`.
    public static func withLearned(in folder: URL) -> CameraLibrary {
        let read = load(folder)
        return CameraLibrary(names: shipped.names.merging(read.names), learned: read.entries, shipped: shipped.shipped)
    }

    /// A `Cameras` folder, read: `makes.json` and every `<Make>/<Model>.json`. A file that is not a valid entry is
    /// left out and named in `problems`.
    public static func load(_ folder: URL) -> (names: CameraNames, entries: [CameraEntry], problems: [String]) {
        var names = CameraNames(), entries: [CameraEntry] = [], problems: [String] = []
        let files = FileManager.default
        if let data = try? Data(contentsOf: folder.appendingPathComponent("makes.json")) {
            if let read = try? JSONDecoder().decode(CameraNames.self, from: data), read.schema == CameraEntry.schema { names = read } else { problems.append("makes.json: not the makers' names of schema \(CameraEntry.schema)") }
        }
        for make in ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
            let inside = folder.appendingPathComponent(make)
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: inside.path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            for file in ((try? files.contentsOfDirectory(atPath: inside.path)) ?? []).sorted() where file.hasSuffix(".json") {
                do {
                    let entry = try CameraEntry.decode(Data(contentsOf: inside.appendingPathComponent(file)))
                    if entry.path != "\(make)/\(file)" { problems.append("\(make)/\(file): the entry is \(entry.make) \(entry.model), whose file is \(entry.path)") }
                    entries.append(entry)
                } catch { problems.append("\(make)/\(file): \(error)") }
            }
        }
        return (names, entries, problems)
    }

    /// Entries, written as a `Cameras` folder: each at its path, and the makers' names (those already there kept).
    public static func write(_ entries: [CameraEntry], names: CameraNames = CameraNames(), to folder: URL) throws {
        let files = FileManager.default
        for e in entries {
            let url = folder.appendingPathComponent(e.path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try e.json().write(to: url, options: .atomic)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try load(folder).names.merging(names).adding(entries).json().write(to: folder.appendingPathComponent("makes.json"), options: .atomic)
    }

    /// An Adobe DNG the user opened, kept as an entry of the learned layer in `folder` (merged with what was learned
    /// of the camera before). Nil for a DNG that is no source: not Adobe's (its Software tag), not a mosaic, or at
    /// odds with what was learned, which then stays as it was.
    @discardableResult
    public static func learn(fromDNG file: Data, name: String, in folder: URL) -> CameraEntry? {
        let known = withLearned(in: folder)
        guard var entry = try? CameraEntry(dng: file, name: name, names: known.names), isAdobes(entry.sources[0].software) else { return nil }
        if let before = known.learned.first(where: { $0.uniqueCameraModel == entry.uniqueCameraModel }) {
            guard let merged = try? before.merged(with: entry) else { return nil }
            if merged == before { return before }
            entry = merged
        }
        guard (try? write([entry], names: known.names, to: folder)) != nil else { return nil }
        return entry
    }

    /// The owner's rule for a source (2026-12-20): a DNG written by Adobe Lightroom or Adobe DNG Converter.
    public static func isAdobes(_ software: String) -> Bool { software.hasPrefix("Adobe ") }

    /// The entries for a camera as a file names it, the learned ones first.
    public func entries(make: String, model: String) -> [(layer: Layer, entry: CameraEntry)] {
        let key = names.key(make: make, model: model)
        func matches(_ e: CameraEntry) -> Bool {
            names.key(make: e.make, model: e.model) == key
                || e.aliases.contains { names.key(make: $0.make, model: $0.model) == key }
                || names.key(make: e.make, model: e.uniqueCameraModel) == key
        }
        return learned.filter(matches).map { (.learned, $0) } + shipped.filter(matches).map { (.shipped, $0) }
    }

    /// The levels, the white balance and the colour for a file's facts: the file's own where it states them, then
    /// the first entry that has a value for this file. Throws `unsupported`, naming what no layer has.
    public func resolve(_ stated: RawFacts) throws -> Resolved {
        var facts = stated
        let found = entries(make: facts.make, model: facts.model)
        var origins: [String: Origin] = [:]
        func origin(_ layer: Layer, _ e: CameraEntry) -> Origin { Origin(layer: layer, camera: e.uniqueCameraModel, sources: e.sources.map(\.file)) }
        func missing(_ what: String) -> UnpackFailure {
            .unsupported(found.isEmpty ? "no entry among the cameras for \(facts.make) \(facts.model), and the file states no \(what)"
                         : "neither the file nor the entry for \(found[0].entry.uniqueCameraModel) has a \(what) for this file")
        }
        // The visible image first: what an entry holds of a DNG (its levels, its filter array) is of that image.
        var frame: RawMosaic.Rect?
        if !facts.statesItsImage {
            for (layer, e) in found where frame == nil {
                guard let f = e.frames?.first(where: { $0.rawSize == [facts.width, facts.height] }) else { continue }
                (frame, origins["frame"]) = (RawMosaic.Rect(x: f.visible[0], y: f.visible[1], width: f.visible[2], height: f.visible[3]), origin(layer, e))
                origins["frame"]?.sources = f.seenIn.map(\.file)
            }
            guard frame != nil else { throw missing("visible image for a raw image of \(facts.width) × \(facts.height) (the server's reading of one of the camera's files)") }
        }
        if let frame { facts = facts.framed(frame) }
        let size = [facts.width, facts.height]
        /// The entry's levels for this file: the filter array the entry's own, the levels the only ones seen or
        /// those seen at this sensitivity and size.
        func levels(_ e: CameraEntry) -> CameraEntry.Levels? {
            if let cfa = e.cfa, cfa.repeat == [facts.period, facts.period] {
                let stated = (0..<(facts.period * facts.period)).map { i -> Int in
                    let c = Int(facts.pattern[(i / facts.period) * 6 + i % facts.period])
                    return c == 3 ? 1 : c
                }
                if stated != cfa.pattern { return nil }
            }
            return CameraEntry.choose(e.levels ?? [], seenAt: \.seenAt, iso: facts.iso, imageSize: size)
        }

        var black = facts.black
        if black != nil { origins["black"] = .file }
        for (layer, e) in found where black == nil {
            // One level for every sensel of the repeat (a sensel's first sample): which level is whose, in a file
            // whose image may start elsewhere than the DNG's active area, is not the entry's to say.
            let planes = e.samplesPerPixel ?? 1
            guard let l = levels(e), let first = l.black.first, stride(from: 0, to: l.black.count, by: planes).allSatisfy({ l.black[$0] == first }) else { continue }
            (black, origins["black"]) = ([Float](repeating: Float(first), count: 4), origin(layer, e))
        }
        var white = facts.white
        if white != nil { origins["white"] = .file }
        for (layer, e) in found where white == nil {
            guard let l = levels(e), let first = l.white.first else { continue }
            (white, origins["white"]) = (Float(first), origin(layer, e))
        }
        var calibrations = facts.calibrations
        if calibrations != nil { origins["matrix"] = .file }
        for (layer, e) in found where calibrations == nil {
            guard let d65 = e.d65Calibration else { continue }
            (calibrations, origins["matrix"]) = ([d65], origin(layer, e))
        }
        // The white balance is a photo's, never a camera's: the file's or none.
        guard let asShot = facts.asShotMul else { throw missing("white balance") }
        origins["whiteBalance"] = .file
        guard let black else { throw missing("black level") }
        guard let white else { throw missing("white level") }
        guard let calibrations else { throw missing("colour matrix under D65") }
        return Resolved(black: black, white: white, asShotMul: asShot, calibrations: calibrations, frame: frame, origins: origins)
    }
}

extension CameraNames {
    func merging(_ other: CameraNames) -> CameraNames {
        var out = self
        for (name, aliases) in other.makes { out.makes[name] = Array(Set((out.makes[name] ?? []) + aliases)).sorted() }
        return out
    }
}

extension CameraEntry {
    /// The colour for a file that is not a DNG, as the server gives such a file its colour: one matrix, at 6504 K.
    /// The server takes LibRaw's matrix for the model; this takes the entry's ColorMatrix under D65, bare (for the
    /// Nikon D5 the two are the same nine numbers: docs/TESTING.md, "The oracle's answers"). Single precision first,
    /// as the server holds a matrix LibRaw read. Nil for an entry without a calibration under D65.
    public var d65Calibration: CameraColor.Calibration? {
        guard let m = calibrations?.first(where: { $0.illuminant == Self.d65 && $0.colorMatrix.count == 9 })?.colorMatrix else { return nil }
        let rows = (0..<3).map { r in (0..<3).map { c in Double(Float(m[r * 3 + c])) } }
        guard rows.contains(where: { $0.contains { abs($0) > 1e-9 } }) else { return nil }
        return .init(temperatureK: 6504, xyzToCamera: rows)
    }
}
