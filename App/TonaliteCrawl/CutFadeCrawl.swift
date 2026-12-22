// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Cutting a faded clip (the owner, 2026-12-18: "Cutting a faded clip should open a dialog bubble that points to the
// cut and asks the user if they want to fade left, fade right, both or none"; TimelineTracks.swift's CutFadeBubble):
// a clip without fades is cut with no bubble; faded, the cut is made at once and the bubble offers the four; "Both"
// is one step of History with its cut, and one undo; a tap elsewhere keeps the plain cut. The timeline is deleted
// after.

import XCTest

final class CutFadeCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// History's rows that name a cut, read and closed.
    @MainActor
    private func cuts(_ app: XCUIApplication) -> [String] {
        app.buttons["video.history"].tap()
        let rows = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'cut in two'"))
        _ = rows.firstMatch.waitForExistence(timeout: 5)
        let labels = rows.allElementsBoundByIndex.map(\.label)
        app.buttons["Done"].firstMatch.tap()
        wait(1)
        return labels
    }

    @MainActor
    func testCuttingAFadedClipAsksAboutItsEdges() throws {
        let app = XCUIApplication()
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        guard app.buttons["videos.clip.0"].waitForExistence(timeout: 20) else { throw XCTSkip("no clip on this phone") }
        app.buttons["videos.newTimeline"].tap()
        app.buttons["Create"].firstMatch.tap()
        XCTAssertTrue(app.buttons["video.addVideo"].waitForExistence(timeout: 10), "the new timeline did not open")
        defer {
            app.buttons["video.project"].tap()
            app.buttons["video.delete"].firstMatch.tap()
            app.buttons["Delete the timeline"].firstMatch.tap()
        }
        // Each piece of the faded cut needs room for its fade at the cut after its own at its other end: 2 × 0.5 s,
        // and a quarter of a second more each side for where the playhead lands. A clip with no such room is passed
        // over for the next that has it, whichever the library holds first (in the release's crawl of 2026-12-21 the
        // first was 2.0 s long, and the cut landed at 0.32 s).
        let fade = 0.5, margin = 0.25
        let room = 2 * fade + margin
        let clipLength = TimelineImport.intoStoryline(app, atLeast: 2 * room + 0.5)
        XCTAssertNotNil(clipLength, "no clip of at least \(2 * room + 0.5) s could be put in the storyline")
        guard clipLength != nil else { return }
        let timeline = app.descendants(matching: .any)["video.timeline"].firstMatch
        let time = app.staticTexts["video.time"].firstMatch
        let split = app.buttons["video.split"].firstMatch
        let bubble = app.buttons["cut.fade.both"].firstMatch
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video.item.'"))
        /// The playhead moved by a swipe on the blank space under the clips: slowly, and held at the end. A quick one
        /// is a flick, and the timeline glides on (TimelineTracks' `glideOn`) as far as the machine's load lets it: in
        /// the release's crawl of 2026-12-21 it went to within half a second of the clip's end, where the piece after
        /// the cut has no room for a fade in, and "Both" was rightly only "fade left". `points` is how far the finger
        /// goes left (into the timeline), right when negative.
        func swipe(_ points: CGFloat) {
            let frame = timeline.frame
            let d = min(max(points, -0.4 * frame.width), 0.4 * frame.width) / frame.width
            timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + d / 2, dy: 0.9))
                .press(forDuration: 0.05, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5 - d / 2, dy: 0.9)),
                       withVelocity: XCUIGestureVelocity(60), thenHoldForDuration: 0.3)
            wait(1.5)
        }
        /// The playhead's time and the timeline's length, from its label, "Playhead at 0:02.31 of 0:14.47".
        func times() -> (at: Double, length: Double)? {
            let parts = time.label.replacingOccurrences(of: "Playhead at ", with: "").components(separatedBy: " of ").map { text -> Double? in
                let mmss = text.split(separator: ":")
                guard mmss.count == 2, let m = Double(mmss[0]), let s = Double(mmss[1]) else { return nil }
                return m * 60 + s
            }
            guard parts.count == 2, let at = parts[0], let length = parts[1] else { return nil }
            return (at, length)
        }
        /// The playhead brought to the clip's middle, within `room` of neither end: a swipe sized by the timeline's
        /// zoom (TimelineTracks' `pps`: the whole timeline in the half of its width right of the playhead), read
        /// back from the playhead's label and swiped again until it is there. True when it is.
        func toTheMiddle() -> Bool {
            for _ in 0..<6 {
                guard let (t, length) = times() else { return false }
                if t >= room && length - t >= room { return true }
                let pps = min(max((timeline.frame.width / 2 - 24) / CGFloat(max(length, 1)), 4), 120)
                swipe(CGFloat(length / 2 - t) * pps)
            }
            guard let (t, length) = times() else { return false }
            return t >= room && length - t >= room
        }

        // Without fades: cut as it always was, no bubble.
        XCTAssertTrue(toTheMiddle(), "the playhead couldn't be brought to the clip's middle: \(time.label)")
        split.tap()
        wait(1)
        XCTAssertFalse(bubble.exists, "a clip without fades asked about fades at its cut")
        XCTAssertEqual(items.count, 2, "the clip without fades wasn't cut in two")
        app.buttons["video.undo"].firstMatch.tap()
        wait(1)
        XCTAssertEqual(items.count, 1, "undo didn't take the cut back")

        // Faded in and out by half a second.
        let item = app.buttons["video.item.0"]
        if !item.isSelected { item.tap() }
        XCTAssertTrue(app.buttons["timing.fadeIn"].firstMatch.waitForExistence(timeout: 5), "no fades for the chosen clip")
        app.buttons["timing.fadeIn"].firstMatch.tap()
        app.buttons["0.5 s"].firstMatch.tap()
        app.buttons["timing.fadeOut"].firstMatch.tap()
        app.buttons["0.5 s"].firstMatch.tap()
        wait(1)

        // The cut well inside the clip: each piece has room for its fade at the cut (half a second) after its own at
        // its other end, so "Both" fades both.
        _ = toTheMiddle()
        let at = times()
        XCTAssertNotNil(at, "the playhead's time can't be read: \(time.label)")
        if let (t, length) = at {
            XCTAssertTrue(t >= room && length - t >= room, "the cut at \(t) s of \(length) s leaves a piece too short to fade")
        }

        // Cut: made at once, and the bubble offers the four.
        split.tap()
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), "cutting a faded clip opened no bubble")
        for name in ["left", "right", "both", "none"] {
            XCTAssertTrue(app.buttons["cut.fade.\(name)"].exists, "the bubble has no cut.fade.\(name)")
        }
        XCTAssertEqual(app.buttons["cut.fade.left"].label, "Fade left of the cut")
        XCTAssertEqual(app.buttons["cut.fade.none"].label, "No fade at the cut")
        // One control height, and none wider than the screen leaves.
        let heights = Set(["left", "right", "both", "none"].map { app.buttons["cut.fade.\($0)"].frame.height.rounded() })
        XCTAssertEqual(heights.count, 1, "the bubble's choices are of different heights: \(heights)")
        XCTAssertTrue(app.buttons["cut.fade.none"].frame.maxX <= app.frame.maxX, "the bubble runs off the screen")
        keep(app, "The bubble at the cut")
        bubble.tap()
        wait(1)
        XCTAssertFalse(bubble.exists, "the bubble stayed after a choice")
        XCTAssertEqual(items.count, 2, "the faded clip wasn't cut in two")
        // The piece after the cut, chosen, fades in from it: "Both" applied, not "Fade left" (nor none).
        XCTAssertEqual(app.buttons["timing.fadeIn"].firstMatch.label, "Fade in, 0.5 s", "the piece after the cut doesn't fade in from it")
        keep(app, "Cut, fading both ways")
        var named = cuts(app)
        XCTAssertEqual(named.count, 1, "the cut and its fades are not one step of History: \(named)")
        XCTAssertTrue(named.first?.contains("fade left and right") ?? false, "History doesn't say how the cut fades: \(named)")
        // One undo takes back the cut and its fades together.
        app.buttons["video.undo"].firstMatch.tap()
        wait(1)
        XCTAssertEqual(items.count, 1, "one undo didn't take back the cut and its fades")

        // Cut again, and a tap elsewhere: the plain cut is kept.
        split.tap()
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), "the second cut of the faded clip opened no bubble")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        wait(1.5)
        XCTAssertFalse(bubble.exists, "a tap elsewhere didn't close the bubble")
        XCTAssertEqual(items.count, 2, "the cut wasn't kept after a tap elsewhere")
        named = cuts(app)
        XCTAssertTrue(named.contains { !$0.contains("fade") }, "the cut closed with a tap elsewhere isn't a plain one in History: \(named)")
    }
}
