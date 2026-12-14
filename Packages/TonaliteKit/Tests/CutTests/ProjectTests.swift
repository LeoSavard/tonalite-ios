// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A video project reads and writes as the web editor's (tonality-nle crates/nle/src/project.rs), and the storyline's
// operations keep every cut in its clip.

import Develop
import Foundation
import Testing
@testable import Cut

@Test func aProjectFromTheWebReadsWithItsDefaults() throws {
    let json = #"{"id":"p1765600000000","name":"Walk","items":[{"key":"a1b2","in_s":1.5,"out_s":4.0}],"updated":7}"#
    let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(p.width == 3840 && p.height == 2160 && p.fpsNum == 60 && p.fpsDen == 1)
    #expect(p.items.count == 1 && p.items[0].duration == 2.5 && p.items[0].grade == nil)
    let out = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any]
    #expect(out?["fps_num"] as? Int == 60)
    let item = (out?["items"] as? [[String: Any]])?.first
    #expect(item?["in_s"] as? Double == 1.5 && item?["id"] == nil, "the phone's own id is not saved")
}

@Test func aGradeTravelsWithItsClip() throws {
    var p = Project.create(name: "  Graded  ")
    #expect(p.name == "Graded" && Project.isID(p.id))
    p.add(key: "k", duration: 10)
    var grade = EditRecipe()
    grade.exposure = 0.5
    p.items[0].grade = grade
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back.items[0].grade?.exposure == 0.5)
    #expect(Project.create(name: " ").name == "Untitled")
}

@Test func theStorylineKeepsEachCutInItsClip() {
    var p = Project.create(name: "Cuts")
    p.add(key: "a", duration: 10)
    p.add(key: "b", duration: 4)
    #expect(p.duration == 14 && p.starts == [0, 10])
    p.trim(0, inS: 2, outS: 20, clipDuration: 10)
    #expect(p.items[0].inS == 2 && p.items[0].outS == 10)
    p.trim(0, inS: 11, clipDuration: 10)
    #expect(abs(p.items[0].duration - p.frame) < 1e-9, "at least a frame")
    p.trim(0, inS: 0, outS: 6, clipDuration: 10)
    let at = p.locate(7)
    #expect(at?.index == 1 && at?.offset == 1)
    let cut = p.split(at: 3)
    #expect(cut)
    #expect(p.items.map(\.key) == ["a", "a", "b"] && p.items[0].outS == 3 && p.items[1].inS == 3)
    let again = p.split(at: 3)
    #expect(!again, "on a cut already")
    p.move(from: 2, to: 0)
    #expect(p.items.map(\.key) == ["b", "a", "a"])
    p.remove(at: 1)
    #expect(p.duration == 4 + 3)
    #expect(throws: Project.Problem.noClip(item: 0)) { try p.validate(durations: [:]) }
    #expect(throws: Never.self) { try p.validate(durations: ["a": 10, "b": 4]) }
}

@Test func theStoreListsTheLastSavedFirst() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("projects-\(UUID().uuidString)")
    let store = ProjectStore(folder: dir)
    let a = try store.save(Project(id: "pa", name: "A"), now: Date(timeIntervalSince1970: 10))
    try store.save(Project(id: "pb", name: "B"), now: Date(timeIntervalSince1970: 20))
    #expect(store.list().map(\.id) == ["pb", "pa"])
    #expect(try store.get("pa") == a)
    try store.delete("pb")
    #expect(store.list().map(\.id) == ["pa"])
    #expect(throws: (any Error).self) { try store.save(Project(id: "../x", name: "bad")) }
}
