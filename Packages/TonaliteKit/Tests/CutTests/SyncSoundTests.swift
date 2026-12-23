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

@Test func aSyncedSoundIsCutToItsClipLaidUnderItAndTheClipMuted() throws {
    var t = try shoot()
    // cam1 begins 100 s into the recording: its 2 s to 6 s are the recording's 102 s to 106 s.
    #expect(t.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 600) == 0)
    let s = t.sounds[0]
    #expect(s.id == "s" && s.inS == 102 && s.outS == 106 && s.atS == 0 && s.speed == 1 && s.gainDB == 3)
    #expect(s.synced == .init(to: "a", offsetS: 100, method: .waveform, verdict: .sure))
    #expect(t.items[0].muted && !t.items[1].muted)
    // Written as the web writes it, and read back.
    let json = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
    #expect(json.contains(#""sync":{"#) && json.contains(#""offset_s":100"#) && !json.contains(#""rate""#))
    #expect(try JSONDecoder().decode(Project.self, from: Data(json.utf8)).sounds[0].synced == s.synced)
}

@Test func aSoundSyncedToOneClipStaysAndTheNextClipGetsItsOwn() throws {
    var first = try shoot()
    first.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 600)
    // cam2 at twice the speed, after cam1's 4 s: its 10 s take 5 s, and its sound plays at 2 too.
    var t = first
    #expect(t.syncSound(.item(1), sound: 0, offsetS: 200, method: .waveform, verdict: .sure, soundSeconds: 600) == 1)
    #expect(t.sounds.count == 2 && t.sounds[0] == first.sounds[0])
    let s = t.sounds[1]
    #expect(s.inS == 200 && s.outS == 210 && s.atS == 4 && s.speed == 2 && s.synced?.to == "b" && s.id != "s")
    // Synced again to the same clip, the sound itself moves.
    var again = first
    again.syncSound(.item(0), sound: 0, offsetS: 101, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(again.sounds.count == 1 && again.sounds[0].inS == 103)
}

@Test func aRecordingThatCoversPartOfAClipIsLaidWhereItBeginsOrNotAtAll() throws {
    var t = try shoot()
    // The recorder was started 3 s after cam1: the clip's 2 s to 3 s have no recording.
    t.syncSound(.item(0), sound: 0, offsetS: -3, method: .waveform, verdict: .sure, soundSeconds: 600)
    #expect(t.sounds[0].inS == 0 && t.sounds[0].outS == 3 && t.sounds[0].atS == 1)
    // It ended before the clip's cut begins; a picture has no sound to match.
    var u = try shoot()
    #expect(u.syncSound(.item(0), sound: 0, offsetS: 100, method: .waveform, verdict: .sure, soundSeconds: 101) == nil)
    #expect(u.syncSound(.overlay(1), sound: 0, offsetS: 0, method: .waveform, verdict: .sure, soundSeconds: 600) == nil)
    #expect(u == (try shoot()))
}

@Test func aVideoOnALaneIsSyncedWhereItLies() throws {
    var t = try shoot()
    t.syncSound(.overlay(0), sound: 0, offsetS: 50, method: .timecode, verdict: .likely, soundSeconds: 600)
    let s = t.sounds[0]
    #expect(s.inS == 51 && s.outS == 53 && s.atS == 5 && s.synced?.to == "o" && s.synced?.method == .timecode)
    #expect(t.overlays[0].muted)
}

@Test func aSmallDriftIsSplitAboutTheMiddleALargeOnePlayedOut() throws {
    var t = try shoot()
    // 100 parts in a million over cam1's 4 s is 0.4 ms: the sound keeps its pace, right at the clip's middle (4 s).
    t.syncSound(.item(0), sound: 0, offsetS: 100, rate: 1.0001, method: .waveform, verdict: .sure, soundSeconds: 600)
    let small = t.sounds[0]
    #expect(small.speed == 1 && abs(small.inS - 102.0004) < 1e-9 && abs(small.outS - small.inS - 4) < 1e-9)
    #expect(small.synced?.rate == 1.0001)
    // The same drift over half an hour is 180 ms: the sound plays at the recorder's pace.
    var long = try shoot()
    long.items = [long.items[0]]
    (long.items[0].inS, long.items[0].outS) = (0, 1800)
    long.syncSound(.item(0), sound: 0, offsetS: 10, rate: 1.0001, method: .waveform, verdict: .sure, soundSeconds: 4000)
    let s = long.sounds[0]
    #expect(abs(s.speed - 1.0001) < 1e-12 && abs(s.outS - s.inS - 1800.18) < 1e-9 && abs(s.duration - 1800) < 1e-9)
}
