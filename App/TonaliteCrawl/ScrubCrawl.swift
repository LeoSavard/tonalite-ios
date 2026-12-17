// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The playhead moved by the timeline (the owner, 2026-12-16: "I cannot seem to move the seeker forward or backward"):
// a timeline with a clip, swiped left and right; the time moves each way and the page stays open. Deleted after.

import XCTest

final class ScrubCrawl: XCTestCase {
    @MainActor
    func testSwipingTheTimelineMovesThePlayhead() throws {
        let app = XCUIApplication()
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        guard app.buttons["videos.clip.0"].waitForExistence(timeout: 20) else { throw XCTSkip("no clip on this phone") }
        app.buttons["videos.newTimeline"].tap()
        app.buttons["Create"].firstMatch.tap()
        let add = app.buttons["video.addVideo"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "the new timeline did not open")
        defer {
            app.buttons["video.project"].tap()
            app.buttons["video.delete"].firstMatch.tap()
            app.buttons["Delete the timeline"].firstMatch.tap()
        }
        add.tap()
        app.buttons["video.add.clips"].firstMatch.tap()
        let plus = app.buttons.matching(identifier: "video.add")
        XCTAssertTrue(plus.firstMatch.waitForExistence(timeout: 15), "no clips to add")
        plus.element(boundBy: 0).tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["video.item.0"].waitForExistence(timeout: 10))
        let time = app.staticTexts["video.time"].firstMatch
        let timeline = app.descendants(matching: .any)["video.timeline"].firstMatch
        func now() -> String { time.label }
        let start = now()
        print("clip starts at \(app.buttons["video.item.0"].frame.minX)")
        // On the blank space below the clip, as the owner did, then on the clip.
        for (label, y) in [("clip", 0.4), ("blank", 0.9), ("clip again", 0.4)] {
            let before = now()
            timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y))
                .press(forDuration: 0.01, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y)))
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "after swiping the \(label) left; clip at \(app.buttons["video.item.0"].frame.minX)"
            shot.lifetime = .keepAlways
            self.add(shot)
            XCTAssertNotEqual(now(), before, "swiping the \(label) left didn't move the playhead (clip at \(app.buttons["video.item.0"].frame.minX))")
            let later = now()
            timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: y))
                .press(forDuration: 0.01, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: y)))
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            XCTAssertNotEqual(now(), later, "swiping the \(label) right didn't move the playhead back")
            XCTAssertTrue(add.exists, "a swipe on the timeline left the page")
        }
        _ = start
    }
}
