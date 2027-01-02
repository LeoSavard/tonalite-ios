// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// When something of the camera's was taken, by what it says itself and not by its folder's date: a folder moved to a drive is a new
// one there, and the library said of everything moved that it was taken at that minute (the owner, 2027-01-02: "after moving
// files from my phone to the SSD, the files' creation dates changed"). No web counterpart.

import Foundation

public enum TakenDate {
    /// The moment in a name the camera gave, `<what>-yyyyMMdd-HHmmss…`, in the phone's time; the last in the name, where a merge's or
    /// a run's has two. Nil where there is none, or it is no moment.
    public static func named(_ name: String, timeZone: TimeZone = .current) -> Date? {
        guard let found = name.matches(of: /(?:^|\D)(\d{8})-(\d{6})(?!\d)/).last else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.isLenient = false
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.date(from: found.output.1 + "-" + found.output.2)
    }

    /// The moment a record states (ISO 8601, `taken`), else the name's.
    public static func of(record: String?, name: String, timeZone: TimeZone = .current) -> Date? {
        record.flatMap { ISO8601DateFormatter().date(from: $0) } ?? named(name, timeZone: timeZone)
    }
}
