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

// MARK: What the timeline's fuzz test broke (Tests/FuzzTests, docs/TESTING.md)

/// Seed 20: `.addClip X`, `.addClip X`, `.move(item: 0, to: 1)`. Two uses of one film changing places were compared by
/// their film alone: History called the step "Changed", or "Clips trimmed" where their cuts differed, and a run of
/// such moves was no step of the storyline's.
@Test func twoUsesOfOneFilmChangingPlacesAreClipsMoved() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.add(key: "a", duration: 10)
    p.trim(1, inS: 4, clipDuration: 10)
    var q = p
    q.move(from: 0, to: 1)
    #expect(TimelineStep.summary(from: p, to: q) == "Clips moved")
    #expect(Project.changed(from: p, to: q) == ["storyline"])
    // The same two, trimmed where they are, are trimmed.
    var r = p
    r.trim(0, outS: 5, clipDuration: 10)
    #expect(TimelineStep.summary(from: p, to: r) == "Clip 1 trimmed")
    // Versions kept before a clip had an id are read with new ones each: still compared by their place.
    let old = #"{"id":"p1","name":"Walk","items":[{"key":"a","in_s":0,"out_s":10},{"key":"a","in_s":4,"out_s":10}]}"#
    let then = try! JSONDecoder().decode(Project.self, from: Data(old.utf8))
    var later = try! JSONDecoder().decode(Project.self, from: Data(old.utf8))
    later.trim(1, inS: 5, clipDuration: 10)
    #expect(TimelineStep.summary(from: then, to: later) == "Clip 2 trimmed")
}

/// The history's fuzz, seed 5: an overlay removed and another added within one step (History folds a run of changes
/// to the overlays into one version) left as many overlays, and the version was named "Changed". The same for a clip
/// taken out and another put in, which was "Clips moved", and a sound that came with no clip's being separated.
@Test func piecesTakenOutAndOthersPutInAreNamed() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.addOverlay(.picture, key: "pic", outS: 4, at: 1)
    var q = p
    q.removeOverlay(0)
    q.addTitle(.plain, at: 2)
    #expect(TimelineStep.summary(from: p, to: q) == "Overlay replaced")
    // A clip for another, and a clip for the same film again.
    var r = p
    r.remove(at: 0)
    r.add(key: "b", duration: 3)
    #expect(TimelineStep.summary(from: p, to: r) == "Clip replaced")
    var s = p
    s.remove(at: 0)
    s.add(key: "a", duration: 10)
    #expect(s != p && TimelineStep.summary(from: p, to: s) == "Clip replaced")
    // A sound another device added, and a clip's grade changed there.
    var t = p
    t.sounds.append(.init(key: "a", inS: 0, outS: 2, atS: 12))
    #expect(TimelineStep.summary(from: p, to: t) == "Sound added")
    var u = p
    u.items[0].gradeFrom = "shared:abc"
    #expect(TimelineStep.summary(from: p, to: u) == "Clip 1 graded")
}

/// A picture's halves each show from 0 (a picture is cut from 0, whatever is done to it), and a faded clip's halves
/// share its fades: the step is still named as the cut it is, not as a clip added.
@Test func aPictureCutInTwoIsNamedSo() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.addPicture(key: "pic")
    var q = p
    let cut = q.split(at: 11)
    #expect(cut && q.items.count == 3)
    #expect(TimelineStep.summary(from: p, to: q) == "Clip 2 cut in two")
    // A faded clip's halves share its fades, and it is still a cut.
    p.setFades(0, in: 1, out: 1)
    q = p
    q.split(at: 5)
    #expect(TimelineStep.summary(from: p, to: q) == "Clip 1 cut in two")
}

/// What the person chose for a cut's two edges (the owner, 2026-12-18: "fade left, fade right, both or none") is in
/// the step's name; a plain cut is named as before. The sound apart of the clip cut, cut with it, is part of the cut:
/// no "Sound added".
@Test func aCutsFadesAreNamedInItsStep() {
    var p = Project(id: "p1", name: "Walk")
    p.add(key: "a", duration: 10)
    p.add(key: "b", duration: 6)
    p.setFades(1, in: 1, out: 2)
    func cut(_ fade: Project.CutFade) -> String {
        var q = p
        q.split(at: 13, fade: fade)
        return TimelineStep.summary(from: p, to: q)
    }
    #expect(cut(.none) == "Clip 2 cut in two")
    #expect(cut(.left) == "Clip 2 cut in two, fade left")
    #expect(cut(.right) == "Clip 2 cut in two, fade right")
    #expect(cut(.both) == "Clip 2 cut in two, fade left and right")
    // Its sound apart, cut with it.
    p.separateSound(1)
    #expect(cut(.none) == "Clip 2 cut in two")
    #expect(cut(.both) == "Clip 2 cut in two, fade left and right")
    // A clip with no fade whose sound apart has one: the sound's fade at the cut is the cut's.
    p.setFades(1, in: 0, out: 0)
    #expect(cut(.left) == "Clip 2 cut in two, fade left")
    // Bringing one half's sound back is named for that half.
    var q = p
    q.split(at: 13)
    var r = q
    r.rejoinSound(2)
    #expect(TimelineStep.summary(from: q, to: r) == "Clip 3's sound brought back")
}
