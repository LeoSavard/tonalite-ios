// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline's page as the owner laid it out (2026-12-16; VideoEditor.swift, TimelineTracks.swift): two of the phone's
// clips added; the first chosen, its end's bracket dragged shorter, then held still and dragged again, finely; the
// second held and moved before the first; the first's sound separated into the row below; the settings a tap away
// and the exports in the menu; the page never scrolls. The timeline is deleted after. Skipped where the phone has
// fewer than two clips.

import XCTest

final class TimelineCrawl: XCTestCase {
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testTrimMoveAndSeparate() throws {
        let app = XCUIApplication()
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        guard app.buttons["videos.clip.1"].waitForExistence(timeout: 20) else { throw XCTSkip("fewer than two clips on this phone") }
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
        plus.element(boundBy: 1).tap()
        app.buttons["Done"].firstMatch.tap()

        let first = app.buttons["video.item.0"]
        let second = app.buttons["video.item.1"]
        XCTAssertTrue(second.waitForExistence(timeout: 10), "the two clips are not in the storyline")
        keep(app, "A timeline, two clips")

        // Chosen: its brackets; its end dragged shorter (the clip's spoken length, "Clip 1, <name>, 0:15.00").
        func length(_ element: XCUIElement) -> Double {
            let parts = element.label.components(separatedBy: ", ")
            guard parts.count > 2 else { return 0 }
            let clock = parts[2].split(separator: ":").compactMap { Double($0) }
            return clock.count == 2 ? clock[0] * 60 + clock[1] : 0
        }
        first.tap()
        let end = app.descendants(matching: .any)["video.handle.end"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 5), "choosing the clip shows no brackets")
        let before = length(first)
        let grab = end.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.05, thenDragTo: grab.withOffset(CGVector(dx: -40, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = length(app.buttons["video.item.0"])
        XCTAssertLessThan(after, before - 1, "dragging the end's bracket did not shorten the clip (\(before) s → \(after) s)")
        keep(app, "The first clip, trimmed")

        // Held still first, then dragged: fine, a tenth as far.
        let end2 = app.descendants(matching: .any)["video.handle.end"].firstMatch
        let grab2 = end2.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab2.press(forDuration: 0.9, thenDragTo: grab2.withOffset(CGVector(dx: -40, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let fine = length(app.buttons["video.item.0"])
        XCTAssertLessThan(fine, after, "the fine drag did nothing")
        XCTAssertGreaterThan(fine, after - (before - after) / 3, "the drag after holding still was not fine (\(after) s → \(fine) s)")

        // The second held and moved before the first.
        let secondName = second.label
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: app.buttons["video.item.0"].coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let nowFirst = app.buttons["video.item.0"].label
        XCTAssertTrue(nowFirst.contains(secondName.components(separatedBy: ", ")[1]), "holding and moving the second clip did not put it first: \(nowFirst)")
        keep(app, "The second clip moved first")

        // The first's sound separated: a sound under the storyline.
        app.buttons["video.item.0"].tap()
        app.buttons["video.separate"].tap()
        XCTAssertTrue(app.buttons["video.sound.0"].waitForExistence(timeout: 5), "no sound under the storyline")
        XCTAssertTrue(app.buttons["video.item.0"].label.contains("its sound separated"), "the clip doesn't say its sound is apart")
        keep(app, "A sound separated")
        // Brought back: the sound apart goes.
        app.buttons["video.item.0"].tap()
        app.buttons["video.separate"].tap()
        XCTAssertFalse(app.buttons["video.sound.0"].waitForExistence(timeout: 3), "the sound apart stayed when brought back")
        app.buttons["video.item.0"].tap()
        app.buttons["video.separate"].tap()
        XCTAssertTrue(app.buttons["video.sound.0"].waitForExistence(timeout: 5), "separating again made no sound")

        // The settings a tap away, the exports in the menu.
        app.buttons["video.settings"].tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        keep(app, "The timeline's settings")
        app.swipeDown(velocity: .fast)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.buttons["video.project"].tap()
        XCTAssertTrue(app.buttons["video.exports"].firstMatch.waitForExistence(timeout: 5), "no Exports in the menu")
        app.buttons["video.exports"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Exports"].waitForExistence(timeout: 5), "Exports did not open")
        app.buttons["Done"].firstMatch.tap()
    }
}
