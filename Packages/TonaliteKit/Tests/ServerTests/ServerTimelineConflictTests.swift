// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's clashes, named by this iPhone's storyline and settled by the other side's values
// (ServerTimelineConflict.swift; tonality-editor docs/VIDEO.md, "Merging by id").

import Cut
import Foundation
@testable import Server
import Testing

private typealias Conflict = ServerTimelineState.Conflict

private func walk() -> Project {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 4)
    p.add(key: "b", duration: 4)
    p.add(key: "c", duration: 4)
    p.items[0].id = "i1"
    p.items[1].id = "i2"
    p.items[2].id = "i3"
    p.separateSound(1)
    p.sounds[0].id = "s1"
    return p
}

@Test func aClashIsNamedByItsClipsPlaceInThisIPhonesStoryline() {
    let p = walk()
    #expect(Conflict.name("items/i2/in_s", in: p) == "The in point of clip 2")
    #expect(Conflict.name("items/i3/out_s", in: p) == "The out point of clip 3")
    #expect(Conflict.name("items/i2/sound_apart", in: p) == "Clip 2’s sound apart")
    #expect(Conflict.name("items/i1/grade", in: p) == "Clip 1’s grade")
    #expect(Conflict.name("items/i1/key", in: p) == "The film clip 1 uses")
    #expect(Conflict.name("items/i1/web_note", in: p) == "Clip 1’s “web_note”")
    #expect(Conflict.name("items/gone/in_s", in: p) == "The in point of a clip")
    #expect(Conflict.name("items/gone/sound_apart", in: p) == "A clip’s sound apart")
    #expect(Conflict.name("items/i3", in: p) == "Clip 3, removed on one side")
    #expect(Conflict.name("items/gone", in: p) == "A clip, removed on one side")
    #expect(Conflict.name("items/order", in: p) == "The order of the storyline")
    #expect(Conflict.name("audio/s1/at_s", in: p) == "Sound 1’s start")
    #expect(Conflict.name("audio/s1/out_s", in: p) == "Sound 1’s out point")
    #expect(Conflict.name("audio/s9/at_s", in: p) == "A sound’s start")
    #expect(Conflict.name("audio/s1", in: p) == "Sound 1, removed on one side")
    // The settings as before.
    #expect(Conflict.name("name", in: p) == "Name" && Conflict.name("size", in: nil) == "Frame size")
    #expect(Conflict.name("rate", in: p) == "Frame rate" && Conflict.name("items", in: p) == "The storyline")
    #expect(Conflict.name("audio", in: p) == "The sounds apart" && Conflict.name("fill", in: p) == "fill")
}

@Test func aClashsPathIsReadWithIdsThatHoldASlash() {
    #expect(Conflict.Path("items/order") == .order)
    #expect(Conflict.Path("name") == .setting("name") && Conflict.Path("items") == .setting("items"))
    #expect(Conflict.Path("items/a/b/in_s", ids: ["a/b"]) == .field(list: "items", id: "a/b", field: "in_s"))
    #expect(Conflict.Path("items/a/b", ids: ["a/b"]) == .entry(list: "items", id: "a/b"))
    #expect(Conflict.Path("audio/x/at_s") == .field(list: "audio", id: "x", field: "at_s"))
    #expect(Conflict.Path("items/x") == .entry(list: "items", id: "x"))
}

private func setting(_ path: String, theirs: JSONValue?) -> Conflict.Setting {
    Conflict.Setting(path: path, base: nil, theirs: theirs, yours: nil)
}

private func items(_ v: JSONValue) -> [[String: JSONValue]] {
    guard case .object(let top) = v, case .array(let a)? = top["items"] else { return [] }
    return a.compactMap { if case .object(let o) = $0 { o } else { nil } }
}

@Test func theOtherSidesChoicesAreAppliedByPath() throws {
    let doc = try ServerTimeline.shared(walk(), id: "srv1", keys: ["a": "ka", "b": "kb", "c": "kc"], over: nil)
    // A field of an item, one taken off, a setting, the frame.
    var out = Conflict.choose([
        setting("items/i2/in_s", theirs: .number(0.5)),
        setting("items/i2/sound_apart", theirs: .null),
        setting("name", theirs: .string("Walk, cut")),
        setting("size", theirs: .object(["width": .number(1920), "height": .number(1080)])),
        setting("audio/s1/at_s", theirs: .number(0.75)),
    ], in: doc)
    var it = items(out)
    #expect(it[1]["in_s"] == .number(0.5) && it[1]["sound_apart"] == nil && it[0]["in_s"] == .number(0))
    guard case .object(let top) = out, case .array(let audio)? = top["audio"], case .object(let s)? = audio.first else { Issue.record("no sound"); return }
    #expect(top["name"] == .string("Walk, cut") && top["width"] == .number(1920) && top["height"] == .number(1080))
    #expect(s["at_s"] == .number(0.75))

    // Removed there: removed here too.
    out = Conflict.choose([setting("items/i3", theirs: .null)], in: doc)
    #expect(items(out).map { $0["id"] } == [.string("i1"), .string("i2")])
    // Trimmed there: replaced whole.
    let trimmed: JSONValue = .object(["id": .string("i1"), "key": .string("ka"), "in_s": .number(1), "out_s": .number(3)])
    out = Conflict.choose([setting("items/i1", theirs: trimmed)], in: doc)
    #expect(items(out)[0]["in_s"] == .number(1) && items(out).count == 3)
    // Removed here, changed there: brought back, at the end.
    let back: JSONValue = .object(["id": .string("i9"), "key": .string("kz"), "in_s": .number(0), "out_s": .number(2)])
    out = Conflict.choose([setting("items/i9", theirs: back)], in: doc)
    #expect(items(out).map { $0["id"] } == [.string("i1"), .string("i2"), .string("i3"), .string("i9")])

    // The other side's order, an item it doesn't name left in its place.
    let four = Conflict.choose([setting("items/i9", theirs: back)], in: doc)
    out = Conflict.choose([setting("items/order", theirs: .array([.string("i3"), .string("i1"), .string("i9")]))], in: four)
    it = items(out)
    #expect(it.map { $0["id"] } == [.string("i3"), .string("i2"), .string("i1"), .string("i9")])
    #expect(it[1]["id"] == .string("i2"), "the item the order doesn't name moved")
}
