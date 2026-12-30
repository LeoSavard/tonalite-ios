// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A piece's own level (Cut/Gain.swift; the server's S-27, the web's gain.ts): read and written as the server keeps it,
// added to its clip's, carried by a split, a sound separated and brought back, and a move between a lane and the
// storyline; the slider's words and several pieces moved together, as the web's tests have them.

import Foundation
@testable import Cut
import Testing

@Test func aPiecesLevelIsReadAndWrittenAsTheServerKeepsIt() throws {
    let json = #"""
    {"id": "p", "name": "L", "items": [
      {"id": "a", "key": "k", "in_s": 0, "out_s": 2, "gain_db": -6},
      {"id": "b", "key": "k", "in_s": 2, "out_s": 4, "gain_db": 99, "muted": true},
      {"id": "c", "key": "k", "in_s": 4, "out_s": 5, "gain_db": "loud", "muted": "yes"}],
     "audio": [{"id": "s", "key": "k", "in_s": 0, "out_s": 1, "at_s": 0, "gain_db": -50, "muted": true}],
     "overlays": [{"id": "o", "kind": "video", "key": "k", "in_s": 0, "out_s": 1, "at_s": 0, "lane": 0, "gain_db": 3.5}]}
    """#
    let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    // Kept to −40…+12, not a number read as 0, muted only where true.
    #expect(p.items.map(\.gainDB) == [-6, 12, 0] && p.items.map(\.muted) == [false, true, false])
    #expect(p.sounds[0].gainDB == -40 && p.sounds[0].muted)
    #expect(p.overlays[0].gainDB == 3.5 && !p.overlays[0].muted)
    // Left out at their defaults.
    let back = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(back.components(separatedBy: "gain_db").count - 1 == 4)
    #expect(back.components(separatedBy: "\"muted\"").count - 1 == 2)
    #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
}

@Test func aPieceIsHeardAtItsClipsLevelWithItsOwnAdded() {
    var clip = ClipEdit()
    clip.volumeDB = -6
    #expect(SoundLevel.heard(clip, SoundLevel(db: -3)) == SoundLevel(db: -9))
    // The sum isn't kept to the range.
    clip.volumeDB = -40
    #expect(SoundLevel.heard(clip, SoundLevel(db: -40)).db == -80)
    #expect(clip.volume(with: SoundLevel(db: 0, muted: true)) == 0)
    clip.muted = true
    #expect(clip.volume(with: SoundLevel(db: 6)) == 0)
    #expect(abs(ClipEdit().volume(with: SoundLevel(db: -20)) - 0.1) < 1e-6)
}

@Test func aSplitASeparationAndAMoveKeepAPiecesLevel() throws {
    var p = Project(id: "p", name: "L")
    p.add(key: "a", duration: 10)
    p.items[0].level = SoundLevel(db: -6, muted: false)
    let cut = p.split(at: 4)
    #expect(cut)
    #expect(p.items.map(\.gainDB) == [-6, -6])
    // A sound separated starts with its clip's, then has its own.
    let separated = p.separateSound(1)
    let j = try #require(separated)
    #expect(p.sounds[j].gainDB == -6)
    p.sounds[j].level = SoundLevel(db: -12, muted: true)
    // Brought back: the clip takes its one sound's level.
    p.rejoinSound(1)
    #expect(p.items[1].level == SoundLevel(db: -12, muted: true) && p.sounds.isEmpty)
    // Onto a lane and back, kept.
    let laid = p.itemToLane(1, at: 1, lane: 0)
    let k = try #require(laid)
    #expect(p.overlays[k].level == SoundLevel(db: -12, muted: true))
    let back = p.laneToStoryline(k, at: 0)
    let i = try #require(back)
    #expect(p.items[i].level == SoundLevel(db: -12, muted: true))
}

@Test func aHalfBroughtBackTakesItsOwnSoundsLevel() throws {
    var p = Project(id: "p", name: "L")
    p.add(key: "a", duration: 10)
    let separated = p.separateSound(0)
    let j = try #require(separated)
    p.sounds[j].gainDB = -9
    // Its sound cut in two (the clip cut with it): each half's own.
    let cut = p.split(at: 5)
    #expect(cut)
    p.items[0].gainDB = 2
    let mine = p.sounds.filter { $0.owner == p.items[0].id }
    #expect(mine.count == 1)
    p.rejoinSound(0)
    #expect(p.items[0].gainDB == -9)
}

@Test func theLevelSlidersWordsAndSeveralPiecesMovedTogether() {
    #expect(SoundLevel.words(SoundLevel.off) == "Off")
    #expect(SoundLevel.figure(SoundLevel.off) == "Off" && SoundLevel.figure(-6.5) == "−6.5" && SoundLevel.figure(0) == "0")
    #expect(SoundLevel.words(0) == "0 dB" && SoundLevel.words(-6) == "−6 dB" && SoundLevel.words(3.5) == "+3.5 dB")
    #expect(SoundLevel.at(-39.8) == SoundLevel(db: -40) && SoundLevel.at(-41, was: SoundLevel(db: -3)) == SoundLevel(db: -3, muted: true))
    #expect(SoundLevel(db: -3, muted: true).slider == SoundLevel.off)
    var file = ClipEdit()
    #expect(SoundLevel.fileNote(file) == nil)
    file.volumeDB = -6
    #expect(SoundLevel.fileNote(file) == "File −6 dB")
    file.muted = true
    #expect(SoundLevel.fileNote(file) == "File off")
    // The first to −6 from 0: the others by −6 each, kept in range, each its own mute.
    let base = [SoundLevel(db: 0), SoundLevel(db: -38), SoundLevel(db: 6, muted: true)]
    #expect(SoundLevel.moved(base, to: -6) == [SoundLevel(db: -6), SoundLevel(db: -40), SoundLevel(db: 0, muted: true)])
    // Off mutes all, their levels kept; leaving Off brings all back.
    let off = SoundLevel.moved(base, to: SoundLevel.off)
    #expect(off.allSatisfy(\.muted) && off.map(\.db) == [0, -38, 6])
    #expect(SoundLevel.moved(off, to: 0).allSatisfy { !$0.muted })
}
