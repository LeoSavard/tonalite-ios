// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's speed and fades (the owner, 2026-12-17; Cut/Project.swift): its length on the timeline at its speed, a cut
// and a separated sound in the clip's own seconds, fades kept within it, and the fields as the server keeps them.

import Foundation
@testable import Cut
import Testing

@Test func aClipsSpeedSetsItsLengthAndCutsStayInItsOwnSeconds() throws {
    var p = Project(id: "p", name: "S")
    p.add(key: "a", duration: 10)
    p.add(key: "b", duration: 4)
    p.setSpeed(0, 2)
    #expect(p.items[0].duration == 5 && p.duration == 9 && p.starts[1] == 5)
    // Cut at 2 s of the timeline: 4 s into the clip.
    let cut = p.split(at: 2)
    #expect(cut)
    #expect(p.items[0].outS == 4 && p.items[1].inS == 4 && p.items[1].speed == 2)
    // Its sound separated keeps the speed, so it lasts as long as its picture.
    let separated = p.separateSound(1)
    let j = try #require(separated)
    #expect(p.sounds[j].speed == 2 && p.sounds[j].duration == p.items[1].duration)
    // A sound's end dragged a second later: two seconds more of its clip.
    let out = p.sounds[j].outS
    p.trimSound(j, end: p.sounds[j].endS - 1, clipDuration: 10)
    #expect(abs(p.sounds[j].outS - (out - 2)) < 1e-9)
    // Slowed, then fades longer than it, kept within it.
    p.setSpeed(2, 0.5)
    #expect(p.items[2].duration == 8)
    p.setFades(2, in: 6, out: 6)
    #expect(abs(p.items[2].fadeIn + p.items[2].fadeOut - 8) < 1e-9)
    #expect(Project.faded(at: 0, length: 8, fadeIn: 2, fadeOut: 2) == 0)
    #expect(Project.faded(at: 1, length: 8, fadeIn: 2, fadeOut: 2) == 0.5)
    #expect(Project.faded(at: 4, length: 8, fadeIn: 2, fadeOut: 2) == 1)
    #expect(Project.faded(at: 7.5, length: 8, fadeIn: 2, fadeOut: 2) == 0.25)
    // Saved only where it changes something.
    var json = String(decoding: try JSONEncoder().encode(Project(id: "q", name: "Q")), as: UTF8.self)
    #expect(!json.contains("speed") && !json.contains("fade_in"))
    json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(json.contains("\"speed\":2") && json.contains("\"fade_in\""))
    let back = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(back.items == p.items && back.sounds == p.sounds)
}

/// Speeds in words (the owner, 2026-12-17): fractions for a quarter, a half and three quarters.
@Test func speedsAreWrittenAsFractionsWherePlain() {
    #expect(Project.speedChoices.map(Project.speedLabel) == ["¼×", "½×", "¾×", "1×", "1.5×", "2×", "4×"])
    #expect(Project.speedLabel(1.25) == "1.25×" && Project.speedLabel(16) == "16×")
}
