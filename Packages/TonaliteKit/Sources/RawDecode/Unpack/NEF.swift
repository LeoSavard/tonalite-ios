// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A Nikon NEF's mosaic, unpacked, for the one kind docs/specs/NEF.md describes: an uncompressed 14-bit raw image as
// a Nikon D5 writes it. The same `UnpackedRaw` a DNG gives (DNG.swift), with the colour the server gives a file that
// is not a DNG: one matrix at 6504 K (CameraTable.swift), the as-shot multipliers, no baseline exposure.
//
// Sources, cited beside each field below. Nikon publishes no specification of the format, so each fact is either a
// public standard's or one the owner's own files show and LibRaw's outputs, run as a black box, agree with
// (docs/TESTING.md, "The oracle's answers"); nothing is another decoder's code (docs/CLEAN-ROOM.md):
// - TIFF, Revision 6.0 (Adobe, 1992): the container (section 2), the baseline fields (section 8).
// - Exif 3.1 (CIPA DC-008-2026): 4.6.3.1.1 (the Exif IFD pointer, tag 34665) and 4.6.6.4.1 (MakerNote, tag 37500,
//   whose "contents are up to the manufacturer").
// - docs/specs/NEF.md, "What the files show": where the raw image is and how its samples are stored.
// - specs/nikon-makernote.md (the specification side's, from the public tag lists of Exiv2,
//   https://exiv2.org/tags-nikon.html, and ExifTool, https://exiftool.org/TagNames/Nikon.html; names and types only),
//   each tag used here verified there against the oracle on the owner's two D5 files: the MakerNote's container,
//   0x000c (the as-shot red and blue levels) and 0x003d (the black level).
// - The levels and the matrix the file does not state: the per-camera table, from the owner's Lightroom DNGs.
//
// What is not known is not guessed: a file that departs from what was verified (another compression, another bit
// depth, black levels that differ between the four positions, a white balance entry of another shape, a camera
// without an entry in the table) is `unsupported` and stays on Apple's decode. Plain Swift, tested on Linux.

import ColorScience
import Foundation

public enum NEFFile {
    // Exif 3.1: 4.6.3.1.1 and 4.6.6.4.1.
    static let exifIFD = 34665, makerNote = 37500
    // specs/nikon-makernote.md: WB_RBLevels (four RATIONALs: red, blue, 1, 1) and BlackLevel (four SHORTs).
    static let wbRBLevels = 0x000C, blackLevel = 0x003D

    /// A TIFF that is not a DNG and whose IFD 0 names Nikon as its maker (TIFF 6.0, section 8, "Make").
    public static func isNEF(_ file: Data) -> Bool {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first) else { return false }
        return isNikon(tiff, ifd0)
    }

    static func isNikon(_ tiff: TIFFReader, _ ifd0: TIFFReader.Directory) -> Bool {
        ifd0.fields[DNGFile.dngVersion] == nil && (tiff.text(ifd0, DNGFile.make) ?? "").uppercased().hasPrefix("NIKON")
    }

    /// The size of the raw image `unpack` would read, or nil for a file it would refuse, as far as the directories
    /// tell (no sample is read).
    public static func mosaicSize(_ file: Data, table: CameraTable = .shipped) -> (width: Int, height: Int)? {
        guard let parts = try? parts(file, table: table) else { return nil }
        return (parts.samples.width, parts.samples.height)
    }

    public static func reads(_ file: Data, table: CameraTable = .shipped) -> Bool { mosaicSize(file, table: table) != nil }

    public static func unpack(_ file: Data, table: CameraTable = .shipped) throws -> UnpackedRaw {
        let p = try parts(file, table: table)
        let mosaic = RawMosaic(
            width: p.samples.width, height: p.samples.height, data: try p.samples.read(),
            black: [Float](repeating: p.black, count: 4), white: p.white, pattern: p.pattern, period: 2,
            flip: Orientation.flip(exif: p.orientation), crop: nil)
        if let why = mosaic.unusable { throw UnpackFailure.damaged(why) }
        return UnpackedRaw(mosaic: mosaic, camera: p.camera, make: p.make, model: p.model)
    }

    /// Everything but the samples.
    struct Parts {
        var samples: DNGFile.Samples
        var pattern: [UInt8]
        var black: Float
        var white: Float
        var orientation: Int
        var camera: CameraColor
        var make: String
        var model: String
    }

    static func parts(_ file: Data, table: CameraTable) throws -> Parts {
        let tiff: TIFFReader
        let ifd0: TIFFReader.Directory
        do {
            tiff = try TIFFReader(file)
            ifd0 = try tiff.directory(at: tiff.first)
        } catch { throw UnpackFailure.unsupported("\(error)") }
        guard isNikon(tiff, ifd0) else { throw UnpackFailure.unsupported("not a NEF (its maker is not Nikon, or it is a DNG)") }
        let (make, model) = (tiff.text(ifd0, DNGFile.make) ?? "", tiff.text(ifd0, DNGFile.model) ?? "")

        // The raw image (docs/specs/NEF.md): the directory under IFD 0's SubIFDs with NewSubFileType 0 and
        // PhotometricInterpretation 32803; the others are previews.
        guard let raw = DNGFile.rawDirectory(tiff), tiff.integer(raw, DNGFile.photometric) == 32803 else {
            throw UnpackFailure.unsupported("a NEF without a colour filter array's raw image")
        }
        // docs/specs/NEF.md: Compression 1 with BitsPerSample 14 is each sample in a 16-bit word of the file's byte
        // order, its 14 bits low, which the strip's length shows (`Samples` holds the file to that length). The
        // camera's compressed settings (Compression 34713) and its 12-bit one are open questions there.
        let compression = tiff.integer(raw, DNGFile.compression) ?? 1
        guard compression == 1 else { throw UnpackFailure.unsupported("a compressed NEF (Compression \(compression)): docs/specs/NEF.md, question 5") }
        let bits = tiff.integer(raw, DNGFile.bitsPerSample) ?? 0
        guard bits == 14 else { throw UnpackFailure.unsupported("a NEF of \(bits) bits a sample: docs/specs/NEF.md, question 6") }
        let samples = try DNGFile.Samples(tiff, raw, wholeWords: true)
        let (pattern, period) = try DNGFile.filterArray(tiff, raw)
        guard period == 2 else { throw UnpackFailure.unsupported("a NEF whose filter array is not 2 × 2") }

        // The per-camera table: the matrix under D65 and the white level, which the file does not state.
        guard let entry = table.camera(make: make, model: model) else {
            throw UnpackFailure.unsupported("no entry in the camera table for \(make) \(model)")
        }
        guard let calibration = entry.d65Calibration else {
            throw UnpackFailure.unsupported("the camera table's entry for \(entry.uniqueCameraModel) has no matrix under D65")
        }

        let note = try makerNote(tiff, ifd0)

        // The black level: the file's own (0x003d) before the table's. One level is used for all four sensels of the
        // repeat, so four that differ are refused: which of them is which sensel's is not verified (docs/specs/NEF.md).
        var black = entry.blackLevel
        if let own = note.tiff.numbers(note.directory, blackLevel) {
            guard own.count == 4 else { throw UnpackFailure.unsupported("a NEF whose black level entry has \(own.count) values") }
            black = own
        }
        guard let level = black.first, black.allSatisfy({ $0 == level }) else {
            throw UnpackFailure.unsupported("a NEF whose black levels differ between sensels (\(black)): docs/specs/NEF.md, question 1")
        }

        // The as-shot white balance (0x000c): red and blue against a green of 1, then two 1s. Single precision, as
        // the server holds the multipliers LibRaw read.
        guard let levels = note.tiff.numbers(note.directory, wbRBLevels)?.map({ Float($0) }), levels.count == 4, levels[2] == 1, levels[3] == 1,
              levels[0] > 0, levels[1] > 0, levels[0].isFinite, levels[1].isFinite else {
            throw UnpackFailure.unsupported("a NEF without the as-shot white balance in the form verified (MakerNote 0x000c): docs/specs/NEF.md, question 2")
        }
        let camera = CameraColor(asShotMul: [Double(levels[0]), 1, Double(levels[1])], calibrations: [calibration])

        return Parts(
            samples: samples, pattern: pattern, black: Float(level), white: Float(entry.whiteLevel),
            // TIFF 6.0, section 8, "Orientation", in IFD 0.
            orientation: tiff.integer(ifd0, DNGFile.orientation) ?? 1, camera: camera, make: make, model: model)
    }

    /// The MakerNote's own directory. Its container (specs/nikon-makernote.md, "Checked by the specification side":
    /// read from the files' bytes): the six bytes "Nikon\0", four more, then a TIFF header of its own whose offsets
    /// count from that header, ten bytes into the MakerNote.
    public static func makerNote(_ tiff: TIFFReader, _ ifd0: TIFFReader.Directory) throws -> (tiff: TIFFReader, directory: TIFFReader.Directory) {
        guard let exifAt = tiff.integer(ifd0, exifIFD), let exif = try? tiff.directory(at: exifAt), let field = exif.fields[makerNote] else {
            throw UnpackFailure.unsupported("a NEF without a MakerNote")
        }
        let bytes = tiff.data.subdata(in: field.at..<(field.at + field.count))
        guard bytes.count > 18, Array(bytes.prefix(6)) == Array("Nikon".utf8) + [0] else {
            throw UnpackFailure.unsupported("a NEF whose MakerNote is not in the layout verified (docs/specs/NEF.md)")
        }
        do {
            let inner = try TIFFReader(bytes.subdata(in: 10..<bytes.count))
            return (inner, try inner.directory(at: inner.first))
        } catch { throw UnpackFailure.unsupported("a NEF whose MakerNote can't be read: \(error)") }
    }
}

/// A RAW file through whichever of the phone's unpackers reads it.
public enum RawFile {
    public static func unpack(_ file: Data, table: CameraTable = .shipped) throws -> UnpackedRaw {
        if NEFFile.isNEF(file) { return try NEFFile.unpack(file, table: table) }
        return try DNGFile.unpack(file)
    }

    /// The size of the raw image `unpack` would read, or nil for a file it would refuse.
    public static func mosaicSize(_ file: Data, table: CameraTable = .shipped) -> (width: Int, height: Int)? {
        NEFFile.isNEF(file) ? NEFFile.mosaicSize(file, table: table) : DNGFile.mosaicSize(file)
    }
}
