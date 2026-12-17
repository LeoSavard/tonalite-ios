// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Transform tool and the timeline's first version (the owner, 2026-12-16; TransformOverlay.swift,
// VideoLibrary.swift): a portrait timeline with one clip; the clip chosen and the tool turned on, its outline on the
// viewer; a pinch scales it, a drag moves it, both one step in History ("Clip 1 placed"); Reset; Crop on. Then the
// first version opened from History: the frame stays portrait and no version is added. The timeline is deleted after.

import XCTest

final class TransformCrawl: XCTestCase {
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testTransformAndTheFirstVersion() throws {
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
        // Portrait, from the settings.
        app.buttons["video.settings"].tap()
        let shape = app.buttons["timeline.shape"].firstMatch
        XCTAssertTrue(shape.waitForExistence(timeout: 5), "no Shape in the settings")
        shape.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Portrait'")).firstMatch.tap()
        app.buttons["timeline.done"].tap()

        add.tap()
        app.buttons["video.add.clips"].firstMatch.tap()
        let plus = app.buttons.matching(identifier: "video.add")
        XCTAssertTrue(plus.firstMatch.waitForExistence(timeout: 15), "no clips to add")
        plus.element(boundBy: 0).tap()
        app.buttons["Done"].firstMatch.tap()
        let item = app.buttons["video.item.0"]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the clip is not in the storyline")
        let viewer = app.descendants(matching: .any)["video.viewer"].firstMatch
        XCTAssertTrue(viewer.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(viewer.frame.height, viewer.frame.width * 1.5, "the viewer is not portrait: \(viewer.frame)")
        keep(app, "A portrait timeline")

        // The tool: the outline, a pinch, a drag.
        item.tap()
        app.buttons["video.transform"].tap()
        let outline = app.descendants(matching: .any)["transform.outline"].firstMatch
        XCTAssertTrue(outline.waitForExistence(timeout: 10), "no outline on the viewer")
        let reading = app.staticTexts["transform.reading"].firstMatch
        XCTAssertTrue(reading.label.hasPrefix("100 %"), "the reading: \(reading.label)")
        outline.pinch(withScale: 0.5, velocity: -1)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(reading.label.hasPrefix("100 %"), "the pinch did not scale: \(reading.label)")
        let from = outline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: outline.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "The clip scaled and moved")
        app.buttons["transform.crop"].tap()
        keep(app, "Crop on")
        app.buttons["transform.crop"].tap()

        app.buttons["video.history"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Clip 1 placed'")).firstMatch.waitForExistence(timeout: 5),
                      "History doesn't say the clip was placed")
        keep(app, "History: the clip placed")
        let count = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'versions'")).firstMatch
        let versions = count.label
        // The first version opened: portrait still, and no version added.
        app.descendants(matching: .any).matching(identifier: "version.row").allElementsBoundByIndex.last?.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(count.label, versions, "opening the first version added one")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Renamed'")).firstMatch.exists,
                       "a Renamed version appeared")
        keep(app, "The first version opened")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertGreaterThan(viewer.frame.height, viewer.frame.width * 1.5, "the first version is not portrait: \(viewer.frame)")
        // Back where it was: Reset there.
        XCTAssertFalse(app.buttons["video.item.0"].exists, "the first version has a clip")
    }
}
