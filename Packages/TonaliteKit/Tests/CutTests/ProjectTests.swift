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
    #expect(item?["in_s"] as? Double == 1.5)
    let id = try #require(item?["id"] as? String, "an item read without an id is given one, and saved")
    #expect(id == p.items[0].id && UUID(uuidString: id) != nil && id == id.lowercased())
}

@Test func theFrameTakesAShapeAndTheEncodingReadsBackWithItsDefaults() throws {
    // A project from the web has the phone's defaults: HLG, HEVC, AAC at 48 kHz, clips fitted.
    let web = try JSONDecoder().decode(Project.self, from: Data(#"{"id":"p1","name":"W"}"#.utf8))
    #expect(web.encoding == Encoding() && web.shape == .landscape && web.ratioLabel == "16:9")
    var p = Project.create(name: "Shapes")
    (p.width, p.height) = Project.frame(.openGate, longEdge: 4216, current: (p.width, p.height))
    #expect(p.width == 4216 && p.height == 3016 && p.shape == .openGate && p.ratioLabel == "1.40:1")
    // Held upright (the owner, 2026-12-16).
    (p.width, p.height) = Project.frame(.openGatePortrait, longEdge: 4216, current: (p.width, p.height))
    #expect(p.width == 3016 && p.height == 4216 && p.shape == .openGatePortrait)
    (p.width, p.height) = Project.frame(.portrait, longEdge: 3840, current: (p.width, p.height))
    #expect(p.width == 2160 && p.height == 3840 && p.shape == .portrait && p.longEdge == 3840)
    (p.width, p.height) = Project.frame(.square, longEdge: 1081, current: (p.width, p.height))
    #expect(p.width == 1080 && p.height == 1080 && p.shape == .square)
    (p.width, p.height) = Project.frame(.custom, longEdge: 0, current: (2001, 1000))
    #expect(p.width == 2000 && p.height == 1000 && p.shape == .custom && p.ratioLabel == "2:1")
    p.encoding = Encoding(colour: .pq, video: .proRes422HQ, videoMbps: 0, audio: .pcm, sampleRate: 96000, audioKbps: 256, fill: true)
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any]
    #expect(json?["colour_space"] as? String == "rec2100-pq" && json?["video_codec"] as? String == "prores-422-hq"
            && json?["audio_sample_rate"] as? Int == 96000 && json?["fill"] as? Bool == true)
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back.encoding == p.encoding)
    // H.264 is 8-bit: no HDR with it.
    p.encoding = Encoding(colour: .hlg, video: .h264)
    #expect(throws: Project.Problem.eightBitHDR) { try p.validate(durations: [:]) }
    p.encoding.colour = .sdr
    #expect(throws: Never.self) { try p.validate(durations: [:]) }
    // The automatic bit rate: 4K at 60 in HEVC is about 50 Mb/s.
    #expect(Encoding.automaticMbps(width: 3840, height: 2160, fps: 60, codec: .hevc) == 50)
    #expect(Encoding(videoMbps: 80).mbps(width: 3840, height: 2160, fps: 60) == 80)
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

@Test func aSoundSeparatedGoesUnderItsPictureAndReadsBack() throws {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 4)
    p.add(key: "b", duration: 6)
    #expect(p.separateSound(1) == 0)
    #expect(p.separateSound(1) == nil, "a sound separated twice")
    #expect(p.items[1].soundApart && !p.items[0].soundApart)
    var expected = Project.Sound(key: "b", inS: 0, outS: 6, atS: 4)
    expected.id = p.sounds[0].id
    // It names the clip it was separated from (2026-12-18).
    expected.owner = p.items[1].id
    #expect(p.sounds == [expected] && p.sounds[0].id != p.items[1].id)
    let data = try JSONEncoder().encode(p)
    let json = String(decoding: data, as: UTF8.self)
    #expect(json.contains(#""audio":[{"#) && json.contains(#""at_s":4"#) && json.contains(#""sound_apart":true"#))
    let back = try JSONDecoder().decode(Project.self, from: data)
    #expect(back == p)
    // A timeline without sounds writes no `audio`, and an item without `sound_apart` has its sound.
    var plain = Project(id: "p2", name: "Plain")
    plain.add(key: "a", duration: 2)
    let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
    #expect(!plainJSON.contains("audio\":[") && !plainJSON.contains("sound_apart"))
    try p.validate(durations: ["a": 4, "b": 6])
}

@Test func aSoundTrimsByItsEdgesAndStacksWhereItOverlaps() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.separateSound(0)
    // Its start dragged later by 2 s: the in point follows, the end stays.
    p.trimSound(0, start: 2, clipDuration: 10)
    #expect(p.sounds[0].atS == 2 && p.sounds[0].inS == 2 && p.sounds[0].endS == 10)
    // Not before the clip's start, nor the timeline's.
    p.trimSound(0, start: -5, clipDuration: 10)
    #expect(p.sounds[0].atS == 0 && p.sounds[0].inS == 0)
    // Its end: kept in the clip.
    p.trimSound(0, end: 30, clipDuration: 10)
    #expect(p.sounds[0].outS == 10)
    p.trimSound(0, end: 5, clipDuration: 10)
    #expect(p.sounds[0].endS == 5)
    // Moved: a second sound overlapping it goes in the next lane, one after it back in the first.
    p.sounds.append(Project.Sound(key: "a", inS: 0, outS: 3, atS: 4))
    p.sounds.append(Project.Sound(key: "a", inS: 0, outS: 3, atS: 5))
    #expect(p.soundLanes == [0, 1, 0])
    p.moveSound(1, to: -3)
    #expect(p.sounds[1].atS == 0)
    #expect(p.length == 10)
    p.moveSound(2, to: 20)
    #expect(p.length == 23)
    p.removeSound(0)
    #expect(p.sounds.count == 2)
}

@Test func aSoundBroughtBackLeavesNoCopyApart() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 4)
    p.add(key: "b", duration: 6)
    p.separateSound(0)
    p.separateSound(1)
    p.rejoinSound(0)
    #expect(!p.items[0].soundApart && p.sounds.map(\.key) == ["b"])
    // Its sound removed first: brought back all the same.
    p.removeSound(0)
    p.rejoinSound(1)
    #expect(!p.items[1].soundApart && p.sounds.isEmpty)
}

@Test func whereAClipCameFromTravelsWithItAndItsSound() throws {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "Takes/run-1/take-01/developed.mov", duration: 4)
    p.items[0].from = .init(device: "Léo’s iPhone", name: "take-01", take: .init(day: "2026-12-13", take: "run-1/take-01", size: "full"))
    p.separateSound(0)
    #expect(p.sounds[0].from == p.items[0].from)
    let data = try JSONEncoder().encode(p)
    #expect(String(decoding: data, as: UTF8.self).contains(#""from":{"#))
    #expect(try JSONDecoder().decode(Project.self, from: data) == p)
    // A "from" the phone can't read is no reason to refuse the timeline.
    let odd = #"{"id":"p2","name":"Odd","items":[{"key":"a","in_s":0,"out_s":1,"from":"somewhere"}]}"#
    let read = try JSONDecoder().decode(Project.self, from: Data(odd.utf8))
    #expect(read.items[0].from == nil)
}

// MARK: Item ids (tonality-editor docs/VIDEO.md, "Item ids")

@Test func anItemsIdIsKeptAsItCameAndThroughEveryEdit() throws {
    let json = #"{"id":"p1","name":"W","items":[{"id":"x","key":"a","in_s":0,"out_s":4},{"id":"x","key":"b","in_s":0,"out_s":2},{"id":7,"key":"c","in_s":0,"out_s":2}],"audio":[{"id":"s-1","key":"a","in_s":0,"out_s":1,"at_s":0.5}]}"#
    var p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(p.items[0].id == "x" && p.sounds[0].id == "s-1")
    #expect(p.items[1].id != "x" && !p.items[1].id.isEmpty, "an id its list used before is replaced")
    #expect(UUID(uuidString: p.items[2].id) != nil, "an id that isn't a string is replaced by a new one")
    let long = String(repeating: "a", count: 65)
    #expect(Project.entryID(long) != long && Project.entryID(String(repeating: "é", count: 32)) == String(repeating: "é", count: 32))
    #expect(Project.entryID("") != "")

    let ids = p.items.map(\.id)
    p.trim(0, inS: 1, clipDuration: 4)
    p.move(from: 0, to: 2)
    #expect(p.items.map(\.id) == [ids[1], ids[2], ids[0]], "a trim and a move keep each item's id")
    // Back out and in: the ids as they were.
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back == p && back.items.map(\.id) == p.items.map(\.id) && back.sounds[0].id == "s-1")
}

@Test func aCutInTwoKeepsTheIdOnTheFirstHalfAndASeparatedSoundHasItsOwn() {
    var p = Project(id: "p1", name: "W")
    p.add(key: "a", duration: 4)
    p.add(key: "a", duration: 4)
    #expect(p.items[0].id != p.items[1].id, "a clip added twice is two items, two ids")
    let first = p.items[0].id
    let cut = p.split(at: 1)
    #expect(cut)
    #expect(p.items[0].id == first && p.items[1].id != first && p.items[1].id != p.items[2].id)
    #expect(UUID(uuidString: p.items[1].id) != nil && p.items[1].id == p.items[1].id.lowercased())
    let sound = p.separateSound(0)!
    #expect(p.sounds[sound].id != first && Set(p.items.map(\.id)).count == 3, "the sound apart is a new entry, the item keeps its id")
}

@Test func aProjectSavedBeforeIdsIsGivenThemOnceInItsFile() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ids-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ProjectStore(folder: folder)
    let old = #"{"id":"p1","name":"Old","items":[{"key":"a","in_s":0,"out_s":2}],"audio":[{"key":"a","in_s":0,"out_s":1,"at_s":0}],"updated":7}"#
    try Data(old.utf8).write(to: folder.appendingPathComponent("p1.json"))
    let first = try store.get("p1"), second = try store.get("p1")
    #expect(first.items[0].id == second.items[0].id && first.sounds[0].id == second.sounds[0].id, "the ids made stay from one read to the next")
    #expect(second.updated == 7, "writing the ids down isn't a save")
    #expect(store.list().first?.items[0].id == first.items[0].id)
}
