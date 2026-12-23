// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Videos and pictures over the storyline (the owner, 2026-12-16: "overlaying videos, text, images"; free lanes, each
// overlay keeping its own time when the storyline's clips move, like the sounds apart). Lane 0 is just above the
// storyline; a higher lane is drawn over a lower one. Two overlays never overlap on one lane: one placed where another
// is goes to the nearest free lane above (`Project.lanes`: seventeen over the storyline, sixteen under). Saved as `"overlays": [{id, kind, key, in_s, out_s, at_s, lane, transform,
// opacity, from}]`, proposed to the server (tonality-editor docs/UI.md), whose reader keeps a field it doesn't know
// until its export composes them too. The web's timeline page has no overlays yet. Plain Swift, tested on Linux.

import Foundation

extension Project {
    public struct Overlay: Codable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            /// A clip of the library, cut by its in and out points, with its sound.
            case video
            /// A still (`key` a picture of the library), shown from `at_s` for `out_s` seconds.
            case picture
            /// Words (`title`), shown as a picture is; `key` is "title".
            case title
        }

        public var id = Project.newID()
        public var kind: Kind
        public var key: String
        /// A video's in and out in seconds of its clip; a picture's are 0 and how long it shows.
        public var inS: Double
        public var outS: Double
        /// Where it starts on the timeline, seconds.
        public var atS: Double
        public var lane: Int
        /// Where its picture sits in the frame (`Transform`); none is as the timeline fits or fills it.
        public var transform: Transform?
        /// How much it covers what is under it, 0 to 1.
        public var opacity = 1.0
        /// Where its clip or picture came from (`Source`), for a device that hasn't got it.
        public var from: Source?
        /// A title's words and look (Title.swift).
        public var title: Title?
        /// Seconds over which it comes in and goes out (its opacity, and a video's sound), saved as `fade_in` and
        /// `fade_out`, left out at 0.
        public var fadeIn = 0.0
        public var fadeOut = 0.0
        /// A video's speed, as a storyline clip's (the owner, 2026-12-17: a clip at another speed may move onto a lane),
        /// and whether its sound plays apart (from `Project.sounds`), it silent here. Saved as `speed` and
        /// `sound_apart`, left out at 1 and false.
        public var speed = 1.0
        public var soundApart = false
        /// A video's own level and mute, as a storyline item's (`Item.gainDB`), saved as `gain_db` and `muted`, left out
        /// at 0 and false.
        public var gainDB = 0.0
        public var muted = false
        /// The sound a video was synced with and is wired to (Wire.swift): that sound's id, saved as `wire`.
        public var wire: String?

        public init(kind: Kind, key: String, inS: Double, outS: Double, atS: Double, lane: Int = 0) {
            (self.kind, self.key, self.inS, self.outS, self.atS, self.lane) = (kind, key, inS, outS, atS, lane)
        }

        /// Its length on the timeline: its cut at its speed.
        public var duration: Double { (outS - inS) / speed }
        public var endS: Double { atS + duration }

        enum CodingKeys: String, CodingKey {
            case id, kind, key, inS = "in_s", outS = "out_s", atS = "at_s", lane, transform, opacity, from, title
            case fadeIn = "fade_in", fadeOut = "fade_out", speed, soundApart = "sound_apart", gainDB = "gain_db", muted, wire
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = Project.entryID(try? c.decodeIfPresent(String.self, forKey: .id))
            kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .video
            key = try c.decode(String.self, forKey: .key)
            inS = try c.decodeIfPresent(Double.self, forKey: .inS) ?? 0
            outS = try c.decode(Double.self, forKey: .outS)
            atS = try c.decodeIfPresent(Double.self, forKey: .atS) ?? 0
            lane = min(max(try c.decodeIfPresent(Int.self, forKey: .lane) ?? 0, Project.lanes.lowerBound), Project.lanes.upperBound)
            transform = (try? c.decodeIfPresent(Transform.self, forKey: .transform)).flatMap { $0.isIdentity ? nil : $0 }
            opacity = min(max(try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1, 0), 1)
            from = try? c.decodeIfPresent(Source.self, forKey: .from)
            title = try? c.decodeIfPresent(Title.self, forKey: .title)
            fadeIn = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeIn)) ?? 0)
            fadeOut = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeOut)) ?? 0)
            speed = Project.speeds.clamp((try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1)
            // Only a clip has a speed, a cut from later in it, and a sound to separate.
            if kind != .video { Project.still(&inS, &outS, &speed) }
            soundApart = kind == .video && ((try? c.decodeIfPresent(Bool.self, forKey: .soundApart)) ?? false)
            level = SoundLevel.read(try? c.decodeIfPresent(Double.self, forKey: .gainDB), try? c.decodeIfPresent(Bool.self, forKey: .muted))
            wire = try? c.decodeIfPresent(String.self, forKey: .wire)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(kind, forKey: .kind)
            try c.encode(key, forKey: .key)
            try c.encode(inS, forKey: .inS)
            try c.encode(outS, forKey: .outS)
            try c.encode(atS, forKey: .atS)
            try c.encode(lane, forKey: .lane)
            if let transform, !transform.isIdentity { try c.encode(transform, forKey: .transform) }
            if opacity != 1 { try c.encode(opacity, forKey: .opacity) }
            try c.encodeIfPresent(from, forKey: .from)
            try c.encodeIfPresent(title, forKey: .title)
            if fadeIn > 0 { try c.encode(fadeIn, forKey: .fadeIn) }
            if fadeOut > 0 { try c.encode(fadeOut, forKey: .fadeOut) }
            if speed != 1 { try c.encode(speed, forKey: .speed) }
            if soundApart { try c.encode(true, forKey: .soundApart) }
            if gainDB != 0 { try c.encode(gainDB, forKey: .gainDB) }
            if muted { try c.encode(true, forKey: .muted) }
            try c.encodeIfPresent(wire, forKey: .wire)
        }

        public static func == (a: Overlay, b: Overlay) -> Bool {
            a.id == b.id && a.kind == b.kind && a.key == b.key && a.inS == b.inS && a.outS == b.outS && a.atS == b.atS
                && a.lane == b.lane && (a.transform ?? Transform()) == (b.transform ?? Transform())
                && a.opacity == b.opacity && a.from == b.from && a.title == b.title
                && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut && a.speed == b.speed && a.soundApart == b.soundApart
                && a.gainDB == b.gainDB && a.muted == b.muted && a.wire == b.wire
        }

        /// It and `other` are on the timeline at the same time, whatever their lanes.
        func meets(_ other: Overlay) -> Bool { atS < other.endS - 1e-9 && other.atS < endS - 1e-9 }
    }

    /// The lanes a timeline has: sixteen under the storyline (-1 the nearest) and seventeen over it (0 the nearest), as
    /// many as a timeline's file holds (one read with a lane past the last is read on the last).
    public static let lanes = -16...16

    /// How long a picture shows when it is added.
    public static let pictureSeconds = 4.0

    /// How many lanes of overlays there are over the storyline: one above the highest used.
    public var overlayLanes: Int { (overlays.map(\.lane).filter { $0 >= 0 }.max() ?? -1) + 1 }
    /// And under it (the owner, 2026-12-17: "the second video can't go under the first one"): lanes -1, -2, … drawn
    /// beneath the storyline, lane -1 the nearest.
    public var lanesBelow: Int { -(overlays.map(\.lane).filter { $0 < 0 }.min() ?? 0) }

    /// The nearest free lane to `lane`, where `from`…`to` meets no overlay but `except`: away from the storyline first
    /// (up for a lane over it, down for one under), then back toward it; none where every lane of that side is taken
    /// then.
    public func freeLane(from lane: Int, _ from: Double, _ to: Double, except: Int? = nil) -> Int? {
        freeLane(from: min(max(lane, Self.lanes.lowerBound), Self.lanes.upperBound), from, to, ignoring: except.map { [$0] } ?? [])
    }

    /// As `freeLane(from:_:_:except:)`, for a lane there is and passing over the overlays `ignoring`; `back` false
    /// looks away from the storyline only.
    func freeLane(from lane: Int, _ from: Double, _ to: Double, ignoring: Set<Int>, back: Bool = true) -> Int? {
        guard Self.lanes.contains(lane) else { return nil }
        func free(_ l: Int) -> Bool {
            !overlays.indices.contains { !ignoring.contains($0) && overlays[$0].lane == l && overlays[$0].atS < to - 1e-9 && overlays[$0].endS > from + 1e-9 }
        }
        let away = lane < 0 ? Array(stride(from: lane, through: Self.lanes.lowerBound, by: -1)) : Array(lane...Self.lanes.upperBound)
        if let l = away.first(where: free) { return l }
        guard back else { return nil }
        let toward = lane < 0 ? Array(stride(from: lane + 1, through: -1, by: 1)) : Array(stride(from: lane - 1, through: 0, by: -1))
        return toward.first(where: free)
    }

    /// Overlay `index` given a lane for where it is: the nearest free one to `lane`. Where every lane of that side is
    /// taken at its time, it goes on the side's last lane after everything there, rather than over another.
    mutating func place(_ index: Int, lane: Int) {
        let o = overlays[index]
        if let free = freeLane(from: lane, o.atS, o.endS, except: index) {
            overlays[index].lane = free
            return
        }
        let last = lane < 0 ? Self.lanes.lowerBound : Self.lanes.upperBound
        overlays[index].lane = last
        overlays[index].atS = overlays.indices.filter { $0 != index && overlays[$0].lane == last }.map { overlays[$0].endS }.max() ?? o.atS
    }

    /// Adds an overlay from `atS`, on the lowest free lane from `lane` up (the lanes closed up after). Its index.
    @discardableResult
    public mutating func addOverlay(_ kind: Overlay.Kind, key: String, inS: Double = 0, outS: Double, at atS: Double,
                                    lane: Int = 0) -> Int {
        overlays.append(Overlay(kind: kind, key: key, inS: inS, outS: max(outS, inS + frame), atS: max(0, atS)))
        place(overlays.count - 1, lane: lane)
        compactLanes()
        return overlays.count - 1
    }

    /// Moves overlay `index` to start at `atS` (not before the timeline's start, or no further before it than it lies)
    /// on `lane`, or the nearest free lane above it. It stays where it is where every lane of that side is taken
    /// then. One wired to a sound takes the sound and the other overlays wired to it along, left and right, by as
    /// much (the lane is its own); where a storyline clip is wired to that sound too, it changes lane only. The web's
    /// `moveOverlay`.
    public mutating func moveOverlay(_ index: Int, to atS: Double, lane: Int) {
        guard overlays.indices.contains(index) else { return }
        let o = overlays[index]
        let wire = self.wire(of: .overlay(index)) == nil ? nil : o.wire
        let held = wire.map { !wired(to: $0).items.isEmpty } ?? false
        let at = held ? o.atS : max(min(0, o.atS), atS)
        guard let free = freeLane(from: lane, at, at + o.duration, except: index) else { return }
        if let wire, !held { shiftGroup(wire, by: at - o.atS, but: index) }
        (overlays[index].atS, overlays[index].lane) = (at, free)
        compactLanes()
    }

    /// Overlay `index` put at `atS`, wherever that is, on the nearest free lane from `lane`; nothing else moves. False
    /// where it has no lane to go to.
    mutating func putOverlay(_ index: Int, at atS: Double, lane: Int) -> Bool {
        guard overlays.indices.contains(index),
              let free = freeLane(from: lane, atS, atS + overlays[index].duration, except: index) else { return false }
        (overlays[index].atS, overlays[index].lane) = (atS, free)
        compactLanes()
        return true
    }

    /// Overlays `chosen` and sounds `chosenSounds` moved together (the box's): all by `seconds`, as far toward the
    /// timeline's start as the earliest can go, the overlays `lanes` up or down too. Those moved keep their order over
    /// one another: one that lands where another overlay lies goes to the next free lane away from the storyline, and
    /// those that were over it stay over it. Where one of them has no lane to go to, none moves.
    public mutating func moveTogether(overlays chosen: [Int], sounds chosenSounds: [Int] = [], by seconds: Double, lanes: Int) {
        let ks = Set(chosen).filter(overlays.indices.contains)
        let js = Set(chosenSounds).filter(sounds.indices.contains)
        guard !ks.isEmpty || !js.isEmpty, seconds.isFinite else { return }
        let earliest = (ks.map { overlays[$0].atS } + js.map { sounds[$0].atS }).min() ?? 0
        // One that lies before the timeline's start goes no further before it; the others stop at it.
        let dt = max(seconds, min(0, -earliest))
        // A wired group among them moves once, whole, however many of it are chosen; one a storyline clip holds stays.
        var groups = Set<String>()
        for j in js where isWired(.sound(j)) { groups.insert(sounds[j].id) }
        for k in ks where wire(of: .overlay(k)) != nil { groups.insert(overlays[k].wire ?? "") }
        // As many lanes as asked, or as far as there are lanes for the outermost of them.
        let wanted = ks.map { overlays[$0].lane + lanes }
        var shift = lanes
        if let highest = wanted.max(), highest > Self.lanes.upperBound { shift -= highest - Self.lanes.upperBound }
        if let lowest = wanted.min(), lowest < Self.lanes.lowerBound { shift += Self.lanes.lowerBound - lowest }
        func target(_ k: Int) -> Int { overlays[k].lane + shift }
        // Those that land over the storyline from the lowest up, those under it from the nearest down: one pushed off
        // a taken lane goes away from the storyline, and those placed after it keep to its far side.
        let over = ks.filter { target($0) >= 0 }.sorted { (overlays[$0].lane, $0) < (overlays[$1].lane, $1) }
        let under = ks.filter { target($0) < 0 }.sorted { (overlays[$0].lane, $0) > (overlays[$1].lane, $1) }
        var moved = self
        var waiting = ks
        var placed: [Int] = []
        for k in over + under {
            let o = overlays[k]
            var want = target(k)
            for m in placed where (target(m) < 0) == (want < 0) && overlays[m].lane != o.lane && overlays[m].meets(o) {
                want = want < 0 ? min(want, moved.overlays[m].lane - 1) : max(want, moved.overlays[m].lane + 1)
            }
            waiting.remove(k)
            let at = o.wire.map(groups.contains) == true ? o.atS : o.atS + dt
            guard let free = moved.freeLane(from: want, at, at + o.duration, ignoring: waiting.union([k]), back: false) else { return }
            (moved.overlays[k].atS, moved.overlays[k].lane) = (at, free)
            placed.append(k)
        }
        for j in js where !groups.contains(sounds[j].id) { moved.sounds[j].atS = sounds[j].atS + dt }
        for id in groups where wired(to: id).items.isEmpty { moved.shiftGroup(id, by: dt) }
        moved.compactLanes()
        self = moved
    }

    /// Trims overlay `index` as its edges are dragged: its start (a video's in with it, its end staying put) or its
    /// end; a video kept in its clip (`clipDuration`), not over its lane's neighbours nor before the timeline's start,
    /// at least a frame long where there is room for one; its fades kept within what is left.
    public mutating func trimOverlay(_ index: Int, start: Double? = nil, end: Double? = nil, clipDuration: Double? = nil) {
        guard overlays.indices.contains(index) else { return }
        var o = overlays[index]
        let f = frame
        let others = overlays.indices.filter { $0 != index && overlays[$0].lane == o.lane }
        let before = others.map { overlays[$0].endS }.filter { $0 <= o.atS + 1e-9 }.max() ?? 0
        let after = others.map { overlays[$0].atS }.filter { $0 >= o.endS - 1e-9 }.min() ?? .infinity
        // A video's clip seconds go `speed` to a second of the timeline.
        if let start {
            // A frame before its end bounds it; its clip's start and the neighbour before it, before all (one shorter
            // than a frame, after its speed or the timeline's rate changed, stops there).
            let lowest = min(o.kind == .video ? max(o.atS - o.inS / o.speed, before) : before, o.atS)
            let t = max(min(start, o.endS - f), lowest)
            // Where it has nowhere to go, it stays exactly where it is (`Project.noMove`).
            if abs(t - o.atS) > Self.noMove {
                if o.kind == .video { o.inS = max(0, o.inS + (t - o.atS) * o.speed) } else { o.outS -= t - o.atS }
                o.atS = t
            }
        }
        if let end {
            let longest = min(o.kind == .video ? o.atS + ((clipDuration ?? .infinity) - o.inS) / o.speed : .infinity, max(after, o.endS))
            let t = min(max(end, o.atS + f), longest)
            // Where there is nothing left to take, it stays as it is.
            if t > o.atS { o.outS = min(o.inS + (t - o.atS) * o.speed, o.kind == .video ? clipDuration ?? .infinity : .infinity) }
        }
        Self.keepFades(&o.fadeIn, &o.fadeOut, within: o.duration)
        overlays[index] = o
    }

    public mutating func removeOverlay(_ index: Int) {
        guard overlays.indices.contains(index) else { return }
        overlays.remove(at: index)
        compactLanes()
    }

    /// No empty lane between a used one and the storyline: each lane moved toward the storyline past the empty ones,
    /// the order kept, over it and under it alike.
    public mutating func compactLanes() {
        let above = Set(overlays.map(\.lane).filter { $0 >= 0 }).sorted()
        let below = Set(overlays.map(\.lane).filter { $0 < 0 }).sorted(by: >)
        var to = Dictionary(uniqueKeysWithValues: above.enumerated().map { ($1, $0) })
        for (n, l) in below.enumerated() { to[l] = -(n + 1) }
        for i in overlays.indices { overlays[i].lane = to[overlays[i].lane] ?? overlays[i].lane }
    }
}
