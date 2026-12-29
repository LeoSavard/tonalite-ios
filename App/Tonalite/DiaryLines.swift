// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the sends, the drive, the server's jobs and the merges of photos write in the app's diary (Diagnostics.swift;
// docs/DESIGN.md, "Report a problem"): kinds, counts, sizes and times. Never a photo's name, a preset's, a timeline's or
// a drive's: a person may have given it, and the report is sent to someone else. No web counterpart.

import Foundation
import Server

extension Diagnostics {
    /// Why something failed, without a word that names a file (Server's DiaryWords.swift).
    static func why(_ error: any Error) -> String { DiaryWords.why(error) }

    /// `line` with each photo's name in it by its number, for the notes of a merge, which name the photos they are of.
    static func unnamed(_ line: String, photos: [String]) -> String {
        photos.enumerated().sorted { $0.element.count > $1.element.count }.reduce(line) { text, photo in
            photo.element.isEmpty ? text : text.replacingOccurrences(of: photo.element, with: "photo \(photo.offset + 1)")
        }
    }
}
