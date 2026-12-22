// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Black and white's stock as a person uses it (tonality-editor, web/src/lib/modules/film/StockControls.svelte): a
// stock kept on the iPhone chosen in place of the film type, its datasheet named, and None again. The app keeps the
// engine's synthetic test stock first (`-TonaliteSampleStock`), as though brought in from Files, which a test can't
// reach. TONALITE_CRAWL_PHOTOS: the first RAW is used.

import XCTest

final class StockTool: XCTestCase {
    private static let raws: Set<String> = ["dng", "arw", "cr2", "cr3", "nef", "raf", "orf", "rw2"]

    @MainActor
    func testChooseAndNone() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first(where: { Self.raws.contains(($0 as NSString).pathExtension.lowercased()) }) else {
            throw XCTSkip("no RAW among TONALITE_CRAWL_PHOTOS")
        }
        // The engine's test stock, beside this file in the checkout (a simulator reads the Mac's files).
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let stock = repo.appendingPathComponent("Packages/TonaliteKit/Tests/DevelopTests/Fixtures/synthetic-stock.json").path
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteSampleStock", stock]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.effects"]
        XCTAssertTrue(app.reachGroup(group), "Effects could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        XCTAssertTrue(app.buttons["look.menu"].waitForExistence(timeout: 5), "no Film type")
        if app.filmType != "Black & white" { XCTAssertTrue(app.chooseFilmType("Black & white"), "no Black & white") }
        XCTAssertEqual(app.filmType, "Black & white")

        let none = app.buttons["stock.none"]
        XCTAssertTrue(none.waitForExistence(timeout: 5), "no Stock section")
        let importing = app.buttons["stock.import"]
        XCTAssertTrue(importing.exists, "no Import a stock file…")
        let kept = app.buttons["stock.tonality-synthetic"]
        XCTAssertTrue(kept.waitForExistence(timeout: 10), "the kept stock is not offered")
        kept.tap()
        XCTAssertTrue(kept.isSelected, "the stock was not chosen")
        XCTAssertFalse(app.buttons["film.panchromatic"].isSelected, "a film type stayed chosen with a stock")
        XCTAssertTrue(app.buttons["stock.export"].exists, "no Export the file")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Black and white, a stock chosen"
        shot.lifetime = .keepAlways
        add(shot)
        none.tap()
        XCTAssertTrue(none.isSelected, "None did not take the stock off")
        XCTAssertTrue(app.buttons["film.panchromatic"].isSelected, "None did not go back to panchromatic")

        // A menu: Local files (and From the server where a server is paired: ServerPhotoCrawl's), closed by a tap
        // outside it (its items may cover its own label).
        for _ in 0..<3 where !importing.isHittable { app.swipeUp() }
        importing.tap()
        XCTAssertTrue(app.buttons["Local files"].waitForExistence(timeout: 3), "Import a stock file… offers no Local files")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertFalse(app.buttons["Local files"].waitForExistence(timeout: 1), "a second tap left the menu open")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        // Help → Film stocks, as the web's "how to make one".
        let help = app.buttons["stock.help"]
        XCTAssertTrue(help.waitForExistence(timeout: 5), "no How to make one")
        for _ in 0..<3 where !help.isHittable { app.swipeUp() }
        help.tap()
        XCTAssertTrue(app.navigationBars["Film stocks"].waitForExistence(timeout: 5), "How to make one opened no help")
        XCTAssertTrue(app.staticTexts["Making one from the datasheet"].exists, "the help has not its parts")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertFalse(app.navigationBars["Film stocks"].waitForExistence(timeout: 2), "Close left the help up")
    }
}
