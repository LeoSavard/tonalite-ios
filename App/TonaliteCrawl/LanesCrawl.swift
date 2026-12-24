// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Clips placed around the storyline (the owner, 2026-12-17: "the second video can't go under the first one on a
// separate track or over it as an overlay … it should be more flexible"): two clips in the storyline; the second held
// and dragged under the storyline goes onto a lane under it, the timeline as long as its last frame; held and dragged
// back onto the storyline, it goes in among its clips. The timeline is deleted after.

import XCTest

final class LanesCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testAClipMovedUnderTheStorylineAndBack() throws {
        let app = XCUIApplication()
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        guard app.buttons["videos.clip.1"].waitForExistence(timeout: 20) else { throw XCTSkip("fewer than two clips on this phone") }
        app.buttons["videos.newTimeline"].tap()
        app.buttons["Create"].firstMatch.tap()
        XCTAssertTrue(app.buttons["video.addVideo"].waitForExistence(timeout: 10), "the new timeline did not open")
        defer {
            app.buttons["video.project"].tap()
            app.buttons["video.delete"].firstMatch.tap()
            app.buttons["Delete the timeline"].firstMatch.tap()
        }
        XCTAssertTrue(TimelineImport.intoStoryline(app, [0, 1]), "the two clips couldn't be put in the storyline")
        let timeline = app.descendants(matching: .any)["video.timeline"].firstMatch
        let second = app.buttons["video.item.1"]
        keep(app, "Two clips")
        // At twice its speed first: it may still move onto a lane (the owner, 2026-12-17).
        second.tap()
        app.buttons["timing.speed"].firstMatch.tap()
        app.buttons["2×"].firstMatch.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "The second at 2×")
        // Held, and dragged to the timeline's lower part, under the storyline.
        // Where it is drawn: the second clip, at 2× now, in the timeline's right part, the storyline in its middle.
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.55))
            .press(forDuration: 0.6, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.95)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        keep(app, "After dragging it down")
        let under = app.buttons["video.overlay.0"]
        XCTAssertTrue(under.waitForExistence(timeout: 5), "the clip didn't go onto a lane")
        XCTAssertTrue(under.label.contains("under the storyline"), "the lane: \(under.label)")
        XCTAssertTrue(under.label.contains("at 2×"), "the lane's clip lost its speed: \(under.label)")
        XCTAssertFalse(app.buttons["video.item.1"].exists, "the clip stayed in the storyline")
        keep(app, "A clip under the storyline")
        // Back onto the storyline, at its end.
        // From where it is drawn, on the lane under the storyline, to the storyline's row: by their frames, the
        // timeline's height being what the picture leaves it (2026-12-23).
        let row = app.buttons["video.item.0"].frame
        let storylineY = (row.midY - timeline.frame.minY) / timeline.frame.height
        under.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: storylineY)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(app.buttons["video.item.1"].waitForExistence(timeout: 5), "the clip didn't go back into the storyline")
        XCTAssertTrue(app.buttons["video.item.1"].label.contains("at 2×"), "the clip lost its speed: \(app.buttons["video.item.1"].label)")
        XCTAssertFalse(app.buttons["video.overlay.0"].exists, "the lane's clip stayed")
        keep(app, "Back in the storyline")
    }
}
