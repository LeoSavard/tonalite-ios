// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's unpack of a file against LibRaw's outputs for the same file, LibRaw run as a program and never read
// (docs/CLEAN-ROOM.md, "The oracle"): `raw-unpack oracle <file> <directory>`, where the directory holds
// `mosaic.pgm` (`unprocessed_raw`: the raw values, unscaled, a binary PGM of 16-bit big-endian samples) and
// `identify.txt` (`raw-identify -v`). Only the lines of `identify.txt` named below are read, each for what its label
// says; what a label leaves unsaid is reported, not assumed (docs/TESTING.md, "The oracle's answers").

import ColorScience
import Foundation
import RawDecode

/// A binary PGM (Netpbm's "P5": the magic, the width, the height and the maximum as text separated by white space,
/// `#` starting a comment, one white-space byte, then the samples row by row, two bytes each, most significant
/// first, when the maximum is above 255).
func readPGM(_ url: URL) throws -> (width: Int, height: Int, samples: [UInt16]) {
    let d = try Data(contentsOf: url, options: .mappedIfSafe)
    return try d.withUnsafeBytes { b -> (Int, Int, [UInt16]) in
        var at = 0
        func token() -> String {
            var out: [UInt8] = []
            while at < b.count {
                let c = b[at]
                if c == UInt8(ascii: "#") { while at < b.count, b[at] != 10 { at += 1 }; continue }
                let space = c == 32 || (9...13).contains(c)
                if space, !out.isEmpty { break }
                at += 1
                if !space { out.append(c) }
            }
            return String(decoding: out, as: UTF8.self)
        }
        guard token() == "P5", let w = Int(token()), let h = Int(token()), let top = Int(token()), w > 0, h > 0 else {
            throw TIFFReader.Failure("\(url.lastPathComponent) is not a binary PGM")
        }
        at += 1
        let size = top > 255 ? 2 : 1
        guard b.count - at >= w * h * size else { throw TIFFReader.Failure("\(url.lastPathComponent): \(b.count - at) bytes for \(w) × \(h)") }
        var samples = [UInt16](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            samples[i] = size == 2 ? UInt16(b[at + 2 * i]) << 8 | UInt16(b[at + 2 * i + 1]) : UInt16(b[at + i])
        }
        return (w, h, samples)
    }
}

/// What `raw-identify -v` printed, by label.
struct Identify {
    let lines: [String]

    init(_ url: URL) throws { lines = try String(contentsOf: url, encoding: .isoLatin1).components(separatedBy: "\n") }

    /// The numbers on the first line that starts with `label` (after the label).
    func numbers(_ label: String) -> [Double]? {
        guard let line = lines.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(label) }) else { return nil }
        return Self.numbers(String(line.trimmingCharacters(in: .whitespaces).dropFirst(label.count)))
    }

    func text(_ label: String) -> String? {
        guard let line = lines.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(label) }) else { return nil }
        return String(line.trimmingCharacters(in: .whitespaces).dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
    }

    /// The three lines of three numbers under the line that is `title`.
    func matrix(_ title: String) -> [[Double]]? {
        guard let at = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == title }), at + 3 < lines.count else { return nil }
        let rows = (1...3).map { Self.numbers(lines[at + $0]) }
        return rows.allSatisfy({ $0.count == 3 }) ? rows : nil
    }

    static func numbers(_ s: String) -> [Double] {
        s.split(whereSeparator: { " \t,:".contains($0) }).compactMap { Double($0) }
    }
}

/// The comparison, as a report; `agrees` is false when anything checked differs.
func compareWithOracle(file: String, directory: String) throws -> (report: [String: Any], agrees: Bool) {
    let raw = try RawFile.unpack(Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe))
    let m = raw.mosaic
    let dir = URL(fileURLWithPath: directory)
    let id = try Identify(dir.appendingPathComponent("identify.txt"))
    var report: [String: Any] = ["file": URL(fileURLWithPath: file).lastPathComponent, "phone": describe(m)]
    var checks: [String: Any] = [:]
    var agrees = true
    func check(_ name: String, _ same: Bool, phone: Any, oracle: Any) {
        checks[name] = ["agrees": same, "phone": phone, "oracle": oracle] as [String: Any]
        if !same { agrees = false }
    }
    func note(_ name: String, phone: Any, oracle: Any, _ why: String) {
        checks[name] = ["notChecked": why, "phone": phone, "oracle": oracle] as [String: Any]
    }

    // The samples: `unprocessed_raw` writes the whole raw image (its log gives the margins; none in these files).
    do {
        let pgm = try readPGM(dir.appendingPathComponent("mosaic.pgm"))
        // "Margins: top=T, left=L" in `unprocessed.log`: where LibRaw's visible image starts in the PGM.
        var (top, left) = (0, 0)
        if let log = try? Identify(dir.appendingPathComponent("unprocessed.log")), let margins = log.lines.first(where: { $0.hasPrefix("Margins:") }) {
            let n = Identify.numbers(margins.replacingOccurrences(of: "=", with: " "))
            if n.count == 2 { (top, left) = (Int(n[0]), Int(n[1])) }
        }
        if pgm.width >= m.width + left, pgm.height >= m.height + top {
            var differing = 0, largest = 0, first: [Int] = []
            for y in 0..<m.height {
                for x in 0..<m.width {
                    let (a, b) = (m.data[y * m.width + x], pgm.samples[(y + top) * pgm.width + x + left])
                    if a == b { continue }
                    if differing == 0 { first = [x, y, Int(a), Int(b)] }
                    differing += 1
                    largest = max(largest, abs(Int(a) - Int(b)))
                }
            }
            var detail: [String: Any] = ["samples": m.data.count, "differing": differing, "largestDifference": largest, "oracleChecksum": checksum(pgm.samples),
                                         "oracleMargins": [top, left], "oracleSize": [pgm.width, pgm.height]]
            if differing > 0 { detail["firstDifference"] = first }
            checks["samples"] = ["agrees": differing == 0, "detail": detail] as [String: Any]
            if differing > 0 { agrees = false }
        } else {
            check("samples", false, phone: [m.width, m.height], oracle: [pgm.width, pgm.height])
        }
    } catch {
        checks["samples"] = ["notChecked": "mosaic.pgm could not be read: \(error.localizedDescription)"]
    }

    // "Image size:  W x H": the visible image.
    if let size = id.numbers("Image size:"), size.count == 2 {
        check("size", size == [Double(m.width), Double(m.height)], phone: [m.width, m.height], oracle: size)
    }
    // "Image flip: n": LibRaw's own numbering, which the server keeps (Mosaic.swift, `Orientation`).
    if let flip = id.numbers("Image flip:")?.first { check("flip", Int(flip) == m.flip, phone: m.flip, oracle: Int(flip)) }
    // "Filter pattern: RGGBRGGBRGGBRGGB": read as the 2 × 2 repeat in reading order, said four times over. That
    // reading is this tool's; the samples' own agreement with a DNG of the same shot stands behind it.
    if let text = id.text("Filter pattern:"), text.count >= 4 {
        let names: [Character] = ["R", "G", "B", "G"]
        let phone = String([0, 1, 6, 7].map { names[Int(m.pattern[$0])] })
        if m.period == 2 {
            check("pattern", String(text.prefix(4)) == phone, phone: phone, oracle: text)
        } else {
            note("pattern", phone: (0..<6).map { y in String((0..<6).map { x in names[Int(m.pattern[y * 6 + x])] }) }, oracle: text,
                 "raw-identify prints sixteen letters, not a 6 × 6 repeat's thirty-six: the samples' agreement is the check")
        }
    }
    // "black: n" (one level), or "cblack[6 .. 9]: a b c d" under "BlackLevelRepeatDim: 2 x 2" (a level for each
    // sensel of the repeat, in the order printed).
    // "cblack[6 .. n]" is as many levels as the repeat has sensels (2 × 2, 6 × 6); "cblack[0 .. 3]: a b c d" alone is
    // a level a colour. A level that varies within a colour is out of the phone's samples, so only levels that
    // are one a colour compare.
    let common = id.numbers("black:")?.first ?? 0
    if let dim = id.numbers("BlackLevelRepeatDim:"), dim.count == 2, dim[0] == dim[1], Int(dim[0]) == m.period,
       let line = id.lines.first(where: { $0.hasPrefix("cblack[6 ..") }), let colon = line.firstIndex(of: ":") {
        let levels = Identify.numbers(String(line[line.index(after: colon)...]))
        let phone = (0..<(m.period * m.period)).map { Double(m.black[Int(m.pattern[($0 / m.period) * 6 + $0 % m.period])]) }
        check("black", phone == levels.map { $0 + common }, phone: phone, oracle: ["black": common, "cblack": levels] as [String: Any])
    } else if let line = id.lines.first(where: { $0.hasPrefix("cblack[0 .. 3]:") }), let colon = line.firstIndex(of: ":") {
        let levels = Identify.numbers(String(line[line.index(after: colon)...]))
        let phone = m.black.map { Double($0) }
        check("black", levels.count == 4 && [0, 1, 2, 3].allSatisfy { phone[$0] == levels[$0] + common }, phone: phone, oracle: ["black": common, "cblack": levels] as [String: Any])
    } else if let black = id.numbers("black:")?.first {
        check("black", m.black.allSatisfy { Double($0) == black }, phone: m.black.map { Double($0) }, oracle: black)
    }
    // "Highlight linearity limits: a b c d". For a DNG the four are the file's WhiteLevel. For another format the
    // output has no line for LibRaw's `maximum`, which is the white the server takes: so the limits are shown beside
    // the phone's white and nothing is concluded from them.
    if let limits = id.numbers("Highlight linearity limits:") {
        if DNGFile.isDNG(try Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe)) {
            check("white", limits.allSatisfy { $0 == Double(m.white) }, phone: Double(m.white), oracle: limits)
        } else {
            note("white", phone: Double(m.white), oracle: ["highlightLinearityLimits": limits],
                 "raw-identify prints no `maximum` for a file that is not a DNG; the linearity limits are another quantity")
        }
    }
    // "Raw inset, width x height: W x H left: L top: T".
    if let inset = id.numbers("Raw inset, width x height:"), inset.count == 4 {
        let oracle = [Int(inset[2]), Int(inset[3]), Int(inset[0]), Int(inset[1])]
        let phone = m.crop.map { [$0.x, $0.y, $0.width, $0.height] } ?? []
        if DNGFile.isDNG(try Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe)) {
            check("crop", phone == oracle, phone: phone, oracle: oracle)
        } else {
            note("crop", phone: phone, oracle: oracle,
                 "the server crops a DNG alone (its shim's `default_crop`): a file of another format keeps its whole image there, and here")
        }
    }
    // "As shot  r g b g2 …": the first three coefficients, printed to six significant digits.
    if let line = id.lines.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("As shot") }) {
        let coeffs = Array(Identify.numbers(line).prefix(3))
        let phone = raw.camera.asShotMul
        let same = coeffs.count == 3 && zip(phone, coeffs).allSatisfy { String(format: "%g", $0) == String(format: "%g", $1) }
        check("asShot", same, phone: phone, oracle: coeffs)
    }
    // "XYZ->CamRGB matrix:": printed to four decimals. Against the phone's matrix under D65 (6504 K).
    // For a DNG the line is shown and not checked: the server builds a DNG's colour from the DNG's own tags (below).
    if let matrix = id.matrix("XYZ->CamRGB matrix:") {
        if id.matrix("DNG color matrix 1:") == nil {
            let d65 = raw.camera.calibrations.first { $0.temperatureK == 6504 }?.xyzToCamera ?? []
            check("matrixD65", sameTo4(d65, matrix), phone: d65, oracle: matrix)
        } else {
            checks["xyzToCamRGBOracle"] = matrix
        }
    }
    // A DNG's own: "DNG Illuminant n: name", "DNG color matrix n:" and "DNG calibration matrix n:". The phone's
    // calibrations, in order, are AnalogBalance · CameraCalibration · ColorMatrix as the server composes them: so
    // against the product of the two matrices printed (four decimals each, hence the wider margin).
    for n in 1...2 {
        guard let matrix = id.matrix("DNG color matrix \(n):"), let name = id.text("DNG Illuminant \(n):") else { continue }
        let phone = raw.camera.calibrations.count >= n ? raw.camera.calibrations[n - 1] : nil
        let kelvin = ["Illuminant A": 2856.0, "D65": 6504.0, "D50": 5003.0, "D55": 5503.0, "D75": 7504.0][name]
        let calibration = id.matrix("DNG calibration matrix \(n):") ?? [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        let composed = (0..<3).map { r in (0..<3).map { c in (0..<3).reduce(0.0) { $0 + calibration[r][$1] * matrix[$1][c] } } }
        check("colorMatrix\(n)", phone.map { sameTo4($0.xyzToCamera, composed, margin: 0.0003) && $0.temperatureK == kelvin } ?? false,
              phone: ["temperatureK": phone?.temperatureK ?? 0, "xyzToCamera": phone?.xyzToCamera ?? []] as [String: Any],
              oracle: ["illuminant": name, "colorMatrix": matrix, "calibrationMatrix": calibration] as [String: Any])
    }
    if let baseline = id.numbers("Baseline exposure:")?.first { checks["baselineExposureOracle"] = baseline }
    report["checks"] = checks
    // `agrees` speaks for what was checked alone: what was not is named beside it.
    report["agrees"] = agrees
    report["notChecked"] = checks.compactMap { ($0.value as? [String: Any])?["notChecked"] == nil ? nil : $0.key }.sorted()
    return (report, agrees)
}

func sameTo4(_ a: [[Double]], _ b: [[Double]], margin: Double = 0.00005) -> Bool {
    a.count == 3 && b.count == 3 && zip(a, b).allSatisfy { ra, rb in
        ra.count == 3 && rb.count == 3 && zip(ra, rb).allSatisfy { abs($0 - $1) < margin + 1e-9 }
    }
}

/// A file's directories, for the person who writes docs/specs/: every field's tag, type, count and first values, the
/// trees under SubIFDs and the Exif IFD, and a Nikon MakerNote's own directory.
func dumpDirectories(_ path: String) throws {
    let tiff = try TIFFReader(Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe))
    func show(_ t: TIFFReader, _ d: TIFFReader.Directory, _ title: String) {
        print(title)
        for tag in d.fields.keys.sorted() {
            let f = d.fields[tag]!
            let value: String
            if [50938, 50939, 50940, 50982].contains(tag) {
                // A camera profile's tables (ProfileHueSatMapData1 and 2, ProfileToneCurve, ProfileLookTableData):
                // Adobe's, left where they are (the owner, 2026-12-20).
                value = "(not shown)"
            } else if f.type == 2 {
                value = "\"\(t.text(d, tag) ?? "")\""
            } else {
                let numbers = t.numbers(d, tag, limit: 12) ?? []
                value = numbers.map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int($0)) : String($0) }.joined(separator: " ") + (f.count > 12 ? " …" : "")
            }
            print(String(format: "  %5d (0x%04x) type %2d count %8d  ", tag, tag, f.type, f.count) + value)
        }
    }
    let all = tiff.directories()
    for (i, d) in all.enumerated() { show(tiff, d, "directory \(i)") }
    guard let ifd0 = all.first, let at = tiff.integer(ifd0, 34665), let exif = try? tiff.directory(at: at) else { return }
    show(tiff, exif, "Exif IFD")
    if let note = try? NEFFile.makerNote(tiff, ifd0) { show(note.tiff, note.directory, "Nikon MakerNote") }
}

/// A mosaic of several samples a sensel (a dual-pixel sensor's DNG), which the phone does not unpack: which of the
/// file's samples LibRaw's mosaic holds. `raw-unpack planes <file.dng> <directory>`.
func comparePlanes(file: String, directory: String) throws -> [String: Any] {
    let stored = try DNGFile.stored(Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe))
    let pgm = try readPGM(URL(fileURLWithPath: directory).appendingPathComponent("mosaic.pgm"))
    var report: [String: Any] = ["stored": [stored.width, stored.height, stored.planes], "oracle": [pgm.width, pgm.height]]
    guard pgm.width == stored.width, pgm.height == stored.height else { return report }
    let n = stored.planes
    var differing = [Int](repeating: 0, count: n + 1), highest = [Int](repeating: 0, count: n + 1)
    for i in 0..<(pgm.width * pgm.height) {
        var sum = 0
        for p in 0..<n {
            let v = Int(stored.samples[i * n + p])
            sum += v
            highest[p] = max(highest[p], v)
            if v != Int(pgm.samples[i]) { differing[p] += 1 }
        }
        highest[n] = max(highest[n], sum)
        if sum != Int(pgm.samples[i]) { differing[n] += 1 }
    }
    for p in 0..<n { report["sample\(p)"] = ["differingFromOracle": differing[p], "highest": highest[p]] }
    report["sum"] = ["differingFromOracle": differing[n], "highest": highest[n]]
    return report
}
