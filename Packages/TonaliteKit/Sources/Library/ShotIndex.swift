// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the camera's library knows of its photos without opening them (the owner, 2027-01-02: "it's getting difficult to find a
// specific image. Since all the images already hold tags, we could sort and search the library using them […] Images that are on the
// external drive should still be shown in the library, with the drive icon turning yellow when the disk is absent and red if the disk is
// present but the file is not on it"): one entry a shot, from what its own record says, kept on the phone; where each one is; and the
// search, the filters and the order. Plain Swift, tested on Linux. No web counterpart: the web's library is the server's folders.

import Foundation

public struct ShotIndex: Codable, Equatable, Sendable {
    /// Where a shot's files are: on the phone, or on a drive, by what tells one drive from another and the name a person knows it by.
    public enum Place: Codable, Equatable, Hashable, Sendable {
        case phone
        case drive(id: String, name: String)

        public var onDrive: Bool { if case .drive = self { true } else { false } }
    }

    /// What can be said of it now.
    public enum Standing: String, CaseIterable, Sendable {
        case phone, drive
        /// Its drive is not plugged in.
        case away
        /// Its drive is, and it is not there.
        case missing
    }

    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        /// Its folder's name.
        public var id: String
        /// `panorama`, `hdr`, `burst`, `lowLight`, `cameras`, `print`, `photo`, or `merged`, of photos taken before.
        public var kind: String
        public var title: String
        /// What the tile says under the title, but when it was taken.
        public var what: String
        public var taken: Date
        /// The lenses' names (`main`, `telephoto`, `ultraWide`, `front`).
        public var lenses: [String]
        public var merged: Bool
        public var depth: Bool
        public var iso: Double?
        public var seconds: Double?
        /// A merged panorama's projection.
        public var projection: String?
        /// The file that stands for it, in its folder.
        public var picture: String
        /// All its files.
        public var bytes: Int64
        public var place: Place

        public init(id: String, kind: String, title: String, what: String, taken: Date, lenses: [String] = [], merged: Bool = true, depth: Bool = false,
                    iso: Double? = nil, seconds: Double? = nil, projection: String? = nil, picture: String, bytes: Int64 = 0, place: Place = .phone) {
            (self.id, self.kind, self.title, self.what, self.taken, self.lenses) = (id, kind, title, what, taken, lenses)
            (self.merged, self.depth, self.iso, self.seconds, self.projection) = (merged, depth, iso, seconds, projection)
            (self.picture, self.bytes, self.place) = (picture, bytes, place)
        }

        /// A kind that is merged from several photos.
        public var needsMerge: Bool { !merged && !["photo", "merged"].contains(kind) }
    }

    public private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// What was found: every shot of the phone, and of the drive where one is plugged in (`drive`, its entries' places its own). One the
    /// phone had and that is nowhere now is gone, deleted in Files or by the app; one of a drive stays, whichever way it is gone from it.
    public mutating func found(phone: [Entry], drive: [Entry]) {
        var now: [String: Entry] = [:]
        for e in entries.values where e.place.onDrive { now[e.id] = e }
        for e in drive + phone { now[e.id] = e }
        // On both, it is the drive's, as it is opened there first; but never one the drive no longer has.
        for e in drive { now[e.id] = e }
        entries = now
        last = Set((drive + phone).map(\.id))
    }

    /// Those found the last time.
    private var last: Set<String> = []

    /// `drive`: the one plugged in, by its `id`; nil, none.
    public func standing(_ e: Entry, drive: String?) -> Standing {
        switch e.place {
        case .phone: .phone
        case .drive(let id, _): id != drive ? .away : last.contains(e.id) ? .drive : .missing
        }
    }

    /// Taken out of the library: deleted, or no longer wanted there.
    public mutating func forget(_ id: String) { (entries[id], _) = (nil, last.remove(id)) }

    // MARK: The file

    /// Nothing known where there is no file, or one that cannot be read: the next look finds what is there.
    public static func read(_ file: URL) -> ShotIndex {
        (try? JSONDecoder().decode(ShotIndex.self, from: Data(contentsOf: file))) ?? ShotIndex()
    }

    public func write(_ file: URL) throws { try JSONEncoder().encode(self).write(to: file, options: .atomic) }
}

/// What is asked of the library: words, filters and an order.
public struct ShotQuery: Equatable, Sendable {
    public enum Order: String, CaseIterable, Sendable { case newest, oldest, largest, kind }

    public var words = ""
    /// Of each, any of those chosen; none chosen, all.
    public var kinds: Set<String> = []
    public var lenses: Set<String> = []
    public var standings: Set<ShotIndex.Standing> = []
    /// Only those still to merge; only those with a depth map.
    public var toMerge = false
    public var depth = false
    public var order = Order.newest

    public init() {}

    /// Something is left out.
    public var filters: Bool { !words.trimmingCharacters(in: .whitespaces).isEmpty || !kinds.isEmpty || !lenses.isEmpty || !standings.isEmpty || toMerge || depth }

    /// The entries it asks for, in its order. `standing`: where each is now.
    public func of(_ entries: some Collection<ShotIndex.Entry>, calendar: Calendar = .current, locale: Locale = .current, now: Date = .now,
                   standing: (ShotIndex.Entry) -> ShotIndex.Standing) -> [ShotIndex.Entry] {
        let asked = Self.tokens(words)
        let found = entries.filter { e in
            (kinds.isEmpty || kinds.contains(e.kind)) && (lenses.isEmpty || !lenses.isDisjoint(with: e.lenses))
                && (standings.isEmpty || standings.contains(standing(e))) && (!toMerge || e.needsMerge) && (!depth || e.depth)
                && (asked.isEmpty || Self.has(Self.words(of: e, standing: standing(e), calendar: calendar, locale: locale, now: now), asked))
        }
        return found.sorted { a, b in
            switch order {
            case .newest: (a.taken, a.id) > (b.taken, b.id)
            case .oldest: (a.taken, a.id) < (b.taken, b.id)
            case .largest: (a.bytes, a.taken, a.id) > (b.bytes, b.taken, b.id)
            case .kind: a.title != b.title ? a.title.localizedStandardCompare(b.title) == .orderedAscending : (a.taken, a.id) > (b.taken, b.id)
            }
        }
    }

    /// Lower case, without accents, `×` an `x`: what is typed and what is said, alike.
    private static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "×", with: "x").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    static func tokens(_ s: String) -> [String] {
        plain(s).split { !$0.isLetter && !$0.isNumber && $0 != "/" && $0 != "." }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "./")) }.filter { !$0.isEmpty }
    }

    /// Every word asked for begins one of `words`; a number is one whole, so that 2 is the second of the month and not every year.
    private static func has(_ words: Set<String>, _ asked: [String]) -> Bool {
        asked.allSatisfy { a in a.allSatisfy(\.isNumber) ? words.contains(a) : words.contains { $0.hasPrefix(a) } }
    }

    private static let spoken: [String: [String]] = [
        "main": ["main", "wide", "1x"], "telephoto": ["telephoto", "4x"], "ultraWide": ["ultra", "wide", "ultrawide", "0.5x"], "front": ["front", "selfie"],
        "panorama": ["panorama", "pano"], "hdr": ["hdr", "bracket"], "burst": ["burst"], "lowLight": ["low", "light", "night"], "cameras": ["three", "cameras"],
        "print": ["print", "printed"], "photo": ["photo", "single"], "merged": ["merged"],
    ]

    /// What an entry may be found by: what it is, its lenses, its day, its exposure, and where it is.
    static func words(of e: ShotIndex.Entry, standing: ShotIndex.Standing, calendar: Calendar, locale: Locale, now: Date) -> Set<String> {
        var out = tokens(e.title) + tokens(e.what) + tokens(e.id.replacingOccurrences(of: "-", with: " ")) + (spoken[e.kind] ?? []) + e.lenses.flatMap { spoken[$0] ?? [$0] }
        if let p = e.projection { out.append(plain(p)) }
        if e.depth { out.append("depth") }
        out += e.needsMerge ? ["unmerged", "waiting"] : []
        if let iso = e.iso { out += ["iso", "\(Int(iso))", "iso\(Int(iso))"] }
        if let s = e.seconds, s > 0 { out.append(s >= 1 ? "\(Int(s.rounded()))s" : "1/\(Int((1 / s).rounded()))") }
        // The day, in the person's language and in English.
        let d = calendar.dateComponents([.year, .month, .day], from: e.taken)
        out += [d.year, d.day].compactMap { $0.map(String.init) }
        for l in [locale, Locale(identifier: "en_US")] {
            let f = DateFormatter()
            (f.locale, f.calendar, f.timeZone) = (l, calendar, calendar.timeZone)
            for part in ["MMMM", "MMM", "EEEE"] {
                f.dateFormat = part
                out += tokens(f.string(from: e.taken))
            }
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: e.taken), to: calendar.startOfDay(for: now)).day {
            if days == 0 { out.append("today") } else if days == 1 { out.append("yesterday") }
        }
        switch standing {
        case .phone: out += ["iphone", "phone"]
        case .drive: out.append("drive")
        case .away: out += ["drive", "unplugged"]
        case .missing: out += ["drive", "missing"]
        }
        if case .drive(_, let name) = e.place { out += name.split(separator: "/").flatMap { tokens(String($0)) } }
        return Set(out)
    }
}
