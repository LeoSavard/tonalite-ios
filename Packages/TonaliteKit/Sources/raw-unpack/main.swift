// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A RAW file's mosaic as the phone unpacks it, for the two checks of docs/TESTING.md ("The RAW decode"):
//
//   raw-unpack <file> [<out.mosaic>]          what was unpacked of a DNG, a NEF or an ARW, as JSON; with a second path, the
//                                             mosaic file (MosaicFile.swift) the reference harness runs the server's
//                                             ingest on
//   raw-unpack compare <a.mosaic> <b.mosaic>  two mosaics sample by sample and level by level (a NEF's and the same
//                                             shot's DNG's, say); exits 1 when they differ
//   raw-unpack oracle <file> <directory>      the unpack check: the phone's unpack of the file against LibRaw's
//                                             outputs for it (`mosaic.pgm`, `identify.txt`, and the server's own
//                                             reading, `server.libraw.json`, where there is one: Oracle.swift);
//                                             exits 1 when anything checked differs
//   raw-unpack readings <file> <directory>    for any file, unpacked or not: what the server read beside what the
//                                             file's own directories state
//   raw-unpack camera-table [-o <Cameras folder>] <dng or raw file>…
//                                             the cameras' entries (CameraEntry.swift) from Adobe's DNGs, one file a
//                                             camera, with the makers' names; a raw file that is no DNG (a NEF, an
//                                             ARW) gives its camera's entry the visible image the server's reading
//                                             of it holds (`server.libraw.json` beside the file); says which values vary between a
//                                             camera's DNGs; exits 1 when two DNGs disagree on what is the camera's,
//                                             or when an entry already there has sources that were not given
//   raw-unpack planes <file.dng> <directory>  for a DNG of several samples a sensel: which of them LibRaw's mosaic is
//   raw-unpack directories <file>             the file's TIFF directories, for docs/specs/
//   raw-unpack opcodes <file.dng>             the opcode lists of a DNG's raw image, listed (DNG 1.7.1, chapter 7)
//
// Plain Swift: it runs on the Linux machine beside the oracle as it does on a Mac.

import ColorScience
import Foundation
import RawDecode

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func json(_ value: Any) -> String {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

/// FNV-1a over the samples (64 bits, little-endian bytes): one number to tell two unpacks apart by.
func checksum(_ samples: [UInt16]) -> String {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for s in samples {
        h = (h ^ UInt64(s & 0xFF)) &* 0x0000_0100_0000_01B3
        h = (h ^ UInt64(s >> 8)) &* 0x0000_0100_0000_01B3
    }
    return String(h, radix: 16)
}

func describe(_ m: RawMosaic) -> [String: Any] {
    var lo = UInt16.max, hi = UInt16.min
    for s in m.data { lo = min(lo, s); hi = max(hi, s) }
    return [
        "width": m.width, "height": m.height, "period": m.period, "flip": m.flip,
        "black": m.black.map { Double($0) }, "white": Double(m.white),
        "pattern": (0..<m.period).map { y in (0..<m.period).map { x in Int(m.pattern[y * 6 + x]) } },
        "crop": m.crop.map { [$0.x, $0.y, $0.width, $0.height] } ?? [],
        "lowest": Int(lo), "highest": Int(hi), "checksum": checksum(m.data),
        "clip": Double(Levels.clipLevel(m)),
    ]
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "compare", arguments.count == 3 {
    do {
        let (a, wbA) = try MosaicFile.read(URL(fileURLWithPath: arguments[1]))
        let (b, wbB) = try MosaicFile.read(URL(fileURLWithPath: arguments[2]))
        var report: [String: Any] = ["a": describe(a), "b": describe(b), "wbA": wbA.map { Double($0) }, "wbB": wbB.map { Double($0) }]
        var same = a.width == b.width && a.height == b.height
        if same {
            var differing = 0, largest = 0, first: [Int] = []
            for i in 0..<a.data.count where a.data[i] != b.data[i] {
                if differing == 0 { first = [i % a.width, i / a.width, Int(a.data[i]), Int(b.data[i])] }
                differing += 1
                largest = max(largest, abs(Int(a.data[i]) - Int(b.data[i])))
            }
            report["samplesDiffering"] = differing
            report["largestDifference"] = largest
            if differing > 0 { report["firstDifference"] = first }
            same = differing == 0
        }
        let levels = a.black == b.black && a.white == b.white && a.pattern == b.pattern && a.period == b.period
            && a.flip == b.flip && a.crop == b.crop && wbA == wbB
        report["samplesEqual"] = same
        report["levelsEqual"] = levels
        print(json(report))
        exit(same && levels ? 0 : 1)
    } catch { fail("\(error)") }
}
if arguments.first == "oracle", arguments.count == 3 {
    do {
        let (report, agrees) = try compareWithOracle(file: arguments[1], directory: arguments[2])
        print(json(report))
        exit(agrees ? 0 : 1)
    } catch { fail("\(arguments[1]): \(error)") }
}
if arguments.first == "camera-table", arguments.count >= 2 {
    func refuse(_ why: String) -> Never {
        FileHandle.standardError.write(Data((why + "\n").utf8))
        exit(1)
    }
    do {
        var paths = Array(arguments.dropFirst()), out: URL?
        if paths.count >= 2, paths[0] == "-o" { (out, paths) = (URL(fileURLWithPath: paths[1]), Array(paths.dropFirst(2))) }
        // The makers' names already in the folder, so that a maker keeps its one spelling.
        let known = out.map { CameraLibrary.load($0) }
        let files = try paths.map { (url: URL(fileURLWithPath: $0), data: try Data(contentsOf: URL(fileURLWithPath: $0), options: .mappedIfSafe)) }
        let names = known?.names ?? CameraNames()
        var entries = try CameraEntry.entries(from: files.filter { DNGFile.isDNG($0.data) }.map { ($0.url.lastPathComponent, $0.data) }, names: names)
        // A raw file that is no DNG: the visible image the server's reading of it holds, for its camera's entry.
        var frames: [(make: String, model: String, frame: CameraEntry.Frame)] = []
        for f in files where !DNGFile.isDNG(f.data) {
            let name = f.url.lastPathComponent
            guard let unpacker = RawFile.unpacker(for: f.data) else { refuse("\(name): neither a DNG nor a raw file of a format this unpacks") }
            let facts: RawFacts
            do { facts = try unpacker.facts(f.data) } catch { refuse("\(name): \(error)") }
            guard let reading = try? Data(contentsOf: f.url.deletingLastPathComponent().appendingPathComponent("server.libraw.json")) else {
                refuse("\(name): no server.libraw.json beside it (the server's reading of the file)")
            }
            frames.append((facts.make, facts.model, try CameraEntry.frame(reading: reading, of: name, size: (facts.width, facts.height))))
        }
        entries = try CameraEntry.adding(frames: frames, to: entries, names: names.adding(entries))
        for e in entries {
            // The owner's rule for a source: Adobe Lightroom's or Adobe DNG Converter's.
            for s in e.sources where !CameraLibrary.isAdobes(s.software) { refuse("\(s.file): written by \"\(s.software)\", not by Adobe Lightroom or Adobe DNG Converter") }
            if let before = known?.entries.first(where: { $0.path == e.path }) {
                let dropped = before.sources.map(\.file).filter { file in !e.sources.contains { $0.file == file } }
                if !dropped.isEmpty { refuse("\(e.path) was made from \(dropped.joined(separator: ", ")) too: give every source of a camera") }
                let seen = (before.frames ?? []).flatMap(\.seenIn).map(\.file).filter { file in !(e.frames ?? []).contains { $0.seenIn.contains { $0.file == file } } }
                if !seen.isEmpty { refuse("\(e.path) has the visible image read of \(seen.joined(separator: ", ")) too: give every file of a camera") }
            }
            let varies = e.varies ?? []
            let framed = (e.frames ?? []).map { "\($0.rawSize[0]) × \($0.rawSize[1]): \($0.visible)" }.joined(separator: "; ")
            FileHandle.standardError.write(Data("\(e.path): \(e.sources.count) source\(e.sources.count == 1 ? "" : "s"); \(varies.isEmpty ? "nothing varies" : "varies: " + varies.joined(separator: ", "))\(framed.isEmpty ? "" : "; visible image of a raw image of " + framed)\n".utf8))
        }
        if let out {
            try CameraLibrary.write(entries, names: known?.names ?? CameraNames(), to: out)
        } else {
            for e in entries { FileHandle.standardOutput.write(try e.json()) }
        }
        exit(0)
    } catch let error as CameraEntry.Failure { refuse(error.description) } catch { fail("\(error)") }
}
if arguments.first == "readings", arguments.count == 3 {
    do {
        let data = try JSONSerialization.data(withJSONObject: try readings(file: arguments[1], directory: arguments[2]), options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self)); exit(0)
    } catch { fail("\(arguments[1]): \(error)") }
}
if arguments.first == "planes", arguments.count == 3 {
    do { print(json(try comparePlanes(file: arguments[1], directory: arguments[2]))); exit(0) } catch { fail("\(arguments[1]): \(error)") }
}
if arguments.first == "opcodes", arguments.count == 2 {
    do { print(json(try listOpcodes(arguments[1]))); exit(0) } catch { fail("\(arguments[1]): \(error)") }
}
if arguments.first == "directories", arguments.count == 2 {
    do { try dumpDirectories(arguments[1]); exit(0) } catch { fail("\(arguments[1]): \(error)") }
}
guard arguments.count == 1 || arguments.count == 2 else {
    fail("usage: raw-unpack <file> [<out.mosaic>]\n       raw-unpack compare <a.mosaic> <b.mosaic>\n       raw-unpack oracle <file> <directory>\n       raw-unpack readings <file> <directory>\n"
        + "       raw-unpack camera-table [-o <Cameras folder>] <dng or raw file>…\n       raw-unpack planes <file.dng> <directory>\n"
        + "       raw-unpack directories <file>\n       raw-unpack opcodes <file.dng>")
}
do {
    let file = try Data(contentsOf: URL(fileURLWithPath: arguments[0]), options: .mappedIfSafe)
    let started = Date()
    let raw = try RawFile.unpack(file)
    var report = describe(raw.mosaic)
    report["make"] = raw.make
    report["model"] = raw.model
    report["asShotMul"] = raw.camera.asShotMul
    if !raw.origins.isEmpty { report["origins"] = raw.origins }
    report["calibrations"] = raw.camera.calibrations.map { ["temperatureK": $0.temperatureK, "xyzToCamera": $0.xyzToCamera] as [String: Any] }
    report["seconds"] = (Date().timeIntervalSince(started) * 1000).rounded() / 1000
    if arguments.count == 2 {
        try MosaicFile.write(raw.mosaic, wb: raw.wb, to: URL(fileURLWithPath: arguments[1]))
    }
    print(json(report))
} catch { fail("\(arguments[0]): \(error)") }
