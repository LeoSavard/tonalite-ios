// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Titles (the owner, 2026-12-16 and 17; Cut/Title.swift, TitleEditor.swift): a clip in the storyline; Text from the +
// menu waits, is dragged above the storyline and lies over it, chosen, the Transform tool on it, its outline on the
// picture; Edit clip makes it a lower third; dragged on the picture it moves; its words change and name it on the
// timeline. The timeline is deleted after.

import XCTest

final class TitleCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testALowerThirdMovedAndReworded() throws {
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

        app.buttons["video.addVideo"].firstMatch.tap()
        let textEntry = app.buttons["video.title"].firstMatch
        XCTAssertTrue(textEntry.waitForExistence(timeout: 5), "no Text in the + menu")
        textEntry.tap()
        XCTAssertTrue(app.descendants(matching: .any)["video.waiting.0"].waitForExistence(timeout: 5), "the title doesn't wait")
        TimelineImport.drag(app, to: CGVector(dx: 0.55, dy: 0.04))
        let title = app.buttons["video.overlay.0"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the title isn't on the timeline")
        XCTAssertTrue(title.label.hasPrefix("Title Text"), "the title: \(title.label)")
        let outline = app.descendants(matching: .any)["transform.outline"].firstMatch
        XCTAssertTrue(outline.waitForExistence(timeout: 10), "the title can't be moved on the picture")
        // Its style chosen on it: a lower third (the owner, 2026-12-17).
        app.buttons["video.editClip"].tap()
        let style = app.buttons["title.style"].firstMatch
        XCTAssertTrue(style.waitForExistence(timeout: 5), "no Style in the title's editor")
        style.tap()
        app.buttons["Lower third"].firstMatch.tap()
        app.buttons["title.done"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(app.buttons["video.overlay.0"].label.hasPrefix("Title Name"), "the style didn't change: \(app.buttons["video.overlay.0"].label)")
        keep(app, "A lower third on the picture")
        outline.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo: outline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "The lower third moved")

        app.buttons["video.editClip"].tap()
        let text = app.textViews["title.text"].exists ? app.textViews["title.text"] : app.textFields["title.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), "Edit clip doesn't open the title's words")
        text.tap()
        text.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "Léo")
        keep(app, "The title's words")
        app.buttons["title.done"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(app.buttons["video.overlay.0"].label.hasPrefix("Title Léo"), "the words didn't change: \(app.buttons["video.overlay.0"].label)")
        keep(app, "The title reworded")
    }
}
