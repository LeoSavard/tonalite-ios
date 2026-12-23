// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sync audio on the timeline (Cut/SyncSound.swift): the web's tests of `syncPair` and `syncSound`
// (tonality-editor web/scripts/cut.test.mjs), on the same timeline and with the same answers.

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

@Test func syncAudioTakesOneSoundAndTheClipsToLayItUnder() throws {
    let t = try shoot()
    #expect(t.syncPair([.item(0), .sound(0)])?.videos == [.item(0)])
    let all = t.syncPair([.sound(0), .item(0), .overlay(0), .item(1)])
    #expect(all?.videos == [.item(0), .overlay(0), .item(1)] && all?.sound == 0)
    #expect(t.syncPair([.item(0), .item(1)]) == nil)
    #expect(t.syncPair([.sound(0)]) == nil)
    #expect(t.syncPair([.sound(0), .overlay(1)]) == nil)
    #expect(t.syncPair([.item(0), .sound(0), .overlay(1)]) == nil)
}

@Test func aSyncedSoundIsMovedWholeToLineUpWithItsClipAndTheClipMuted() throws {
    var t = try shoot()
    // cam1 begins 100 s into the recording: its 2 s, the storyline's start, is the recording's 102 s. The sound
    // begins 102 s before the timeline does, whole: nothing of it is left out (shown there, not exported).
    #expect(t.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 600) == 0)
    let s = t.sounds[0]
    #expect(s.id == "s" && s.inS == 0 && s.outS == 600 && s.atS == -102 && s.speed == 1 && s.gainDB == 3)
    #expect(s.synced == .init(to: "a", offsetS: 100, method: .waveform, verdict: .sure))
    #expect(t.items[0].muted && !t.items[1].muted && t.items[0].wire == "s")
    // Written as the web writes it, and read back.
    let json = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
    #expect(json.contains(#""sync":{"#) && json.contains(#""offset_s":100"#) && !json.contains(#""rate""#))
    #expect(json.contains(#""wire":"s""#) && json.contains(#""at_s":-102"#))
    #expect(try JSONDecoder().decode(Project.self, from: Data(json.utf8)) == t)
    // A recorder started 3 s after cam1: the whole sound, from where the clip's 3 s is seen.
    var late = try shoot()
    late.syncSound(.item(0), sound: 0, offsetS: -3, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(late.sounds[0].inS == 0 && late.sounds[0].outS == 600 && late.sounds[0].atS == 1)
}

@Test func aSoundLinedUpWithOneClipStaysALaneVideoMovesToItAStorylineClipGoesOntoALane() throws {
    var first = try shoot()
    first.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 600)
    // cam3's 1 s is the recording's 151 s, which the sound (begun 102 s before 0) plays at 49 s: the video goes there.
    var lane = first
    #expect(lane.syncSound(.overlay(0), sound: 0, offsetS: 150, method: .waveform, verdict: .sure, soundSeconds: 600) == 0)
    #expect(lane.sounds == first.sounds && lane.overlays[0].atS == 49 && lane.overlays[0].muted && lane.overlays[0].wire == "s")
    // cam2 in the storyline: its 0 s is the recording's 200 s, which the sound plays at 98 s. It leaves the storyline
    // for a lane there, with its speed, muted; the sound stays as it is.
    var t = first
    #expect(t.syncSound(.item(1), sound: 0, offsetS: 200, method: .waveform, verdict: .sure, soundSeconds: 600) == 0)
    #expect(t.sounds == first.sounds && t.items.map(\.id) == ["a"])
    let o = try #require(t.overlays.last)
    #expect(o.key == "cam2" && o.inS == 0 && o.outS == 10 && o.atS == 98 && o.speed == 2 && o.muted && o.kind == .video && o.wire == "s")
    // A lane video whose first moment the sound doesn't hold (before its in) gets a second sound too.
    var early = first
    (early.sounds[0].inS, early.sounds[0].atS) = (102, 0)
    #expect(early.syncSound(.overlay(0), sound: 0, offsetS: 50, method: .waveform, verdict: .sure, soundSeconds: 600) == 1)
    #expect(early.overlays[0].atS == 5 && early.overlays[0].wire == early.sounds[1].id)
    // One the whole sound holds before the timeline's start goes there, whole: it is not cut at 0:00.
    var before = first
    before.syncSound(.overlay(0), sound: 0, offsetS: 50, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(before.overlays[0].inS == 1 && before.overlays[0].outS == 3 && before.overlays[0].atS == -51)
    // Synced again to the same clip, the sound itself moves, and what is wired to it with it.
    var again = lane
    again.syncSound(.item(0), sound: 0, offsetS: 101, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(again.sounds.count == 1 && again.sounds[0].inS == 0 && again.sounds[0].atS == -103 && again.overlays[0].atS == 48)
}

@Test func aRecordingWithNothingOfAClipIsNotLaid() throws {
    // It ended before the clip's cut begins; a picture has no sound to match.
    var u = try shoot()
    #expect(u.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 101) == nil)
    #expect(u.syncSound(.overlay(1), sound: 0, offsetS: 0, method: .waveform, verdict: .sure, soundSeconds: 600) == nil)
    #expect(u == (try shoot()))
}

@Test func aVideoOnALaneIsSyncedWhereItLies() throws {
    // cam3's 1 s, at 5 s of the timeline, is the recording's 51 s: the sound begins 46 s before the timeline.
    var t = try shoot()
    t.syncSound(.overlay(0), sound: 0, offsetS: 50, method: .timecode, verdict: .likely, soundSeconds: 600)
    let s = t.sounds[0]
    #expect(s.inS == 0 && s.outS == 600 && s.atS == -46 && s.synced?.to == "o" && s.synced?.method == .timecode)
    #expect(t.overlays[0].muted && t.overlays[0].wire == "s")
    // A sound cut before is moved as it is cut.
    var short = try shoot()
    (short.sounds[0].inS, short.sounds[0].outS, short.sounds[0].atS) = (50, 60, 30)
    short.syncSound(.overlay(0), sound: 0, offsetS: 50, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(short.sounds[0].inS == 50 && short.sounds[0].outS == 60 && short.sounds[0].atS == 4)
}

@Test func aSmallDriftIsSplitAboutTheMiddleALargeOnePlayedOut() throws {
    var t = try shoot()
    (t.sounds[0].inS, t.sounds[0].outS) = (110, 600)
    // 100 parts in a million over cam1's 4 s is 0.4 ms: the sound keeps its pace, right at the clip's middle (4 s).
    t.syncSound(.item(0), sound: 0, offsetS: 100, rate: 1.0001, method: .waveform, verdict: .sure, soundSeconds: 600)
    let small = t.sounds[0]
    #expect(small.speed == 1 && abs(small.atS - (110 - 102.0004)) < 1e-9 && small.inS == 110 && small.outS == 600)
    #expect(small.synced?.rate == 1.0001)
    // The same drift over half an hour is 180 ms: the sound plays at the recorder's pace.
    var long = try shoot()
    long.items = [long.items[0]]
    (long.items[0].inS, long.items[0].outS) = (0, 1800)
    (long.sounds[0].inS, long.sounds[0].outS, long.sounds[0].atS) = (10, 1810.18, 7)
    long.syncSound(.item(0), sound: 0, offsetS: 10, rate: 1.0001, method: .waveform, verdict: .sure, soundSeconds: 4000)
    let s = long.sounds[0]
    #expect(abs(s.speed - 1.0001) < 1e-12 && s.atS == 0 && abs(s.duration - 1800) < 1e-9)
}
