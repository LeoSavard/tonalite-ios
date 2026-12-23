// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The wire between a synced clip and its sound (Cut/Wire.swift): the web's tests (tonality-editor
// web/scripts/cut.test.mjs, "the wire"), on the same timeline and with the same answers.

import Foundation
@testable import Cut
import Testing

private func shoot() throws -> Project {
    let json = #"""
    {"id": "t", "name": "n", "width": 1920, "height": 1080, "fps_num": 30, "fps_den": 1, "items": [
      {"id": "a", "key": "cam1", "in_s": 2, "out_s": 6},
      {"id": "b", "key": "cam2", "in_s": 0, "out_s": 10, "speed": 2}],
     "audio": [{"id": "s", "key": "rec", "in_s": 0, "out_s": 600, "at_s": 0, "gain_db": 3}],
     "overlays": [{"id": "o", "kind": "video", "key": "cam3", "in_s": 1, "out_s": 3, "at_s": 5, "lane": 0},
                  {"id": "p", "kind": "picture", "key": "pic", "in_s": 0, "out_s": 4, "at_s": 0, "lane": 1}]}
    """#
    return try JSONDecoder().decode(Project.self, from: Data(json.utf8))
}

/// cam1 in the storyline wired to the recording, cam3 on a lane wired to it too.
private func wiredShoot() throws -> Project {
    var t = try shoot()
    t.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 600)
    t.syncSound(.overlay(0), sound: 0, offsetS: 150, method: .waveform, verdict: .sure, soundSeconds: 600)
    return t
}

private func cam3(_ t: Project) -> Project.Overlay { t.overlays.first { $0.id == "o" }! }

@Test func aWiredSoundAndItsLaneVideosMoveTogetherAndAreNotCutAtTheTimelinesStart() throws {
    // No storyline clip on the wire: cam3 (at 5 s) and the sound (at -46 s).
    var t = try shoot()
    t.syncSound(.overlay(0), sound: 0, offsetS: 50, method: .waveform, verdict: .sure, soundSeconds: 600)
    var later = t
    later.moveOverlay(0, to: 8, lane: 0)
    #expect(cam3(later).atS == 8 && later.sounds[0].atS == -43)
    // It changes lane alone: up and down is its own.
    var up = t
    up.moveOverlay(0, to: 5, lane: 2)
    #expect(cam3(up).atS == 5 && up.sounds[0].atS == -46 && cam3(up).lane != cam3(t).lane)
    // The sound moved takes the video along, whole.
    var s = t
    s.moveSound(0, to: -40)
    #expect(s.sounds[0].atS == -40 && cam3(s).atS == 11 && cam3(s).inS == 1 && cam3(s).outS == 3)
    // Held, it goes no further before the start than it lies.
    var held = t
    held.moveSound(0, to: -60)
    #expect(held == t)
    // The video goes before 0:00 with its sound, and is not cut there.
    var back = t
    (back.sounds[0].atS, back.overlays[0].atS) = (3, 1)
    back.moveSound(0, to: 0)
    #expect(back.sounds[0].atS == 0 && cam3(back).atS == -2 && cam3(back).inS == 1 && cam3(back).outS == 3)
    // Several chosen on one wire move once.
    var both = t
    both.moveTogether(overlays: [0], sounds: [0], by: 2, lanes: 0)
    #expect(cam3(both).atS == 7 && both.sounds[0].atS == -44)
    // A timeline with pieces before 0:00 is one the phone keeps.
    try back.validate(durations: ["cam1": 100, "cam2": 100, "cam3": 100, "rec": 600])
}

@Test func whatAStorylineClipHoldsOnItsWireStaysWithIt() throws {
    let t = try wiredShoot()
    #expect(t.sounds[0].atS == -102 && cam3(t).atS == 49)
    // The sound can't be moved from under its storyline clip, nor the lane video along it; its lane is its own.
    var s = t
    s.moveSound(0, to: 5)
    #expect(s == t)
    var o = t
    o.moveOverlay(0, to: 60, lane: 2)
    #expect(cam3(o).atS == 49 && o.sounds[0].atS == -102)
    // A clip put in before cam1: the storyline moves it 3 s on, and the sound and cam3 with it.
    var put = t
    put.items.insert(Project.Item(key: "cam4", inS: 0, outS: 3), at: 0)
    put.follow(from: t)
    #expect(put.sounds[0].atS == -99 && cam3(put).atS == 52)
    // cam1's start trimmed 1 s in: what it shows then is 1 s earlier on the timeline, and so is its sound.
    var trimmed = t
    trimmed.items[0].inS = 3
    trimmed.follow(from: t)
    #expect(trimmed.sounds[0].atS == -103 && cam3(trimmed).atS == 48)
    // Its end trimmed: nothing moves.
    var end = t
    end.items[0].outS = 5
    end.follow(from: t)
    #expect(end.sounds[0].atS == -102)
    // Cut in two at 1 s, its sound is cut there too: the new sound is the second half's, wired to it, and says so;
    // cam3, which starts after the cut, goes with the second sound. Nothing moves.
    var halves = t
    let cut = halves.split(at: 1)
    #expect(cut)
    halves.follow(from: t)
    let (a1, a2) = (halves.sounds[0], halves.sounds[1])
    #expect(a1.id == "s" && a1.inS == 0 && a1.outS == 103 && a1.atS == -102)
    #expect(a2.inS == 103 && a2.outS == 600 && a2.atS == 1 && a2.gainDB == 3 && a2.synced?.offsetS == 100)
    #expect(halves.items.prefix(2).map(\.wire) == ["s", a2.id])
    #expect(a1.synced?.to == "a" && a2.synced?.to == halves.items[1].id)
    #expect(cam3(halves).wire == a2.id && cam3(halves).atS == 49)
    // Each half holds its own sound from then on: a clip put in between moves the second half's, not the first's.
    var apart = halves
    apart.items.insert(Project.Item(key: "cam4", inS: 0, outS: 2), at: 1)
    apart.follow(from: halves)
    #expect(apart.sounds[0].atS == -102 && apart.sounds[1].atS == 3 && cam3(apart).atS == 51)
    // A sound that doesn't reach the cut stays whole with the first half; the second has no wire.
    var kept = t
    kept.sounds[0].outS = 102.5
    let again = kept.split(at: 1)
    #expect(again && kept.sounds.count == 1 && kept.items[0].wire == "s" && kept.items[1].wire == nil)
    // Taken onto a lane, the clip takes its wire along; put back in the storyline, the wire comes to where it is.
    var lane = t
    let made = lane.itemToLane(0, at: 20, lane: 0)
    let k = try #require(made)
    #expect(lane.overlays[k].atS == 20 && lane.overlays[k].wire == "s" && lane.sounds[0].atS == -82 && cam3(lane).atS == 69)
    var home = lane
    let i = home.laneToStoryline(k, at: 0)
    #expect(i == 0)
    #expect(home.items[0].wire == "s" && home.sounds[0].atS == -102 && cam3(home).atS == 49)
}

@Test func aWireIsTakenOffAPieceOrOffASoundWithTheSound() throws {
    let t = try wiredShoot()
    #expect(t.wired(to: "s").items == [0] && t.wired(to: "s").overlays == [0])
    #expect(t.wire(of: .overlay(0)) == 0 && t.isWired(.sound(0)) && t.isWired(.item(0)) && !t.isWired(.item(1)))
    var one = t
    one.unwire(.overlay(0))
    #expect(one.overlays[0].wire == nil && one.items[0].wire == "s")
    var all = t
    all.unwire(.sound(0))
    #expect(all.wired(to: "s").items.isEmpty && all.wired(to: "s").overlays.isEmpty && !all.isWired(.sound(0)))
    var gone = t
    gone.removeSound(0)
    #expect(gone.items[0].wire == nil && gone.overlays[0].wire == nil)
    // Off its wire, a piece moves alone.
    one.moveOverlay(0, to: 60, lane: 0)
    #expect(cam3(one).atS == 60 && one.sounds[0].atS == -102)
}

@Test func aClipOfSoundAloneIsLaidWholeAsASoundAndSyncedLikeAnyOther() throws {
    // A recorder's file, ten minutes long, laid at the playhead (the web's `addSound`, the same answers).
    var t = try shoot()
    t.sounds = []
    let j = t.addSound(key: "zoom", seconds: 600, at: 2.5)
    let s = t.sounds[0]
    #expect(j == 0 && s.key == "zoom" && s.inS == 0 && s.outS == 600 && s.atS == 2.5 && !s.id.isEmpty)
    #expect(t.items == (try shoot()).items)
    // Beside the sounds there, in its own row where they overlap.
    var two = try shoot()
    two.addSound(key: "zoom", seconds: 600, at: 0)
    #expect(two.soundLanes == [0, 1])
    // Synced to cam1 as a separated sound is.
    t.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(t.sounds[0].atS == -102 && t.items[0].wire == s.id)
    // The files that are a sound, as the server names them.
    #expect(Project.isSoundFile("ZOOM0001.WAV") && Project.isSoundFile("Videos/room.flac") && Project.isSoundFile("a.m4a"))
    #expect(!Project.isSoundFile("A001.mov") && !Project.isSoundFile("notes"))
}

@Test func whatLiesBeforeTheTimelinesStartIsLeftOutOfWhatPlays() throws {
    var t = try wiredShoot()
    t.sounds[0].fadeIn = 110
    // A picture half before the start, and a video wholly before it.
    (t.overlays[1].atS, t.overlays[1].fadeIn) = (-1, 0.5)
    t.overlays[0].atS = -10
    let p = t.fromStart
    #expect(p.sounds[0].atS == 0 && p.sounds[0].inS == 102 && p.sounds[0].outS == 600 && p.sounds[0].fadeIn == 8)
    #expect(p.overlays.map(\.id) == ["p"] && p.overlays[0].atS == 0 && p.overlays[0].duration == 3 && p.overlays[0].fadeIn == 0)
    #expect(p.items == t.items && p.length == t.length)
    // The timeline kept is as it was, and one with nothing before its start is itself.
    #expect(t.sounds[0].atS == -102)
    let plain = try shoot()
    #expect(plain.fromStart == plain)
}
