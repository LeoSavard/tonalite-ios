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

        choice.tap()
        app.buttons["None"].firstMatch.tap()
        XCTAssertEqual(choice.value as? String, "None", "None did not take the LUT off")
        XCTAssertFalse(app.buttons["lut.space.srgb"].exists, "Built for stayed without a LUT")
    }
}
