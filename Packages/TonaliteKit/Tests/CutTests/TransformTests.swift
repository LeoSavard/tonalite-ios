// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A storyline clip's transform (Cut/Transform.swift): where its picture lands in the frame, what a crop keeps, and the
// field as the server keeps it.

import Foundation
@testable import Cut
import Testing

private func near(_ p: (x: Double, y: Double), _ q: (Double, Double)) -> Bool { abs(p.x - q.0) < 1e-9 && abs(p.y - q.1) < 1e-9 }

@Test func aPortraitPictureFitsAPortraitFrameAndMovesScalesAndTurnsAboutItsCentre() {
    let source = (width: 3016.0, height: 4216.0), frame = (width: 2160.0, height: 3840.0)
    // Fitted: as wide as the frame, centred, black above and below.
    let fitted = Project.Transform().corners(source: source, frame: frame, fill: false)
    let h = 4216.0 * 2160 / 3016
    #expect(near(fitted[0], (0, (3840 - h) / 2)) && near(fitted[2], (2160, (3840 + h) / 2)))
    // Half the size, a quarter of the frame to the right: its centre at 3/4 across.
    let moved = Project.Transform(x: 0.25, scale: 0.5).corners(source: source, frame: frame, fill: false)
    #expect(near(((moved[0].x + moved[2].x) / 2, (moved[0].y + moved[2].y) / 2), (1620, 1920)))
    #expect(abs((moved[1].x - moved[0].x) - 1080) < 1e-9)
    // A quarter turn clockwise: the top left corner goes to the top right.
    let turned = Project.Transform(rotation: 90).corners(source: source, frame: frame, fill: false)
    #expect(turned[0].x > 1080 && turned[0].y < 1920)
    // The matrix and its inverse meet.
    let m = Project.Transform(x: 0.1, y: -0.2, scale: 1.3, rotation: 17).matrix(source: source, frame: frame, fill: true)
    #expect(near(m.inverted!.apply(m.apply((100, 200))), (100, 200)))
}

@Test func aCropKeepsTheRestWhereItWas() {
    let source = (width: 1000.0, height: 500.0), frame = (width: 1000.0, height: 500.0)
    let t = Project.Transform(crop: .init(left: 0.1, top: 0.2, right: 0.3, bottom: 0))
    let k = t.kept(source: source)
    #expect(k.x == 100 && k.y == 100 && abs(k.width - 600) < 1e-9 && k.height == 400)
    let c = t.corners(source: source, frame: frame, fill: false)
    #expect(near(c[0], (100, 100)) && near(c[2], (700, 500)))
    // Never less than a hundredth.
    let all = Project.Transform(crop: .init(left: 0.7, right: 0.7)).kept(source: source)
    #expect(abs(all.width - 10) < 1e-9)
}

@Test func theTransformIsSavedOnlyWhenItMovesSomething() throws {
    var p = Project(id: "p", name: "T")
    p.add(key: "a", duration: 5)
    var json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(!json.contains("transform"))
    p.items[0].transform = .init(x: 0.5, scale: 2, crop: .init(top: 0.1))
    json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(json.contains("\"transform\""))
    let back = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
    #expect(back.items[0].transform == p.items[0].transform)
    // As another reader may write it: missing keys are their defaults.
    let partial = try JSONDecoder().decode(Project.Transform.self, from: Data(#"{"x":0.2,"crop":{"left":0.1}}"#.utf8))
    #expect(partial == Project.Transform(x: 0.2, crop: .init(left: 0.1)))
    // Splitting a clip keeps the transform on both halves.
    var q = p
    let cut = q.split(at: 2)
    #expect(cut)
    #expect(q.items[1].transform == p.items[0].transform)
}
