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
    let data = try Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe)
    let dir = URL(fileURLWithPath: directory)
    // A file that states its white balance in no way the phone reads (an ARW: docs/specs/ARW.md, question 1) is
    // refused by the phone, and compared here all the same, with the multipliers the server read of it.
    var raw: UnpackedRaw, refusal: String?
    do { raw = try RawFile.unpack(data) } catch {
        let mul = ServerReading(dir)?.doubles("cam_mul") ?? []
        guard mul.count >= 3, mul[1] > 0, let facts = try? RawFile.unpacker(for: data)?.facts(data), facts.asShotMul == nil else { throw error }
        raw = try RawFile.unpack(data, whiteBalance: [mul[0] / mul[1], 1, mul[2] / mul[1]])
        refusal = "\(error)"
    }
    let m = raw.mosaic
    let id = try Identify(dir.appendingPathComponent("identify.txt"))
    var report: [String: Any] = ["file": URL(fileURLWithPath: file).lastPathComponent, "phone": describe(m)]
    if let refusal { report["thePhoneRefusesIt"] = refusal }
    if !raw.origins.isEmpty { report["origins"] = raw.origins }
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
    // "Margins: top=T, left=L" in `unprocessed.log`: where LibRaw's visible image starts in the PGM.
    var (top, left) = (0, 0)
    do {
        let pgm = try readPGM(dir.appendingPathComponent("mosaic.pgm"))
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
        if top > 0 || left > 0 {
            // libraw-bin 0.21 prints the inset of an image with margins at twice its place: 168, 92 for the Canon EOS
            // M3's DNG, whose inset the server's LibRaw (0.22) holds at 84, 46, the file's own (docs/specs/DNG.md,
            // question 10). The server's reading is the check, where the folder has one.
            note("crop", phone: phone, oracle: oracle, "raw-identify of LibRaw 0.21 prints an inset at twice its place for an image with margins")
        } else if DNGFile.isDNG(try Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe)) {
            check("crop", phone == oracle, phone: phone, oracle: oracle)
        } else {
            note("crop", phone: phone, oracle: oracle,
                 "the server crops a DNG alone (its shim's `default_crop`): a file of another format keeps its whole image there, and here")
        }
    }
    // "As shot  r g b g2 …": the first three coefficients, printed to six significant digits; in the camera's own
    // scale for some files (a Nikon D3's 468 256 344), so taken against green.
    if let line = id.lines.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("As shot") }) {
        var coeffs = Array(Identify.numbers(line).prefix(3))
        if coeffs.count == 3, coeffs[1] > 0, coeffs[1] != 1 { coeffs = coeffs.map { $0 / coeffs[1] } }
        let phone = raw.camera.asShotMul
        let same = coeffs.count == 3 && zip(phone, coeffs).allSatisfy { String(format: "%g", $0) == String(format: "%g", $1) }
if refusal == nil { check("asShot", same, phone: phone, oracle: coeffs) } else { note("asShot", phone: "none read", oracle: coeffs, "the file's white balance is in its maker's private tags alone") }
    }
    // "XYZ->CamRGB matrix:": printed to four decimals. Against the phone's matrix under D65 (6504 K).
    // For a DNG the line is shown and not checked: the server builds a DNG's colour from the DNG's own tags (below).
    if let matrix = id.matrix("XYZ->CamRGB matrix:") {
        if id.matrix("DNG color matrix 1:") == nil {
            let d65 = raw.camera.calibrations.first { $0.temperatureK == 6504 }?.xyzToCamera ?? []
            if !sameTo4(d65, matrix), sameTo4(d65, matrix, margin: 0.00015) {
                // One unit of the fourth decimal: LibRaw's own number for the camera against Adobe's in its DNG of
                // the camera's file, which the entry holds by the owner's rule (docs/specs/NEF.md, question 3).
                let apart = zip(d65.joined(), matrix.joined()).filter { abs($0 - $1) > 0.00005 }.count
                note("matrixD65", phone: d65, oracle: matrix, "\(apart) of the nine numbers are 0.0001 from LibRaw's: the entry's are Adobe's, from its DNG of the camera's file")
            } else {
                check("matrixD65", sameTo4(d65, matrix), phone: d65, oracle: matrix)
            }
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
    // The server's own reading, where the folder has it: the reference the phone must match.
    if let server = ServerReading(dir) {
        let isDNG = DNGFile.isDNG(try Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe))
        compareWithServer(raw, isDNG: isDNG, given: refusal != nil, server, check: { check($0, $1, phone: $2, oracle: $3) }, note: { note($0, phone: $1, oracle: $2, $3) })
    }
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

// MARK: - The server's own reading

/// `server.libraw.json`: what the server's LibRaw build held for the file, written by the server (docs/PEER.md,
/// S-22). The names are LibRaw's public data fields, as its documentation names them (libraw.org, "Data Structures
/// and Constants"); each is read here for what the server takes from it, and each reading below was first checked on
/// files whose value is known from the file itself (docs/TESTING.md, "The server's readings").
struct ServerReading {
    let fields: [String: Any]

    init?(_ directory: URL) {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("server.libraw.json")),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.fields = fields
    }

    func int(_ name: String) -> Int? { (fields[name] as? NSNumber)?.intValue }
    func doubles(_ name: String) -> [Double] { (fields[name] as? [NSNumber])?.map(\.doubleValue) ?? [] }
    var cblack: [Int] { (fields["cblack"] as? [NSNumber])?.map(\.intValue) ?? [] }
    var unpackError: String? { fields["unpack_error"].map { "\($0)" } }

    /// The colour (0 red, 1 green, 2 blue, 3 the second green) of a sensel of the visible image. `filters` is two
    /// bits a sensel, the lowest first, two sensels a row and eight rows; 9 says the 6 × 6 array in `xtrans` instead.
    /// Checked on the D5's files, whose pattern (RGGB) the DNG's CFAPattern states: 0xB4B4B4B4.
    func colour(x: Int, y: Int) -> Int? {
        guard let filters = fields["filters"] as? NSNumber else { return nil }
        let f = filters.uint32Value
        if f == 9 {
            guard let rows = fields["xtrans"] as? [[NSNumber]], rows.count == 6, rows.allSatisfy({ $0.count == 6 }) else { return nil }
            return rows[y % 6][x % 6].intValue
        }
        if f < 1000 { return nil }
        return Int(f >> UInt32(((y % 8) * 2 + x % 2) * 2) & 3)
    }

    /// The black level of a sensel of the visible image: `black`, plus `cblack`'s level for the sensel's colour
    /// (its first four), plus its level for the sensel's place in the repeat (`cblack[4]` rows by `cblack[5]`
    /// columns, from `cblack[6]` on, row by row).
    func black(x: Int, y: Int) -> Double? {
        guard let common = int("black"), let c = colour(x: x, y: y) else { return nil }
        let cb = cblack
        func at(_ i: Int) -> Int { i < cb.count ? cb[i] : 0 }
        var level = common + at(min(c, 3))
        if at(4) > 0, at(5) > 0 { level += at(6 + (y % at(4)) * at(5) + x % at(5)) }
        return Double(level)
    }

    /// One line of what the server read, for a file the phone does not unpack too.
    var summary: [String: Any] {
        var s: [String: Any] = [:]
        for name in ["make", "model", "is_dng", "raw_width", "raw_height", "width", "height", "left_margin", "top_margin", "flip", "black", "maximum",
                     "colors", "unpack_error", "changed_by_unpack", "cam_mul"] {
            if let v = fields[name] { s[name] = v }
        }
        if let f = fields["filters"] as? NSNumber { s["filters"] = String(f.uint32Value, radix: 16) }
        let cb = cblack
        s["cblack"] = cb.count > 48 ? Array(cb.prefix(48)) + [-1, cb.count] : cb
        if let crops = fields["raw_inset_crops"] as? [[String: NSNumber]], let c = crops.first {
            s["inset"] = ["left", "top", "width", "height"].map { c[$0]?.intValue ?? -1 }
        }
        return s
    }
}

/// The phone's unpack against the server's reading, added to the report's checks under names that start "server".
func compareWithServer(_ raw: UnpackedRaw, isDNG: Bool, given: Bool = false, _ server: ServerReading,
                       check: (String, Bool, Any, Any) -> Void, note: (String, Any, Any, String) -> Void) {
    let m = raw.mosaic
    if let w = server.int("width"), let h = server.int("height") {
        check("serverSize", w == m.width && h == m.height, [m.width, m.height], [w, h])
    }
    if let flip = server.int("flip") { check("serverFlip", flip == m.flip, m.flip, flip) }
    // The pattern and the black level, sensel by sensel over one repeat of both (the pattern's and the levels').
    let span = m.period == 6 ? 6 : 8
    var phonePattern: [Int] = [], serverPattern: [Int] = [], phoneBlack: [Double] = [], serverBlack: [Double] = []
    for y in 0..<span {
        for x in 0..<span {
            let c = Int(m.pattern[(y % m.period) * 6 + x % m.period])
            phonePattern.append(c)
            phoneBlack.append(Double(m.black[c]))
            if let s = server.colour(x: x, y: y) { serverPattern.append(s) }
            if let b = server.black(x: x, y: y) { serverBlack.append(b) }
        }
    }
    // The second green is 3 on both sides for a 2 × 2 array; a 6 × 6 array has one green (1).
    if serverPattern.count == phonePattern.count {
        check("serverPattern", serverPattern == phonePattern, Array(phonePattern.prefix(span)) + Array(phonePattern[span..<(2 * span)]),
              Array(serverPattern.prefix(span)) + Array(serverPattern[span..<(2 * span)]))
    }
    if serverBlack.count == phoneBlack.count {
        check("serverBlack", serverBlack == phoneBlack, Array(Set(phoneBlack)).sorted(), ["black": server.int("black") ?? 0, "cblack": Array(server.cblack.prefix(42))] as [String: Any])
    }
    if let maximum = server.int("maximum") { check("serverWhite", Double(maximum) == Double(m.white), Double(m.white), maximum) }
    // `cam_mul`: the as-shot multipliers, red, green, blue (and a fourth), in the camera's own scale: against green.
    let mul = server.doubles("cam_mul")
    if mul.count >= 3, mul[1] > 0 {
        let scaled = [mul[0] / mul[1], 1, mul[2] / mul[1]]
        let phone = raw.camera.asShotMul
        // In single precision, which is what the server holds: to the last bit.
if given { note("serverAsShot", "none read", scaled, "the file's white balance is in its maker's private tags alone: the server's was given to the unpack") } else { check("serverAsShot", zip(phone, scaled).allSatisfy { Float($0) == Float($1) }, phone, scaled) }
    }
    // `raw_inset_crops[0]`: counted from the corner of the whole raw image, so less the margins of the visible one.
    if let inset = server.summary["inset"] as? [Int], inset.count == 4, let left = server.int("left_margin"), let top = server.int("top_margin") {
        let phone = m.crop.map { [$0.x, $0.y, $0.width, $0.height] } ?? []
        if inset[0] == 65535 || inset[2] == 0 {
            // No inset: the server has no crop to take.
            if isDNG { check("serverCrop", phone.isEmpty || phone == [0, 0, m.width, m.height], phone, "none") }
        } else {
            let server = [inset[0] - left, inset[1] - top, inset[2], inset[3]]
            if isDNG {
                check("serverCrop", phone == server, phone, server)
            } else {
                note("serverCrop", phone, server, "the server crops a DNG alone: a file of another format keeps its whole image there, and here")
            }
        }
    }
    note("serverMatrix", raw.camera.calibrations.map(\.xyzToCamera), server.fields["rgb_cam"] ?? [],
         "`rgb_cam` is camera to sRGB, made by LibRaw from the matrix the server takes; how is not in a public document: raw-identify's XYZ->CamRGB is the check")
}

/// For a file the phone does not unpack: what the server read beside what the file's own directories state.
func readings(file: String, directory: String) throws -> [String: Any] {
    var report: [String: Any] = ["file": URL(fileURLWithPath: file).lastPathComponent]
    if let server = ServerReading(URL(fileURLWithPath: directory)) { report["server"] = server.summary }
    let data = try Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe)
    guard let tiff = try? TIFFReader(data), let ifd0 = try? tiff.directory(at: tiff.first) else {
        report["tiff"] = "not a TIFF 6.0 file (its first bytes are not a TIFF header's)"
        return report
    }
    var stated: [String: Any] = ["make": tiff.text(ifd0, 271) ?? "", "model": tiff.text(ifd0, 272) ?? "", "software": tiff.text(ifd0, 305) ?? "",
                                 "orientation": tiff.integer(ifd0, 274) ?? 0]
    if let raw = DNGFile.rawDirectory(tiff) {
        for (name, tag) in [("width", 256), ("height", 257), ("bitsPerSample", 258), ("compression", 259), ("photometric", 262), ("samplesPerPixel", 277),
                            ("sampleFormat", 339), ("cfaRepeat", 33421), ("cfaPattern", 33422), ("blackLevelRepeat", 50713), ("blackLevel", 50714),
                            ("whiteLevel", 50717), ("defaultCropOrigin", 50719), ("defaultCropSize", 50720), ("activeArea", 50829)] {
            if let n = tiff.numbers(raw, tag, limit: 40) { stated[name] = n.count == 1 ? n[0] as Any : n as Any }
        }
        for (name, tag) in [("linearizationTable", 50712), ("opcodeList1", 51008), ("opcodeList2", 51009), ("opcodeList3", 51022)] {
            if let f = raw.fields[tag] { stated[name] = "\(f.count) values" }
        }
    }
    if let note = try? NEFFile.makerNote(tiff, ifd0) {
        for (name, tag) in [("nef0x0093", 0x93), ("nef0x003d", 0x3d), ("nef0x000c", 0x0c), ("nef0x0e22", 0xe22), ("nef0x0045", 0x45)] {
            if let n = note.tiff.numbers(note.directory, tag, limit: 8) { stated[name] = n }
        }
        if let f = note.directory.fields[0x96] { stated["nef0x0096"] = "\(f.count) bytes" }
    }
    report["stated"] = stated
    return report
}

/// The opcode lists of a DNG's raw image, listed: for docs/specs/DNG.md's question on what a list holds. Read as
/// DNG 1.7.1, chapter 7 ("Opcode List Processing") lays a list out: big-endian whatever the file's order; a count;
/// then for each opcode its ID, the DNG version that defined it, its flags (bit 0: optional; bit 1: may be skipped
/// for a preview) and the length of its parameters. A GainMap's parameters (opcode ID 9, same chapter) are shown
/// with the range of its gains. Nothing is applied.
func listOpcodes(_ path: String) throws -> [String: Any] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    let tiff = try TIFFReader(data)
    guard let raw = DNGFile.rawDirectory(tiff) else { throw UnpackFailure.damaged("no raw image") }
    let names = [1: "WarpRectilinear", 2: "WarpFisheye", 3: "FixVignetteRadial", 4: "FixBadPixelsConstant", 5: "FixBadPixelsList", 6: "TrimBounds",
                 7: "MapTable", 8: "MapPolynomial", 9: "GainMap", 10: "DeltaPerRow", 11: "DeltaPerColumn", 12: "ScalePerRow", 13: "ScalePerColumn",
                 14: "WarpRectilinear2"]
    var report: [String: Any] = ["file": URL(fileURLWithPath: path).lastPathComponent]
    for (list, tag) in [("opcodeList1", 51008), ("opcodeList2", 51009), ("opcodeList3", 51022)] {
        guard let field = raw.fields[tag] else { continue }
        let bytes = [UInt8](data.subdata(in: field.at..<(field.at + field.count)))
        func u32(_ at: Int) -> Int { at + 4 <= bytes.count ? Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) : 0 }
        func f64(_ at: Int) -> Double { Double(bitPattern: UInt64(u32(at)) << 32 | UInt64(u32(at + 4))) }
        var opcodes: [[String: Any]] = [], at = 4
        for _ in 0..<min(u32(0), 256) where at + 16 <= bytes.count {
            let (id, version, flags, size) = (u32(at), u32(at + 4), u32(at + 8), u32(at + 12))
            var o: [String: Any] = ["id": id, "name": names[id] ?? "?", "dngVersion": [version >> 24, version >> 16 & 255, version >> 8 & 255, version & 255],
                                    "optional": flags & 1 == 1, "skippedForAPreview": flags & 2 == 2, "bytes": size]
            let p = at + 16
            if id == 9, size >= 76 {
                let (v, h, planes) = (u32(p + 32), u32(p + 36), u32(p + 72))
                o["area"] = ["top": u32(p), "left": u32(p + 4), "bottom": u32(p + 8), "right": u32(p + 12)]
                o["plane"] = u32(p + 16); o["planes"] = u32(p + 20); o["pitch"] = [u32(p + 24), u32(p + 28)]
                o["mapPoints"] = [v, h]; o["mapSpacing"] = [f64(p + 40), f64(p + 48)]; o["mapOrigin"] = [f64(p + 56), f64(p + 64)]; o["mapPlanes"] = planes
                let gains = (0..<min(v * h * planes, (size - 76) / 4)).map { Double(Float(bitPattern: UInt32(u32(p + 76 + $0 * 4)))) }
                if let lo = gains.min(), let hi = gains.max() { o["gains"] = ["lowest": lo, "highest": hi, "count": gains.count] }
            }
            opcodes.append(o)
            at = p + size
        }
        report[list] = opcodes
    }
    return report
}
