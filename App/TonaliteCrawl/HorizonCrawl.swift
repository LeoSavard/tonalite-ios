// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The virtual horizon and the exposure's compensation over the picture, in photo and in video (the owner, 2026-12-31): the
// horizon is one switch for both cameras, kept; the compensation is set by a slider that comes with a tap on the picture
// or for its own glyph, across from the focus's, and leaves by itself. The simulator's horizon stands as it is told
// (`-horizon.roll`, `-horizon.pitch`).

import XCTest

final class HorizonCrawl: XCTestCase {
    @MainActor
    private func launch(_ roll: Double, _ pitch: Double, mode: String = "photo") -> XCUIApplication {
        let app = XCUIApplication()
        // Under 0 as the app reads it (HorizonView.swift).
        func told(_ v: Double) -> String { "\(v)".replacingOccurrences(of: "-", with: "m") }
        app.launchArguments = ["-camera.mode", mode, "-photo.series", "", "-photo.panorama", "NO", "-photo.threeCameras", "NO", "-horizon.roll", told(roll),
                               "-horizon.pitch", told(pitch)] + (mode == "video" ? ["-TonaliteVideoScreen"] : [])
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 30), "no camera button")
        camera.tap()
        return app
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        (a.name, a.lifetime) = (name, .keepAlways)
        add(a)
    }

    @MainActor
    func testTheHorizonIsOneSwitchForBothCameras() throws {
        continueAfterFailure = false
        var app = launch(-6, -9)
        let shown = { app.descendants(matching: .any)["camera.horizon.shown"].firstMatch }
        let button = app.buttons["photo.horizon"]
        XCTAssertTrue(button.waitForExistence(timeout: 20), "photo has no horizon")
        if button.isSelected { button.tap() }
        XCTAssertFalse(shown().exists)
        button.tap()
        XCTAssertTrue(shown().waitForExistence(timeout: 5) && button.isSelected, "the horizon didn't come")
        keep(app, "Photo: the horizon, rolled and pointing down")
        app.terminate()
        // Level, then looking straight down: kept from the time before.
        for (name, roll, pitch) in [("level", 0.0, 0.0), ("looking up", 3.0, 14.0), ("straight down", 7.0, -84.0)] {
            app = launch(roll, pitch)
            XCTAssertTrue(shown().waitForExistence(timeout: 20), "the horizon is not kept")
            keep(app, "Photo: the horizon, \(name)")
            app.terminate()
        }
        // In video too, off by its own switch in Tools; sideways.
        app = launch(4, -5, mode: "video")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertTrue(shown().waitForExistence(timeout: 20), "video has no horizon")
        keep(app, "Video: the horizon")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        keep(app, "Video: the horizon, sideways")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let tools = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tools'")).firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 10), "no Tools")
        tools.tap()
        let off = app.buttons["camera.horizon"]
        XCTAssertTrue(off.waitForExistence(timeout: 5) && off.isSelected, "Tools has no lit horizon")
        keep(app, "Video: Tools")
        off.tap()
        XCTAssertTrue(shown().waitForNonExistence(timeout: 5), "it stays")
    }

    @MainActor
    func testTheExposureIsCompensatedByAFinger() throws {
        continueAfterFailure = false
        let app = launch(0, 0)
        let glyph = app.buttons["photo.bias"], slider = app.descendants(matching: .any)["exposure.slider"].firstMatch, zero = app.buttons["exposure.zero"]
        XCTAssertTrue(glyph.waitForExistence(timeout: 20), "photo has no compensation")
        XCTAssertFalse(slider.exists, "the slider stands there unasked")
        glyph.tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "the glyph opens nothing")
        let from = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -40)))
        XCTAssertTrue(zero.label.contains("+1."), "up is not brighter: \(zero.label)")
        XCTAssertTrue((glyph.value as? String ?? "").hasPrefix("+1."), "the glyph says \(glyph.value ?? "nothing")")
        keep(app, "Photo: the compensation, by its glyph")
        zero.tap()
        XCTAssertTrue((glyph.value as? String ?? "").hasPrefix("0"), "0 gives nothing back: \(glyph.value ?? "")")
        // It leaves by itself, and comes with a tap on the picture, across from the focus.
        XCTAssertTrue(slider.waitForNonExistence(timeout: 8), "it stays")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        let focus = app.descendants(matching: .any)["focus.slider"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5) && focus.exists, "a tap on the picture brings no compensation")
        XCTAssertGreaterThan(abs(slider.frame.midX - focus.frame.midX), app.frame.width / 2, "the two stand together")
        keep(app, "Photo: the focus and the exposure, after a tap")
        // Not where the exposure is by hand.
        app.buttons["photo.iso"].tap()
        app.buttons["photo.iso.400"].tap()
        XCTAssertTrue(glyph.waitForNonExistence(timeout: 5), "a compensation offered over an ISO by hand")
        app.buttons["photo.iso"].tap()
        app.buttons["photo.iso.auto"].tap()
        XCTAssertTrue(glyph.waitForExistence(timeout: 5))
    }

    /// A slow shutter has a timer beside it, which shows the picture at the shutter's own speed; any other has none (the owner,
    /// 2027-01-02: "it should be possible to set up the shot smoothly").
    @MainActor
    func testASlowShutterHasItsTimer() {
        continueAfterFailure = false
        let app = launch(0, 0)
        let shutter = app.buttons["photo.shutterSpeed"], timer = app.buttons["photo.slowPreview"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 20), "no Shutter\n\(app.debugDescription)")
        func choose(_ id: String) {
            shutter.tap()
            let value = app.buttons[id]
            XCTAssertTrue(value.waitForExistence(timeout: 5), "no \(id)")
            for _ in 0..<8 where !value.isHittable { app.scrollViews.containing(.button, identifier: id).firstMatch.swipeLeft() }
            value.tap()
        }
        choose("photo.shutterSpeed.1/250")
        XCTAssertFalse(timer.waitForExistence(timeout: 2), "a timer for a quick shutter")
        choose("photo.shutterSpeed.2 s")
        XCTAssertTrue(timer.waitForExistence(timeout: 5), "no timer for a slow shutter")
        XCTAssertFalse(timer.isSelected, "the picture is at the shutter's speed without being asked")
        keep(app, "Photo a slow shutter")
        timer.tap()
        XCTAssertTrue(timer.isSelected, "the timer does not answer")
        timer.tap()
        choose("photo.shutterSpeed.auto")
        XCTAssertTrue(timer.waitForNonExistence(timeout: 5), "the timer stays")
    }
}
