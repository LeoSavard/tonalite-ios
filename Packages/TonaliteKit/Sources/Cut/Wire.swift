// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The wire (tonality-editor web/src/lib/modules/video/cut/model.ts: `wiredTo`, `wireOf`, `shiftGroup`, `follow`,
// `unwire`; its docs/VIDEO.md, "The wire"): a clip synced with a sound is wired to it, as Final Cut Pro's connected
// clips are (the owner, 2026-12-23: "a wire attaches the clip to the sound like in final cut pro, so they always move
// together left and right. They can change lanes by being moved up and down"). Saved as `wire` on the item or the
// overlay: the sound's id. Plain Swift, tested on Linux (WireTests, the web's scripts/cut.test.mjs).

import Foundation

extension Project {
    /// The pieces wired to sound `id`: storyline items and overlays, by index.
    public func wired(to id: String) -> (items: [Int], overlays: [Int]) {
        (items.indices.filter { items[$0].wire == id }, overlays.indices.filter { overlays[$0].wire == id })
    }

    /// The sound a piece is wired to, where that sound is still there: its index.
    public func wire(of piece: Piece) -> Int? {
        let id: String?
        switch piece {
        case .item(let i): id = items.indices.contains(i) ? items[i].wire : nil
        case .overlay(let k): id = overlays.indices.contains(k) ? overlays[k].wire : nil
        case .sound: id = nil
        }
        return id.flatMap { id in sounds.firstIndex { $0.id == id } }
    }

    /// Whether `piece` is on a wire: a clip wired to a sound that is there, or a sound with clips wired to it.
    public func isWired(_ piece: Piece) -> Bool {
        guard case .sound(let j) = piece else { return wire(of: piece) != nil }
        guard sounds.indices.contains(j) else { return false }
        let w = wired(to: sounds[j].id)
        return !w.items.isEmpty || !w.overlays.isEmpty
    }

    /// Sound `id` and every overlay wired to it moved by `dt` seconds, their places against each other kept. Nothing
    /// stops at the timeline's start: a piece moved before it by another's movement is not cut (the owner,
    /// 2026-12-23). Overlay `but` is left where it is.
    public mutating func shiftGroup(_ id: String, by dt: Double, but: Int? = nil) {
        guard dt != 0, dt.isFinite else { return }
        for j in sounds.indices where sounds[j].id == id { sounds[j].atS += dt }
        for k in overlays.indices where overlays[k].wire == id && k != but { overlays[k].atS += dt }
    }

    /// Where storyline item `i` holds what is wired to it: the timeline time of its clip's first moment.
    func anchor(_ i: Int) -> Double { starts[i] - items[i].inS / items[i].speed }

    /// Each sound a storyline clip is wired to, and every overlay wired to that sound, moved as that clip moved from
    /// `before` (trimmed at its start, or a clip before it trimmed, removed, moved or put in): the wire follows the
    /// storyline. The first such clip that is in both decides.
    public mutating func follow(from before: Project) {
        for s in sounds {
            for i in wired(to: s.id).items {
                let id = items[i].id
                guard let was = before.items.firstIndex(where: { $0.id == id && $0.wire == s.id }) else { continue }
                let dt = anchor(i) - before.anchor(was)
                if abs(dt) > 1e-9 { shiftGroup(s.id, by: dt) }
                break
            }
        }
    }

    /// The wire of `piece` taken off: a clip's own, or, for a sound, that of every piece wired to it.
    public mutating func unwire(_ piece: Piece) {
        switch piece {
        case .item(let i): if items.indices.contains(i) { items[i].wire = nil }
        case .overlay(let k): if overlays.indices.contains(k) { overlays[k].wire = nil }
        case .sound(let j):
            guard sounds.indices.contains(j) else { return }
            let id = sounds[j].id
            for i in items.indices where items[i].wire == id { items[i].wire = nil }
            for k in overlays.indices where overlays[k].wire == id { overlays[k].wire = nil }
        }
    }

    /// The timeline as it plays and is exported: what a sound or an overlay has before the timeline's start (moved
    /// there on its wire, kept whole on the timeline: the owner, 2026-12-23) left out, the rest where it was, its
    /// fade in as far along as it was. One that ends before the start is not in it. The server's `sound_args` and the
    /// web's player do the same; the timeline kept is never this one.
    public var fromStart: Project {
        var p = self
        p.sounds = sounds.compactMap { s in
            guard s.atS < 0 else { return s }
            guard s.endS > 0 else { return nil }
            var s = s
            (s.inS, s.fadeIn, s.atS) = (s.inS - s.atS * s.speed, max(0, s.fadeIn + s.atS), 0)
            return s
        }
        p.overlays = overlays.compactMap { o in
            guard o.atS < 0 else { return o }
            guard o.endS > 0 else { return nil }
            var o = o
            // A clip from later in it; a picture or a title for less long.
            if o.kind == .video { o.inS -= o.atS * o.speed } else { o.outS += o.atS }
            (o.fadeIn, o.atS) = (max(0, o.fadeIn + o.atS), 0)
            return o
        }
        return p
    }
}
