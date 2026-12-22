// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A Sony ARW's mosaic, unpacked, for the one kind docs/specs/ARW.md describes: the uncompressed 14-bit raw image a
// Sony ILCE-7RM4 writes (the owner, 2026-12-21: the uncompressed formats, and nothing compressed). The same
// `RawFacts` a NEF gives (NEF.swift), completed by the camera's entry.
//
// Sony publishes no specification of the format, and no public list of its private tags is at hand. So this reads
// only what public standards define, and each fact was checked on the owner's file against LibRaw's outputs, run as
// a black box (docs/specs/ARW.md, "What was verified"); nothing is another decoder's code (docs/CLEAN-ROOM.md):
// - TIFF, Revision 6.0 (Adobe, 1992): the container (section 2), the baseline fields (section 8), the raw image in
//   a SubIFD (TIFF/EP's layout, as a NEF's).
// - TIFF/EP's CFARepeatPatternDim and CFAPattern (tags 33421, 33422), as DNG 1.7.1, chapter 2, cites them.
// - Digital Negative (DNG) Specification 1.7.1.0, chapter 4, "WhiteLevel" (tag 50717): the file carries the tag
//   though it is no DNG, and its number is the server's white level for the file.
// - Exif 3.1 (CIPA DC-008-2026), 4.6.3.1.1 (the Exif IFD) and 4.6.6.7.5 (PhotographicSensitivity).
// - The black level, the matrix and the visible image within the raw image, none of which a standard tag of the
//   file states: the camera's entry (CameraLibrary.swift).
//
// What the file states only in Sony's private tags is not read, and not guessed: **the as-shot white balance**. A
// white balance is a photo's and no entry's, so until a public source names where it is (docs/specs/ARW.md,
// question 1) `RawFile.unpack` refuses the file, which stays on Apple's decode; with the multipliers given from the
// server's reading of the same file, the unpack is complete and compared (`raw-unpack oracle`). Sony's compressed
// files (Compression 32767) and the 12-bit uncompressed one are refused. Plain Swift, tested on Linux.

import ColorScience
import Foundation

public enum ARWFile {
    /// A TIFF that is not a DNG and whose IFD 0 names Sony as its maker (TIFF 6.0, section 8, "Make").
    public static func isARW(_ file: Data) -> Bool {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first) else { return false }
        return isSony(tiff, ifd0)
    }

    static func isSony(_ tiff: TIFFReader, _ ifd0: TIFFReader.Directory) -> Bool {
        ifd0.fields[DNGFile.dngVersion] == nil && (tiff.text(ifd0, DNGFile.make) ?? "").uppercased().hasPrefix("SONY")
    }

    /// What the file states, and where its samples are.
    static func parts(_ file: Data) throws -> (facts: RawFacts, samples: DNGFile.Samples) {
        let tiff: TIFFReader
        let ifd0: TIFFReader.Directory
        do {
            tiff = try TIFFReader(file)
            ifd0 = try tiff.directory(at: tiff.first)
        } catch { throw UnpackFailure.unsupported("\(error)") }
        guard isSony(tiff, ifd0) else { throw UnpackFailure.unsupported("not an ARW (its maker is not Sony, or it is a DNG)") }

        // The raw image (docs/specs/ARW.md): IFD 0's one SubIFD, NewSubFileType 0 and PhotometricInterpretation
        // 32803; IFD 0 itself and the directory after it are JPEG previews.
        guard let raw = DNGFile.rawDirectory(tiff), tiff.integer(raw, DNGFile.photometric) == 32803 else {
            throw UnpackFailure.unsupported("an ARW without a colour filter array's raw image")
        }
        // docs/specs/ARW.md: Compression 1 with BitsPerSample 14 is each sample in a 16-bit word of the file's byte
        // order, its 14 bits low, which the strip's length shows (`Samples` holds the file to that length) and
        // LibRaw's mosaic of the file confirms. Sony's own compression (32767) is not in this work.
        let compression = tiff.integer(raw, DNGFile.compression) ?? 1
        guard compression == 1 else { throw UnpackFailure.unsupported("a compressed ARW (Compression \(compression)): docs/specs/ARW.md, question 4") }
        let bits = tiff.integer(raw, DNGFile.bitsPerSample) ?? 0
        guard bits == 14 else { throw UnpackFailure.unsupported("an ARW of \(bits) bits a sample: docs/specs/ARW.md, question 6") }
        let samples = try DNGFile.Samples(tiff, raw, wholeWords: true)
        guard samples.planes == 1 else { throw UnpackFailure.unsupported("an ARW of \(samples.planes) samples a sensel") }
        let (pattern, period) = try DNGFile.filterArray(tiff, raw)
        guard period == 2 else { throw UnpackFailure.unsupported("an ARW whose filter array is not 2 × 2") }

        // DNG 1.7.1, "WhiteLevel", in the raw image's directory: 16383 in the file verified, the server's own.
        // Where a file has none the entry's is asked.
        var white: Float?
        if let stated = tiff.numbers(raw, DNGFile.whiteLevel)?.first, stated > 0, stated <= 65535 { white = Float(stated) }

        var iso: Int?
        if let at = tiff.integer(ifd0, NEFFile.exifIFD), let exif = try? tiff.directory(at: at) { iso = tiff.integer(exif, CameraEntry.sensitivity) }
        var facts = RawFacts(
            make: tiff.text(ifd0, DNGFile.make) ?? "", model: tiff.text(ifd0, DNGFile.model) ?? "", iso: iso,
            width: samples.width, height: samples.height, pattern: pattern, period: period,
            // TIFF 6.0, section 8, "Orientation", in IFD 0.
            flip: Orientation.flip(exif: tiff.integer(ifd0, DNGFile.orientation) ?? 1),
            // No crop: the server gives a file that is not a DNG none (the file's DefaultCropOrigin and
            // DefaultCropSize, DNG's tags too, are left: docs/specs/ARW.md, question 2). No black level and no
            // white balance: both are in Sony's private tags alone.
            crop: nil, black: nil, white: white, asShotMul: nil, calibrations: nil)
        facts.statesItsImage = false
        return (facts, samples)
    }
}

public struct ARWUnpacker: RawUnpacker {
    public init() {}
    public var name: String { "ARW" }
    public func recognises(_ file: Data) -> Bool { ARWFile.isARW(file) }
    public func facts(_ file: Data) throws -> RawFacts { try ARWFile.parts(file).facts }

    public func read(_ file: Data) throws -> (facts: RawFacts, samples: [UInt16]) {
        let p = try ARWFile.parts(file)
        return (p.facts, try p.samples.read())
    }
}
