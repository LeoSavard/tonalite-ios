// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A RAW file's mosaic as the phone unpacks it, for the two checks of docs/TESTING.md ("The RAW decode"):
//
//   raw-unpack <file.dng> [<out.mosaic>]      what was unpacked, as JSON; with a second path, the mosaic file
//                                             (MosaicFile.swift) the reference harness runs the server's ingest on
//   raw-unpack compare <a.mosaic> <b.mosaic>  the unpack check: two mosaics (the phone's, the LibRaw oracle's) sample
//                                             by sample and level by level; exits 1 when they differ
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
guard arguments.count == 1 || arguments.count == 2 else {
    fail("usage: raw-unpack <file.dng> [<out.mosaic>]\n       raw-unpack compare <a.mosaic> <b.mosaic>")
}
do {
    let file = try Data(contentsOf: URL(fileURLWithPath: arguments[0]), options: .mappedIfSafe)
    let started = Date()
    let raw = try DNGFile.unpack(file)
    var report = describe(raw.mosaic)
    report["make"] = raw.make
    report["model"] = raw.model
    report["asShotMul"] = raw.camera.asShotMul
    report["calibrations"] = raw.camera.calibrations.map { ["temperatureK": $0.temperatureK, "xyzToCamera": $0.xyzToCamera] as [String: Any] }
    report["seconds"] = (Date().timeIntervalSince(started) * 1000).rounded() / 1000
    if arguments.count == 2 {
        try MosaicFile.write(raw.mosaic, wb: raw.wb, to: URL(fileURLWithPath: arguments[1]))
    }
    print(json(report))
} catch { fail("\(arguments[0]): \(error)") }
