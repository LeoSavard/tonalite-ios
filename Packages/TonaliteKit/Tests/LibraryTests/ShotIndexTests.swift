// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library's index (Library's ShotIndex): what stays when a drive goes, and what is found by what.

import Foundation
@testable import Library
import Testing

@Suite struct ShotIndexTests {
    typealias Entry = ShotIndex.Entry
    private static let ssd = ShotIndex.Place.drive(id: "A", name: "iOS-drive/Tonalité")
    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto")!
        return c
    }
    private static func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    private func photo(_ id: String, _ taken: Date = day(2027, 1, 2), place: ShotIndex.Place = .phone) -> Entry {
        Entry(id: id, kind: "photo", title: "Photo", what: "main camera", taken: taken, lenses: ["main"], picture: "a.dng", place: place)
    }

    @Test func aDrivesPhotosStayWhenItGoes() {
        var index = ShotIndex()
        index.found(phone: [photo("one"), photo("two")], drive: [photo("three", place: Self.ssd), photo("four", place: Self.ssd)])
        func standing(_ id: String, _ drive: String?) -> ShotIndex.Standing? { index.entries[id].map { index.standing($0, drive: drive) } }
        #expect(standing("one", "A") == .phone && standing("three", "A") == .drive)
        // Unplugged; and one of the phone's deleted in Files.
        index.found(phone: [photo("one")], drive: [])
        #expect(standing("two", nil) == nil, "a photo deleted from the phone stays")
        #expect(standing("three", nil) == .away && standing("four", nil) == .away)
        // Another drive is not this one.
        #expect(standing("three", "B") == .away)
        // Back, without one of them.
        index.found(phone: [photo("one")], drive: [photo("four", place: Self.ssd)])
        #expect(standing("three", "A") == .missing && standing("four", "A") == .drive)
        index.forget("three")
        #expect(standing("three", "A") == nil)
        // Brought back to the phone.
        index.found(phone: [photo("one"), photo("four")], drive: [])
        #expect(standing("four", "A") == .phone)
    }

    @Test func itIsKept() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(ShotIndex.read(file).entries.isEmpty)
        var index = ShotIndex()
        index.found(phone: [photo("one")], drive: [photo("two", place: Self.ssd)])
        try index.write(file)
        #expect(ShotIndex.read(file) == index)
    }

    @Test func photosAreFoundByWhatTheyAre() {
        var pano = Entry(id: "pano-20261224-101500", kind: "panorama", title: "Panorama", what: "20 frames, main camera, sphere", taken: Self.day(2026, 12, 24), lenses: ["main"],
                         projection: "sphere", picture: "m.dng", bytes: 900, place: Self.ssd)
        pano.iso = 64
        let low = Entry(id: "low-light-20270102-080612", kind: "lowLight", title: "Low light", what: "16 frames", taken: Self.day(2027, 1, 2), lenses: ["telephoto"], merged: false,
                        iso: 1600, seconds: 0.25, picture: "l.dng", bytes: 400)
        let deep = Entry(id: "shot-20270101-090000", kind: "photo", title: "Photo", what: "ultra wide, depth", taken: Self.day(2027, 1, 1), lenses: ["ultraWide"], depth: true,
                         iso: 400, seconds: 0.01, picture: "s.dng", bytes: 30)
        let all = [pano, low, deep]
        func found(_ change: (inout ShotQuery) -> Void) -> [String] {
            var q = ShotQuery()
            change(&q)
            return q.of(all, calendar: Self.calendar, locale: Locale(identifier: "fr_CA"), now: Self.day(2027, 1, 2, 20)) { $0.place.onDrive ? .away : .phone }.map(\.kind)
        }
        #expect(found { _ in } == ["lowLight", "photo", "panorama"])
        for (words, kinds) in [("pano", ["panorama"]), ("january", ["lowLight", "photo"]), ("janvier", ["lowLight", "photo"]), ("Décembre", ["panorama"]), ("2027", ["lowLight", "photo"]),
                               ("2", ["lowLight"]), ("4x", ["lowLight"]), ("4×", ["lowLight"]), ("iso 1600", ["lowLight"]), ("iso400", ["photo"]), ("1/4", ["lowLight"]), ("1/100", ["photo"]),
                               ("depth", ["photo"]), ("today", ["lowLight"]), ("yesterday wide", ["photo"]), ("drive", ["panorama"]), ("tonalite", ["panorama"]), ("sphere december", ["panorama"]),
                               ("saturday", ["lowLight"]), ("unmerged", ["lowLight"]), ("low light telephoto", ["lowLight"]), ("cat", []), ("  ", ["lowLight", "photo", "panorama"])] {
            #expect(found { $0.words = words } == kinds, "\(words)")
        }
        #expect(found { $0.kinds = ["photo", "panorama"] } == ["photo", "panorama"])
        #expect(found { $0.lenses = ["telephoto", "front"] } == ["lowLight"] && found { $0.depth = true } == ["photo"])
        #expect(found { $0.toMerge = true } == ["lowLight"] && found { $0.standings = [.away] } == ["panorama"])
        #expect(found { $0.kinds = ["photo"]; $0.words = "december" } == [])
        #expect(found { $0.order = .oldest } == ["panorama", "photo", "lowLight"] && found { $0.order = .largest } == ["panorama", "lowLight", "photo"])
        #expect(found { $0.order = .kind } == ["lowLight", "panorama", "photo"])
    }

    @Test func whatLeavesSomethingOutIsSaid() {
        var q = ShotQuery()
        #expect(!q.filters)
        q.words = " "
        q.order = .largest
        #expect(!q.filters)
        q.lenses = ["main"]
        #expect(q.filters)
    }
}
