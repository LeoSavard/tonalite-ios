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
        XCTAssertTrue(tile.isSelected, "the photo tapped isn't chosen")
        let chosen = XCTAttachment(screenshot: app.screenshot())
        chosen.name = "A photo chosen in Recent"
        chosen.lifetime = .keepAlways
        add(chosen)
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

    /// Remove from Recent in the selection bar asks a second tap (the web's 78184a4; not tapped twice here, so Recent
    /// stays for the other tests); a photo opened from Recent steps to the next and back (the web's 5980102).
    @MainActor
    func testRemoveAsksAgainAndThePhotosNeighbours() throws {
        let app = XCUIApplication()
        app.launch()
        let select = app.buttons["recent.select"]
        if !select.waitForExistence(timeout: 5) {
            let photos = app.buttons["home.photos"]
            XCTAssertTrue(photos.waitForExistence(timeout: 10), "\(app.debugDescription)")
            photos.tap()
        }
        let tiles = app.buttons.matching(identifier: "recent.photo")
        guard select.waitForExistence(timeout: 10), tiles.firstMatch.waitForExistence(timeout: 5) else {
            throw XCTSkip("Recent is empty: an earlier test puts a photo there")
        }
        select.tap()
        tiles.firstMatch.tap()
        let remove = app.buttons["selection.removeRecent"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "the selection bar has no Remove from Recent")
        XCTAssertEqual(remove.label, "Remove from Recent")
        remove.tap()
        XCTAssertEqual(remove.label, "Remove 1? Tap again", "Remove from Recent didn't ask a second tap")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Remove from Recent, asking again"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["selection.done"].tap()

        guard tiles.count >= 2 else { throw XCTSkip("one photo in Recent: no next to step to") }
        tiles.firstMatch.tap()
        let next = app.buttons["photo.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 120), "no Next photo for a photo opened from Recent")
        XCTAssertFalse(app.buttons["photo.previous"].isEnabled, "the first photo has a previous one")
        let status = app.staticTexts["status"]
        _ = status.waitForExistence(timeout: 120)
        next.tap()
        let previous = app.buttons["photo.previous"]
        let stepped = NSPredicate(format: "exists == true AND enabled == true")
        expectation(for: stepped, evaluatedWith: previous)
        waitForExpectations(timeout: 120)
        let moved = XCTAttachment(screenshot: app.screenshot())
        moved.name = "The next photo of Recent"
        moved.lifetime = .keepAlways
        add(moved)
        previous.tap()
        XCTAssertTrue(app.buttons["photo.next"].waitForExistence(timeout: 120))
    }
}
