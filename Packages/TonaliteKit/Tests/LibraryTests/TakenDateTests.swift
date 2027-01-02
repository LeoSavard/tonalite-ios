// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// When something was taken, by its record or its name (Library's TakenDate).

import Foundation
import Library
import Testing

@Suite struct TakenDateTests {
    private let here = TimeZone(identifier: "America/Toronto")!
    /// 2027-01-02 08:06:12 there.
    private let when = Date(timeIntervalSince1970: 1_798_895_172)

    @Test func theNameSaysWhen() {
        for name in ["low-light-20270102-080612", "shot-20270102-080612-2", "merged_low-light-20270102-080612.dng", "20270102-080612.mosaic.mov",
                     "run-20270102-080612-camera-60-mosaic-400-front", "20270102-080612-main-16.dng"] {
            #expect(TakenDate.named(name, timeZone: here) == when, "\(name)")
        }
        // The take's own, not its run's.
        #expect(TakenDate.named("run-20270101-000000-camera/20270102-080612.mosaic", timeZone: here) == when)
        for name in ["merge", "IMG_4571", "shot-20271399-250000", "120270102-0806123"] { #expect(TakenDate.named(name, timeZone: here) == nil, "\(name)") }
    }

    /// The record first: it states its time zone, and the phone may have travelled since.
    @Test func theRecordIsBelievedFirst() {
        #expect(TakenDate.of(record: "2027-01-02T13:06:12Z", name: "shot-20270102-140612", timeZone: here) == when)
        #expect(TakenDate.of(record: "yesterday", name: "shot-20270102-080612", timeZone: here) == when)
        #expect(TakenDate.of(record: nil, name: "merge", timeZone: here) == nil)
    }
}
