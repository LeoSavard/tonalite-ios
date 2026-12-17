// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Videos and pictures over the storyline (the owner, 2026-12-16: "overlaying videos, text, images"; free lanes, each
// overlay keeping its own time when the storyline's clips move, like the sounds apart). Lane 0 is just above the
// storyline; a higher lane is drawn over a lower one. Two overlays never overlap on one lane: one placed where another
// is goes to the nearest free lane above. Saved as `"overlays": [{id, kind, key, in_s, out_s, at_s, lane, transform,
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

        public init(kind: Kind, key: String, inS: Double, outS: Double, atS: Double, lane: Int = 0) {
            (self.kind, self.key, self.inS, self.outS, self.atS, self.lane) = (kind, key, inS, outS, atS, lane)
        }

        /// Its length on the timeline: its cut at its speed.
        public var duration: Double { (outS - inS) / speed }
        public var endS: Double { atS + duration }

        enum CodingKeys: String, CodingKey {
            case id, kind, key, inS = "in_s", outS = "out_s", atS = "at_s", lane, transform, opacity, from, title
            case fadeIn = "fade_in", fadeOut = "fade_out", speed, soundApart = "sound_apart"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = Project.entryID(try? c.decodeIfPresent(String.self, forKey: .id))
            kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .video
            key = try c.decode(String.self, forKey: .key)
            inS = try c.decodeIfPresent(Double.self, forKey: .inS) ?? 0
            outS = try c.decode(Double.self, forKey: .outS)
            atS = try c.decodeIfPresent(Double.self, forKey: .atS) ?? 0
            lane = min(max(try c.decodeIfPresent(Int.self, forKey: .lane) ?? 0, -16), 16)
            transform = (try? c.decodeIfPresent(Transform.self, forKey: .transform)).flatMap { $0.isIdentity ? nil : $0 }
            opacity = min(max(try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1, 0), 1)
            from = try? c.decodeIfPresent(Source.self, forKey: .from)
            title = try? c.decodeIfPresent(Title.self, forKey: .title)
            fadeIn = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeIn)) ?? 0)
            fadeOut = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeOut)) ?? 0)
            speed = kind == .video ? Project.speeds.clamp((try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1) : 1
            soundApart = (try? c.decodeIfPresent(Bool.self, forKey: .soundApart)) ?? false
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
        }

        public static func == (a: Overlay, b: Overlay) -> Bool {
            a.id == b.id && a.kind == b.kind && a.key == b.key && a.inS == b.inS && a.outS == b.outS && a.atS == b.atS
                && a.lane == b.lane && (a.transform ?? Transform()) == (b.transform ?? Transform())
                && a.opacity == b.opacity && a.from == b.from && a.title == b.title
                && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut && a.speed == b.speed && a.soundApart == b.soundApart
        }
    }

    /// How long a picture shows when it is added.
    public static let pictureSeconds = 4.0

    /// How many lanes of overlays there are over the storyline: one above the highest used.
    public var overlayLanes: Int { (overlays.map(\.lane).filter { $0 >= 0 }.max() ?? -1) + 1 }
    /// And under it (the owner, 2026-12-17: "the second video can't go under the first one"): lanes -1, -2, … drawn
    /// beneath the storyline, lane -1 the nearest.
    public var lanesBelow: Int { -(overlays.map(\.lane).filter { $0 < 0 }.min() ?? 0) }

    /// The nearest free lane to `lane`, away from the storyline (up for a lane over it, down for one under), where
    /// `from`…`to` meets no overlay but `except`.
    public func freeLane(from lane: Int, _ from: Double, _ to: Double, except: Int? = nil) -> Int {
        var l = lane
        let step = lane < 0 ? -1 : 1
        while overlays.indices.contains(where: { $0 != except && overlays[$0].lane == l && overlays[$0].atS < to - 1e-9 && overlays[$0].endS > from + 1e-9 }) {
            l += step
        }
        return l
    }

    /// Adds an overlay from `atS`, on the lowest free lane from `lane` up (the lanes closed up after). Its index.
    @discardableResult
    public mutating func addOverlay(_ kind: Overlay.Kind, key: String, inS: Double = 0, outS: Double, at atS: Double,
                                    lane: Int = 0) -> Int {
        let at = max(0, atS)
        var o = Overlay(kind: kind, key: key, inS: inS, outS: max(outS, inS + frame), atS: at)
        o.lane = freeLane(from: lane, at, at + o.duration)
        overlays.append(o)
        compactLanes()
        return overlays.count - 1
    }

    /// Moves overlay `index` to start at `atS` (not before the timeline's start) on `lane`, or the nearest free lane
    /// above it.
    public mutating func moveOverlay(_ index: Int, to atS: Double, lane: Int) {
        guard overlays.indices.contains(index) else { return }
        let at = max(0, atS)
        overlays[index].atS = at
        overlays[index].lane = freeLane(from: lane, at, at + overlays[index].duration, except: index)
        compactLanes()
    }

    /// Trims overlay `index` as its edges are dragged: its start (a video's in with it, its end staying put) or its
    /// end; a video kept in its clip (`clipDuration`), each at least a frame long, not over its lane's neighbours.
    public mutating func trimOverlay(_ index: Int, start: Double? = nil, end: Double? = nil, clipDuration: Double? = nil) {
        guard overlays.indices.contains(index) else { return }
        var o = overlays[index]
        let f = frame
        let others = overlays.indices.filter { $0 != index && overlays[$0].lane == o.lane }
        let before = others.map { overlays[$0].endS }.filter { $0 <= o.atS + 1e-9 }.max() ?? 0
        let after = others.map { overlays[$0].atS }.filter { $0 >= o.endS - 1e-9 }.min() ?? .infinity
        // A video's clip seconds go `speed` to a second of the timeline.
        if let start {
            let lowest = o.kind == .video ? max(o.atS - o.inS / o.speed, before) : before
            let t = min(max(start, lowest), o.endS - f)
            if o.kind == .video { o.inS += (t - o.atS) * o.speed } else { o.outS -= t - o.atS }
            o.atS = t
        }
        if let end {
            let longest = o.kind == .video ? o.atS + ((clipDuration ?? .infinity) - o.inS) / o.speed : .infinity
            let t = max(min(end, longest, after), o.atS + f)
            o.outS = o.inS + (t - o.atS) * o.speed
        }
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
