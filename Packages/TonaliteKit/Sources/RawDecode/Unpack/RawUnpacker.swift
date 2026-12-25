// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The unpackers as plug-ins (the owner, 2026-12-20: "generic and modular"). A format is one type that conforms to
// `RawUnpacker`: it recognises its files, and returns the mosaic's samples with the facts the file itself states.
// What the facts lack, the cameras' entries fill (CameraLibrary's `resolve`): a new format is a new unpacker's file
// and a line in `RawFile.unpackers`; a new camera is a new JSON file; neither touches the other. Each unpacker is
// written from public specifications alone (docs/CLEAN-ROOM.md). Plain Swift, tested on Linux.

import ColorScience
import Foundation

/// What a RAW file states of itself. Nil is "the file does not say": the cameras' entries may.
public struct RawFacts: Sendable {
    public var make: String
    public var model: String
    /// The photo's sensitivity (Exif 3.1, 4.6.6.7.5, tag 34855) and the raw image's size: what an entry's values
    /// that vary are matched by.
    public var iso: Int?
    public var width: Int
    public var height: Int
    /// The filter array as `RawMosaic` holds it: 6 × 6 colour indices, and the period.
    public var pattern: [UInt8]
    public var period: Int
    /// The orientation still to apply (`Orientation`).
    public var flip: Int
    /// The picture within the image. A file's own, or none: an entry's typical geometry is never applied.
    public var crop: RawMosaic.Rect?
    /// A black level for each colour index, and the level a sample saturates at.
    public var black: [Float]?
    public var white: Float?
    /// The as-shot multipliers (red, green, blue), green at 1.
    public var asShotMul: [Double]?
    /// The file's own colour, where it has one (a DNG's).
    public var calibrations: [CameraColor.Calibration]?
    /// The stops the file wants over its values, for a photo of Tonalité's own camera (`DNGFile.ownExposure`); nil for any
    /// other, whatever it states: those have the server's stand-in.
    public var baselineExposure: Double?
    /// Whether the image stated above is the one to develop: a DNG's is, by its own rules. A maker's own file
    /// states its raw image and not which part of it the picture is made of: that is then an entry's to say
    /// (`CameraEntry.Frame`), and a file without one is refused.
    public var statesItsImage = true

    public init(make: String, model: String, iso: Int? = nil, width: Int, height: Int, pattern: [UInt8], period: Int, flip: Int = 0,
                crop: RawMosaic.Rect? = nil, black: [Float]? = nil, white: Float? = nil, asShotMul: [Double]? = nil,
                calibrations: [CameraColor.Calibration]? = nil) {
        (self.make, self.model, self.iso, self.width, self.height) = (make, model, iso, width, height)
        (self.pattern, self.period, self.flip, self.crop) = (pattern, period, flip, crop)
        (self.black, self.white, self.asShotMul, self.calibrations) = (black, white, asShotMul, calibrations)
    }

    /// The facts of the visible image `frame` within this one: its size, and the filter array from its corner.
    public func framed(_ frame: RawMosaic.Rect) -> RawFacts {
        var out = self
        (out.width, out.height) = (frame.width, frame.height)
        for y in 0..<6 { for x in 0..<6 { out.pattern[y * 6 + x] = pattern[((y + frame.y) % period) * 6 + (x + frame.x) % period] } }
        if let c = crop {
            let (x0, y0) = (max(c.x, frame.x), max(c.y, frame.y))
            let (x1, y1) = (min(c.x + c.width, frame.x + frame.width), min(c.y + c.height, frame.y + frame.height))
            out.crop = x1 > x0 && y1 > y0 ? RawMosaic.Rect(x: x0 - frame.x, y: y0 - frame.y, width: x1 - x0, height: y1 - y0) : nil
        }
        return out
    }
}

/// One format's unpacker.
public protocol RawUnpacker: Sendable {
    /// The format's name, for a person ("DNG", "NEF").
    var name: String { get }
    /// Whether the file is this format's, from its header and its first directory: nothing is decoded.
    func recognises(_ file: Data) -> Bool
    /// What the file states, without its samples. Throws `UnpackFailure.unsupported` for a file of this format the
    /// unpacker does not read (a compression it has no decoder for).
    func facts(_ file: Data) throws -> RawFacts
    /// The facts and the samples of the visible image: `facts.width × facts.height`, row-major, what varies of the
    /// black level within a colour already out of them.
    func read(_ file: Data) throws -> (facts: RawFacts, samples: [UInt16])
}

/// A RAW file through whichever unpacker reads it, the cameras' entries filling what the file does not state.
public enum RawFile {
    /// The formats, in the order they are asked.
    public static let unpackers: [any RawUnpacker] = [DNGUnpacker(), NEFUnpacker(), ARWUnpacker()]

    public static func unpacker(for file: Data) -> (any RawUnpacker)? { unpackers.first { $0.recognises(file) } }

    /// `whiteBalance`: the as-shot multipliers (red, green, blue) for a file that does not state them in a way this
    /// reads, known from elsewhere: the server's reading of the same file, in the oracle's comparison and the tests
    /// (docs/specs/ARW.md, question 1). Never the phone's: it has no such reading, and refuses the file.
    public static func unpack(_ file: Data, cameras: CameraLibrary = .shipped, whiteBalance: [Double]? = nil) throws -> UnpackedRaw {
        guard let unpacker = unpacker(for: file) else { throw UnpackFailure.unsupported("not a file of a format this unpacks") }
        func completed(_ stated: RawFacts) -> RawFacts {
            var facts = stated
            if facts.asShotMul == nil, let whiteBalance, whiteBalance.count == 3 { facts.asShotMul = whiteBalance }
            return facts
        }
        // Resolved before a sample is read: a file no layer completes costs nothing.
        _ = try cameras.resolve(completed(try unpacker.facts(file)))
        let read = try unpacker.read(file)
        var (facts, samples) = (completed(read.facts), read.samples)
        let r = try cameras.resolve(facts)
        var origins = r.origins.mapValues(\.description)
        if read.facts.asShotMul == nil { origins["whiteBalance"] = "given, not the file's" }
        if let frame = r.frame {
            // The visible image alone, as the server's mosaic is LibRaw's.
            if (frame.x, frame.y, frame.width, frame.height) != (0, 0, facts.width, facts.height) {
                var visible = [UInt16](repeating: 0, count: frame.width * frame.height)
                for y in 0..<frame.height {
                    let from = (y + frame.y) * facts.width + frame.x
                    visible.replaceSubrange((y * frame.width)..<((y + 1) * frame.width), with: samples[from..<(from + frame.width)])
                }
                samples = visible
            }
            facts = facts.framed(frame)
        }
        let mosaic = RawMosaic(
            width: facts.width, height: facts.height, data: samples, black: r.black, white: r.white, pattern: facts.pattern,
            period: facts.period, flip: facts.flip, crop: facts.crop)
        if let why = mosaic.unusable { throw UnpackFailure.damaged(why) }
        return UnpackedRaw(
            mosaic: mosaic, camera: CameraColor(asShotMul: r.asShotMul, calibrations: r.calibrations, baselineExposure: facts.baselineExposure), make: facts.make, model: facts.model,
            origins: origins)
    }

    /// The camera's colour as the file states it, or an entry of `cameras` completes it: any DNG's, a mosaic's or linear,
    /// and a maker's file this unpacks. Nil where it isn't known. No sample is read.
    public static func camera(_ file: Data, cameras: CameraLibrary = .shipped) -> CameraColor? {
        if DNGFile.isDNG(file) { return DNGFile.camera(file) }
        guard let facts = try? unpacker(for: file)?.facts(file), let r = try? cameras.resolve(facts) else { return nil }
        return CameraColor(asShotMul: r.asShotMul, calibrations: r.calibrations)
    }

    /// The size of the raw image `unpack` would read, or nil for a file it would refuse, as far as the directories
    /// and the cameras' entries tell (no sample is read).
    public static func mosaicSize(_ file: Data, cameras: CameraLibrary = .shipped) -> (width: Int, height: Int)? {
        // A DNG by its own rule (a 2 × 2 repeat alone: the ingest's X-Trans kernel is not on the phone yet).
        if DNGFile.isDNG(file) { return DNGFile.mosaicSize(file) }
        guard let unpacker = unpacker(for: file), let facts = try? unpacker.facts(file), let r = try? cameras.resolve(facts) else { return nil }
        return r.frame.map { ($0.width, $0.height) } ?? (facts.width, facts.height)
    }
}

/// A DNG: everything is the file's own (DNG.swift).
public struct DNGUnpacker: RawUnpacker {
    public init() {}
    public var name: String { "DNG" }
    public func recognises(_ file: Data) -> Bool { DNGFile.isDNG(file) }

    public func facts(_ file: Data) throws -> RawFacts { try DNGFile.facts(file) }

    public func read(_ file: Data) throws -> (facts: RawFacts, samples: [UInt16]) {
        let raw = try DNGFile.unpack(file)
        return (DNGFile.facts(of: raw, iso: DNGFile.sensitivity(file)), raw.mosaic.data)
    }
}
