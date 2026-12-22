// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A Nikon NEF's mosaic, unpacked, for the one kind docs/specs/NEF.md describes: an uncompressed 14-bit raw image as
// a Nikon D5 and a Nikon D3 write it, of any body whose file is laid out so and whose camera has an entry that says
// which part of the raw image the server develops (the owner, 2026-12-21: every uncompressed NEF). The same `UnpackedRaw` a DNG gives (DNG.swift), with the colour the server gives a file that
// is not a DNG: one matrix at 6504 K (the camera's entry), the as-shot multipliers, a white level of every bit set,
// no baseline exposure.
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
//   each tag used here verified there against the oracle on the owner's two D5 files, and against the server's own
//   reading on a file of each of seven bodies (docs/specs/NEF.md, "What the seven bodies' files show"): the
//   MakerNote's container, 0x000c (the as-shot red and blue levels), 0x003d (the black level, where the body
//   writes it) and 0x0093 (the compression's kind: absent from every uncompressed file of the owner's library).
// - The white level: the sample's bits all set, as the server's LibRaw has it for every NEF sampled from the
//   owner's library (docs/specs/NEF.md, "The white level"; docs/PEER.md, S-22).
// - The matrix, which the file does not state, the black level where it states none, and the visible image within
//   the raw image (a D3's is 4284 of its 4288 columns): the camera's entry (CameraLibrary.swift).
//
// What is not known is not guessed: a file that departs from what was verified (another compression, another bit
// depth, black levels that differ between the four positions, a white balance entry of another shape, a camera
// without an entry) is `unsupported` and stays on Apple's decode. Plain Swift, tested on Linux.

import ColorScience
import Foundation

public enum NEFFile {
    // Exif 3.1: 4.6.3.1.1 and 4.6.6.4.1.
    static let exifIFD = 34665, makerNote = 37500
    // specs/nikon-makernote.md: WB_RBLevels (four RATIONALs: red, blue, 1, 1) and BlackLevel (four SHORTs).
    static let wbRBLevels = 0x000C, blackLevel = 0x003D
    // specs/nikon-makernote.md: NEFCompression.
    static let nefCompression = 0x0093

    /// A TIFF that is not a DNG and whose IFD 0 names Nikon as its maker (TIFF 6.0, section 8, "Make").
    public static func isNEF(_ file: Data) -> Bool {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first) else { return false }
        return isNikon(tiff, ifd0)
    }

    static func isNikon(_ tiff: TIFFReader, _ ifd0: TIFFReader.Directory) -> Bool {
        ifd0.fields[DNGFile.dngVersion] == nil && (tiff.text(ifd0, DNGFile.make) ?? "").uppercased().hasPrefix("NIKON")
    }

    /// What the file states, and where its samples are.
    static func parts(_ file: Data) throws -> (facts: RawFacts, samples: DNGFile.Samples) {
        let tiff: TIFFReader
        let ifd0: TIFFReader.Directory
        do {
            tiff = try TIFFReader(file)
            ifd0 = try tiff.directory(at: tiff.first)
        } catch { throw UnpackFailure.unsupported("\(error)") }
        guard isNikon(tiff, ifd0) else { throw UnpackFailure.unsupported("not a NEF (its maker is not Nikon, or it is a DNG)") }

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
        guard samples.planes == 1 else { throw UnpackFailure.unsupported("a NEF of \(samples.planes) samples a sensel") }
        let (pattern, period) = try DNGFile.filterArray(tiff, raw)
        guard period == 2 else { throw UnpackFailure.unsupported("a NEF whose filter array is not 2 × 2") }

        let note = try makerNote(tiff, ifd0)
        // Every uncompressed NEF of the owner's library (26,421 files of a D5 and a D3) is without 0x0093. The tag
        // lists name values of it for other uncompressed and packed layouts, none of which was seen: refused.
        if let kind = note.tiff.integer(note.directory, nefCompression) {
            throw UnpackFailure.unsupported("a NEF whose MakerNote names its compression (0x0093 is \(kind)) where the files verified have none: docs/specs/NEF.md, question 5")
        }

        // The black level (0x003d), where the file has it. One level is used for all four sensels of the repeat, so
        // four that differ are refused: which of them is which sensel's is not verified (docs/specs/NEF.md).
        var black: [Float]?
        if let own = note.tiff.numbers(note.directory, blackLevel) {
            guard own.count == 4, own.allSatisfy({ $0 == own[0] }) else {
                throw UnpackFailure.unsupported("a NEF whose black levels differ between sensels (\(own)): docs/specs/NEF.md, question 1")
            }
            black = [Float](repeating: Float(own[0]), count: 4)
        }

        // The as-shot white balance (0x000c): red and blue against a green of 1, then two 1s. Single precision, as
        // the server holds the multipliers LibRaw read.
        guard let levels = note.tiff.numbers(note.directory, wbRBLevels)?.map({ Float($0) }), levels.count == 4, levels[2] == 1, levels[3] == 1,
              levels[0] > 0, levels[1] > 0, levels[0].isFinite, levels[1].isFinite else {
            throw UnpackFailure.unsupported("a NEF without the as-shot white balance in the form verified (MakerNote 0x000c): docs/specs/NEF.md, question 2")
        }

        var iso: Int?
        if let at = tiff.integer(ifd0, exifIFD), let exif = try? tiff.directory(at: at) { iso = tiff.integer(exif, CameraEntry.sensitivity) }
        var facts = RawFacts(
            make: tiff.text(ifd0, DNGFile.make) ?? "", model: tiff.text(ifd0, DNGFile.model) ?? "", iso: iso,
            width: samples.width, height: samples.height, pattern: pattern, period: period,
            // TIFF 6.0, section 8, "Orientation", in IFD 0.
            flip: Orientation.flip(exif: tiff.integer(ifd0, DNGFile.orientation) ?? 1),
            // No crop: the server's picture of a NEF is the whole raw image (docs/specs/NEF.md, question 4).
            crop: nil, black: black,
            // The white level is the sample's bits all set (docs/specs/NEF.md, "The white level"): what the server's
            // LibRaw holds for a NEF, 16383 at 14 bits and 4095 at 12 on the seven bodies of the owner's library,
            // and the server's picture is the one to match. Not the camera's entry's, which is a DNG's. The file
            // states no matrix: the entry has it.
            white: Float((1 << bits) - 1), asShotMul: [Double(levels[0]), 1, Double(levels[1])], calibrations: nil)
        // Which part of the raw image the server develops is not in the file: the camera's entry has it, or the
        // file is refused (docs/specs/NEF.md, "The visible image").
        facts.statesItsImage = false
        return (facts, samples)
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

public struct NEFUnpacker: RawUnpacker {
    public init() {}
    public var name: String { "NEF" }
    public func recognises(_ file: Data) -> Bool { NEFFile.isNEF(file) }
    public func facts(_ file: Data) throws -> RawFacts { try NEFFile.parts(file).facts }

    public func read(_ file: Data) throws -> (facts: RawFacts, samples: [UInt16]) {
        let p = try NEFFile.parts(file)
        return (p.facts, try p.samples.read())
    }
}
