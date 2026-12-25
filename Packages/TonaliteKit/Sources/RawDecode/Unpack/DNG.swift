// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A DNG's mosaic, unpacked: the raw image's samples, its levels, its filter array, its crop, its orientation and its
// colour, in the form Tonalité's server hands its ingest (`RawMosaic`, Mosaic.swift). The server gets these from
// LibRaw; this is written from the specification instead (docs/CLEAN-ROOM.md), and the two are compared on real
// files (docs/TESTING.md, "The RAW decode").
//
// Sources, cited beside each field below:
// - Digital Negative (DNG) Specification, version 1.7.1.0 (Adobe, September 2023): chapter 2 ("DNG Format
//   Overview": the raw IFD, SubIFD trees), chapter 3 ("Restrictions and Extensions to Existing TIFF Tags":
//   BitsPerSample, Compression, PhotometricInterpretation, Orientation), chapter 4 ("DNG Tags"), chapter 5 ("Mapping
//   Raw Values to Linear Reference Values") and chapter 6 ("Mapping Camera Color Space to CIE XYZ Space").
// - TIFF, Revision 6.0 (Adobe, 1992): section 8 (the baseline fields), section 15 (tiles), section 19 (SampleFormat).
// - ISO 12234-2 (TIFF/EP): CFARepeatPatternDim and CFAPattern. That standard was not at hand when the citations were
//   checked (2026-12-20): what is used of the two tags is what DNG 1.7.1 says of them (chapter 3,
//   "PhotometricInterpretation"; chapter 4, "CFAPlaneColor") and the colour codes 0 red, 1 green, 2 blue, which Exif 3.1
//   gives for its own CFAPattern (CIPA DC-008-2026, 4.6.6.7.34, table 13).
// - Exif 3.1 (CIPA DC-008-2026), 4.6.6.7.20 ("LightSource"): the codes of CalibrationIlluminant.
//
// What becomes of the fields follows the server's own code, which may be translated: the composition of the black
// levels and the crop (tonality-editor, crates/libraw-sys/shim/shim.cpp, `sc_get_mosaic` and `default_crop`, the
// owner's), and the colour (crates/color/src/camera.rs, `LibrawColor::camera_color`, `dng_xyz_to_camera`,
// `illuminant_temperature`). Plain Swift, tested on Linux.

import ColorScience
import Foundation

/// A RAW file's mosaic and what the develop needs beside it.
public struct UnpackedRaw: Sendable {
    public var mosaic: RawMosaic
    /// The camera's colour as the server builds it for this file. No baseline exposure: the server gives none to a
    /// file its mosaic path reads, and uses its stand-in; but a photo of Tonalité's own camera has the one it states.
    public var camera: CameraColor
    public var make: String
    public var model: String
    /// Where each value came from ("black", "white", "whiteBalance", "matrix"): the file, or a camera's entry and
    /// its sources (CameraLibrary's `resolve`). Empty for a DNG unpacked on its own.
    public var origins: [String: String] = [:]

    /// The as-shot multipliers as the ingest takes them (red, green, blue).
    public var wb: [Float] { camera.asShotMul.map { Float($0) } }
}

/// Why a file isn't unpacked here. `unsupported`: a kind of file this code doesn't read (a linear DNG, a compression
/// it has no decoder for), which another decoder may. `damaged`: a file that breaks its own format.
public enum UnpackFailure: Error, CustomStringConvertible, Equatable {
    case unsupported(String)
    case damaged(String)

    public var description: String {
        switch self {
        case .unsupported(let why), .damaged(let why): return why
        }
    }
}

public enum DNGFile {
    // Tags. TIFF 6.0 (section 8; the tiles' in section 15; SampleFormat in section 19):
    static let newSubfileType = 254, imageWidth = 256, imageLength = 257, bitsPerSample = 258, compression = 259
    static let photometric = 262, fillOrder = 266, make = 271, model = 272, stripOffsets = 273, orientation = 274
    static let samplesPerPixel = 277, rowsPerStrip = 278, stripByteCounts = 279, tileWidth = 322, tileLength = 323
    static let tileOffsets = 324, tileByteCounts = 325, sampleFormat = 339, software = 305, dateTime = 306, subIFDs = 330
    // TIFF/EP (ISO 12234-2):
    static let cfaRepeatPatternDim = 33421, cfaPattern = 33422
    // DNG 1.7.1, chapter 4:
    static let dngVersion = 50706, cfaPlaneColor = 50710, cfaLayout = 50711, linearizationTable = 50712
    static let blackLevelRepeatDim = 50713, blackLevel = 50714, blackLevelDeltaH = 50715, blackLevelDeltaV = 50716
    static let whiteLevel = 50717, defaultCropOrigin = 50719, defaultCropSize = 50720, uniqueCameraModel = 50708
    static let colorMatrix1 = 50721, cameraCalibration1 = 50723, analogBalance = 50727
    static let asShotNeutral = 50728, calibrationIlluminant1 = 50778, activeArea = 50829, forwardMatrix1 = 50964

    /// True for a TIFF whose first directory has a DNGVersion (DNG 1.7.1, chapter 4: "DNGVersion … required", IFD 0).
    public static func isDNG(_ file: Data) -> Bool {
        guard let tiff = try? TIFFReader(file), let d = try? tiff.directory(at: tiff.first) else { return false }
        return d.fields[dngVersion] != nil
    }

    /// The raw IFD (DNG 1.7.1, chapter 2, "SubIFD Trees" and chapter 3, "NewSubFileType": 0 marks the main, full
    /// resolution raw image; "PhotometricInterpretation": 32803 is a colour filter array, 34892 linear raw): the
    /// largest such image of the file.
    public static func rawDirectory(_ tiff: TIFFReader) -> TIFFReader.Directory? {
        let raws = tiff.directories().filter { d in
            (tiff.integer(d, newSubfileType) ?? 0) == 0 && [32803, 34892].contains(tiff.integer(d, photometric) ?? -1)
        }
        func pixels(_ d: TIFFReader.Directory) -> Int { (tiff.integer(d, imageWidth) ?? 0) * (tiff.integer(d, imageLength) ?? 0) }
        return raws.max(by: { pixels($0) < pixels($1) })
    }

    /// The camera's colour a DNG states (`cameraColour`), whatever its raw image; nil for a file that isn't one, or that
    /// states none.
    public static func camera(_ file: Data) -> CameraColor? {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first), ifd0.fields[dngVersion] != nil else { return nil }
        return try? cameraColour(tiff, ifd0)
    }

    /// Whether `unpack` reads the file, as far as its directories tell (nothing is decoded): a DNG whose raw image
    /// is a mosaic stored in a way this code has a decoder for, with the colour the develop needs.
    public static func reads(_ file: Data) -> Bool { mosaicSize(file) != nil }

    /// The size of the raw image `unpack` would read (before its active area and crop), or nil where `reads` is false.
    public static func mosaicSize(_ file: Data) -> (width: Int, height: Int)? {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first), ifd0.fields[dngVersion] != nil else { return nil }
        guard let raw = rawDirectory(tiff), tiff.integer(raw, photometric) == 32803 else { return nil }
        guard let samples = try? Samples(tiff, raw), let (_, period) = try? filterArray(tiff, raw), period == 2 else { return nil }
        guard (try? cameraColour(tiff, ifd0)) != nil else { return nil }
        return (samples.width, samples.height)
    }

    /// The raw image as the file stores it, before the linearization table, the active area and the levels, every
    /// sample of a sensel side by side: for the tools that compare an unpack with another program's.
    public static func stored(_ file: Data) throws -> (width: Int, height: Int, planes: Int, samples: [UInt16]) {
        let tiff = try TIFFReader(file)
        guard let raw = rawDirectory(tiff) else { throw UnpackFailure.damaged("a DNG with no raw image") }
        let samples = try Samples(tiff, raw)
        return (samples.width, samples.height, samples.planes, try samples.readAll())
    }

    public static func unpack(_ file: Data) throws -> UnpackedRaw { try unpack(file, decode: true) }

    /// What the file states, as a `RawUnpacker` gives it: `unpack` without the samples.
    static func facts(_ file: Data) throws -> RawFacts { facts(of: try unpack(file, decode: false), iso: sensitivity(file)) }

    static func facts(of raw: UnpackedRaw, iso: Int?) -> RawFacts {
        let m = raw.mosaic
        var facts = RawFacts(
            make: raw.make, model: raw.model, iso: iso, width: m.width, height: m.height, pattern: m.pattern, period: m.period, flip: m.flip,
            crop: m.crop, black: m.black, white: m.white, asShotMul: raw.camera.asShotMul, calibrations: raw.camera.calibrations)
        facts.baselineExposure = raw.camera.baselineExposure
        return facts
    }

    /// The photo's sensitivity: PhotographicSensitivity of the Exif IFD (Exif 3.1, CIPA DC-008-2026, 4.6.3.1.1: the
    /// Exif IFD pointer, tag 34665; 4.6.6.7.5: tag 34855).
    static func sensitivity(_ file: Data) -> Int? {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first), let at = tiff.integer(ifd0, 34665),
              let exif = try? tiff.directory(at: at) else { return nil }
        return tiff.integer(exif, 34855)
    }

    /// `decode` false leaves the samples unread (the mosaic's `data` empty): everything else is the same.
    static func unpack(_ file: Data, decode: Bool) throws -> UnpackedRaw {
        let tiff: TIFFReader
        let ifd0: TIFFReader.Directory
        do {
            tiff = try TIFFReader(file)
            ifd0 = try tiff.directory(at: tiff.first)
        } catch { throw UnpackFailure.unsupported("\(error)") }
        guard ifd0.fields[dngVersion] != nil else { throw UnpackFailure.unsupported("not a DNG (no DNGVersion)") }

        guard let raw = rawDirectory(tiff) else { throw UnpackFailure.damaged("a DNG with no raw image") }
        guard tiff.integer(raw, photometric) == 32803 else {
            throw UnpackFailure.unsupported("a linear DNG: its image is already demosaiced")
        }
        let samples = try Samples(tiff, raw)
        // Several samples a sensel (SamplesPerPixel 2: a dual-pixel sensor's DNG): the first of each is read, with the
        // first's levels below, which is the mosaic LibRaw hands the server for such a file (docs/specs/DNG.md,
        // question 9: every sample equal on a Canon EOS 5D Mark IV's).
        var stored = decode ? try samples.read(plane: 0) : []

        // Chapter 5, "Linearization": a LinearizationTable maps each stored value; values past its end take its last.
        if let table = tiff.integers(raw, linearizationTable), !table.isEmpty {
            let last = table.count - 1
            let map = (0...65535).map { UInt16(clamping: table[min($0, last)]) }
            for i in stored.indices { stored[i] = map[Int(stored[i])] }
        }

        // Chapter 4, "ActiveArea": top, left, bottom, right of the sensels that saw light; the whole image by default.
        var area = (top: 0, left: 0, bottom: samples.height, right: samples.width)
        if let a = tiff.integers(raw, activeArea), a.count == 4 {
            guard a[0] >= 0, a[1] >= 0, a[2] <= samples.height, a[3] <= samples.width, a[0] < a[2], a[1] < a[3] else {
                throw UnpackFailure.damaged("an ActiveArea outside the image: \(a)")
            }
            area = (a[0], a[1], a[2], a[3])
        }
        let (width, height) = (area.right - area.left, area.bottom - area.top)
        var visible = stored
        if decode, width != samples.width || height != samples.height {
            visible = [UInt16](repeating: 0, count: width * height)
            for y in 0..<height {
                let from = (y + area.top) * samples.width + area.left
                visible.replaceSubrange((y * width)..<((y + 1) * width), with: stored[from..<(from + width)])
            }
        }
        stored = []

        let (pattern, period) = try filterArray(tiff, raw)
        func colour(_ y: Int, _ x: Int) -> Int { Int(pattern[(y % period) * 6 + x % period]) }

        // Chapter 4, "WhiteLevel": the fully saturated level of each sample of a sensel (the first's is taken),
        // 2^BitsPerSample − 1 by default.
        let white = tiff.numbers(raw, whiteLevel)?.first ?? Double((1 << samples.bits) - 1)

        // Chapter 5, "Black Subtraction": a sensel's black level is the BlackLevel of its place in the repeating
        // pattern (BlackLevelRepeatDim: rows, columns; its origin the ActiveArea's corner; one level of zero by
        // default), plus its column's BlackLevelDeltaH, plus its row's BlackLevelDeltaV.
        //
        // The server's ingest takes one level for each colour. So, as its shim composes them (`sc_get_mosaic`): the
        // level of a colour is the mean of the pattern's over that colour's sensels, plus each delta array's mean;
        // whatever a sensel's own level departs from that by is taken out of its sample here, rounded.
        var repeatRows = 1, repeatColumns = 1
        if let dim = tiff.integers(raw, blackLevelRepeatDim), dim.count == 2, dim[0] > 0, dim[1] > 0 { (repeatRows, repeatColumns) = (dim[0], dim[1]) }
        var levels = [Double](repeating: 0, count: repeatRows * repeatColumns)
        if let stated = tiff.numbers(raw, blackLevel) {
            // Chapter 4, "BlackLevel": "stored in row-column-sample scan order", so a sensel's samples are together.
            guard stated.count >= levels.count * samples.planes else { throw UnpackFailure.damaged("\(stated.count) black levels for a pattern of \(repeatRows) × \(repeatColumns)") }
            levels = levels.indices.map { stated[$0 * samples.planes] }
        }
        var deltaH = tiff.numbers(raw, blackLevelDeltaH) ?? [], deltaV = tiff.numbers(raw, blackLevelDeltaV) ?? []
        func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        let (meanH, meanV) = (mean(deltaH), mean(deltaV))
        // An array that isn't one value for each column (or row) of the active area stays in as its mean alone.
        if deltaH.count != width { deltaH = [] }
        if deltaV.count != height { deltaV = [] }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        // One tile holds every pairing of a colour with a place in the levels' pattern.
        let (tileRows, tileColumns) = (period / gcd(period, repeatRows) * repeatRows, period / gcd(period, repeatColumns) * repeatColumns)
        func level(_ y: Int, _ x: Int) -> Float { Float(levels[(y % repeatRows) * repeatColumns + x % repeatColumns] + meanH + meanV) }
        var sum = [Double](repeating: 0, count: 4), count = [Int](repeating: 0, count: 4)
        var low = [Float](repeating: .infinity, count: 4), high = [Float](repeating: -.infinity, count: 4)
        var whole = 0.0
        for y in 0..<tileRows {
            for x in 0..<tileColumns {
                let (c, b) = (colour(y, x), level(y, x))
                sum[c] += Double(b)
                count[c] += 1
                (low[c], high[c]) = (min(low[c], b), max(high[c], b))
                whole += Double(b)
            }
        }
        // A colour the array never names has no sensel to subtract from; it takes the mean of the whole pattern.
        let black = (0..<4).map { c in Float(count[c] > 0 ? sum[c] / Double(count[c]) : whole / Double(tileRows * tileColumns)) }
        let varies = (0..<4).contains { count[$0] > 0 && high[$0] - low[$0] > 1e-3 }
        if decode, varies || !deltaH.isEmpty || !deltaV.isEmpty {
            var tile = [Float](repeating: 0, count: tileRows * tileColumns)
            if varies {
                for y in 0..<tileRows { for x in 0..<tileColumns { tile[y * tileColumns + x] = level(y, x) - black[colour(y, x)] } }
            }
            for y in 0..<height {
                let row = deltaV.isEmpty ? 0 : deltaV[y] - meanV
                for x in 0..<width {
                    let excess = row + (deltaH.isEmpty ? 0 : deltaH[x] - meanH) + Double(tile[(y % tileRows) * tileColumns + x % tileColumns])
                    if excess != 0 {
                        visible[y * width + x] = UInt16(min(65535, max(0, (Double(visible[y * width + x]) - excess).rounded())))
                    }
                }
            }
        }

        // Chapter 4, "DefaultCropOrigin" and "DefaultCropSize": the picture within the active area, from its corner
        // (horizontal first). Kept only where it lies inside and is not the whole of it (the shim's `default_crop`).
        var crop: RawMosaic.Rect?
        if let o = tiff.numbers(raw, defaultCropOrigin), let s = tiff.numbers(raw, defaultCropSize), o.count == 2, s.count == 2 {
            let r = RawMosaic.Rect(x: Int(o[0].rounded()), y: Int(o[1].rounded()), width: Int(s[0].rounded()), height: Int(s[1].rounded()))
            let inside = r.width > 0 && r.height > 0 && r.x >= 0 && r.y >= 0 && r.x + r.width <= width && r.y + r.height <= height
            if inside, r.width != width || r.height != height { crop = r }
        }
        // A corner that is not on the filter array's repeat moves up to it, and the size is less by as much: the
        // inset the server's LibRaw holds for such a DNG (docs/TESTING.md, "The server's readings": 13, 6 with
        // 4256 × 2832 is 14, 6 with 4255 × 2832 on a 2 × 2 array; 16, 21 with 6000 × 4000 is 18, 24 with 5998 × 3997
        // on a 6 × 6 one), and the server's picture is the one to match. The specification's crop is the file's own.
        if let r = crop {
            let (dx, dy) = ((period - r.x % period) % period, (period - r.y % period) % period)
            if dx > 0 || dy > 0 {
                crop = r.width > dx && r.height > dy ? RawMosaic.Rect(x: r.x + dx, y: r.y + dy, width: r.width - dx, height: r.height - dy) : nil
            }
        }

        // Chapter 3, "Orientation": of the raw image, in IFD 0 (a raw IFD's own, where a writer put one, first).
        let turn = tiff.integer(raw, orientation) ?? tiff.integer(ifd0, orientation) ?? 1

        let mosaic = RawMosaic(
            width: width, height: height, data: visible, black: black, white: Float(white), pattern: pattern, period: period,
            flip: Orientation.flip(exif: turn), crop: crop)
        if decode, let why = mosaic.unusable { throw UnpackFailure.damaged(why) }
        return UnpackedRaw(
            mosaic: mosaic, camera: try cameraColour(tiff, ifd0),
            make: tiff.text(ifd0, make) ?? "", model: tiff.text(ifd0, model) ?? "")
    }

    /// The filter array as the ingest names it: 6 × 6 colour indices and the period. TIFF/EP's CFARepeatPatternDim
    /// (rows, columns) and CFAPattern (one colour code a sensel of the repeat, in reading order: 0 red, 1 green,
    /// 2 blue), DNG's CFAPlaneColor (the colour code of each plane the colour matrices speak of; red, green, blue by
    /// default) and CFALayout (1: a rectangular array). The repeat starts at the ActiveArea's top-left corner (DNG
    /// 1.7.1, chapter 3, "PhotometricInterpretation": "The origin of the repeating CFA pattern is the top-left corner
    /// of the ActiveArea rectangle"), which is where `unpack` counts rows and columns from. A Bayer array's second
    /// green, the one on the blue's row, is index 3, so that each of the four sensels of the block keeps a black
    /// level of its own.
    static func filterArray(_ tiff: TIFFReader, _ raw: TIFFReader.Directory) throws -> (pattern: [UInt8], period: Int) {
        guard (tiff.integer(raw, cfaLayout) ?? 1) == 1 else { throw UnpackFailure.unsupported("a staggered filter array (CFALayout \(tiff.integer(raw, cfaLayout) ?? 0))") }
        guard (tiff.integers(raw, cfaPlaneColor) ?? [0, 1, 2]) == [0, 1, 2] else { throw UnpackFailure.unsupported("a filter array whose planes aren't red, green, blue") }
        guard let dim = tiff.integers(raw, cfaRepeatPatternDim), dim.count == 2, let codes = tiff.integers(raw, cfaPattern), codes.count == dim[0] * dim[1] else {
            throw UnpackFailure.damaged("a filter array without its pattern")
        }
        guard codes.allSatisfy({ (0...2).contains($0) }) else { throw UnpackFailure.unsupported("a filter array with colours other than red, green, blue") }
        guard dim == [2, 2] || dim == [6, 6] else { throw UnpackFailure.unsupported("a filter array of \(dim[0]) × \(dim[1])") }
        let period = dim[0]
        var pattern = [UInt8](repeating: 0, count: 36)
        for y in 0..<6 {
            for x in 0..<6 {
                let code = codes[(y % period) * period + x % period]
                let besideBlue = codes[(y % period) * period + (x + 1) % period] == 2
                pattern[y * 6 + x] = UInt8(period == 2 && code == 1 && besideBlue ? 3 : code)
            }
        }
        return (pattern, period)
    }

    /// The camera's colour (DNG 1.7.1, chapter 6): the as-shot neutral as multipliers, and for each calibration
    /// illuminant the matrix from XYZ to this camera, AnalogBalance · CameraCalibration · ColorMatrix. Built as the
    /// server builds it from what LibRaw read of the same tags (`LibrawColor::camera_color`), single precision
    /// included, so that the two agree to the last bit where LibRaw kept the file's numbers.
    static func cameraColour(_ tiff: TIFFReader, _ ifd0: TIFFReader.Directory) throws -> CameraColor {
        func matrix(_ tag: Int) -> [[Double]]? {
            guard let v = tiff.numbers(ifd0, tag), v.count == 9 else { return nil }
            return (0..<3).map { r in (0..<3).map { c in Double(Float(v[r * 3 + c])) } }
        }
        func product(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
            var out = [[Double]](repeating: [0, 0, 0], count: 3)
            for r in 0..<3 {
                for c in 0..<3 {
                    var sum = 0.0
                    for k in 0..<3 { sum += a[r][k] * b[k][c] }
                    out[r][c] = sum
                }
            }
            return out
        }
        func isZero(_ m: [[Double]]) -> Bool { m.allSatisfy { $0.allSatisfy { abs($0) < 1e-9 } } }
        let identity: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        var balance: [Double] = [1, 1, 1]
        if let ab = tiff.numbers(ifd0, analogBalance)?.map({ Double(Float($0)) }), ab.count == 3, ab.allSatisfy({ $0 > 0 && $0.isFinite }) { balance = ab }
        var calibrations: [CameraColor.Calibration] = []
        for n in 0..<2 {
            // ColorMatrix1 and 2, CameraCalibration1 and 2, CalibrationIlluminant1 and 2 are consecutive tags.
            guard let m = matrix(colorMatrix1 + n), !isZero(m), let code = tiff.integer(ifd0, calibrationIlluminant1 + n),
                  let kelvin = illuminantTemperature(code) else { continue }
            var calibration = identity
            if let cc = matrix(cameraCalibration1 + n), !isZero(cc) { calibration = cc }
            let scaled = product([[balance[0], 0, 0], [0, balance[1], 0], [0, 0, balance[2]]], product(calibration, m))
            calibrations.append(.init(temperatureK: kelvin, xyzToCamera: scaled))
        }
        guard !calibrations.isEmpty else { throw UnpackFailure.unsupported("a DNG without a colour matrix for a known illuminant") }
        // "AsShotNeutral": the camera's values for a neutral under the shot's light; the multipliers are their
        // reciprocals, green at 1.
        guard let neutral = tiff.numbers(ifd0, asShotNeutral)?.map({ Float($0) }), neutral.count == 3, neutral.allSatisfy({ $0 > 0 && $0.isFinite }) else {
            throw UnpackFailure.unsupported("a DNG without an as-shot neutral")
        }
        let mul = neutral.map { 1 / $0 }
        return CameraColor(asShotMul: [Double(mul[0]) / Double(mul[1]), 1, Double(mul[2]) / Double(mul[1])], calibrations: calibrations,
                           baselineExposure: ownExposure(tiff, ifd0))
    }

    /// The stops a photo of Tonalité's own camera (Still's MosaicDNG, by its Software) states it wants over the sensor's
    /// values: the gain the phone showed it with, which the preview has (the owner, 2026-12-25: "The pictures still come out
    /// much darker than the preview"; that one stated 3.39 where the stand-in is 1.15). Nil for any other file.
    static func ownExposure(_ tiff: TIFFReader, _ ifd0: TIFFReader.Directory) -> Double? {
        guard tiff.text(ifd0, 305)?.hasPrefix("Tonalit") == true, let ev = tiff.numbers(ifd0, 50730)?.first, ev.isFinite, abs(ev) <= 8 else { return nil }
        return ev
    }

    /// `ownExposure` of a file: nil for one that is no DNG of Tonalité's camera.
    public static func ownExposure(_ file: Data) -> Double? {
        guard let tiff = try? TIFFReader(file), let ifd0 = try? tiff.directory(at: tiff.first), ifd0.fields[50706] != nil else { return nil }
        return ownExposure(tiff, ifd0)
    }

    /// The correlated colour temperature of a calibration illuminant, by its Exif LightSource code (Exif 3.1, CIPA
    /// DC-008-2026, 4.6.6.7.20: tag
    /// 37384), as the server maps them (`illuminant_temperature`).
    static func illuminantTemperature(_ code: Int) -> Double? {
        switch code {
        case 17, 3: return 2856      // standard light A, tungsten
        case 24: return 3200         // ISO studio tungsten
        case 15: return 3450         // white fluorescent
        case 14: return 4150         // cool white fluorescent
        case 2: return 4200          // fluorescent
        case 18: return 4874         // standard light B
        case 13: return 5000         // day white fluorescent
        case 23: return 5003         // D50
        case 1, 4, 9: return 5500    // daylight, flash, fine weather
        case 20: return 5503         // D55
        case 12: return 6430         // daylight fluorescent
        case 10, 21: return 6504     // cloudy, D65
        case 19: return 6774         // standard light C
        case 11, 22: return 7504     // shade, D75
        default: return nil
        }
    }

    /// The raw image's samples as stored: strips or tiles, uncompressed or lossless JPEG.
    struct Samples {
        let tiff: TIFFReader
        let width, height, bits: Int
        /// SamplesPerPixel (TIFF 6.0, section 8): the samples of a sensel side by side (PlanarConfiguration 1).
        let planes: Int
        let compression: Int
        /// The blocks the image is stored in: where each lies in the image, its size as stored, its bytes in the file.
        var blocks: [(x: Int, y: Int, width: Int, height: Int, at: Int, count: Int)] = []

        /// `wholeWords`: the samples are stored one to a 16-bit word in the file's byte order whatever BitsPerSample
        /// says, as a maker's own file may (docs/specs/NEF.md); the blocks' lengths must then say so too.
        init(_ tiff: TIFFReader, _ d: TIFFReader.Directory, wholeWords: Bool = false) throws {
            self.tiff = tiff
            guard let w = tiff.integer(d, imageWidth), let h = tiff.integer(d, imageLength), w > 0, h > 0, w * h <= 1 << 30 else {
                throw UnpackFailure.damaged("a raw image without a size")
            }
            (width, height) = (w, h)
            planes = tiff.integer(d, samplesPerPixel) ?? 1
            guard (1...4).contains(planes) else { throw UnpackFailure.damaged("a mosaic of \(planes) samples a sensel") }
            // TIFF 6.0, section 8, "PlanarConfiguration" (tag 284): 1, the default, stores a sensel's samples together.
            guard planes == 1 || (tiff.integer(d, 284) ?? 1) == 1 else { throw UnpackFailure.unsupported("a mosaic stored a plane at a time") }
            // TIFF 6.0, section 19 ("Data Sample Format"): 1 is unsigned integers, the default.
            guard (tiff.integer(d, sampleFormat) ?? 1) == 1 else { throw UnpackFailure.unsupported("a mosaic that isn't unsigned integers") }
            // DNG 1.7.1, chapter 3, "BitsPerSample": 8 to 32 bits; this reads up to 16, what a `RawMosaic` holds.
            let stated = tiff.integer(d, bitsPerSample) ?? 1
            guard (8...16).contains(stated) else { throw UnpackFailure.unsupported("a mosaic of \(stated) bits a sample") }
            bits = wholeWords ? 16 : stated
            // DNG 1.7.1, chapter 3, "Compression": 1 uncompressed, 7 JPEG (lossless for a mosaic), 8 Deflate,
            // 34892 lossy JPEG, 52546 JPEG XL.
            compression = tiff.integer(d, DNGFile.compression) ?? 1
            guard compression == 1 || compression == 7 else {
                let names = [8: "Deflate", 34892: "lossy JPEG", 52546: "JPEG XL"]
                throw UnpackFailure.unsupported("a mosaic compressed with \(names[compression] ?? "scheme \(compression)")")
            }
            guard (tiff.integer(d, fillOrder) ?? 1) == 1 else { throw UnpackFailure.unsupported("a mosaic with its bits in reverse order (FillOrder 2)") }
            if let tw = tiff.integer(d, tileWidth), let tl = tiff.integer(d, tileLength) {
                // TIFF 6.0, section 15: tiles of TileWidth × TileLength, left to right and top to bottom; the ones at
                // the right and bottom edges are stored whole, padded.
                guard tw > 0, tl > 0, let at = tiff.integers(d, tileOffsets), let counts = tiff.integers(d, tileByteCounts) else {
                    throw UnpackFailure.damaged("tiles without their offsets")
                }
                let (across, down) = ((w + tw - 1) / tw, (h + tl - 1) / tl)
                guard at.count >= across * down, counts.count >= across * down else { throw UnpackFailure.damaged("\(at.count) tiles where \(across * down) are needed") }
                for i in 0..<(across * down) { blocks.append((i % across * tw, i / across * tl, tw, tl, at[i], counts[i])) }
            } else {
                // TIFF 6.0, section 8: strips of RowsPerStrip rows (the whole image by default), the last one shorter.
                guard let at = tiff.integers(d, stripOffsets), let counts = tiff.integers(d, stripByteCounts) else {
                    throw UnpackFailure.damaged("a raw image without strips or tiles")
                }
                let rows = min(max(tiff.integer(d, rowsPerStrip) ?? h, 1), h)
                let strips = (h + rows - 1) / rows
                guard at.count >= strips, counts.count >= strips else { throw UnpackFailure.damaged("\(at.count) strips where \(strips) are needed") }
                for i in 0..<strips { blocks.append((0, i * rows, w, min(rows, h - i * rows), at[i], counts[i])) }
            }
            for b in blocks where b.at < 0 || b.count <= 0 || b.at + b.count > tiff.data.count {
                throw UnpackFailure.damaged("image data outside the file")
            }
            if wholeWords {
                for b in blocks where b.count != b.width * b.height * 2 * planes {
                    throw UnpackFailure.unsupported("a mosaic of \(stated) bits a sample whose blocks are not whole 16-bit words (\(b.count) bytes for \(b.width) × \(b.height))")
                }
            }
        }

        /// One sample a sensel, row-major: the image of a mosaic of one sample a sensel, or sample `plane` of each.
        func read(plane: Int = 0) throws -> [UInt16] {
            let all = try readAll()
            guard planes > 1 else { return all }
            return (0..<(width * height)).map { all[$0 * planes + plane] }
        }

        /// Every sample, row-major, a sensel's samples side by side. The blocks are decoded at once on every core: each
        /// writes its own part.
        func readAll() throws -> [UInt16] {
            let (sensels, planes) = (self.width, self.planes)
            var out = [UInt16](repeating: 0, count: sensels * planes * height)
            let failures = Failures()
            // From here a "column" is a sample: `planes` of them a sensel.
            let (little, bits, compression, width, height) = (tiff.littleEndian, self.bits, self.compression, sensels * planes, self.height)
            let blocks = self.blocks.map { (x: $0.x * planes, y: $0.y, width: $0.width * planes, height: $0.height, at: $0.at, count: $0.count) }
            tiff.data.withUnsafeBytes { file in
                out.withUnsafeMutableBufferPointer { out in
                    let work = Work(file: file, out: out)
                    DispatchQueue.concurrentPerform(iterations: blocks.count) { i in
                        let b = blocks[i]
                        let bytes = UnsafeRawBufferPointer(rebasing: work.file[b.at..<(b.at + b.count)])
                        let (columns, rows) = (min(b.width, width - b.x), min(b.height, height - b.y))
                        do {
                            if compression == 7 {
                                // DNG 1.7.1, chapter 3, "Compression": the lossless JPEG of a block need not have the
                                // block's shape, only its samples in the block's order: a mosaic's 256 × 256 tile is
                                // commonly a frame of 128 × 256 with two components.
                                let (frame, samples) = try LosslessJPEG.decode(bytes)
                                let line = frame.width * frame.components
                                guard line >= columns, frame.height >= rows else {
                                    throw UnpackFailure.damaged("a JPEG of \(frame.width) × \(frame.height) × \(frame.components) for a block of \(b.width) × \(b.height)")
                                }
                                for y in 0..<rows {
                                    for x in 0..<columns { work.out[(b.y + y) * width + b.x + x] = samples[y * line + x] }
                                }
                            } else {
                                // DNG 1.7.1, chapter 3, "BitsPerSample": 16-bit samples in the file's byte order; other
                                // depths packed with the most significant bit first (TIFF's FillOrder 1), whatever the
                                // file's byte order. TIFF 6.0, section 8, "Compression": each row starts on a byte boundary.
                                let rowBytes = (b.width * bits + 7) / 8
                                guard bytes.count >= rowBytes * rows else { throw UnpackFailure.damaged("a block cut short") }
                                for y in 0..<rows {
                                    let row = y * rowBytes, to = (b.y + y) * width + b.x
                                    if bits == 16 {
                                        for x in 0..<columns {
                                            let (a, c) = (UInt16(bytes[row + 2 * x]), UInt16(bytes[row + 2 * x + 1]))
                                            work.out[to + x] = little ? a | c << 8 : a << 8 | c
                                        }
                                    } else if bits == 8 {
                                        for x in 0..<columns { work.out[to + x] = UInt16(bytes[row + x]) }
                                    } else {
                                        var held = 0, count = 0, at = row
                                        for x in 0..<columns {
                                            while count < bits { held = held << 8 | Int(bytes[at]); at += 1; count += 8 }
                                            work.out[to + x] = UInt16((held >> (count - bits)) & ((1 << bits) - 1))
                                            count -= bits
                                            held &= (1 << count) - 1
                                        }
                                    }
                                }
                            }
                        } catch { failures.add("\(error)") }
                    }
                }
            }
            if let first = failures.first { throw UnpackFailure.damaged(first) }
            return out
        }

        /// Pointers the blocks' workers share: each writes samples no other does.
        struct Work: @unchecked Sendable {
            let file: UnsafeRawBufferPointer
            let out: UnsafeMutableBufferPointer<UInt16>
        }

        final class Failures: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [String] = []
            func add(_ s: String) { lock.lock(); all.append(s); lock.unlock() }
            var first: String? { lock.lock(); defer { lock.unlock() }; return all.first }
        }
    }
}
