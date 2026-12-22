// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's speed and fades (the owner, 2026-12-17; VideoEditor.swift's TimingRow): a clip in the storyline, chosen;
// at 2× the timeline is half as long and the clip says so; a fade in and a fade out of half a second; History names
// them. The timeline is deleted after.

import XCTest

final class TimingCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testSpeedAndFades() throws {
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
        XCTAssertTrue(TimelineImport.intoStoryline(app, [0]), "the clip couldn't be put in the storyline")
        let time = app.staticTexts["video.time"].firstMatch
        let before = time.label
        let item = app.buttons["video.item.0"]
        if !item.isSelected { item.tap() }
        let speed = app.buttons["timing.speed"].firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 5), "no Speed for the chosen clip")
        speed.tap()
        app.buttons["2×"].firstMatch.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(app.buttons["video.item.0"].label.contains("2×"), "the clip doesn't say 2×: \(app.buttons["video.item.0"].label)")
        XCTAssertNotEqual(time.label, before, "the timeline's length didn't change at 2×")
        app.buttons["timing.fadeIn"].firstMatch.tap()
        app.buttons["0.5 s"].firstMatch.tap()
        app.buttons["timing.fadeOut"].firstMatch.tap()
        app.buttons["0.5 s"].firstMatch.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(app.buttons["timing.fadeIn"].label.contains("0.5"), "the fade in: \(app.buttons["timing.fadeIn"].label)")
        keep(app, "At 2×, faded in and out")
        app.buttons["video.history"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Fades'")).firstMatch.waitForExistence(timeout: 5),
                      "History doesn't name the fades")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'at 2×'")).firstMatch.exists, "History doesn't name the speed")
        app.buttons["Done"].firstMatch.tap()
    }
}
