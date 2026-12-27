// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A phone timeline in the server's terms (ServerTimeline.swift): keys swapped, grades translated, the phone's own
// still left out, the sounds apart mapped; and the export's request.

import Cut
import Develop
import Foundation
@testable import Server
import Testing

private func timeline() -> Project {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "Takes/run-1/take-01/developed.mov", duration: 10)
    p.add(key: "Videos/IMG_1.mov", duration: 4)
    var grade = EditRecipe()
    grade.exposure = 0.5
    p.items[0].grade = grade
    p.items[0].gradeFrom = "shared:abc"
    p.separateSound(1)
    return p
}

private let keys = [
    "Takes/run-1/take-01/developed.mov": String(repeating: "a", count: 40),
    "Videos/IMG_1.mov": String(repeating: "b", count: 40),
]

@Test func aTimelineInTheServersTermsHasItsKeysAndGrades() throws {
    guard case .object(let top) = try ServerTimeline.project(timeline(), keys: keys),
          case .array(let items) = top["items"], case .object(let first) = items[0], case .object(let second) = items[1],
          case .array(let audio) = top["audio"], case .object(let sound) = audio[0]
    else { Issue.record("not the timeline's shape"); return }
    #expect(first["key"] == .string(keys["Takes/run-1/take-01/developed.mov"]!))
    #expect(first["grade_from"] == nil, "the phone's own still went to the server")
    guard case .object(let grade) = first["grade"] else { Issue.record("no grade"); return }
    #expect(grade["processVersion"] == .number(Double(ServerEdit.processVersion)), "the grade isn't the server's EditParams")
    #expect(second["grade"] == nil && second["sound_apart"] == .bool(true))
    #expect(sound["key"] == .string(keys["Videos/IMG_1.mov"]!) && sound["at_s"] == .number(10))
    #expect(top["name"] == .string("Walk") && top["fps_num"] == .number(60))
}

@Test func aLanesClipKeepsItsOwnGradeOnTheServerAndBack() throws {
    var p = timeline()
    p.addOverlay(.video, key: "Videos/IMG_1.mov", outS: 2, at: 1)
    var bright = EditRecipe()
    bright.exposure = 1
    p.setGrade(bright, of: p.overlays[0].id)
    // The clip as it came, said by an empty grade rather than none.
    p.setGrade(EditRecipe(), of: p.items[1].id)
    p.items[0].gradeFrom = nil
    let sent = try ServerTimeline.project(p, keys: keys)
    guard case .object(let top) = sent, case .array(let lanes)? = top["overlays"], case .object(let lane) = lanes[0],
          case .array(let items)? = top["items"], case .object(let second) = items[1]
    else { Issue.record("not the timeline's shape"); return }
    #expect(lane["grade"] == .object(ServerEdit(bright).tree) && second["grade"] == .object(ServerEdit(EditRecipe()).tree))
    let names = Dictionary(uniqueKeysWithValues: keys.map { ($0.value, $0.key) })
    let back = try ServerTimeline.local(sent, id: p.id) { key, _ in names[key] ?? key }
    #expect(back == p, "a grade changed on its way to the server and back")
    // One saved before the ProRAW tone map had a say (process 12) does not turn it off: a film has none.
    var old = top
    old["overlays"] = .array([.object(lane.merging(["grade": .object(["processVersion": .number(12), "exposure": .object(["ev": .number(1)])])]) { $1 })])
    let read = try ServerTimeline.local(.object(old), id: p.id) { key, _ in names[key] ?? key }.overlays[0].grade
    #expect(read?.exposure == 1 && read?.cameraToneMap == true)
}

/// A grade made elsewhere, on a piece the phone moves or trims: it goes back as it came, its process version and the fields
/// the phone has no place for with it; graded here, those stay under the change.
@Test func aPiecesGradeGoesBackAsTheServerWroteIt() throws {
    var p = timeline()
    p.items[0].grade = nil
    p.items[0].gradeFrom = nil
    let theirs: JSONValue = .object(["processVersion": .number(12), "exposure": .object(["ev": .number(1)]), "cameraProfile": .object(["id": .string("x")])])
    guard case .object(var top) = try ServerTimeline.project(p, keys: keys), case .array(var items)? = top["items"], case .object(var first) = items[0]
    else { Issue.record("not the timeline's shape"); return }
    first["grade"] = theirs
    items[0] = .object(first)
    top["items"] = .array(items)
    let held = JSONValue.object(top)
    let names = Dictionary(uniqueKeysWithValues: keys.map { ($0.value, $0.key) })
    var here = try ServerTimeline.local(held, id: p.id) { key, _ in names[key] ?? key }
    #expect(here.items[0].grade?.exposure == 1)
    func sent() throws -> [String: JSONValue] {
        guard case .object(let top) = try ServerTimeline.shared(here, id: p.id, keys: keys, over: held), case .array(let items)? = top["items"],
              case .object(let first) = items[0], case .object(let grade)? = first["grade"] else { return [:] }
        return grade
    }
    here.items[0].outS -= 1
    #expect(try JSONValue.object(sent()) == theirs, "a grade nobody touched was written anew")
    here.items[0].grade?.exposure = 2
    let changed = try sent()
    #expect(changed["cameraProfile"] == .object(["id": .string("x")]), "graded here, the piece lost what the phone doesn't know")
    #expect(ServerEdit(tree: changed).recipe.exposure == 2)
    // Taken back to none here, it is none there.
    here.items[0].grade = EditRecipe()
    let cleared = try sent()
    #expect(Grade.isNone(ServerEdit(tree: cleared).recipe) && cleared["cameraProfile"] == nil)
}

@Test func aClipWithNoKeyIsSaid() {
    #expect(throws: ServerTimeline.Problem.noKey("Videos/IMG_1.mov")) {
        try ServerTimeline.project(timeline(), keys: ["Takes/run-1/take-01/developed.mov": String(repeating: "a", count: 40)])
    }
}

extension Requests {
    @Test func aTimelineIsExportedWithItsEdits() async throws {
        let server = URL(string: "https://photos.example.com")!
        let session = Stub.session(202, #"{"jobId":"j1","file":"Walk.mov"}"#)
        let project = try ServerTimeline.project(timeline(), keys: keys)
        var edit = ClipEdit()
        edit.volumeDB = -3
        let started = try await ServerClient(session: session).exportTimeline(
            server: server, token: "t", project: project, edits: [keys["Videos/IMG_1.mov"]!: ServerClipEdit(edit)], codec: "hevc")
        #expect(started == JobStarted(jobId: "j1", file: "Walk.mov"))
        let sent = try #require(Stub.lock.withLock { Stub.seen.first })
        #expect(sent.url?.absoluteString == "https://photos.example.com/api/device/video/timelines/export")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(sent.httpBody))
        guard case .object(let o) = body, case .object(let edits) = o["edits"] else { Issue.record("no edits"); return }
        #expect(o["codec"] == .string("hevc") && edits.count == 1)
    }
}

@Test func aTimelineComesBackInThePhonesTerms() throws {
    var p = timeline()
    p.items[0].from = .init(device: "Léo’s iPhone", name: "take-01", take: .init(day: "2026-12-13", take: "run-1/take-01", size: "full"))
    let previous: JSONValue = .object(["id": .string("srv1"), "web_only": .string("kept"), "head": .string("v1")])
    let sent = try ServerTimeline.shared(p, id: "srv1", keys: keys, over: previous)
    guard case .object(let top) = sent else { Issue.record("not an object"); return }
    #expect(top["id"] == .string("srv1") && top["web_only"] == .string("kept") && top["head"] == nil)
    // Back: the keys the phone's again, the grade a recipe, the phone's own id.
    let reverse = Dictionary(uniqueKeysWithValues: keys.map { ($1, $0) })
    var askedWithTake = false
    let back = try ServerTimeline.local(sent, id: "p1") { key, from in
        if from?.take != nil { askedWithTake = true }
        return reverse[key] ?? "Server/\(key).mp4"
    }
    #expect(askedWithTake, "the take a clip came from wasn't handed to the phone")
    #expect(back.id == "p1" && back.items.map(\.key) == p.items.map(\.key) && back.sounds.map(\.key) == p.sounds.map(\.key))
    #expect(back.items[0].grade?.exposure == 0.5 && back.items[0].gradeFrom == nil)
    #expect(back.items[0].from == p.items[0].from && back.items[1].soundApart)
}

@Test func itemAndSoundIdsGoAndComeBackAndAnotherDevicesFieldsStay() throws {
    let p = timeline()
    // The server's last copy: the first item with a field of another device's, and the grade this iPhone has since
    // taken off the second.
    guard case .object(var before) = try ServerTimeline.shared(p, id: "srv1", keys: keys, over: nil),
          case .array(var items) = before["items"], case .object(var first) = items[0], case .object(var second) = items[1]
    else { Issue.record("not the timeline's shape"); return }
    first["web_note"] = .string("from a tab")
    second["grade"] = .object(["exposure": .number(1)])
    second["sound_apart"] = .bool(true)
    items[0] = .object(first)
    items[1] = .object(second)
    before["items"] = .array(items)
    var now = p
    now.items[1].soundApart = false
    let sent = try ServerTimeline.shared(now, id: "srv1", keys: keys, over: .object(before))
    guard case .object(let top) = sent, case .array(let out) = top["items"], case .object(let o0) = out[0], case .object(let o1) = out[1],
          case .array(let audio) = top["audio"], case .object(let s0) = audio[0]
    else { Issue.record("not the timeline's shape"); return }
    #expect(o0["id"] == .string(p.items[0].id) && o1["id"] == .string(p.items[1].id) && s0["id"] == .string(p.sounds[0].id))
    #expect(o0["web_note"] == .string("from a tab"), "another device's own field of an item was lost")
    #expect(o1["grade"] == nil && o1["sound_apart"] == nil, "a field the phone left out came back from the server's copy")

    let back = try ServerTimeline.local(sent, id: "p1") { key, _ in key }
    #expect(back.items.map(\.id) == p.items.map(\.id) && back.sounds.map(\.id) == p.sounds.map(\.id))
    // The server's ids are the phone's from then on.
    guard case .object(var answer) = sent, case .array(var answered) = answer["items"], case .object(var a0) = answered[0] else { return }
    a0["id"] = .string("given-by-the-server")
    answered[0] = .object(a0)
    answer["items"] = .array(answered)
    #expect(try ServerTimeline.local(.object(answer), id: "p1") { key, _ in key }.items[0].id == "given-by-the-server")
}

/// What the timeline's fuzz test broke (Tests/FuzzTests, docs/TESTING.md): a timeline with a picture in its storyline
/// or a title over it, sent to the server and read back. Their keys went through the clips' mapping and came back as
/// clips of the server's ("Server/<key>.mp4"): the picture no longer showed, and the title was no longer one.
@Test func aStorylinePictureAndATitleComeBackFromTheServerAsTheyWent() throws {
    var p = timeline()
    p.addPicture(key: "0f3a9c5e7b1d", at: 1)
    p.addOverlay(.picture, key: "a1b2c3d4e5f6", outS: 4, at: 2)
    p.addTitle(.lowerThird, at: 3)
    p.addOverlay(.video, key: "Videos/IMG_1.mov", outS: 4, at: 0, lane: -1)
    var all = keys
    all["0f3a9c5e7b1d"] = "0f3a9c5e7b1d"
    all["a1b2c3d4e5f6"] = "a1b2c3d4e5f6"
    let sent = try ServerTimeline.shared(p, id: "srv", keys: all, over: nil)
    // Coming back, a key is the phone's only where the phone holds that clip: a picture is no clip of its library.
    let reverse = Dictionary(uniqueKeysWithValues: keys.map { ($1, $0) })
    var asked: [String] = []
    let back = try ServerTimeline.local(sent, id: "p1") { key, _ in
        asked.append(key)
        return reverse[key] ?? "Server/\(key).mp4"
    }
    #expect(back.items.map(\.key) == p.items.map(\.key) && back.items[1].kind == .picture)
    #expect(back.overlays.map(\.key) == p.overlays.map(\.key) && back.overlays[1].key == "title")
    #expect(!asked.contains("title") && !asked.contains("0f3a9c5e7b1d") && !asked.contains("a1b2c3d4e5f6"))
    var grade = back
    grade.items[0].gradeFrom = p.items[0].gradeFrom
    #expect(grade == p, "the timeline comes back as it went, but for the still its grade is edited on")
}

/// A sound apart names the piece it is of (`owner`, the owner, 2026-12-18): the field goes to the server and comes
/// back as it went, through a cut that gives each half its own sound; and it is the phone's to say, so a sound the
/// phone holds with no owner does not take one from the server's last copy.
@Test func aSoundsOwnerGoesToTheServerAndComesBack() throws {
    var p = timeline()
    p.split(at: 12)
    #expect(p.sounds.count == 2 && p.sounds.map(\.owner) == [p.items[1].id, p.items[2].id])
    let sent = try ServerTimeline.shared(p, id: "srv", keys: keys, over: nil)
    guard case .object(let top) = sent, case .array(let audio)? = top["audio"], case .object(let first)? = audio.first else {
        Issue.record("no sounds were sent")
        return
    }
    #expect(first["owner"] == .string(p.items[1].id))
    let reverse = Dictionary(uniqueKeysWithValues: keys.map { ($1, $0) })
    var back = try ServerTimeline.local(sent, id: "p1") { key, _ in reverse[key] ?? key }
    back.items[0].gradeFrom = p.items[0].gradeFrom
    #expect(back == p)
    // The phone's copy with no owner on a sound, over a server's copy that had one: none is sent.
    var old = p
    old.sounds[0].owner = nil
    guard case .object(let again) = try ServerTimeline.shared(old, id: "srv", keys: keys, over: sent),
          case .array(let audioAgain)? = again["audio"], case .object(let firstAgain)? = audioAgain.first else {
        Issue.record("no sounds were sent")
        return
    }
    #expect(firstAgain["owner"] == nil)
}
