// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Overlays on free lanes above the storyline (Cut/Overlay.swift): a lane each where they would overlap, moved and
// trimmed without overlapping a neighbour, the empty lanes closed up, and the field as the server keeps it.

import Foundation
@testable import Cut
import Testing

@Test func overlaysTakeTheLowestFreeLaneAndNeverOverlapOnOne() {
    var p = Project(id: "p", name: "O")
    p.add(key: "a", duration: 20)
    let first = p.addOverlay(.video, key: "b", inS: 2, outS: 6, at: 1)
    let second = p.addOverlay(.picture, key: "pic", outS: Project.pictureSeconds, at: 3)
    let third = p.addOverlay(.video, key: "c", outS: 2, at: 8)
    #expect(p.overlays[first].lane == 0 && p.overlays[second].lane == 1 && p.overlays[third].lane == 0)
    #expect(p.overlayLanes == 2)
    // Moved onto the first's lane where it is: the nearest free lane above, which is its own.
    p.moveOverlay(third, to: 2, lane: 0)
    #expect(p.overlays[third].lane == 2 || p.overlays[third].lane == 1 && p.overlays[second].endS <= 2)
    // Moved clear of everything onto lane 0, the empty lane above closes up.
    p.moveOverlay(third, to: 15, lane: 0)
    #expect(p.overlays[third].lane == 0)
    #expect(p.overlayLanes == 2)
    // The picture keeps its lane while the one under it is used; emptied, it closes up.
    p.removeOverlay(first)
    #expect(p.overlays.map(\.lane) == [1, 0])
    p.removeOverlay(1)
    #expect(p.overlays.map(\.lane) == [0], "the picture moved down to the empty lane")
}

@Test func anOverlaysTrimStopsAtItsClipAndItsNeighbours() {
    var p = Project(id: "p", name: "O")
    p.add(key: "a", duration: 20)
    let v = p.addOverlay(.video, key: "b", inS: 2, outS: 6, at: 4)
    let w = p.addOverlay(.video, key: "c", inS: 0, outS: 3, at: 10)
    #expect(p.overlays[w].lane == 0)
    // The start earlier: the clip's in follows, down to the clip's start (2 s before), the end where it was.
    p.trimOverlay(v, start: 0, clipDuration: 30)
    #expect(p.overlays[v].atS == 2 && p.overlays[v].inS == 0 && p.overlays[v].endS == 8)
    // The end later: stopped by the next overlay on the lane.
    p.trimOverlay(v, end: 20, clipDuration: 30)
    #expect(p.overlays[v].endS == 10)
    // A picture has no clip to run out of; its start moves its length, not an in point.
    let pic = p.addOverlay(.picture, key: "pic", outS: 4, at: 14)
    p.trimOverlay(pic, start: 13)
    #expect(p.overlays[pic].inS == 0 && p.overlays[pic].duration == 5 && p.overlays[pic].atS == 13)
    #expect(p.overlays[pic].endS == 18 && p.length == 20)
}

@Test func overlaysAreSavedAsTheServerKeepsThem() throws {
    var p = Project(id: "p", name: "O")
    p.add(key: "a", duration: 20)
    var json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(!json.contains("overlays"))
    let i = p.addOverlay(.picture, key: "pic", outS: 4, at: 1)
    p.overlays[i].opacity = 0.5
    p.overlays[i].transform = .init(x: 0.3, scale: 0.4)
    json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(json.contains("\"overlays\"") && json.contains("\"kind\":\"picture\""))
    let back = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(back.overlays == p.overlays)
    // As another reader may write one: the defaults.
    let read = try JSONDecoder().decode(Project.Overlay.self, from: Data(#"{"key":"k","out_s":3}"#.utf8))
    #expect(read.kind == .video && read.atS == 0 && read.lane == 0 && read.opacity == 1)
}

/// Titles (Cut/Title.swift; the owner, 2026-12-16): a style comes with its words, size and place; saved on the overlay.
@Test func aTitleComesAsItsStyleAndIsSavedOnItsOverlay() throws {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 10)
    let k = p.addTitle(.lowerThird, at: 2)
    #expect(p.overlays[k].kind == .title && p.overlays[k].key == "title" && p.overlays[k].duration == Project.pictureSeconds)
    #expect(p.overlays[k].title?.box == true && p.overlays[k].title?.align == .leading)
    #expect(p.overlays[k].transform == Project.Transform(x: -0.22, y: 0.3))
    #expect(p.overlays[k].title?.name == "Name")
    p.overlays[k].title?.text = "Léo\nDirector"
    p.overlays[k].title?.colour = "#ff8800"
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back.overlays == p.overlays)
    #expect(back.overlays[k].title?.rgb.0 == 1)
    // A plain title, as another reader may write it.
    let read = try JSONDecoder().decode(Project.Overlay.self, from: Data(#"{"kind":"title","key":"title","out_s":3,"title":{"text":"Hi"}}"#.utf8))
    #expect(read.title?.style == .plain && read.title?.size == 0.06 && read.title?.colour == "#ffffff")
    // A title's start moves its length, as a picture's does.
    p.trimOverlay(k, start: 1)
    #expect(p.overlays[k].inS == 0 && p.overlays[k].duration == 5)
}


/// Lanes under the storyline, pictures in it, and clips moved between the two (the owner, 2026-12-17).
@Test func clipsMoveBetweenTheStorylineAndLanesOverAndUnderIt() throws {
    var p = Project(id: "p", name: "L")
    p.add(key: "a", duration: 6)
    p.add(key: "b", duration: 4)
    p.addPicture(key: "pic", at: 1)
    #expect(p.items[1].kind == .picture && p.duration == 14)
    // The second clip under the first, on lane -1; then another under it goes to -2.
    let moved = p.itemToLane(2, at: 0, lane: -1)
    let k = try #require(moved)
    #expect(p.overlays[k].lane == -1 && p.items.count == 2 && p.lanesBelow == 1)
    p.addOverlay(.video, key: "c", outS: 3, at: 1, lane: -1)
    #expect(p.overlays.map(\.lane).sorted() == [-2, -1] && p.lanesBelow == 2 && p.overlayLanes == 0)
    // Back into the storyline, first: the lane under it closes up.
    let put = p.laneToStoryline(k, at: 0)
    let i = try #require(put)
    #expect(i == 0 && p.items[0].key == "b" && p.overlays.map(\.lane) == [-1])
    // A picture item saved with its kind, read back.
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back.items.map(\.kind) == [.video, .video, .picture] && back.overlays == p.overlays)
}


/// A clip at another speed, or with its sound apart, moves onto a lane and back keeping both (the owner, 2026-12-17).
@Test func aSpedClipWithItsSoundApartMovesOntoALaneAndBack() throws {
    var p = Project(id: "p", name: "S")
    p.add(key: "a", duration: 8)
    p.setSpeed(0, 2)
    let separated = p.separateSound(0)
    #expect(separated != nil)
    let moved = p.itemToLane(0, at: 1, lane: 0)
    let k = try #require(moved)
    #expect(p.overlays[k].speed == 2 && p.overlays[k].soundApart && p.overlays[k].duration == 4)
    // Its end a second later on the timeline: two seconds more of its clip.
    p.trimOverlay(k, end: p.overlays[k].endS - 1, clipDuration: 8)
    #expect(abs(p.overlays[k].outS - 6) < 1e-9)
    p.setOverlaySpeed(k, 0.5)
    #expect(abs(p.overlays[k].duration - 12) < 1e-9)
    let put = p.laneToStoryline(k, at: 0)
    let i = try #require(put)
    #expect(p.items[i].speed == 0.5 && p.items[i].soundApart)
    let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    #expect(back.items == p.items)
}

/// A field another reader wrote that isn't a number or a yes/no falls back to its default, as the server reads it
/// (its note, 2026-12-17), rather than losing the whole overlay.
@Test func anUnreadableSpeedOrSoundApartFallsBackToTheDefault() throws {
    let o = try JSONDecoder().decode(Project.Overlay.self, from: Data(#"{"kind":"video","key":"k","out_s":3,"speed":"fast","sound_apart":"yes","fade_in":"x"}"#.utf8))
    #expect(o.speed == 1 && !o.soundApart && o.fadeIn == 0)
    let i = try JSONDecoder().decode(Project.Item.self, from: Data(#"{"key":"k","in_s":0,"out_s":3,"speed":null,"sound_apart":1}"#.utf8))
    #expect(i.speed == 1 && !i.soundApart)
}
