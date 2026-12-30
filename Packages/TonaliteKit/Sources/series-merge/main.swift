// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A bracket's or a burst's folder merged from a command line as the app merges it, with the processor's demosaic
// (Linux too): for measuring the merge on real series and on made-up ones (docs/MERGES.md, "From the sensels").
//
//   series-merge <folder> <merged.dng>
//   series-merge <folder> <merged.dng> low-light [smoothing grain]
//
// The second is the merge for little light (docs/MERGES.md, "Low light"), with its smoothing and grain if given.
// A `motion.csv` in the folder gives it each frame's shake. `TONALITE_THREADS` in the environment holds the work to
// so many threads, on a machine that is shared.
//
// The folder is read and never written; the merge, its notes and the time it took go to the second path and to the
// standard output.

import Foundation
import MultiFrame
import Still

let arguments = CommandLine.arguments
func usage() -> Never {
    FileHandle.standardError.write(Data("series-merge <folder> <merged.dng> [low-light [smoothing grain]]\n".utf8))
    exit(2)
}
guard arguments.count == 3 || ((arguments.count == 4 || arguments.count == 6) && arguments[3] == "low-light") else { usage() }
let began = Date()
do {
    let (folder, url) = (URL(fileURLWithPath: arguments[1], isDirectory: true), URL(fileURLWithPath: arguments[2]))
    if arguments.count > 3 {
        var settings = LowLight.Settings.standard
        if arguments.count == 6 {
            guard let smoothing = Float(arguments[4]), let grain = Float(arguments[5]) else { usage() }
            settings = LowLight.Settings(smoothing: smoothing, grain: grain)
        }
        let merged = try LowLight.series(folder, to: url, settings: settings)
        print("\(merged.width) x \(merged.height), the reference \(merged.reference + 1)")
        for note in merged.notes { print(note) }
    } else {
        let merged = try Bracket.series(folder, to: url)
        print("\(merged.width) x \(merged.height), the reference \(merged.reference + 1), \(merged.dropped) of \(merged.measured) samples dropped")
        for note in merged.notes { print(note) }
    }
    print(String(format: "%.1f s", Date().timeIntervalSince(began)))
} catch {
    FileHandle.standardError.write(Data("series-merge: \(error)\n".utf8))
    exit(1)
}
