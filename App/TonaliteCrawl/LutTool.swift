// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The LUT tool as a person uses it (tonality-editor, web/src/lib/modules/luts/LutControls.svelte): a LUT kept on the
// iPhone chosen from the picker, its Amount and Built for, and None again. The app keeps a sample LUT first
// (`-TonaliteSampleLUT`), as though brought in from Files, which a test can't reach. TONALITE_CRAWL_PHOTOS: the first
// photo is used.

import XCTest

final class LutTool: XCTestCase {
    @MainActor
    func testChooseAdjustAndNone() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteSampleLUT"]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.colour"]
        XCTAssertTrue(app.reachGroup(group), "Colour could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        let tab = app.buttons["tab.lut"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "no LUT tab in Colour")
        tab.tap()

        let choice = app.buttons["lut.choice"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "no LUT picker")
        XCTAssertTrue(app.buttons["lut.import"].exists, "no Import .cube")
        // Start from none, as the crawl's walk may have left one.
        if (choice.value as? String) != "None" {
            choice.tap()
            app.buttons["None"].firstMatch.tap()
        }
        XCTAssertFalse(app.buttons["lut.space.srgb"].exists, "Built for shows without a LUT")

        choice.tap()
        let sample = app.buttons["Crawl warm"].firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 5), "the kept LUT is not in the picker")
        sample.tap()
        XCTAssertEqual(choice.value as? String, "Crawl warm", "the LUT chosen is not shown")
        let srgb = app.buttons["lut.space.srgb"]
        XCTAssertTrue(srgb.waitForExistence(timeout: 5), "no Built for")
        XCTAssertTrue(srgb.isSelected, "a new LUT is not built for sRGB")
        XCTAssertTrue(app.descendants(matching: .any)["slider.LUT amount"].exists, "no Amount")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "LUT, a look chosen"
        shot.lifetime = .keepAlways
        add(shot)

        app.buttons["lut.space.rec709"].tap()
        XCTAssertTrue(app.buttons["lut.space.rec709"].isSelected, "Rec.709 video was not chosen")
        XCTAssertFalse(srgb.isSelected, "sRGB stayed chosen")

        // Removed from this iPhone, with a second tap: the edit still names it, and says this iPhone hasn't it.
        let remove = app.buttons["lut.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "no Remove from this iPhone")
        for _ in 0..<3 where !remove.isHittable { app.swipeUp() }
        remove.tap()
        XCTAssertTrue(remove.label.hasPrefix("Remove “Crawl warm”?"), "Remove didn't ask first: \(remove.label)")
        remove.tap()
        let gone = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '“Crawl warm” isn’t on this iPhone'")).firstMatch
        XCTAssertTrue(gone.waitForExistence(timeout: 5), "the removed LUT is not shown missing")
        XCTAssertFalse(remove.exists, "Remove stayed for a LUT this iPhone no longer has")

        choice.tap()
        app.buttons["None"].firstMatch.tap()
        XCTAssertEqual(choice.value as? String, "None", "None did not take the LUT off")
        // With none chosen, the panel says what a LUT is, across its width (the owner's note, 2026-12-16).
        let none = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        none.name = "LUT, none chosen"
        none.lifetime = .keepAlways
        add(none)
        XCTAssertFalse(app.buttons["lut.space.srgb"].exists, "Built for stayed without a LUT")
    }

    /// An edit naming a LUT this iPhone hasn't is not shown: the panel says so, and Edit without it takes it out.
    @MainActor
    func testMissingLutIsNotShown() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        let recipe = #"{"process":2,"lut":{"id":"00000000000000ff","name":"Gone","amount":100,"space":"srgb"}}"#
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteRecipe", recipe]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let without = app.buttons["incomplete.without"]
        XCTAssertTrue(without.waitForExistence(timeout: 10), "no incomplete-edit panel for a missing LUT")
        XCTAssertTrue(app.staticTexts["This edit can’t be shown here"].exists, "the panel doesn't say why")
        XCTAssertTrue(app.buttons["incomplete.lut"].exists, "no way to bring in the LUT's file")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "An edit with a missing LUT"
        shot.lifetime = .keepAlways
        add(shot)
        without.tap()
        XCTAssertFalse(without.waitForExistence(timeout: 3), "Edit without it left the panel up")
    }
}

