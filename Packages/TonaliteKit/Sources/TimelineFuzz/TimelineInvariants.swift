// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What is true of every timeline the editor can make, whatever was done to it (docs/TESTING.md, "The engine"), read
// from Cut's code and docs/VIDEO-EDITOR.md. The fuzz tests check all of it after every change.
//
// Of a timeline as it stands (`check(_:world:)`):
//   numbers    every time, speed, fade, opacity and place in the frame is a finite number.
//   ids        each clip, sound and overlay has an id of 1 to 64 bytes that no other of its list has ("Item ids").
//   cut        each piece is cut from 0 or later of its clip, and ends after it starts: none is empty or backwards.
//              A picture's or a title's cut starts at 0.
//   in clip    a clip's, a sound's and a lane clip's cut ends in its clip (`Project.trim`'s rule, the web's `validate`).
//   speed      speeds are within `Project.speeds`; a picture and a title have none (1).
//   fades      a fade is 0 or more, and a piece's two fades together are no longer than it ("kept within its length").
//   start      no sound or overlay starts before the timeline does.
//   lanes      an overlay's lane is one a timeline's file can hold (-16 to 16, as it is read).
//   overlap    two overlays never overlap on one lane ("Two overlays never overlap on a lane").
//   compact    no empty lane between a used one and the storyline, over it and under it ("Lanes close up").
//   opacity    from 0 to 1.
//   kinds      a storyline piece is a clip or a picture; a title overlay has its words and the key "title"; only a
//              clip's sound is apart.
//   length     `length` is the latest end of anything, `duration` the storyline's; `starts` and `locate` agree.
//   sounds     the sounds' rows (`soundLanes`) hold no two that overlap.
//   frame      the frame's sides are even and 16 or more; the rate is above 0.
//   validate   the web's checks pass, but for the settings they are there to refuse (H.264 with HDR, a frame too large).
//   round trip written and read again, the timeline is equal to itself.
//
// Of a change (`check(step:from:to:world:)`):
//   shorter    no change but a speed's makes a piece shorter than a frame that wasn't; a new piece is a frame long or
//              more (`Project.frame`: "the shortest a cut may be"), or as long as the one it was made from.
//   split      a cut in two keeps the first half's id, the storyline's length, the cut's two ends, and what plays: the
//              fade in stays with the first half and the fade out with the second, with no dip at the cut.
//   move       a clip moved along the storyline changes its order only.
//   speed      a speed keeps the cut ("its cut kept").
//   trim       a trim moves the edge dragged and leaves the other where it was.
//   together   pieces the box moves keep their order over one another, and all move by the same time.
// Plain Swift, tested on Linux.

import Cut
import Foundation

public struct Violation: Equatable, Sendable, CustomStringConvertible {
    /// The rule broken, by its name above.
    public let rule: String
    public let detail: String

    public init(_ rule: String, _ detail: String) { (self.rule, self.detail) = (rule, detail) }
    public var description: String { "\(rule): \(detail)" }
}

public enum TimelineInvariants {
    /// Times are equal within this: sums of doubles differ in their last places.
    public static let epsilon = 1e-6
    /// The lanes a timeline's file can hold.
    public static let lanes = -16...16

    private struct Piece {
        let list: String
        let index: Int
        let id: String
        let kind: Project.Overlay.Kind
        let key: String
        let inS, outS, speed, fadeIn, fadeOut: Double
        let at: Double?
        var duration: Double { (outS - inS) / speed }
        var name: String { "\(list) \(index)" }
    }

    private static func pieces(_ p: Project) -> [Piece] {
        p.items.enumerated().map { Piece(list: "clip", index: $0, id: $1.id, kind: $1.kind, key: $1.key, inS: $1.inS, outS: $1.outS,
                                         speed: $1.speed, fadeIn: $1.fadeIn, fadeOut: $1.fadeOut, at: nil) }
            + p.sounds.enumerated().map { Piece(list: "sound", index: $0, id: $1.id, kind: .video, key: $1.key, inS: $1.inS, outS: $1.outS,
                                                speed: $1.speed, fadeIn: $1.fadeIn, fadeOut: $1.fadeOut, at: $1.atS) }
            + p.overlays.enumerated().map { Piece(list: "overlay", index: $0, id: $1.id, kind: $1.kind, key: $1.key, inS: $1.inS, outS: $1.outS,
                                                  speed: $1.speed, fadeIn: $1.fadeIn, fadeOut: $1.fadeOut, at: $1.atS) }
    }

    /// What `p` breaks of the rules of a timeline as it stands. `roundTrip`: also written and read again (the
    /// costliest check; left out while a failure of another rule is shrunk).
    public static func check(_ p: Project, world: FuzzWorld, roundTrip: Bool = true) -> [Violation] {
        var out: [Violation] = []
        func broke(_ rule: String, _ detail: String) { out.append(Violation(rule, detail)) }
        let e = epsilon
        let all = pieces(p)

        for piece in all {
            let n = piece.name
            let numbers = [piece.inS, piece.outS, piece.speed, piece.fadeIn, piece.fadeOut, piece.at ?? 0]
            guard numbers.allSatisfy(\.isFinite) else {
                broke("numbers", "\(n) has a number that isn't one: \(numbers)")
                continue
            }
            if !(1...64).contains(piece.id.utf8.count) { broke("ids", "\(n)'s id is \(piece.id.utf8.count) bytes") }
            if piece.inS < -e { broke("cut", "\(n) starts \(piece.inS) s into its clip") }
            if !(piece.outS > piece.inS) { broke("cut", "\(n) is cut from \(piece.inS) to \(piece.outS)") }
            if piece.kind != .video, piece.inS != 0 { broke("cut", "\(n), a \(piece.kind.rawValue), is cut from \(piece.inS)") }
            if piece.kind == .video, let d = world.duration(piece.key), piece.outS > d + e {
                broke("in clip", "\(n) ends at \(piece.outS) s of a clip \(d) s long")
            }
            if !Project.speeds.contains(piece.speed) { broke("speed", "\(n) plays at \(piece.speed)") }
            if piece.kind != .video, piece.speed != 1 { broke("speed", "\(n), a \(piece.kind.rawValue), has a speed: \(piece.speed)") }
            if piece.fadeIn < 0 || piece.fadeOut < 0 { broke("fades", "\(n) fades over \(piece.fadeIn) and \(piece.fadeOut) s") }
            if piece.outS > piece.inS, piece.fadeIn + piece.fadeOut > piece.duration + e {
                broke("fades", "\(n) is \(piece.duration) s long and fades over \(piece.fadeIn) + \(piece.fadeOut) s")
            }
            if let at = piece.at, at < -e { broke("start", "\(n) starts at \(at) s") }
        }
        for list in ["clip", "sound", "overlay"] {
            let ids = all.filter { $0.list == list }.map(\.id)
            if Set(ids).count != ids.count { broke("ids", "two \(list)s share an id") }
        }

        for (i, it) in p.items.enumerated() {
            if it.kind == .title { broke("kinds", "clip \(i) is a title") }
            if it.soundApart, it.kind != .video { broke("kinds", "clip \(i), a picture, has its sound apart") }
            if let t = it.transform, !finite(t) { broke("numbers", "clip \(i)'s place in the frame: \(t)") }
        }
        for s in p.sounds.indices where world.duration(p.sounds[s].key) == nil {
            broke("kinds", "sound \(s) is of \(p.sounds[s].key), which is no clip")
        }

        for (k, o) in p.overlays.enumerated() {
            if !lanes.contains(o.lane) { broke("lanes", "overlay \(k) is on lane \(o.lane)") }
            if !o.opacity.isFinite || o.opacity < 0 || o.opacity > 1 { broke("opacity", "overlay \(k) covers \(o.opacity)") }
            if let t = o.transform, !finite(t) { broke("numbers", "overlay \(k)'s place in the frame: \(t)") }
            if o.kind == .title {
                if o.title == nil || o.key != "title" { broke("kinds", "title \(k) has key \(o.key) and \(o.title == nil ? "no words" : "its words")") }
                if let t = o.title, !t.size.isFinite { broke("numbers", "title \(k)'s size") }
            } else if o.title != nil {
                broke("kinds", "overlay \(k), a \(o.kind.rawValue), has a title's words")
            }
            if o.soundApart, o.kind != .video { broke("kinds", "overlay \(k), a \(o.kind.rawValue), has its sound apart") }
            for (m, other) in p.overlays.enumerated() where m > k && other.lane == o.lane {
                if o.atS < other.endS - 1e-7 && other.atS < o.endS - 1e-7 {
                    broke("overlap", "overlays \(k) (\(o.atS)–\(o.endS) s) and \(m) (\(other.atS)–\(other.endS) s) share lane \(o.lane)")
                }
            }
        }
        let above = Set(p.overlays.map(\.lane).filter { $0 >= 0 }), below = Set(p.overlays.map(\.lane).filter { $0 < 0 })
        if above != Set(0..<above.count) { broke("compact", "the lanes over the storyline in use are \(above.sorted())") }
        if below != Set((0..<below.count).map { -($0 + 1) }) { broke("compact", "the lanes under the storyline in use are \(below.sorted())") }
        if p.overlayLanes != above.count || p.lanesBelow != below.count {
            broke("compact", "\(p.overlayLanes) lanes over and \(p.lanesBelow) under are counted, \(above.count) and \(below.count) used")
        }

        // The timeline's length, its clips' starts, and the clip found at a moment.
        guard all.allSatisfy({ $0.inS.isFinite && $0.outS.isFinite && $0.speed.isFinite && ($0.at ?? 0).isFinite }) else { return out }
        var end = 0.0, starts: [Double] = []
        for it in p.items {
            starts.append(end)
            end += (it.outS - it.inS) / it.speed
        }
        if abs(p.duration - end) > e { broke("length", "the storyline is \(p.duration) s, its clips \(end) s") }
        let latest = max(end, p.sounds.map { $0.atS + ($0.outS - $0.inS) / $0.speed }.max() ?? 0,
                         p.overlays.map { $0.atS + ($0.outS - $0.inS) / $0.speed }.max() ?? 0)
        if abs(p.length - latest) > e { broke("length", "the timeline is \(p.length) s, its last piece ends at \(latest) s") }
        if p.starts.count != starts.count || zip(p.starts, starts).contains(where: { abs($0 - $1) > e }) {
            broke("length", "the clips start at \(p.starts), not \(starts)")
        }
        if p.items.isEmpty {
            if p.locate(1) != nil { broke("length", "a clip is found on an empty storyline") }
        } else {
            for (i, it) in p.items.enumerated() where it.duration > 4 * e {
                let found = p.locate(starts[i] + it.duration / 2)
                if found?.index != i || abs((found?.offset ?? -1) - it.duration / 2) > e {
                    broke("length", "the middle of clip \(i) is found in clip \(String(describing: found))")
                }
            }
            if let first = p.locate(-1), first.index != 0 || first.offset != 0 { broke("length", "before the start is \(first)") }
            if let last = p.locate(end + 10), last.index != p.items.count - 1 || abs(last.offset - p.items[last.index].duration) > e {
                broke("length", "past the end is \(last)")
            }
        }

        let rows = p.soundLanes
        if rows.count != p.sounds.count || rows.contains(where: { $0 < 0 }) {
            broke("sounds", "\(p.sounds.count) sounds on rows \(rows)")
        } else {
            for (a, s) in p.sounds.enumerated() {
                for (b, t) in p.sounds.enumerated() where b > a && rows[a] == rows[b] && s.atS < t.endS - 1e-7 && t.atS < s.endS - 1e-7 {
                    broke("sounds", "sounds \(a) and \(b) overlap on row \(rows[a])")
                }
            }
        }

        if p.width % 2 != 0 || p.height % 2 != 0 || p.width < 16 || p.height < 16 { broke("frame", "\(p.width) × \(p.height)") }
        if p.fpsNum <= 0 || p.fpsDen <= 0 || !(p.frame > 0) { broke("frame", "\(p.fpsNum)/\(p.fpsDen) frames a second") }
        let refused: Project.Problem? = !(16...8192).contains(p.width) ? .width : !(16...8192).contains(p.height) ? .height
            : p.encoding.video.bits == 8 && p.encoding.colour.isHDR ? .eightBitHDR : nil
        do {
            try p.validate(durations: world.durations)
            if let refused { broke("validate", "\(refused) is not refused") }
        } catch let problem as Project.Problem {
            if problem != refused { broke("validate", "refused: \(problem)") }
        } catch {
            broke("validate", "\(error)")
        }

        if roundTrip {
            do {
                let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
                if back != p { broke("round trip", difference(p, back)) }
            } catch {
                broke("round trip", "not written or not read: \(error)")
            }
        }
        return out
    }

    private static func finite(_ t: Project.Transform) -> Bool {
        [t.x, t.y, t.scale, t.rotation, t.crop.left, t.crop.top, t.crop.right, t.crop.bottom].allSatisfy(\.isFinite)
    }

    /// Where a timeline and itself read again differ, in a line.
    static func difference(_ a: Project, _ b: Project) -> String {
        if a.items.count != b.items.count || a.sounds.count != b.sounds.count || a.overlays.count != b.overlays.count { return "a piece is lost" }
        for (i, (x, y)) in zip(a.items, b.items).enumerated() where x != y { return "clip \(i) was \(x), reads \(y)" }
        for (i, (x, y)) in zip(a.sounds, b.sounds).enumerated() where x != y { return "sound \(i) was \(x), reads \(y)" }
        for (i, (x, y)) in zip(a.overlays, b.overlays).enumerated() where x != y { return "overlay \(i) was \(x), reads \(y)" }
        return "its settings differ: \(a.name) \(a.width)×\(a.height) \(a.fpsNum)/\(a.fpsDen) \(a.encoding), read \(b.name) \(b.width)×\(b.height) \(b.fpsNum)/\(b.fpsDen) \(b.encoding)"
    }

    /// What the change `op` broke, between the timeline `before` it and `after`.
    public static func check(step op: TimelineOp, from before: Project, to after: Project, world: FuzzWorld) -> [Violation] {
        var out: [Violation] = []
        func broke(_ rule: String, _ detail: String) { out.append(Violation(rule, detail)) }
        let e = epsilon
        let frame = after.frame

        // No piece made shorter than a frame; a new one a frame long or as long as what it was made from.
        let speeds: Bool = switch op {
        case .speed, .overlaySpeed: true
        default: false
        }
        let was = Dictionary(pieces(before).map { ("\($0.list) \($0.id)", $0) }, uniquingKeysWith: { a, _ in a })
        let shortestSource = (pieces(before).map(\.duration) + world.clips.map(\.duration) + [Project.pictureSeconds]).min() ?? frame
        for piece in pieces(after) where piece.duration.isFinite {
            if let old = was["\(piece.list) \(piece.id)"] {
                if !speeds, piece.duration < min(old.duration, frame) - e {
                    broke("shorter", "\(piece.name) was \(old.duration) s and is \(piece.duration) s, a frame being \(frame) s")
                }
            } else if piece.duration < min(frame, shortestSource) - e {
                broke("shorter", "\(piece.name), new, is \(piece.duration) s long, a frame being \(frame) s")
            }
        }

        switch op {
        case .split:
            guard after.items.count == before.items.count + 1 else {
                if after != before { broke("split", "a cut that cut nothing changed the timeline") }
                break
            }
            if abs(after.duration - before.duration) > e { broke("split", "the storyline was \(before.duration) s and is \(after.duration) s") }
            guard let i = before.items.indices.first(where: { before.items[$0] != after.items[$0] }) else {
                broke("split", "no clip changed")
                break
            }
            let (whole, first, second) = (before.items[i], after.items[i], after.items[i + 1])
            if first.id != whole.id || second.id == whole.id { broke("split", "the first half's id is not the clip's own") }
            // A clip's halves meet at the cut; a picture's each show from 0, for their share of its length.
            let ends = whole.kind == .video ? first.inS == whole.inS && second.outS == whole.outS && abs(first.outS - second.inS) <= e
                : abs(first.duration + second.duration - whole.duration) <= e
            if !ends || first.key != whole.key || second.key != whole.key || first.kind != whole.kind || second.kind != whole.kind {
                broke("split", "\(whole.inS)–\(whole.outS) s became \(first.inS)–\(first.outS) and \(second.inS)–\(second.outS)")
            }
            // What plays is what played: the level its fades give, at moments across it.
            let length = whole.duration
            for n in 0...16 where length.isFinite && length > 0 {
                let t = length * Double(n) / 16
                let was = Project.faded(at: t, length: length, fadeIn: whole.fadeIn, fadeOut: whole.fadeOut)
                let half = t < first.duration ? first : second
                let now = Project.faded(at: t < first.duration ? t : t - first.duration, length: half.duration, fadeIn: half.fadeIn, fadeOut: half.fadeOut)
                // But where a fade ran past the cut, which no half can hold: there it ends at the cut.
                let across = whole.fadeIn > first.duration + e || whole.fadeOut > second.duration + e
                if !across, abs(was - now) > 1e-6 { broke("split", "a cut changed how the clip fades: \(was) became \(now) at \(t) s of it") }
            }
            if after.sounds != before.sounds || after.overlays != before.overlays { broke("split", "a cut changed a sound or an overlay") }
        case .move:
            if after.items.map(\.id).sorted() != before.items.map(\.id).sorted() || abs(after.duration - before.duration) > e {
                broke("move", "the storyline's clips are not the same ones")
            }
            for it in after.items where before.items.first(where: { $0.id == it.id }) != it { broke("move", "a clip moved was changed") }
            if after.sounds != before.sounds || after.overlays != before.overlays { broke("move", "a move changed a sound or an overlay") }
        case .speed(let i, _):
            guard before.items.indices.contains(i), after.items.count == before.items.count else { break }
            if after.items[i].inS != before.items[i].inS || after.items[i].outS != before.items[i].outS {
                broke("speed", "clip \(i)'s cut went from \(before.items[i].inS)–\(before.items[i].outS) to \(after.items[i].inS)–\(after.items[i].outS)")
            }
        case .overlaySpeed(let k, _):
            guard before.overlays.indices.contains(k), after.overlays.count == before.overlays.count else { break }
            let (x, y) = (before.overlays[k], after.overlays[k])
            if x.inS != y.inS || x.outS != y.outS || x.atS != y.atS { broke("speed", "overlay \(k) was \(x), is \(y)") }
        case .trimSound(let j, let start, let end):
            guard before.sounds.indices.contains(j), after.sounds.count == before.sounds.count else { break }
            let (x, y) = (before.sounds[j], after.sounds[j])
            if start != nil, end == nil, abs(x.endS - y.endS) > e { broke("trim", "sound \(j)'s end moved with its start: \(x.endS) to \(y.endS) s") }
            if start == nil, x.atS != y.atS || x.inS != y.inS { broke("trim", "sound \(j)'s start moved with its end") }
            for m in after.sounds.indices where m != j && after.sounds[m] != before.sounds[m] { broke("trim", "sound \(m) changed with sound \(j)") }
        case .trimOverlay(let k, let start, let end):
            guard before.overlays.indices.contains(k), after.overlays.count == before.overlays.count else { break }
            let (x, y) = (before.overlays[k], after.overlays[k])
            if start != nil, end == nil, abs(x.endS - y.endS) > e { broke("trim", "overlay \(k)'s end moved with its start: \(x.endS) to \(y.endS) s") }
            if start == nil, x.atS != y.atS || x.inS != y.inS { broke("trim", "overlay \(k)'s start moved with its end") }
            if x.lane != y.lane { broke("trim", "overlay \(k) changed lane") }
            for m in after.overlays.indices where m != k && after.overlays[m] != before.overlays[m] { broke("trim", "overlay \(m) changed with overlay \(k)") }
        case .trim(let i, _, _):
            guard before.items.indices.contains(i), after.items.count == before.items.count else { break }
            for m in after.items.indices where m != i && after.items[m] != before.items[m] { broke("trim", "clip \(m) changed with clip \(i)") }
            if after.sounds != before.sounds || after.overlays != before.overlays { broke("trim", "a clip's trim changed a sound or an overlay") }
        case .moveChosen(let chosen, let chosenSounds, _, _):
            let ks = Set(chosen).filter(before.overlays.indices.contains).sorted()
            let js = Set(chosenSounds).filter(before.sounds.indices.contains).sorted()
            guard after.overlays.count == before.overlays.count, after.sounds.count == before.sounds.count else {
                broke("together", "a move lost a piece")
                break
            }
            let moved = ks.map { after.overlays[$0].atS - before.overlays[$0].atS } + js.map { after.sounds[$0].atS - before.sounds[$0].atS }
            if let first = moved.first, moved.contains(where: { abs($0 - first) > e }) { broke("together", "the chosen moved by \(moved) s") }
            for a in ks {
                for b in ks where before.overlays[a].lane < before.overlays[b].lane {
                    let (x, y) = (before.overlays[a], before.overlays[b])
                    let meet = x.atS < y.endS - 1e-7 && y.atS < x.endS - 1e-7
                    if meet, after.overlays[a].lane >= after.overlays[b].lane {
                        broke("together", "overlay \(a) was under overlay \(b) (lanes \(x.lane) and \(y.lane)) and is on lane \(after.overlays[a].lane), the other on \(after.overlays[b].lane)")
                    }
                }
            }
        default:
            break
        }
        return out
    }
}
