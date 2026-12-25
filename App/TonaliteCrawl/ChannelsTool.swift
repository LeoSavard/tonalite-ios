// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Channels tool as a person meets it (tonality-editor, web/src/lib/ui/sections/ChannelsSection.svelte): in Effects,
// after Depth. Red's block dragged onto Blue's column trades places with it; a tap turns Green off and on; No fill puts
// the wheel away and Colour brings it back; everything back in place says so. Photosites is offered on a RAW whose camera
// is known. TONALITE_CRAWL_PHOTOS: the first photo is opened.

import XCTest

final class ChannelsTool: XCTestCase {
    @MainActor
    func testChannelsPanel() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no TONALITE_CRAWL_PHOTOS") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.effects"]
        XCTAssertTrue(app.reachGroup(group), "Effects could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        let tab = app.buttons["tab.channels"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "no Channels tab in Effects")
        tab.tap()
        func block(_ column: String) -> XCUIElement { app.descendants(matching: .any)["channels.block.\(column)"].firstMatch }
        let sentence = app.staticTexts["channels.sentence"]
        XCTAssertTrue(block("red").waitForExistence(timeout: 5), "no blocks")

        func drag(_ from: String, _ to: String) {
            let middle = CGVector(dx: 0.5, dy: 0.5)
            block(from).coordinate(withNormalizedOffset: middle).press(forDuration: 0.05, thenDragTo: block(to).coordinate(withNormalizedOffset: middle))
        }
        // From rest: the photo keeps what an earlier run of this left it with.
        for _ in 0..<4 where sentence.label != "Every channel in its own place" {
            for c in ["Red", "Green", "Blue", "Alpha"] where sentence.label.contains("\(c) off") { block(c.lowercased()).tap() }
            if let r = sentence.label.range(of: #"(Red|Green) shows (green|blue)"#, options: .regularExpression) {
                let words = sentence.label[r].split(separator: " ")
                drag(words[0].lowercased(), String(words[2]))
            }
        }
        XCTAssertEqual(sentence.label, "Every channel in its own place", "the channels could not be put back")
        drag("red", "blue")
        XCTAssertEqual(sentence.label, "Red shows blue, Blue shows red", "the drag didn't trade the blocks")
        shot(app, "Channels, red and blue traded")
        block("green").tap()
        XCTAssertEqual(sentence.label, "Green off, Red shows blue, Blue shows red", "the tap didn't turn Green off")
        block("green").tap()
        drag("blue", "red")
        XCTAssertEqual(sentence.label, "Every channel in its own place")

        block("alpha").tap()
        let luminance = app.descendants(matching: .any)["slider.Background luminance"]
        XCTAssertTrue(luminance.waitForExistence(timeout: 3), "no Luminance for the background")
        shot(app, "Channels, Alpha off over black")
        app.buttons["channels.fill.none"].tap()
        XCTAssertFalse(luminance.waitForExistence(timeout: 1), "No fill left the colour's controls")
        shot(app, "Channels, no fill")
        app.buttons["channels.fill.colour"].tap()
        XCTAssertTrue(luminance.waitForExistence(timeout: 3), "Colour didn't bring its controls back")
        block("alpha").tap()

        let sites = app.buttons["channels.stage.photosites"]
        if sites.exists {
            drag("red", "blue")
            sites.tap()
            XCTAssertTrue(sites.isSelected, "Photosites wasn't chosen")
            shot(app, "Channels, on the photosites")
        }

        // Reset puts everything back in one step, and has nothing to do after.
        let reset = app.buttons["channels.reset"]
        block("green").tap()
        XCTAssertTrue(reset.isEnabled, "Reset is greyed out with Green off")
        reset.tap()
        XCTAssertEqual(sentence.label, "Every channel in its own place", "Reset left the channels moved")
        XCTAssertFalse(reset.isEnabled, "Reset is offered with nothing to put back")
        if sites.exists { XCTAssertFalse(sites.isSelected, "Reset left the change on the photosites") }
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
