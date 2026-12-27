// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Whose grade a film is drawn with (Cut's Grade.swift; the owner, 2026-12-26): a timeline's piece its own, each half of a
// cut its own, on a lane as in the storyline, and none of them moved by what the clip's becomes in the library.

import Cut
import Develop
import Foundation
import Testing

private func graded(_ ev: Double) -> EditRecipe {
    var r = EditRecipe()
    r.exposure = ev
    return r
}

@Suite("A film's grade") struct GradeTests {
    @Test("A piece's own grade comes before its clip's, and an empty one is the clip as it came") func own() {
        #expect(Grade.drawn(piece: graded(1), clip: graded(-1)) == graded(1))
        #expect(Grade.drawn(piece: nil, clip: graded(-1)) == graded(-1))
        #expect(Grade.drawn(piece: EditRecipe(), clip: graded(-1)) == nil)
        #expect(Grade.drawn(piece: nil, clip: nil) == nil)
        // A film has no ProRAW tone map: the switch grades nothing, whichever way it is read.
        var off = EditRecipe()
        off.cameraToneMap = false
        #expect(Grade.isNone(off) && Grade.same(off, nil) && !Grade.same(graded(1), nil))
        #expect(Grade.of(off) == EditRecipe())
    }

    @Test("Numbers a hair apart draw the same; a step of a slider doesn't") func hair() {
        var a = graded(1), b = graded(1)
        (a.contrast, b.contrast) = (20, 19.999999999999996)
        #expect(a != b && Grade.same(a, b))
        b.contrast = 20.5
        #expect(!Grade.same(a, b))
        // The process of a grade with no Clarity says nothing; with some, it does.
        b.contrast = 20
        b.process = 2
        #expect(Grade.same(a, b))
        (a.presence, b.presence) = (Presence(clarity: 30), Presence(clarity: 30))
        #expect(!Grade.same(a, b))
    }

    @Test("A clip cut in two and graded after has a grade a half") func cut() throws {
        var p = Project.create(name: "Cut")
        p.add(key: "a", duration: 10)
        let first = p.items[0].id
        p.setGrade(graded(1), of: first)
        let two = p.split(at: 4)
        #expect(two)
        #expect(p.items.map(\.grade) == [graded(1), graded(1)], "a half lost the grade it was cut with")
        p.setGrade(graded(-2), of: p.items[1].id)
        #expect(p.items.map(\.grade) == [graded(1), graded(-2)])
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(back == p, "the timeline doesn't hold its grades")
    }

    @Test("A clip keeps its grade onto a lane and back") func lanes() throws {
        var p = Project.create(name: "Lanes")
        p.add(key: "a", duration: 4)
        p.setGrade(graded(1), of: p.items[0].id)
        let lane = p.itemToLane(0, at: 0, lane: 0)
        let k = try #require(lane)
        #expect(p.overlays[k].grade == graded(1))
        p.setGrade(graded(2), of: p.overlays[k].id)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
        let item = p.laneToStoryline(k, at: 0)
        let i = try #require(item)
        #expect(p.items[i].grade == graded(2))
        // A picture and a title have none.
        p.addOverlay(.picture, key: "p", outS: 2, at: 0)
        p.setGrade(graded(1), of: p.overlays[0].id)
        #expect(p.overlays[0].grade == nil)
    }

    @Test("What a clip's grade becomes changes no timeline that uses it") func library() {
        var p = Project.create(name: "Library")
        p.add(key: "a", duration: 4)
        p.add(key: "a", duration: 4)
        p.add(key: "b", duration: 4)
        p.addOverlay(.video, key: "a", outS: 2, at: 0)
        p.setGrade(graded(1), of: p.items[0].id)
        let before = p.items.map { Grade.drawn(piece: $0.grade, clip: $0.key == "a" ? graded(-1) : nil) }
        let kept = p.keepGrades(of: "a", as: graded(-1))
        let after = p.items.map { Grade.drawn(piece: $0.grade, clip: $0.key == "a" ? graded(3) : nil) }
        #expect(kept && before == after && p.overlays[0].grade == graded(-1) && p.items[2].grade == nil)
        let again = p.keepGrades(of: "a", as: graded(3))
        #expect(!again, "a piece with a grade of its own was given another")
        // Not graded until now: as it came, from now on.
        p.keepGrades(of: "b", as: nil)
        #expect(Grade.drawn(piece: p.items[2].grade, clip: graded(3)) == nil)
    }

    @Test("The frame to grade is the one under the playhead, or the piece's nearest") func frame() throws {
        var p = Project.create(name: "Frame")
        p.add(key: "a", duration: 10)
        p.add(key: "b", duration: 10)
        p.trim(1, inS: 2, outS: 8, clipDuration: 10)
        p.setSpeed(1, 2)
        let b = p.items[1].id
        #expect(try abs(#require(p.filmTime(of: b, at: 11)) - 4) < 1e-9, "a second in at twice the speed is two of the clip's")
        #expect(p.filmTime(of: b, at: 3) == 2)
        let last = try #require(p.filmTime(of: b, at: 60))
        #expect(last < 8 && last > 7.9)
        #expect(p.filmTime(of: "none", at: 0) == nil)
    }
}
