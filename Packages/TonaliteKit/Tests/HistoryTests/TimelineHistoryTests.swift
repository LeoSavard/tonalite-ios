// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's versions in the photo's history tree (TimelineHistory.swift): a run of trims of one clip is one step, a
// trim of another a new one; each version named in a few words.

import Cut
import Foundation
@testable import History
import Testing

@Test func aTimelinesTrimsFoldAndItsStepsAreNamed() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.add(key: "b", duration: 6)
    var tree = VersionTree<Project>(current: p)
    let now = Date()
    // Trimming clip 1 three times in one session, then clip 2: two steps.
    for out in [9.0, 8.0, 7.0] {
        p.trim(0, outS: out, clipDuration: 10)
        tree.commit(p, base: tree.head, checkpoint: true, session: "s", now: now)
    }
    let afterFirst = tree.nodes.count
    p.trim(1, inS: 1, clipDuration: 6)
    tree.commit(p, base: tree.head, checkpoint: true, session: "s", now: now)
    #expect(tree.nodes.count == afterFirst + 1, "a trim of another clip folded into the first's step")
    #expect(tree.headNode.recipe == p)
    let steps = tree.nodes.dropFirst(2).map { n in TimelineStep.summary(from: tree.node(n.parent!)!.recipe, to: n.recipe) }
    #expect(steps == ["Clip 1 trimmed", "Clip 2 trimmed"])

    var q = p
    q.add(key: "c", duration: 3)
    #expect(TimelineStep.summary(from: p, to: q) == "Clip added")
    var r = q
    r.move(from: 2, to: 0)
    #expect(TimelineStep.summary(from: q, to: r) == "Clips moved")
    var t = q
    t.split(at: 2)
    #expect(TimelineStep.summary(from: q, to: t) == "Clip 1 cut in two")
    var u = q
    u.separateSound(1)
    #expect(TimelineStep.summary(from: q, to: u) == "Clip 2's sound separated")
    u.name = "Walk, cut"
    #expect(TimelineStep.summary(from: q, to: u) == "Clip 2's sound separated · Renamed “Walk, cut”")
}

/// The owner, 2026-12-16: opening a timeline's first version added a "Renamed" step and brought back the default
/// frame, because the tree began from the blank timeline. Its original is now the timeline as it was made.
@Test func aTimelinesFirstVersionIsItselfEmptyAndOpeningItAddsNoStep() {
    var made = Project(id: "p1", name: "First edit")
    (made.width, made.height) = (2160, 3840)
    var tree = VersionTree<Project>(original: made)
    var p = made
    p.add(key: "a", duration: 10)
    tree.commit(p, base: tree.head, checkpoint: true, session: "s")
    #expect(TimelineStep.summary(from: tree.node(tree.headNode.parent!)!.recipe, to: p) == "Clip added")
    // Opening the original gives the portrait timeline back, and keeping it is no new version.
    let opened = tree.checkout(VersionTree<Project>.original)
    #expect(opened == made)
    #expect(tree.commit(made, base: tree.head, checkpoint: true, session: "s") == .unchanged)
    #expect(tree.nodes.count == 2)

    // A tree begun from the blank timeline is given its start; the step that only named it goes.
    var old = VersionTree<Project>()
    old.commit(made, base: old.head, checkpoint: true, session: "s")
    old.commit(p, base: old.head, checkpoint: true, session: "t")
    #expect(old.nodes.count == 3)
    old.replaceOriginal(made)
    #expect(old.nodes.count == 2)
    #expect(old.headNode.recipe == p)
    #expect(old.headNode.parent == VersionTree<Project>.original)
}

@Test func aClipPlacedOrCroppedInTheFrameIsAStepOfItsOwn() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    var q = p
    q.items[0].transform = .init(x: 0.2, scale: 0.5)
    #expect(TimelineStep.summary(from: p, to: q) == "Clip 1 placed")
    #expect(Project.changed(from: p, to: q) == ["transform.0"])
    var r = q
    r.items[0].transform?.crop.left = 0.1
    #expect(TimelineStep.summary(from: q, to: r) == "Clip 1 cropped")
    #expect(TimelineStep.summary(from: r, to: p) == "Clip 1 reset in the frame")
}

@Test func overlaysAddedMovedAndFadedAreNamed() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    var q = p
    q.addOverlay(.picture, key: "pic", outS: 4, at: 1)
    #expect(TimelineStep.summary(from: p, to: q) == "Overlay added")
    var r = q
    r.moveOverlay(0, to: 3, lane: 0)
    #expect(TimelineStep.summary(from: q, to: r) == "Overlay moved")
    #expect(Project.changed(from: q, to: r) == ["overlayAt.0"])
    var t = r
    t.overlays[0].opacity = 0.5
    #expect(TimelineStep.summary(from: r, to: t) == "Overlay’s opacity")
    #expect(TimelineStep.summary(from: t, to: p) == "Overlay removed")
}

@Test func aTitlesNewWordsAreAStep() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.addTitle(.caption, at: 1)
    var q = p
    q.overlays[0].title?.text = "At the lake"
    #expect(TimelineStep.summary(from: p, to: q) == "Title changed")
    #expect(Project.changed(from: p, to: q) == ["overlayTitle.0"])
}
