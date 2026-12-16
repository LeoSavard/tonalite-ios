// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A look pasted across a selection in Recent (tonality-editor, web/src/lib/ui/SelectionBar.svelte): the photo's
// picture in Recent shows its new look at once, not when the photo is next opened. It uses what earlier tests leave:
// a photo in Recent with its edit kept (FromAnotherApp, the walk) and a copied look (LookToolsCrawl), so it skips
// when run alone.

import XCTest

final class SelectionCrawl: XCTestCase {
    @MainActor
    func testPasteLookRedrawsRecent() throws {
        let app = XCUIApplication()
        app.launch()
        let select = app.buttons["recent.select"]
        if !select.waitForExistence(timeout: 5) {
            let photos = app.buttons["home.photos"]
            XCTAssertTrue(photos.waitForExistence(timeout: 10), "\(app.debugDescription)")
            photos.tap()
        }
        let tile = app.buttons.matching(identifier: "recent.photo").firstMatch
        guard select.waitForExistence(timeout: 10), tile.waitForExistence(timeout: 5) else {
            throw XCTSkip("Recent is empty: an earlier test puts a photo there")
        }
        // Its picture, drawn, before the batch.
        Thread.sleep(forTimeInterval: 2)
        let before = tile.screenshot().pngRepresentation

        select.tap()
        tile.tap()
        let paste = app.buttons["selection.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "the selection bar has no Paste look")
        guard paste.isEnabled else { throw XCTSkip("no look copied: LookToolsCrawl copies one") }
        paste.tap()
        let result = app.staticTexts["selection.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no result after Paste look")
        guard result.label.hasPrefix("Applied to 1 of 1") else {
            throw XCTSkip("the photo's edit isn't kept here: \(result.label)")
        }
        add(XCTAttachment(screenshot: app.screenshot()))
        app.buttons["selection.done"].tap()

        // Redrawn through its new edit, in the background, without opening it.
        let redrawn = Date().addingTimeInterval(60)
        var after = tile.screenshot().pngRepresentation
        while after == before, Date() < redrawn {
            Thread.sleep(forTimeInterval: 1)
            after = tile.screenshot().pngRepresentation
        }
        XCTAssertNotEqual(after, before, "Recent still shows the photo's old picture a minute after Paste look")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Recent after Paste look"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
