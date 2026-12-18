// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the timeline's fuzz test broke (Tests/FuzzTests, docs/TESTING.md), each as the few changes it was shrunk to,
// named for what went wrong: a picture in the storyline given a sound, a speed or a cut from later; fades left longer
// than a piece trimmed shorter; a dip to black where a faded clip is cut; overlays past the last lane a file holds;
// two overlays moved together changing their order; a piece shorter than a frame trimmed out of its clip, over its
// neighbour or before the timeline's start; overlays read over one another; an overlay read without an id.

import Foundation
@testable import Cut
import Testing

private func read(_ p: Project) throws -> Project {
    try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
}

/// Seed 3: `.addPicture`, `.toggleSound(item: 0)`. The picture was marked as silent and a "sound" of a picture's key
/// lay under the storyline, which the checks before an export then refused ("no such clip").
@Test func aPictureHasNoSoundToSeparate() throws {
    var p = Project(id: "p", name: "T")
    p.addPicture(key: "pic")
    let separated = p.separateSound(0)
    #expect(separated == nil)
    #expect(p.sounds.isEmpty && !p.items[0].soundApart)
    try p.validate(durations: [:])
    // One written so before reads without it.
    let old = #"{"id":"p","name":"T","items":[{"kind":"picture","key":"pic","in_s":0,"out_s":4,"sound_apart":true}]}"#
    #expect(try JSONDecoder().decode(Project.self, from: Data(old.utf8)).items[0].soundApart == false)
}

/// Seed 1: `.addPicture`, `.trim(item: 0, inS: 1.5)`. A picture's cut is from 0 for as long as it shows ("in 0 and
/// out its length"): its start trimmed left it cut from 1.5, which a reader that shows it for `out_s` plays longer.
@Test func aPictureTrimmedAtItsStartIsStillCutFromZero() throws {
    var p = Project(id: "p", name: "T")
    p.addPicture(key: "pic")
    p.trim(0, inS: 1.5, clipDuration: 24 * 3600)
    #expect(p.items[0].inS == 0 && p.items[0].outS == 2.5 && p.duration == 2.5)
    // Its end as before; both at once, a cut from 1 to 2 is a second from 0.
    p.trim(0, outS: 6, clipDuration: 24 * 3600)
    #expect(p.items[0].inS == 0 && p.items[0].outS == 6)
    p.trim(0, inS: 1, outS: 2, clipDuration: 24 * 3600)
    #expect(p.items[0].inS == 0 && p.items[0].outS == 1)
    // Never shorter than a frame, nor longer than it may be.
    p.trim(0, inS: 50, clipDuration: 24 * 3600)
    #expect(p.items[0].outS == p.frame)
    p.trim(0, outS: 1e9, clipDuration: 24 * 3600)
    #expect(p.items[0].outS == 24 * 3600)
    // Cut in two, each half shows from 0 for its share.
    p.trim(0, outS: 4, clipDuration: 24 * 3600)
    let cut = p.split(at: 1)
    #expect(cut)
    #expect(p.items.map(\.inS) == [0, 0] && p.items.map(\.outS) == [1, 3] && p.items[0].id != p.items[1].id)
    #expect(try read(p) == p)
    // One written with a cut from later keeps the length it showed for, in the storyline and on a lane.
    let old = #"{"id":"p","name":"T","items":[{"kind":"picture","key":"pic","in_s":1.5,"out_s":4}],"overlays":[{"kind":"picture","key":"pic","in_s":1,"out_s":4,"at_s":2,"lane":0}]}"#
    let back = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
    #expect(back.items[0].inS == 0 && back.items[0].outS == 2.5)
    #expect(back.overlays[0].inS == 0 && back.overlays[0].outS == 3 && back.overlays[0].endS == 5)
}

/// Seed 12: `.addPicture`, `.speed(item: 0, 2)`, `.itemToLane(item: 0, …)`. The Speed menu gave a storyline picture a
/// speed; moved to a lane it showed for 2 s, and for 4 s once the timeline was saved and read (a lane's picture is
/// read at no speed), so its history's versions no longer matched their files.
@Test func aPictureHasNoSpeed() throws {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 5)
    p.addPicture(key: "pic")
    p.setSpeed(1, 2)
    #expect(p.items[1].speed == 1 && p.items[1].duration == 4)
    p.setSpeed(0, 2)
    #expect(p.items[0].speed == 2, "a clip's speed is set as before")
    let moved = p.itemToLane(1, at: 1, lane: 0)
    let k = try #require(moved)
    #expect(p.overlays[k].speed == 1 && p.overlays[k].duration == 4)
    #expect(try read(p) == p)
    // One written with a speed keeps the length it showed for.
    let old = #"{"id":"p","name":"T","items":[{"kind":"picture","key":"pic","in_s":0,"out_s":4,"speed":2}],"overlays":[{"kind":"picture","key":"pic","out_s":4,"at_s":0,"lane":0,"speed":4}]}"#
    var back = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
    #expect(back.items[0].speed == 1 && back.items[0].outS == 2 && back.overlays[0].speed == 1 && back.overlays[0].outS == 1)
    // And moved to a lane and back, a picture is what it was.
    let was = back.items[0]
    let onLane = back.itemToLane(0, at: 3, lane: -1)
    let lane = try #require(onLane)
    let inStoryline = back.laneToStoryline(lane, at: 0)
    let i = try #require(inStoryline)
    #expect(back.items[i].outS == was.outS && back.items[i].inS == 0 && back.items[i].speed == 1 && back.items[i].kind == .picture)
}

/// Seeds 2, 5, 6…: `.fades(item: 0, fadeIn: 2, fadeOut: 2)` then a trim to under 4 s. The fades stayed 2 s each on a
/// piece 1 s long: the picture never reached full brightness and the sound's ramps overlapped.
@Test func fadesStayWithinAPieceTrimmedShorter() {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.setFades(0, in: 2, out: 2)
    p.separateSound(0)
    p.setSoundFades(0, in: 2, out: 2)
    let k = p.addOverlay(.video, key: "b", outS: 10, at: 0)
    p.setOverlayFades(k, in: 2, out: 2)
    let t = p.addTitle(.plain, at: 20)
    p.setOverlayFades(t, in: 2, out: 2)

    p.trim(0, outS: 1, clipDuration: 10)
    p.trimSound(0, end: 1, clipDuration: 10)
    p.trimOverlay(k, end: 1, clipDuration: 10)
    p.trimOverlay(t, start: 23)
    for (name, length, fadeIn, fadeOut) in [("clip", p.items[0].duration, p.items[0].fadeIn, p.items[0].fadeOut),
                                            ("sound", p.sounds[0].duration, p.sounds[0].fadeIn, p.sounds[0].fadeOut),
                                            ("overlay", p.overlays[k].duration, p.overlays[k].fadeIn, p.overlays[k].fadeOut),
                                            ("title", p.overlays[t].duration, p.overlays[t].fadeIn, p.overlays[t].fadeOut)] {
        #expect(abs(length - 1) < 1e-9, "\(name)")
        #expect(fadeIn + fadeOut <= length + 1e-9 && fadeIn == fadeOut && fadeIn > 0, "\(name) is \(length) s and fades over \(fadeIn) + \(fadeOut) s")
    }
    // Trimmed from the start too, a clip and a sound.
    var q = Project(id: "q", name: "T")
    q.add(key: "a", duration: 10)
    q.setFades(0, in: 2, out: 1)
    q.trim(0, inS: 8, clipDuration: 10)
    #expect(q.items[0].fadeIn + q.items[0].fadeOut <= 2 + 1e-9)
    // A fade that fits is left as it is.
    q.setFades(0, in: 0.5, out: 0.25)
    q.trim(0, inS: 8.5, clipDuration: 10)
    #expect(q.items[0].fadeIn == 0.5 && q.items[0].fadeOut == 0.25)
}

/// Found by the rule that a cut alone changes nothing of what plays: both halves of a clip that faded in and out kept
/// both fades, so the picture went to black and came back at the cut, and the sound dipped.
/// (Since 2026-12-18 the person chooses what the cut's edges do, `Project.CutFade`: this is the plain cut, "None".)
@Test func aCutLeavesNoDipWhereAFadedClipIsCut() {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.setFades(0, in: 1, out: 2)
    let cut = p.split(at: 4)
    #expect(cut)
    #expect(p.items[0].fadeIn == 1 && p.items[0].fadeOut == 0)
    #expect(p.items[1].fadeIn == 0 && p.items[1].fadeOut == 2)
    // What shows at each moment is what showed before the cut.
    for t in stride(from: 0.0, through: 10, by: 0.25) {
        let was = Project.faded(at: t, length: 10, fadeIn: 1, fadeOut: 2)
        let half = t < 4 ? p.items[0] : p.items[1]
        let now = Project.faded(at: t < 4 ? t : t - 4, length: half.duration, fadeIn: half.fadeIn, fadeOut: half.fadeOut)
        #expect(abs(was - now) < 1e-9, "at \(t) s")
    }
    // A fade longer than its half ends at the cut: no half holds more than itself.
    var q = Project(id: "q", name: "T")
    q.add(key: "a", duration: 10)
    q.setFades(0, in: 6, out: 0)
    let cutEarly = q.split(at: 2)
    #expect(cutEarly)
    #expect(q.items[0].fadeIn == 2 && q.items[1].fadeIn == 0)
}

/// From reading `freeLane`, and then the fuzz from a crowded timeline: an eighteenth overlay at one time went to lane
/// 17, which a timeline's file doesn't hold (read as 16): saved and opened again, two overlays lay on one lane over
/// one another, the timeline drawing one over the other and the film playing them one after the other.
@Test func anOverlayPastTheLastLaneGoesWhereThereIsRoom() throws {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 20)
    for _ in 0..<17 { p.addTitle(.plain, at: 1) }
    #expect(p.overlays.map(\.lane) == Array(0...16))
    // One more over the storyline at that time: no lane is left, so it lies after the last lane's.
    let k = p.addTitle(.plain, at: 1)
    #expect(Project.lanes.contains(p.overlays[k].lane) && p.overlays[k].lane == 16 && p.overlays[k].atS == 5)
    // Under the storyline there is room still.
    let under = p.addOverlay(.picture, key: "pic", outS: 4, at: 1, lane: -1)
    #expect(p.overlays[under].lane == -1 && p.overlays[under].atS == 1)
    // Asked for a lane past the last, one free lane below it is taken.
    var q = Project(id: "q", name: "T")
    q.addTitle(.plain, at: 0, lane: 40)
    q.addTitle(.plain, at: 0, lane: -40)
    #expect(q.overlays.map(\.lane) == [0, -1])
    for candidate in [p, q] {
        for (i, a) in candidate.overlays.enumerated() {
            #expect(Project.lanes.contains(a.lane))
            for b in candidate.overlays[(i + 1)...] where a.lane == b.lane { #expect(!a.meets(b)) }
        }
        #expect(try read(candidate) == candidate)
    }
    // Moved where every lane is taken, an overlay stays where it is; so does one slowed into its neighbours.
    let before = p
    p.moveOverlay(k, to: 1, lane: 3)
    #expect(p == before)
    var r = Project(id: "r", name: "T")
    for _ in 0..<17 { r.addOverlay(.video, key: "b", outS: 2, at: 0) }
    let last = r.addOverlay(.video, key: "b", outS: 2, at: 2, lane: 16)
    #expect(r.overlays[last].lane == 16 && r.overlays[last].atS == 2)
    let crowded = r
    r.setOverlaySpeed(16, 0.5)
    #expect(r == crowded, "slower, it would run over the one after it, and every other lane is taken")
    r.setOverlaySpeed(16, 2)
    #expect(r.overlays[16].speed == 2 && r.overlays[16].lane == 16)
}

/// From reading the box's move (App/Tonalite/VideoEditor.swift, `moveChosen`, which moved its overlays one at a time,
/// the lanes closing up after each): two overlays one over the other, chosen and dragged up a lane, changed places,
/// the one that covered now covered.
@Test func overlaysMovedTogetherKeepTheirOrder() {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 20)
    let under = p.addOverlay(.video, key: "b", outS: 4, at: 2)
    let over = p.addOverlay(.picture, key: "pic", outS: 4, at: 3)
    #expect(p.overlays[under].lane == 0 && p.overlays[over].lane == 1)
    for lanes in [1, 3, -1, 0] {
        var q = p
        q.moveTogether(overlays: [under, over], by: 1.5, lanes: lanes)
        #expect(q.overlays[under].lane < q.overlays[over].lane, "moved \(lanes) lanes")
        #expect(q.overlays[under].atS == 3.5 && q.overlays[over].atS == 4.5)
    }
    // Under the storyline both, the one that was nearest it still is.
    var q = p
    q.moveTogether(overlays: [over, under], by: 0, lanes: -2)
    #expect(q.overlays[under].lane == -2 && q.overlays[over].lane == -1)
    // Onto another overlay: the lower goes over it, the upper stays over the lower.
    var r = p
    let other = r.addOverlay(.video, key: "c", outS: 4, at: 10)
    #expect(r.overlays[other].lane == 0)
    r.moveTogether(overlays: [under, over], by: 8, lanes: 0)
    #expect(r.overlays[other].lane == 0 && r.overlays[under].lane == 1 && r.overlays[over].lane == 2)
    // No earlier than the timeline's start, all by as much; a sound with them.
    var s = p
    s.separateSound(0)
    s.moveSound(0, to: 6)
    s.moveTogether(overlays: [under, over], sounds: [0], by: -30, lanes: 0)
    #expect(s.overlays[under].atS == 0 && s.overlays[over].atS == 1 && s.sounds[0].atS == 4)
    // Where one of them has no lane to go to (seventeen lie there already), none moves.
    var full = Project(id: "f", name: "T")
    for _ in 0..<17 { full.addTitle(.plain, at: 0) }
    full.addTitle(.plain, at: 10)
    full.addTitle(.plain, at: 10)
    #expect(full.overlays[17].lane == 0 && full.overlays[18].lane == 1)
    let was = full
    full.moveTogether(overlays: [17, 18], by: -10, lanes: 0)
    #expect(full == was)
    // Dragged past the last lane, they go as far as there are lanes, their order kept.
    full.moveTogether(overlays: [17, 18], by: 0, lanes: 40)
    #expect(full.overlays[17].lane == 15 && full.overlays[18].lane == 16)
}

/// Seeds of the soak, shrunk: a sound or an overlay made shorter than a frame (by its speed, or the timeline's rate)
/// and then trimmed. Its start went before the timeline's start or its clip's, its end past its clip's end or over the
/// next overlay on its lane.
@Test func aPieceShorterThanAFrameIsTrimmedWithinItsClipAndItsNeighbours() {
    // A sound of a clip of 0.05 s at 16×: 3 ms long, a frame being 17 ms.
    var p = Project(id: "p", name: "T")
    p.add(key: "blink", duration: 0.05)
    p.setSpeed(0, 16)
    p.separateSound(0)
    p.trimSound(0, start: 0.001, clipDuration: 0.05)
    #expect(p.sounds[0].atS >= 0 && p.sounds[0].inS >= 0 && p.sounds[0].outS <= 0.05)
    p.trimSound(0, end: 1, clipDuration: 0.05)
    #expect(p.sounds[0].outS <= 0.05 && p.sounds[0].outS > p.sounds[0].inS)
    #expect(throws: Never.self) { try p.validate(durations: ["blink": 0.05]) }

    // An overlay short of a frame between two neighbours, at a rate of 24 after one of 120.
    var q = Project(id: "q", name: "T")
    q.fpsNum = 120
    q.add(key: "a", duration: 20)
    let first = q.addOverlay(.video, key: "b", outS: 2, at: 0)
    let short = q.addOverlay(.video, key: "c", outS: 0.01, at: 2)
    let next = q.addOverlay(.video, key: "b", inS: 2, outS: 4, at: 2.01)
    #expect(q.overlays.map(\.lane) == [0, 0, 0])
    q.fpsNum = 24
    q.trimOverlay(short, end: 2.005, clipDuration: 0.01)
    #expect(q.overlays[short].endS <= q.overlays[next].atS + 1e-9 && q.overlays[short].outS <= 0.01 + 1e-12)
    q.trimOverlay(short, start: 2.004, clipDuration: 0.01)
    #expect(q.overlays[short].atS >= q.overlays[first].endS - 1e-9 && q.overlays[short].inS >= 0)
    #expect(!q.overlays[short].meets(q.overlays[first]) && !q.overlays[short].meets(q.overlays[next]))
    // One at the timeline's start stays at or after it.
    var r = Project(id: "r", name: "T")
    r.fpsNum = 120
    let k = r.addOverlay(.picture, key: "pic", outS: 0.01, at: 0)
    r.fpsNum = 24
    r.trimOverlay(k, start: 0.005)
    #expect(r.overlays[k].atS >= 0 && r.overlays[k].outS > 0)
}

/// Two devices' changes merged by the server can put two overlays on one lane at one time, and a lane past the last
/// is read as the last: read so, the film played one after the other and the timeline drew them on top of each other.
@Test func overlaysReadOverOneAnotherAreMovedApart() throws {
    let json = #"""
    {"id":"p","name":"T","items":[{"key":"a","in_s":0,"out_s":20}],"overlays":[
      {"id":"one","kind":"video","key":"b","in_s":0,"out_s":4,"at_s":1,"lane":0},
      {"id":"two","kind":"picture","key":"pic","in_s":0,"out_s":4,"at_s":3,"lane":0},
      {"id":"three","kind":"title","key":"title","out_s":4,"at_s":0,"lane":20},
      {"id":"four","kind":"title","key":"title","out_s":4,"at_s":2,"lane":31}]}
    """#
    let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(p.overlays.map(\.id) == ["one", "two", "three", "four"])
    #expect(p.overlays.map(\.lane) == [0, 1, 16, 15], "the later of two goes to the nearest free lane; the first stays")
    #expect(p.overlays.map(\.atS) == [1, 3, 0, 2])
    #expect(try read(p) == p)
}

/// `ProjectStore` gives ids, once and in the file, to a timeline written without them; it passed over the overlays, so
/// an overlay without an id was another overlay at every read (a server merging by id would never match it).
@Test func anOverlayReadWithoutAnIdKeepsTheOneItIsGiven() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ProjectStore(folder: folder)
    let json = #"{"id":"p1","name":"T","items":[{"id":"i","key":"a","in_s":0,"out_s":2}],"overlays":[{"kind":"picture","key":"pic","out_s":4,"at_s":0,"lane":0}]}"#
    try Data(json.utf8).write(to: folder.appendingPathComponent("p1.json"))
    let first = try store.get("p1"), second = try store.get("p1")
    #expect(first.overlays[0].id == second.overlays[0].id)
    #expect(first.items[0].id == "i")
}

// MARK: The fades at a cut (the owner, 2026-12-18)

/// The owner, 2026-12-18: "Cutting a faded clip should open a dialog bubble that points to the cut and asks the user
/// if they want to fade left, fade right, both or none." The clip's own fades stay at its two ends in every case; at
/// the cut, the left piece fades out into it, the right piece fades in from it, both, or neither.
@Test("A cut fades left, right, both or not at all, as chosen", arguments: Project.CutFade.allCases)
func aCutFadesAsChosen(fade: Project.CutFade) {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.setFades(0, in: 1, out: 2)
    let cut = p.split(at: 4, fade: fade)
    #expect(cut)
    // The clip's own: the fade in at the first piece's start, the fade out at the second's end.
    #expect(p.items[0].fadeIn == 1 && p.items[1].fadeOut == 2)
    // At the cut: the fade out's length left of it, the fade in's right of it.
    let (left, right): (Double, Double) = switch fade {
    case .none: (0, 0)
    case .left: (2, 0)
    case .right: (0, 1)
    case .both: (2, 1)
    }
    #expect(p.items[0].fadeOut == left && p.items[1].fadeIn == right)
    #expect(p.duration == 10 && p.items[0].outS == 4 && p.items[1].inS == 4)
}

@Test func aCutWithNoChoiceMadeIsAPlainCut() {
    var p = Project(id: "p", name: "T"), q = Project(id: "p", name: "T")
    for i in 0..<2 {
        var t = i == 0 ? p : q
        t.add(key: "a", duration: 10)
        t.setFades(0, in: 1, out: 2)
        if i == 0 { p = t } else { q = t }
    }
    p.split(at: 4)
    q.split(at: 4, fade: .none)
    #expect(p.items.map(\.fadeIn) == q.items.map(\.fadeIn) && p.items.map(\.fadeOut) == q.items.map(\.fadeOut))
    #expect(p.items[0].fadeOut == 0 && p.items[1].fadeIn == 0)
}

@Test func aClipWithOneFadeLendsItsLengthToBothSidesOfACut() {
    // Only a fade in: its length for the left edge too.
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.setFades(0, in: 0.5)
    p.split(at: 4, fade: .both)
    #expect(p.items[0].fadeIn == 0.5 && p.items[0].fadeOut == 0.5 && p.items[1].fadeIn == 0.5 && p.items[1].fadeOut == 0)
    // Only a fade out: its length for the right edge too.
    var q = Project(id: "q", name: "T")
    q.add(key: "a", duration: 10)
    q.setFades(0, out: 0.75)
    q.split(at: 4, fade: .both)
    #expect(q.items[0].fadeIn == 0 && q.items[0].fadeOut == 0.75 && q.items[1].fadeIn == 0.75 && q.items[1].fadeOut == 0.75)
    // No fade at all: nothing to fade over, whatever is chosen; and nothing to ask.
    var r = Project(id: "r", name: "T")
    r.add(key: "a", duration: 10)
    #expect(!r.cutOffersFades(at: 4) && p.cutOffersFades(at: 1) && q.cutOffersFades(at: 6))
    r.split(at: 4, fade: .both)
    #expect(r.items.allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 })
}

@Test func aCutsFadeIsNeverLongerThanItsPieceNorOverThePiecesOwnFade() {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.setFades(0, in: 3, out: 4)
    // The first piece is 3.5 s and fades in over 3: half a second is left for the cut's fade. The second is 6.5 s and
    // fades out over 4: 2.5 s are left, and the cut's fade in is 3.
    p.split(at: 3.5, fade: .both)
    #expect(p.items[0].fadeIn == 3 && p.items[0].fadeOut == 0.5)
    #expect(p.items[1].fadeIn == 2.5 && p.items[1].fadeOut == 4)
    for it in p.items { #expect(it.fadeIn + it.fadeOut <= it.duration + 1e-12) }
    // A piece of one frame holds a frame of fade at most.
    var q = Project(id: "q", name: "T")
    q.add(key: "a", duration: 10)
    q.setFades(0, out: 2)
    q.split(at: q.frame, fade: .left)
    #expect(q.items[0].fadeOut == q.frame && q.items[1].fadeOut == 2)
}

@Test func aPictureAndAClipAtAnotherSpeedFadeAtACutToo() {
    var p = Project(id: "p", name: "T")
    p.addPicture(key: "pic", seconds: 4)
    p.setFades(0, in: 0.5, out: 0.5)
    p.split(at: 1, fade: .both)
    #expect(p.items[0].fadeOut == 0.5 && p.items[1].fadeIn == 0.5 && p.items[0].inS == 0 && p.items[1].inS == 0)
    // At twice the speed, fades are seconds of the timeline: 10 s of clip are 5 s there.
    var q = Project(id: "q", name: "T")
    q.add(key: "a", duration: 10)
    q.setSpeed(0, 2)
    q.setFades(0, in: 1, out: 1)
    q.split(at: 2, fade: .right)
    #expect(q.items[0].outS == 4 && q.items[1].inS == 4 && q.items[1].fadeIn == 1 && q.items[0].fadeOut == 0)
}

// MARK: Each sound apart is its piece's own (the owner, 2026-12-18: "Fix it properly")

/// What a person saw before: separate a clip's sound, cut the clip in two, bring one half's sound back: the other
/// half was left silent, with no sound on the timeline (`rejoinSound` took every sound of the same film over the same
/// part of it). Now a sound names its piece (`owner`), is cut with it, and only a piece's own sounds go.
@Test func bringingOneHalfsSoundBackLeavesTheOtherHalfsAlone() {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.separateSound(0)
    #expect(p.sounds.count == 1 && p.sounds[0].owner == p.items[0].id)
    let whole = p.sounds[0]
    let cut = p.split(at: 4)
    #expect(cut)
    // The sound was cut with its clip, at the same second of it: two that play as the one did.
    #expect(p.sounds.count == 2)
    #expect(p.sounds[0].id == whole.id && p.sounds[0].owner == p.items[0].id && p.sounds[1].owner == p.items[1].id)
    #expect(p.sounds[0].inS == 0 && p.sounds[0].outS == 4 && p.sounds[0].atS == 0)
    #expect(p.sounds[1].inS == 4 && p.sounds[1].outS == 10 && p.sounds[1].atS == 4)
    #expect(p.items[0].soundApart && p.items[1].soundApart)
    // The first half's sound brought back: the second half's is still there, and its picture still silent over it.
    let second = p.sounds[1]
    p.rejoinSound(0)
    #expect(!p.items[0].soundApart && p.items[1].soundApart)
    #expect(p.sounds == [second])
    // And the other way round.
    p.rejoinSound(1)
    #expect(p.sounds.isEmpty && !p.items[1].soundApart)
}

@Test func aSoundMovedOrTrimmedIsCutWhereItsClipIsCut() {
    // Moved two seconds later and sped up with its clip: cut at the clip's second under the cut, wherever it lies.
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.setSpeed(0, 2)
    p.separateSound(0)
    p.moveSound(0, to: 2)
    p.split(at: 1.5)
    #expect(p.items[1].inS == 3)
    #expect(p.sounds.map(\.inS) == [0, 3] && p.sounds.map(\.outS) == [3, 10] && p.sounds.map(\.atS) == [2, 3.5])
    #expect(p.sounds.map(\.speed) == [2, 2])
    // Trimmed to what only the second half plays: it goes whole to that half, uncut.
    var q = Project(id: "q", name: "T")
    q.add(key: "a", duration: 10)
    q.separateSound(0)
    q.trimSound(0, start: 6, clipDuration: 10)
    q.split(at: 4)
    #expect(q.sounds.count == 1 && q.sounds[0].owner == q.items[1].id && q.sounds[0].inS == 6)
    // The first half's sound brought back: it has none, and the second half's stays.
    q.rejoinSound(0)
    #expect(q.sounds.count == 1 && !q.items[0].soundApart && q.items[1].soundApart)
}

@Test func aSoundsOwnFadesStayAtItsEndsAndTheCutFadesItAsItsPicture() {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.separateSound(0)
    p.setSoundFades(0, in: 1, out: 2)
    // The picture has no fade; its sound has: the cut still has a fade to offer, the sound's.
    #expect(p.cutOffersFades(at: 4))
    p.split(at: 4, fade: .left)
    #expect(p.sounds[0].fadeIn == 1 && p.sounds[0].fadeOut == 2 && p.sounds[1].fadeIn == 0 && p.sounds[1].fadeOut == 2)
    #expect(p.items.allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 })
}

@Test func aSoundFollowsItsClipBetweenTheStorylineAndTheLanes() throws {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.add(key: "b", duration: 5)
    p.separateSound(0)
    let onLane = p.itemToLane(0, at: 1, lane: 0)
    let k = try #require(onLane)
    #expect(p.sounds[0].owner == p.overlays[k].id && p.overlays[k].soundApart)
    let inStoryline = p.laneToStoryline(k, at: 1)
    let i = try #require(inStoryline)
    #expect(p.sounds[0].owner == p.items[i].id && p.items[i].soundApart)
    p.rejoinSound(i)
    #expect(p.sounds.isEmpty)
    // Its clip removed, a sound plays on, owned by nothing there.
    p.separateSound(0)
    p.remove(at: 0)
    #expect(p.sounds.count == 1 && !p.items.contains { $0.id == p.sounds[0].owner })
}

/// A timeline saved before 2026-12-18 has sounds with no `owner`. They read as they were, are their clip's by the rule
/// of then (the same film, over a part of what the clip plays), and are made its own when the clip is cut or its sound
/// brought back.
@Test func aSoundSavedBeforeOwnersIsItsClipsByTheRuleOfThen() throws {
    let old = """
    {"id":"p1","name":"Old","items":[{"id":"i1","key":"a","in_s":0,"out_s":10,"sound_apart":true}],
     "audio":[{"id":"s1","key":"a","in_s":0,"out_s":10,"at_s":0}]}
    """
    var p = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
    #expect(p.sounds[0].owner == nil && p.sounds[0].id == "s1")
    // Written again as it is, it still has none: reading alone changes nothing.
    let again = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(again == p)
    #expect(!String(decoding: try JSONEncoder().encode(p), as: UTF8.self).contains("owner"))
    // Brought back: the sound goes, as it did.
    var back = p
    back.rejoinSound(0)
    #expect(back.sounds.isEmpty && !back.items[0].soundApart)
    // Cut: the sound is cut with its clip, and each part named its half's.
    p.split(at: 4)
    #expect(p.sounds.map(\.owner) == [p.items[0].id, p.items[1].id] && p.sounds[0].id == "s1")
    p.rejoinSound(0)
    #expect(p.sounds.count == 1 && p.sounds[0].inS == 4 && p.items[1].soundApart)
}

/// The timeline the earlier rule left behind: a clip cut in two after its sound was separated, one sound under both
/// halves. Bringing one half's sound back takes that half's part of it, and leaves the other half the rest.
@Test func anOldSoundUnderTwoHalvesIsSharedOutBetweenThem() throws {
    let old = """
    {"id":"p1","name":"Old","items":[{"id":"i1","key":"a","in_s":0,"out_s":4,"sound_apart":true},
                                     {"id":"i2","key":"a","in_s":4,"out_s":10,"sound_apart":true}],
     "audio":[{"id":"s1","key":"a","in_s":0,"out_s":10,"at_s":0,"fade_in":1,"fade_out":1}]}
    """
    let read = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
    // The first half's sound brought back: the second half keeps 4 to 10 s of it, where it was, unowned as it came.
    var p = read
    p.rejoinSound(0)
    #expect(p.sounds.count == 1 && p.sounds[0].inS == 4 && p.sounds[0].outS == 10 && p.sounds[0].atS == 4)
    #expect(p.sounds[0].fadeIn == 0 && p.sounds[0].fadeOut == 1)
    #expect(!p.items[0].soundApart && p.items[1].soundApart)
    // Then the second's: nothing is left.
    p.rejoinSound(1)
    #expect(p.sounds.isEmpty)
    // The second half's first: the first keeps 0 to 4 s, with the sound's own id.
    var q = read
    q.rejoinSound(1)
    #expect(q.sounds.count == 1 && q.sounds[0].inS == 0 && q.sounds[0].outS == 4 && q.sounds[0].atS == 0)
    #expect(q.sounds[0].fadeIn == 1 && q.sounds[0].fadeOut == 0)
    // An owner that is no id (empty, or longer than an id may be) reads as none.
    let odd = old.replacingOccurrences(of: "\"at_s\":0,", with: "\"at_s\":0,\"owner\":\"\",")
    #expect(try JSONDecoder().decode(Project.self, from: Data(odd.utf8)).sounds[0].owner == nil)
}

@Test func aSoundsOwnerIsWrittenAndReadAgain() throws {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    p.separateSound(0)
    let data = try JSONEncoder().encode(p)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let sound = try #require((json["audio"] as? [[String: Any]])?.first)
    #expect(sound["owner"] as? String == p.items[0].id)
    #expect(try JSONDecoder().decode(Project.self, from: data) == p)
}

// MARK: Found once the fuzz cut with fades (2026-12-18)

/// Seed 15: `.addClip`, `.trim(item: 0, inS: 5.34…)`, `.toggleSound(item: 0)`, `.moveSound(0, to: 1.0)`,
/// `.trimSound(0, start: 6.98…)`. A sound one frame long has no shorter to go: dragging its start bracket left it
/// its length but moved it by the last place of a sum (1 s became 1.0000000000000002 s), which the timeline kept as
/// a change and History named "Sound moved". An overlay the same.
@Test func aPieceThatCannotBeTrimmedStaysExactlyWhereItIs() {
    var p = Project(id: "p", name: "T")
    p.add(key: "b", duration: 7.0 / 3)
    p.trim(0, inS: 5.341006930644449, clipDuration: 7.0 / 3)
    p.separateSound(0)
    p.moveSound(0, to: 1)
    let before = p
    p.trimSound(0, start: 6.988444296599912, clipDuration: 7.0 / 3)
    #expect(p == before, "the sound was at \(before.sounds[0].atS) s and is at \(p.sounds[0].atS) s")

    var q = Project(id: "q", name: "T")
    q.addOverlay(.video, key: "b", inS: 7.0 / 3 - q.frame, outS: 7.0 / 3, at: 1)
    let was = q
    q.trimOverlay(0, start: 6.988444296599912, clipDuration: 7.0 / 3)
    #expect(q == was, "the overlay was at \(was.overlays[0].atS) s and is at \(q.overlays[0].atS) s")
}

/// The soak, seed 20261220, step 1505: `.trim(item: 0, inS: nil, outS: 100.05)` on a clip already cut to its clip's end,
/// whose fades filled it. The trim moved nothing, yet the fades, kept within the clip again, each came out shorter in
/// their last places (1e-9 s became 9.999999700000008e-10 s): a change to keep, and a step History named "Fades".
@Test func fadesThatFillTheirPieceStayAsTheyAreWhenNothingMoves() {
    var p = Project(id: "p", name: "T")
    p.add(key: "blink", duration: 0.05)
    p.trim(0, inS: 1.0 / 60, clipDuration: 0.05)
    p.setFades(0, in: 1e-9, out: 30)
    #expect(p.items[0].fadeIn + p.items[0].fadeOut <= p.items[0].duration * (1 + 1e-12))
    let before = p
    for _ in 0..<5 { p.trim(0, outS: 100.05, clipDuration: 0.05) }
    #expect(p == before, "the fades were \(before.items[0].fadeIn) and \(before.items[0].fadeOut) s, and are \(p.items[0].fadeIn) and \(p.items[0].fadeOut) s")
    p.setFades(0, in: 1e-9, out: 30)
    #expect(p == before)
    // A sound and an overlay the same.
    p.separateSound(0)
    p.addOverlay(.video, key: "blink", inS: 1.0 / 60, outS: 0.05, at: 1)
    p.setOverlayFades(0, in: 1e-9, out: 30)
    let again = p
    p.trimSound(0, end: 100, clipDuration: 0.05)
    p.trimOverlay(0, end: 100, clipDuration: 0.05)
    #expect(p == again)
}
