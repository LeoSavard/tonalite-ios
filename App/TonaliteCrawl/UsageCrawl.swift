// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Usage recording (UsageLog.swift): off until turned on in Settings, then what is touched is written down, which Settings
// offers to share and to delete; and the flash's glyph beside it, off, auto, on, with Depth out for it, and its
// preview light.
//   TONALITE_CRAWL_ONLY=UsageCrawl dev/crawl

import XCTest

final class UsageCrawl: XCTestCase {
    @MainActor
    func testWhatIsTouchedIsWrittenDown() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO", "-photo.series", "", "-photo.threeCameras", "NO"]
        app.launch()
        let settings = app.buttons["Settings"], record = app.switches["settings.usage"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings on Home")
        settings.tap()
        for _ in 0..<8 where !record.exists || !record.isHittable { app.swipeUp() }
        XCTAssertTrue(record.isHittable, "no usage recording in Settings")
        let delete = app.buttons["settings.usage.delete"]
        if record.value as? String == "1" { record.switches.firstMatch.tap() }
        if delete.waitForExistence(timeout: 2) {
            delete.tap()
            app.buttons["Delete"].firstMatch.tap()
        }
        XCTAssertFalse(app.buttons["settings.usage.share"].waitForExistence(timeout: 1), "something recorded before it was turned on")
        record.switches.firstMatch.tap()
        XCTAssertEqual(record.value as? String, "1", "it was not turned on")
        app.navigationBars.buttons.firstMatch.tap()

        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 10), "no camera button")
        camera.tap()
        let flash = app.buttons["photo.flash"], depth = app.buttons["photo.depth"]
        XCTAssertTrue(flash.waitForExistence(timeout: 15), "no flash on the picture")
        if !depth.isSelected { depth.tap() }
        XCTAssertEqual(flash.value as? String, "Off", "the flash beside Depth")
        flash.tap()
        XCTAssertEqual(flash.value as? String, "Auto")
        XCTAssertFalse(depth.isSelected, "Depth stays lit with the flash")
        keep(app, "the flash on Auto")
        let on = Date().addingTimeInterval(5)
        while Date() < on, flash.value as? String != "On" { flash.tap() }
        XCTAssertEqual(flash.value as? String, "On")
        // The preview light comes with the flash: a switch, out with it.
        let light = app.buttons["photo.flash.light"]
        XCTAssertTrue(light.waitForExistence(timeout: 5), "no preview light beside the flash")
        XCTAssertEqual(light.value as? String, "Off")
        light.tap()
        XCTAssertEqual(light.value as? String, "On")
        keep(app, "the flash with its preview light")
        light.tap()
        XCTAssertEqual(light.value as? String, "Off", "a second tap puts the preview light out")
        light.tap()
        depth.tap()
        XCTAssertFalse(light.exists, "the preview light stays without the flash")
        // The photo camera's own settings, behind the gear on the picture: fast flash, off until set.
        app.buttons["photo.settings"].tap()
        let fast = app.switches["photo.fastFlash"]
        XCTAssertTrue(fast.waitForExistence(timeout: 5), "no fast flash in the photo camera's settings")
        XCTAssertEqual(fast.value as? String, "0", "fast flash is on before anyone set it")
        keep(app, "the photo camera's settings")
        app.buttons["photo.settings.done"].tap()
        XCTAssertTrue(flash.waitForExistence(timeout: 5), "the camera is not back after its settings")
        XCTAssertEqual(flash.value as? String, "Off", "the flash stays lit with Depth")
        app.buttons["camera.close"].tap()

        settings.tap()
        for _ in 0..<8 where !record.exists || !record.isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["settings.usage.share"].waitForExistence(timeout: 5), "nothing was recorded")
        keep(app, "Settings, usage recorded")
        record.switches.firstMatch.tap()
        XCTAssertEqual(record.value as? String, "0", "it was not turned off")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
