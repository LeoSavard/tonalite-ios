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
