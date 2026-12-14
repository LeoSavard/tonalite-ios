// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Merges a folder from the phone, when MERGE_FOLDER names one (a shot's or a panorama's): a check by eye on real frames.
//   MERGE_FOLDER=/path/to/shot-… swift test --filter mergesAFolderFromThePhone

import Foundation
import Testing
@testable import Stitch

@Test(.enabled(if: ProcessInfo.processInfo.environment["MERGE_FOLDER"] != nil))
func mergesAFolderFromThePhone() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MERGE_FOLDER"]!)
    let start = Date()
    let isPanorama = FileManager.default.fileExists(atPath: dir.appendingPathComponent("panorama.json").path)
    let out = isPanorama ? try Merge.panorama(dir) : try Merge.shot(dir)
    print(out.notes.joined(separator: "\n"))
    print("wrote \(out.url.path) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
}
