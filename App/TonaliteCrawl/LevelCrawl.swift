// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A piece's own level and the timeline's level meter (the owner, 2026-12-21; VideoEditor.swift's LevelRow,
// LevelMeter.swift; the server's S-27): a clip in the storyline, chosen, its Level slider dragged down and
// History naming it "Level"; played, the meter beside the picture reads a level. The timeline is deleted after.

import XCTest

final class LevelCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testAPiecesLevelAndTheMeter() throws {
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
        let meter = app.descendants(matching: .any)["video.meter"].firstMatch
        XCTAssertTrue(meter.waitForExistence(timeout: 5), "no level meter beside the picture")
        let item = app.buttons["video.item.0"]
        if !item.isSelected { item.tap() }
        let level = app.descendants(matching: .any)["slider.Level"].firstMatch
        XCTAssertTrue(level.waitForExistence(timeout: 5), "no Level slider for the chosen clip")
        XCTAssertEqual(level.value as? String, "0 dB")
        // Dragged left a sixth of its width: some dB down (the slider moves from where it is, by the drag).
        let track = level.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: -level.frame.width / 6, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let down = level.value as? String ?? ""
        XCTAssertTrue(down.hasPrefix("−") && down.hasSuffix("dB"), "the Level slider didn't come down: \(down)")
        keep(app, "A clip brought down")
        app.buttons["video.play"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        keep(app, "Playing, the meter reading")
        let words = meter.value as? String ?? ""
        app.buttons["video.play"].tap()
        XCTAssertTrue(words.hasPrefix("Left") && !words.contains("peak −∞"), "the meter read nothing while playing: \(words)")
        app.buttons["video.history"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Level'")).firstMatch.waitForExistence(timeout: 5),
                      "History doesn't name the level")
        app.buttons["Done"].firstMatch.tap()
    }
}
