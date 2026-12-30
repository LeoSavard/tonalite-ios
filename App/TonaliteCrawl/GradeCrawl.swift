// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A film's grade is settings, the clip's in the library and a piece's own in a timeline (the owner, 2026-12-26;
// GradeDesk.swift): a clip graded on one frame goes on from there on another, its editor's history with it; a timeline
// that uses it stays as it looked; a piece graded there has its own, Undo takes it back, and each half of a cut then has
// one of its own. On a stand-in library (StandIn.swift).

import XCTest

final class GradeCrawl: XCTestCase {
    /// The photo editor open on a film's frame: its Exposure slider.
    @MainActor
    private func editor(_ s: StandIn) -> XCUIElement? {
        let light = s.app.buttons["group.light"].firstMatch
        guard light.waitForExistence(timeout: 90) else { XCTFail("the clip's frame didn't open in the photo editor"); return nil }
        let exposure = s.element("slider.Exposure")
        if !exposure.waitForExistence(timeout: 5) { light.tap() }
        guard exposure.waitForExistence(timeout: 10) else { XCTFail("no Exposure slider"); return nil }
        return exposure
    }

    @MainActor
    private func value(_ slider: XCUIElement) -> String { slider.value as? String ?? "" }

    /// Exposure dragged sideways, and what it then reads.
    @MainActor
    private func drag(_ s: StandIn, _ slider: XCUIElement, by points: CGFloat) -> String {
        let from = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: points, dy: 0)))
        s.pause(1)
        return value(slider)
    }

    /// The editor's history: how many versions it lists, the original among them.
    @MainActor
    private func versions(_ s: StandIn) -> Int {
        let history = s.app.buttons["group.history"], light = s.app.buttons["group.light"]
        guard s.app.reachGroup(history) else { return -1 }
        history.tap()
        let rows = s.app.buttons.matching(identifier: "version.row")
        _ = rows.firstMatch.waitForExistence(timeout: 5)
        let n = rows.count
        if s.app.reachGroup(light) { light.tap() }
        return n
    }

    @MainActor
    private func leave(_ s: StandIn) {
        let back = s.app.buttons["Back to Tonalité"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "no way back from the clip's frame")
        back.tap()
    }

    /// A film's frame is offered the tools its grade draws and no other (the owner, 2026-12-29: "The editor allows all the tools that a
    /// photo editor features […] Obviously, many of those do not work"), and its crop is the clip's: turned a quarter there, the
    /// clip is turned on its page.
    @MainActor
    func testAFilmIsOfferedTheToolsItsGradeDraws() throws {
        let s = try StandIn(self, "grade-tools")
        let app = s.app
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        let clip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'videos.clip.' AND label CONTAINS 'stress-b'")).firstMatch
        XCTAssertTrue(s.reach(clip), "the stand-in library's clips are not listed")
        clip.tap()
        let grade = s.element("clip.grade"), graded = s.element("clip.graded"), viewer = s.element("clip.viewer")
        XCTAssertTrue(grade.waitForExistence(timeout: 15), "the clip's page didn't open")
        s.pause(2)
        let before = viewer.frame.size
        XCTAssertGreaterThan(before.width, before.height * 1.2, "the clip is not a lying one: \(before)")
        s.keep(self, "The clip as it came")
        grade.tap()
        guard editor(s) != nil else { return }
        func open(_ group: String) {
            let b = app.buttons["group.\(group)"]
            XCTAssertTrue(app.reachGroup(b), "no \(group)")
            b.tap()
            s.pause(1)
        }
        open("effects")
        XCTAssertTrue(app.buttons["tab.film"].exists && app.buttons["tab.channels"].exists, "Effects has not a film's tools")
        XCTAssertFalse(app.buttons["tab.depth"].exists, "Depth is offered on a film")
        s.keep(self, "A film's Effects")
        open("masks")
        XCTAssertTrue(app.buttons["mask.group.tools"].exists && app.buttons["mask.group.gradients"].exists, "no masks to draw")
        XCTAssertFalse(app.buttons["mask.group.people"].exists || app.buttons["mask.group.features"].exists || app.buttons["mask.server"].exists,
                       "a model's masks are offered on a film")
        XCTAssertTrue(s.element("film.stays").exists, "it isn't said that a mask stays where it is")
        s.keep(self, "A film's Masks")
        open("crop")
        XCTAssertTrue(app.buttons["crop.right"].waitForExistence(timeout: 5), "no crop on a film")
        app.buttons["crop.right"].tap()
        s.pause(1)
        s.keep(self, "A film's frame turned a quarter")
        leave(s)
        XCTAssertTrue(graded.waitForExistence(timeout: 15) && graded.label == "Graded", "the clip isn't graded: \(graded.label)")
        s.pause(3)
        s.keep(self, "The clip, turned by its grade")
        XCTAssertGreaterThan(viewer.frame.height, viewer.frame.width * 1.2, "the clip's page shows it as it came: \(viewer.frame.size)")
        XCTAssertTrue(s.tap("clip.clearGrade"))
        s.pause(3)
        XCTAssertGreaterThan(viewer.frame.width, viewer.frame.height * 1.2, "its grade cleared, the clip is still turned: \(viewer.frame.size)")
    }

    @MainActor
    func testAClipsGradeGoesOnFromFrameToFrameAndTimelinesKeepTheirs() throws {
        let s = try StandIn(self, "grade")
        let app = s.app
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        // The longest clip (6 s), which the stand-in timeline uses, to have two frames to grade on.
        let clip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'videos.clip.' AND label CONTAINS 'stress-b'")).firstMatch
        XCTAssertTrue(s.reach(clip), "the stand-in library's clips are not listed")
        clip.tap()
        let grade = s.element("clip.grade"), graded = s.element("clip.graded")
        XCTAssertTrue(grade.waitForExistence(timeout: 15) && graded.label == "Not graded", "the clip's page says it is graded: \(graded.label)")
        grade.tap()
        guard let first = editor(s) else { return }
        let set = drag(s, first, by: 60)
        XCTAssertNotEqual(set, "0", "Exposure didn't move")
        // Its original and this version, and those of the runs before: the photo editor's store is the simulator's own.
        let made = versions(s)
        XCTAssertGreaterThanOrEqual(made, 2, "the grade has no history")
        s.keep(self, "A clip's frame graded")
        leave(s)
        XCTAssertTrue(grade.waitForExistence(timeout: 15) && graded.label == "Graded", "the clip isn't graded: \(graded.label)")

        // Another frame: the grade is there, and its history.
        let strip = s.element("clip.timeline")
        let from = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: XCUIGestureVelocity(80), thenHoldForDuration: 0.2)
        s.pause(1)
        let moved = s.element("clip.viewer").value as? String ?? ""
        XCTAssertFalse(moved.hasSuffix(" 0:00.00"), "the playhead didn't move: \(moved)")
        s.keep(self, "The clip graded, at another frame")
        grade.tap()
        guard let second = editor(s) else { return }
        s.pause(1)
        s.keep(self, "Another frame of it, its grade gone on with")
        XCTAssertEqual(value(second), set, "another frame opened without the clip's grade")
        XCTAssertEqual(versions(s), made, "another frame opened without the grade's history")
        leave(s)
        XCTAssertTrue(graded.waitForExistence(timeout: 15) && graded.label == "Graded", "looking at another frame lost the grade")

        // The timeline that uses it looks as it did: its piece is not graded.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(s.element("videos.newTimeline").waitForExistence(timeout: 10), "no way back to Videos")
        for _ in 0..<3 { app.swipeDown() }
        XCTAssertTrue(s.tap("videos.timeline.0") && s.element("video.timeline").waitForExistence(timeout: 20), "the timeline didn't open")
        // The playhead well into its second clip (from 4 to 6 s).
        let track = s.element("video.timeline")
        for _ in 0..<30 where (s.clock()?.at ?? 9) < 4.4 {
            let from = track.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.1))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -28, dy: 0)), withVelocity: XCUIGestureVelocity(60), thenHoldForDuration: 0.2)
            s.pause(0.4)
        }
        XCTAssertLessThan(s.clock()?.at ?? 9, 5.7, "the playhead went past the clip")
        let piece = app.buttons["video.item.1"].firstMatch, tool = s.element("video.grade")
        XCTAssertTrue(piece.waitForExistence(timeout: 10))
        piece.tap()
        XCTAssertTrue(tool.waitForExistence(timeout: 5) && tool.isEnabled, "no Grade for the chosen clip")
        XCTAssertEqual(tool.value as? String, "Not graded", "the library's grade changed the timeline")
        s.keep(self, "The timeline, its clip chosen")

        // Its own grade, from as it came; back, the timeline is as it was left.
        let at = s.clock()?.at ?? -1
        tool.tap()
        guard let third = editor(s) else { return }
        XCTAssertNotEqual(value(third), set, "the piece took the library's grade")
        _ = drag(s, third, by: -60)
        leave(s)
        XCTAssertTrue(tool.waitForExistence(timeout: 20), "the timeline isn't back")
        s.pause(2)
        XCTAssertEqual(tool.value as? String, "Graded", "the piece isn't graded, or is no longer chosen")
        XCTAssertEqual(s.clock()?.at ?? -2, at, accuracy: 0.1, "the playhead moved while a piece was graded")
        s.keep(self, "The timeline, its clip graded")
        XCTAssertTrue(s.tap("video.undo"))
        s.pause(1.5)
        piece.tap()
        XCTAssertEqual(tool.value as? String, "Not graded", "Undo didn't take the grade back")
        XCTAssertTrue(s.tap("video.redo"))
        s.pause(1.5)

        // Cut in two: each half has the grade, then one of its own. Closer first: a half is a sliver under the other's bracket.
        track.pinch(withScale: 4, velocity: 4)
        s.pause(1)
        piece.tap()
        XCTAssertEqual(tool.value as? String, "Graded", "Redo didn't bring the grade back")
        let count = s.count("video.item.")
        XCTAssertTrue(s.tap("video.split"))
        s.pause(1.5)
        XCTAssertEqual(s.count("video.item."), count + 1, "the clip wasn't cut at \(s.clock()?.at ?? -1) s")
        let half = app.buttons["video.item.2"].firstMatch
        half.tap()
        XCTAssertEqual(tool.value as? String, "Graded", "a half lost the grade it was cut with")
        tool.press(forDuration: 1)
        let clear = app.buttons["Clear the grade"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "held, Grade offers no Clear the grade")
        s.keep(self, "Grade, held")
        clear.tap()
        s.pause(1.5)
        XCTAssertEqual(tool.value as? String, "Not graded", "the half chosen is graded still")
        piece.tap()
        XCTAssertEqual(tool.value as? String, "Graded", "clearing one half's grade took the other's")
        s.keep(self, "One half graded, the other not")
    }
}
