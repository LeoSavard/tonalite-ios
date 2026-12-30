// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A bracket's or a burst's folder merged from a command line as the app merges it, with the processor's demosaic
// (Linux too): for measuring the merge on real series and on made-up ones (docs/MERGES.md, "From the sensels").
//
//   series-merge <folder> <merged.dng>
//
// The folder is read and never written; the merge, its notes and the time it took go to the second path and to the
// standard output.

import Foundation
import MultiFrame
import Still

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("series-merge <folder> <merged.dng>\n".utf8))
    exit(2)
}
let began = Date()
do {
    let merged = try Bracket.series(URL(fileURLWithPath: arguments[1], isDirectory: true), to: URL(fileURLWithPath: arguments[2]))
    print("\(merged.width) x \(merged.height), the reference \(merged.reference + 1), \(merged.dropped) of \(merged.measured) samples dropped")
    for note in merged.notes { print(note) }
    print(String(format: "%.1f s", Date().timeIntervalSince(began)))
} catch {
    FileHandle.standardError.write(Data("series-merge: \(error)\n".utf8))
    exit(1)
}
