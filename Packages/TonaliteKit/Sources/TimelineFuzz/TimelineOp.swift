// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Every change a person can make to a timeline, as a value (docs/TESTING.md, "The engine"): the fuzz tests draw
// sequences of them, apply them, check the timeline after each, and shrink a sequence that breaks it to the few steps
// that matter. Each is applied as the timeline's page applies it (App/Tonalite/VideoEditor.swift's `VideoModel`: the
// library's duration for a clip's trim, a day for a picture's, the box's removal by index from the last, an opacity
// kept from 0 to 1, a transform that moves nothing kept as none), so that what breaks here breaks there. A step that
// names a piece that isn't there does nothing, as a tap on nothing does, which is what lets a sequence be shrunk by
// taking steps out. Plain Swift, tested on Linux.

import Cut
import Foundation

/// The clips and pictures there are to put on a timeline: the library, as the page knows it.
public struct FuzzWorld: Sendable {
    public struct Clip: Sendable, Equatable {
        public var key: String
        public var duration: Double
        public init(_ key: String, _ duration: Double) { (self.key, self.duration) = (key, duration) }
    }

    public var clips: [Clip]
    public var pictures: [String]

    public init(clips: [Clip], pictures: [String]) { (self.clips, self.pictures) = (clips, pictures) }

    public func duration(_ key: String) -> Double? { clips.first { $0.key == key }?.duration }
    public var durations: [String: Double] { Dictionary(clips.map { ($0.key, $0.duration) }, uniquingKeysWith: { a, _ in a }) }

    /// A library of every kind of clip: one of a few frames, one of half a second, ones of seconds, one of minutes,
    /// one whose length is no round number, and two pictures.
    public static let standard = FuzzWorld(
        clips: [Clip("Videos/blink.mov", 0.05), Clip("Videos/short.mov", 0.5), Clip("Videos/a.mov", 3),
                Clip("Takes/run-1/take-01/developed.mov", 12.4), Clip("Videos/b.mov", 7.0 / 3), Clip("Videos/long.mov", 95.25)],
        pictures: ["0f3a9c5e7b1d", "a1b2c3d4e5f6"])

    /// Where a piece came from, as the page says it when it is added (`VideoModel.source(of:)`).
    public func source(_ key: String) -> Project.Source {
        if key.hasPrefix("Takes/") {
            return Project.Source(device: "Fuzz’s iPhone", name: "take-01", take: .init(day: "2026-12-17", take: "run-1/take-01", size: "full"))
        }
        if pictures.contains(key) { return Project.Source(device: "Fuzz’s iPhone", name: key, path: "Pictures/\(key).heic") }
        return Project.Source(device: "Fuzz’s iPhone", name: key)
    }
}

public enum TimelineOp: Equatable, Sendable {
    /// What the Transform tool is on.
    public enum Target: Equatable, Sendable {
        case item(Int)
        case overlay(Int)
    }

    // The storyline.
    case addClip(key: String, at: Int?)
    case addPicture(key: String, at: Int?)
    case split(at: Double)
    case trim(item: Int, inS: Double?, outS: Double?)
    case move(item: Int, to: Int)
    case remove(item: Int)
    case speed(item: Int, Double)
    case fades(item: Int, fadeIn: Double?, fadeOut: Double?)
    /// The button that separates a clip's sound, or brings it back where it is apart.
    case toggleSound(item: Int)
    // The sounds apart.
    case trimSound(Int, start: Double?, end: Double?)
    case moveSound(Int, to: Double)
    case removeSound(Int)
    case soundFades(Int, fadeIn: Double?, fadeOut: Double?)
    // The lanes over and under the storyline.
    case itemToLane(item: Int, at: Double, lane: Int)
    case laneToStoryline(overlay: Int, place: Int)
    case addOverlay(kind: Project.Overlay.Kind, key: String, at: Double, lane: Int)
    case addTitle(style: Project.Title.Style, at: Double, lane: Int)
    case moveOverlay(Int, to: Double, lane: Int)
    case trimOverlay(Int, start: Double?, end: Double?)
    case removeOverlay(Int)
    case overlaySpeed(Int, Double)
    case overlayFades(Int, fadeIn: Double?, fadeOut: Double?)
    case opacity(overlay: Int, Double)
    case title(overlay: Int, Project.Title)
    case transform(Target, Project.Transform)
    case compactLanes
    // The box: those it chose moved together, or removed.
    case moveChosen(overlays: [Int], sounds: [Int], seconds: Double, lanes: Int)
    case removeChosen(items: [Int], overlays: [Int], sounds: [Int])
    // The timeline's settings.
    case shape(Project.Shape, longEdge: Int)
    case size(width: Int, height: Int)
    case rate(Int)
    case encoding(Encoding)
    case rename(String)

    /// As Swift writes it, to paste into a test.
    public var swift: String { "." + String(describing: self).replacingOccurrences(of: "TimelineFuzz.TimelineOp.Target", with: "") }

    /// A picture in the storyline is trimmed with no clip to run out of: a day, as the page gives it.
    public static let pictureLimit = 24.0 * 3600

    public func apply(to p: inout Project, world: FuzzWorld) {
        switch self {
        case .addClip(let key, let at):
            guard let d = world.duration(key) else { return }
            let i = min(max(0, at ?? p.items.count), p.items.count)
            p.add(key: key, duration: d, at: i)
            p.items[i].from = world.source(key)
        case .addPicture(let key, let at):
            let i = min(max(0, at ?? p.items.count), p.items.count)
            p.addPicture(key: key, at: i)
            p.items[i].from = world.source(key)
        case .split(let time):
            p.split(at: time)
        case .trim(let i, let inS, let outS):
            guard p.items.indices.contains(i) else { return }
            guard let d = p.items[i].kind == .video ? world.duration(p.items[i].key) : Self.pictureLimit else { return }
            p.trim(i, inS: inS, outS: outS, clipDuration: d)
        case .move(let i, let to):
            guard p.items.indices.contains(i), i != to else { return }
            p.move(from: i, to: to)
        case .remove(let i):
            p.remove(at: i)
        case .speed(let i, let speed):
            p.setSpeed(i, speed)
        case .fades(let i, let fadeIn, let fadeOut):
            p.setFades(i, in: fadeIn, out: fadeOut)
        case .toggleSound(let i):
            guard p.items.indices.contains(i) else { return }
            if p.items[i].soundApart { p.rejoinSound(i) } else { p.separateSound(i) }
        case .trimSound(let j, let start, let end):
            guard p.sounds.indices.contains(j), let d = world.duration(p.sounds[j].key) else { return }
            p.trimSound(j, start: start, end: end, clipDuration: d)
        case .moveSound(let j, let at):
            p.moveSound(j, to: at)
        case .removeSound(let j):
            p.removeSound(j)
        case .soundFades(let j, let fadeIn, let fadeOut):
            p.setSoundFades(j, in: fadeIn, out: fadeOut)
        case .itemToLane(let i, let at, let lane):
            p.itemToLane(i, at: at, lane: lane)
        case .laneToStoryline(let k, let place):
            p.laneToStoryline(k, at: place)
        case .addOverlay(let kind, let key, let at, let lane):
            guard kind != .title else { return }
            guard let length = kind == .video ? world.duration(key) : Project.pictureSeconds else { return }
            let k = p.addOverlay(kind, key: key, outS: length, at: at, lane: lane)
            p.overlays[k].from = world.source(key)
        case .addTitle(let style, let at, let lane):
            p.addTitle(style, at: at, lane: lane)
        case .moveOverlay(let k, let at, let lane):
            p.moveOverlay(k, to: at, lane: lane)
        case .trimOverlay(let k, let start, let end):
            guard p.overlays.indices.contains(k) else { return }
            let o = p.overlays[k]
            p.trimOverlay(k, start: start, end: end, clipDuration: o.kind == .video ? world.duration(o.key) : nil)
        case .removeOverlay(let k):
            p.removeOverlay(k)
        case .overlaySpeed(let k, let speed):
            p.setOverlaySpeed(k, speed)
        case .overlayFades(let k, let fadeIn, let fadeOut):
            p.setOverlayFades(k, in: fadeIn, out: fadeOut)
        case .opacity(let k, let value):
            guard p.overlays.indices.contains(k) else { return }
            p.overlays[k].opacity = min(max(value, 0), 1)
        case .title(let k, let title):
            guard p.overlays.indices.contains(k), p.overlays[k].kind == .title else { return }
            p.overlays[k].title = title
        case .transform(let target, let t):
            switch target {
            case .item(let i):
                guard p.items.indices.contains(i) else { return }
                p.items[i].transform = t.isIdentity ? nil : t
            case .overlay(let k):
                guard p.overlays.indices.contains(k) else { return }
                p.overlays[k].transform = t.isIdentity ? nil : t
            }
        case .compactLanes:
            p.compactLanes()
        case .moveChosen(let overlays, let sounds, let seconds, let lanes):
            p.moveChosen(overlays: overlays, sounds: sounds, by: seconds, lanes: lanes)
        case .removeChosen(let items, let overlays, let sounds):
            // From the last of each list, so the indices left stay right.
            for i in Set(items).sorted(by: >) { p.remove(at: i) }
            for k in Set(overlays).sorted(by: >) where p.overlays.indices.contains(k) { p.overlays.remove(at: k) }
            for j in Set(sounds).sorted(by: >) { p.removeSound(j) }
            p.compactLanes()
        case .shape(let shape, let longEdge):
            (p.width, p.height) = Project.frame(shape, longEdge: longEdge, current: (p.width, p.height))
        case .size(let width, let height):
            (p.width, p.height) = Project.frame(.custom, longEdge: 0, current: (width, height))
        case .rate(let fps):
            (p.fpsNum, p.fpsDen) = (fps, 1)
        case .encoding(let encoding):
            p.encoding = encoding
        case .rename(let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { p.name = String(trimmed.prefix(80)) }
        }
    }
}

extension Project {
    /// Those the box chose moved together, as the page moves them (`VideoModel.moveChosen`): the overlays and sounds
    /// by `seconds` (the overlays up or down `lanes` too), as far as the earliest can go.
    mutating func moveChosen(overlays chosen: [Int], sounds chosenSounds: [Int], by seconds: Double, lanes: Int) {
        let ks = Set(chosen).filter(overlays.indices.contains)
        let js = Set(chosenSounds).filter(sounds.indices.contains)
        guard !ks.isEmpty || !js.isEmpty else { return }
        let earliest = (ks.map { overlays[$0].atS } + js.map { sounds[$0].atS }).min() ?? 0
        let dt = max(seconds, -earliest)
        let order = ks.sorted {
            let (a, b) = (overlays[$0].lane, overlays[$1].lane)
            return a != b ? (lanes > 0 ? a > b : a < b) : $0 < $1
        }
        let ids = order.map { overlays[$0].id }
        for id in ids {
            guard let k = overlays.firstIndex(where: { $0.id == id }) else { continue }
            moveOverlay(k, to: overlays[k].atS + dt, lane: overlays[k].lane + lanes)
        }
        for j in js.sorted() { moveSound(j, to: sounds[j].atS + dt) }
    }
}
