// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The fuzz tests' hand (docs/TESTING.md, "The engine"): the next change to a timeline, drawn from all a person can
// make, with the values a person lands on and the ones a slip of the finger gives. Times fall on the timeline's own
// marks (a clip's start, an overlay's end, the last frame), a frame or half a frame either side of them, before the
// start and far past the end; a piece is named by its place, sometimes one that isn't there; speeds and fades are the
// menu's choices, the ends of their ranges, and values past them; lanes are the next one, the farthest allowed and
// past it. Plain Swift, tested on Linux.

import Cut
import Foundation

public enum TimelineGenerator {
    /// The next change to `p`.
    public static func op(_ r: inout FuzzRandom, _ p: Project, world: FuzzWorld) -> TimelineOp {
        // An empty timeline is mostly added to, so a run gets somewhere.
        if p.items.isEmpty && p.overlays.isEmpty && r.chance(0.6) { return add(&r, p, world) }
        let kind = r.weighted([
            (10, 0), (6, 1), (9, 2), (5, 3), (3, 4), (5, 5), (4, 6), (4, 7), (4, 8), (4, 9), (2, 10), (3, 11), (4, 12),
            (3, 13), (6, 14), (3, 15), (6, 16), (7, 17), (3, 18), (4, 19), (3, 20), (3, 21), (2, 22), (4, 23), (1, 24),
            (3, 25), (2, 26), (2, 27), (1, 28), (2, 29), (2, 30), (1, 31),
        ])
        switch kind {
        case 0: return add(&r, p, world)
        case 1: return .split(at: time(&r, p), fade: r.pick([.none, .none, .left, .right, .both]))
        case 2:
            let i = index(&r, p.items.count)
            let d = p.items.indices.contains(i) ? (p.items[i].kind == .video ? world.duration(p.items[i].key) ?? 1 : 30) : 5
            let inS: Double? = r.chance(0.6) ? clipTime(&r, d, frame: p.frame) : nil
            let outS: Double? = inS == nil || r.chance(0.4) ? clipTime(&r, d, frame: p.frame) : nil
            return .trim(item: i, inS: inS, outS: outS)
        case 3: return .move(item: index(&r, p.items.count), to: index(&r, p.items.count + 1))
        case 4: return .remove(item: index(&r, p.items.count))
        case 5: return .speed(item: index(&r, p.items.count), speed(&r))
        case 6: return .fades(item: index(&r, p.items.count), fadeIn: maybe(&r) { fade(&$0) }, fadeOut: maybe(&r) { fade(&$0) })
        case 7: return .toggleSound(item: index(&r, p.items.count))
        case 8:
            let start: Double? = r.chance(0.5) ? time(&r, p) : nil
            return .trimSound(index(&r, p.sounds.count), start: start, end: start == nil || r.chance(0.3) ? time(&r, p) : nil)
        case 9: return .moveSound(index(&r, p.sounds.count), to: time(&r, p))
        case 10: return .removeSound(index(&r, p.sounds.count))
        case 11: return .soundFades(index(&r, p.sounds.count), fadeIn: maybe(&r) { fade(&$0) }, fadeOut: maybe(&r) { fade(&$0) })
        case 12: return .itemToLane(item: index(&r, p.items.count), at: time(&r, p), lane: lane(&r, p))
        case 13: return .laneToStoryline(overlay: index(&r, p.overlays.count), place: index(&r, p.items.count + 1))
        case 14:
            if r.chance(0.35) { return .addOverlay(kind: .picture, key: r.pick(world.pictures), at: time(&r, p), lane: lane(&r, p)) }
            return .addOverlay(kind: .video, key: r.pick(world.clips).key, at: time(&r, p), lane: lane(&r, p))
        case 15: return .addTitle(style: r.pick(Project.Title.Style.allCases), at: time(&r, p), lane: lane(&r, p))
        case 16: return .moveOverlay(index(&r, p.overlays.count), to: time(&r, p), lane: lane(&r, p))
        case 17:
            let start: Double? = r.chance(0.5) ? time(&r, p) : nil
            return .trimOverlay(index(&r, p.overlays.count), start: start, end: start == nil || r.chance(0.3) ? time(&r, p) : nil)
        case 18: return .removeOverlay(index(&r, p.overlays.count))
        case 19: return .overlaySpeed(index(&r, p.overlays.count), speed(&r))
        case 20: return .overlayFades(index(&r, p.overlays.count), fadeIn: maybe(&r) { fade(&$0) }, fadeOut: maybe(&r) { fade(&$0) })
        case 21: return .opacity(overlay: index(&r, p.overlays.count), r.pick([0, 1, 0.5, r.unit(), -0.2, 1.3]))
        case 22: return .title(overlay: index(&r, p.overlays.count), title(&r))
        case 23:
            let target: TimelineOp.Target = r.chance(0.5) ? .item(index(&r, p.items.count)) : .overlay(index(&r, p.overlays.count))
            return .transform(target, transform(&r))
        case 24: return .compactLanes
        case 25:
            return .moveChosen(overlays: r.some(of: p.overlays.count), sounds: r.some(of: p.sounds.count),
                               seconds: r.pick([0, p.frame, -p.frame, r.double(-5...5), -1000, 30]), lanes: r.pick([0, 0, 1, -1, 2, -3, 20]))
        case 26:
            // The box seldom takes half of everything: a few of each.
            func few(_ r: inout FuzzRandom, _ n: Int) -> [Int] { (0..<n).filter { _ in r.chance(0.2) } }
            return .removeChosen(items: few(&r, p.items.count), overlays: few(&r, p.overlays.count), sounds: few(&r, p.sounds.count))
        case 27:
            return .shape(r.pick([.openGate, .openGatePortrait, .landscape, .portrait, .square]), longEdge: r.pick([4216, 3840, 2560, 1920, 1280]))
        case 28: return .size(width: r.pick([r.int(1...9000), 1001, 15, 8192, 8194]), height: r.pick([r.int(1...9000), 999, 16, 2]))
        case 29: return .rate(r.pick(Project.frameRates))
        case 30: return .encoding(encoding(&r))
        default: return .rename(r.pick(["Walk", "  Été à Québec  ", "A", String(repeating: "long ", count: 30), "🎬 \"cut\" \\ one\n", ""]))
        }
    }

    /// The changes that make a crowded timeline, for a run that begins there rather than from nothing (which seldom
    /// fills a lane's side in a few hundred changes): a storyline of every clip and a picture, one clip's sound apart;
    /// every lane over the storyline taken at its start (seventeen) and every lane under it (sixteen), clips, pictures
    /// and titles in turn, one more asked for on each side, which has no lane left; and a second row of pieces further
    /// on, so that a move along a lane meets a neighbour.
    public static func crowded(world: FuzzWorld = .standard) -> [TimelineOp] {
        var ops: [TimelineOp] = world.clips.map { .addClip(key: $0.key, at: nil) }
        if let picture = world.pictures.first { ops.append(.addPicture(key: picture, at: 1)) }
        ops.append(.toggleSound(item: 0))
        let clips = world.clips.filter { $0.duration >= 1 }.map(\.key)
        func piece(_ n: Int, at: Double, lane: Int) -> TimelineOp {
            switch n % 3 {
            case 0 where !clips.isEmpty: .addOverlay(kind: .video, key: clips[(n / 3) % clips.count], at: at, lane: lane)
            case 1 where !world.pictures.isEmpty: .addOverlay(kind: .picture, key: world.pictures[(n / 3) % world.pictures.count], at: at, lane: lane)
            default: .addTitle(style: Project.Title.Style.allCases[n % Project.Title.Style.allCases.count], at: at, lane: lane)
            }
        }
        let over = Project.lanes.upperBound + 1, under = -Project.lanes.lowerBound
        for n in 0...over { ops.append(piece(n, at: 0.5, lane: 0)) }
        for n in 0...under { ops.append(piece(n + 1, at: 0.5, lane: -1)) }
        for n in 0..<6 { ops.append(piece(n + 2, at: 6, lane: n % 2 == 0 ? n / 2 : -(n / 2) - 1)) }
        return ops
    }

    static func add(_ r: inout FuzzRandom, _ p: Project, _ world: FuzzWorld) -> TimelineOp {
        let at: Int? = r.chance(0.5) ? nil : index(&r, p.items.count + 1)
        if r.chance(0.2) { return .addPicture(key: r.pick(world.pictures), at: at) }
        return .addClip(key: r.pick(world.clips).key, at: at)
    }

    static func maybe<T>(_ r: inout FuzzRandom, _ make: (inout FuzzRandom) -> T) -> T? { r.chance(0.65) ? make(&r) : nil }

    /// A place among `count` pieces: mostly one that is there, now and then one that isn't.
    static func index(_ r: inout FuzzRandom, _ count: Int) -> Int {
        if count <= 0 || r.chance(0.04) { return r.pick([-1, count, count + 3]) }
        return r.pick([0, count - 1, r.int(0...(count - 1)), r.int(0...(count - 1))])
    }

    /// A moment of the timeline.
    static func time(_ r: inout FuzzRandom, _ p: Project) -> Double {
        let f = p.frame
        var marks: [Double] = [0, p.duration, p.length] + p.starts
        for s in p.sounds { marks += [s.atS, s.endS] }
        for o in p.overlays { marks += [o.atS, o.endS] }
        switch r.int(0...11) {
        case 0: return 0
        case 1, 2: return r.pick(marks)
        case 3, 4: return r.pick(marks) + r.pick([-f, f, -f / 2, f / 2, -1e-9, 1e-9, 2 * f, -2 * f, 1, -1])
        case 5: return -r.double(0...2)
        case 6: return p.length + r.double(0...30)
        case 7, 8: return (r.double(0...max(p.length, 1)) / f).rounded() * f
        default: return r.double(0...max(p.length + 1, 1))
        }
    }

    /// A second of a clip `duration` long.
    static func clipTime(_ r: inout FuzzRandom, _ duration: Double, frame f: Double) -> Double {
        switch r.int(0...9) {
        case 0: return 0
        case 1: return duration
        case 2: return duration + r.pick([f, 1, 100])
        case 3: return -r.pick([f, 1])
        case 4: return r.pick([f, duration - f, duration / 2, f / 2])
        case 5, 6: return (r.double(0...duration) / f).rounded() * f
        default: return r.double(0...duration)
        }
    }

    static func speed(_ r: inout FuzzRandom) -> Double {
        switch r.int(0...11) {
        case 0: return Project.speeds.lowerBound
        case 1: return Project.speeds.upperBound
        case 2: return exp(r.double(log(0.1)...log(16)))
        case 3: return r.pick([0.01, 0, -1, 100])
        default: return r.pick(Project.speedChoices)
        }
    }

    static func fade(_ r: inout FuzzRandom) -> Double {
        switch r.int(0...7) {
        case 0: return r.double(0...6)
        case 1: return r.pick([-1, 30, 1e-9])
        default: return r.pick(Project.fadeChoices)
        }
    }

    /// A lane to ask for: the storyline's neighbours, one beside those in use, the farthest allowed, and past them.
    static func lane(_ r: inout FuzzRandom, _ p: Project) -> Int {
        switch r.int(0...11) {
        case 0, 1, 2, 3: return 0
        case 4, 5: return -1
        case 6: return p.overlayLanes
        case 7: return -p.lanesBelow - 1
        case 8: return r.pick([16, -16, 17, -17, 40, -40])
        default: return r.int(-3...3)
        }
    }

    static func transform(_ r: inout FuzzRandom) -> Project.Transform {
        if r.chance(0.15) { return Project.Transform() }
        var t = Project.Transform()
        if r.chance(0.7) { (t.x, t.y) = (r.double(-1.5...1.5), r.double(-1.5...1.5)) }
        if r.chance(0.6) {
            let s = Project.Transform.scales
            t.scale = r.pick([s.lowerBound, s.upperBound, exp(r.double(log(s.lowerBound)...log(s.upperBound)))])
        }
        if r.chance(0.5) { t.rotation = r.pick([90, -90, 180, r.double(-360...360)]) }
        if r.chance(0.4) {
            let most = 1 - Project.Transform.Crop.least
            let left = r.double(0...most), top = r.double(0...most)
            t.crop = .init(left: left, top: top, right: r.double(0...(most - left)), bottom: r.double(0...(most - top)))
        }
        return t
    }

    static func title(_ r: inout FuzzRandom) -> Project.Title {
        Project.Title(
            text: r.pick(["Title", "", "Léo\nDirector", "🎬 Ça tourne", "שלום", String(repeating: "A long line of words ", count: 12), "a\n\n\nb"]),
            style: r.pick(Project.Title.Style.allCases), size: r.pick([0.01, 0.5, 0.06, r.double(0.01...0.5)]),
            colour: r.pick(["#ffffff", "#000000", "#ff8800", "#12ab9f"]), box: r.chance(0.5), bold: r.chance(0.5),
            align: r.pick(Project.Title.Align.allCases))
    }

    static func encoding(_ r: inout FuzzRandom) -> Encoding {
        Encoding(colour: r.pick(ColourSpace.allCases), video: r.pick(VideoCodec.allCases),
                 videoMbps: r.pick([0] + Encoding.videoMbpsChoices), audio: r.pick(AudioCodec.allCases),
                 sampleRate: r.pick(Encoding.sampleRates), audioKbps: r.pick(Encoding.audioKbpsChoices),
                 fill: r.chance(0.5), sdrAsOnSDR: r.chance(0.3))
    }
}
