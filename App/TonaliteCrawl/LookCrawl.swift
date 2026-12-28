// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The look of the photo camera's picture (PhotoLook.swift; the owner, 2026-12-27): a preset saved in the editor is chosen
// on the camera, and what is taken with it, a photo or a burst merged behind the camera, opens with it, one Undo from the
// photo as it was taken; Developed, nothing is added. What the screen draws needs a camera: LiveDevelopTests, and the phone.
// TONALITE_CRAWL_PHOTOS: the first photo is used, to make the preset from.

import XCTest

final class LookCrawl: XCTestCase {
    private static let name = "Crawl look, a long name"

    @MainActor
    func testAPhotoOpensWithTheLookItWasTakenWith() throws {
        continueAfterFailure = false
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        // The preset: a photo's light, saved from its version.
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteRecipe", #"{"process":3,"exposure":0.7,"contrast":20}"#]
        app.launch()
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 180), "the photo didn't open")
        let history = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(history), "History could not be scrolled into the strip")
        if !history.isSelected { history.tap() }
        app.versionMenu(0, choose: "Save as preset…")
        let name = app.textFields["preset.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "no preset name field")
        let light = app.buttons["look.section.light"]
        if !light.isSelected { light.tap() }
        name.tap()
        name.typeText(Self.name)
        app.buttons["preset.save"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))

        // The camera: Developed until something is chosen.
        app.terminate()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO", "-photo.threeCameras", "NO", "-photo.depth", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["camera.open"].waitForExistence(timeout: 20), "no camera button")
        app.buttons["camera.open"].tap()
        let look = app.buttons["photo.look"], shutter = app.buttons["camera.shutter"], mode = app.buttons["photo.series"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15) && look.waitForExistence(timeout: 5), "no Look on the camera")
        if mode.label != "Mode Single" { mode.tap(); app.buttons["photo.single"].tap() }
        choose(app, "Developed")
        XCTAssertEqual(look.label, "Look Developed")
        XCTAssertFalse(look.isSelected, "Developed is lit as something chosen")
        // At their longest values.
        for (chip, value) in [("photo.shutterSpeed", "photo.shutterSpeed.1/1000"), ("photo.iso", "photo.iso.12800")] {
            app.buttons[chip].tap()
            let v = app.buttons[value]
            XCTAssertTrue(v.waitForExistence(timeout: 3), "no \(value)")
            if !v.isHittable { v.coordinate(withNormalizedOffset: .zero).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.25))) }
            v.tap()
        }
        for id in ["photo.shutterSpeed", "photo.iso", "photo.look", "photo.scopes", "photo.series"] {
            let b = app.buttons[id]
            XCTAssertTrue(b.isHittable && app.frame.contains(b.frame) && abs(b.frame.midY - look.frame.midY) < 2, "\(id) is not in the row, at \(b.frame)")
        }
        keep(app, "The camera, Developed")
        for chip in ["photo.shutterSpeed", "photo.iso"] {
            app.buttons[chip].tap()
            app.buttons[chip + ".auto"].tap()
        }
        look.tap()
        XCTAssertTrue(app.buttons[Self.name].firstMatch.waitForExistence(timeout: 5), "the preset is not in Look's menu")
        XCTAssertTrue(app.buttons["photo.look.developed"].isSelected, "Developed is not lit in the menu")
        keep(app, "Look, its menu")
        app.buttons[Self.name].firstMatch.tap()
        XCTAssertEqual(look.label, "Look " + Self.name)
        XCTAssertTrue(look.isSelected)
        let note = app.descendants(matching: .any)["camera.note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 3) && note.label.contains(Self.name), "nothing says which look was chosen")
        keep(app, "The camera, a preset")

        // A photo: with it, and one Undo away from without.
        shutter.tap()
        try opens(app, exposure: "0.70", "a photo taken with a look")
        XCTAssertTrue(app.reachGroup(history))
        if !history.isSelected { history.tap() }
        let rows = app.buttons.matching(identifier: "version.row")
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Look: " + Self.name) && rows.element(boundBy: 0).label.contains("Current"),
                      "History doesn't name the look: \(rows.element(boundBy: 0).label)")
        XCTAssertEqual(rows.count, 2, "the photo as it was taken is not in History")
        keep(app, "The photo, its History")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(waits(app, exposure: "0.00"), "one Undo doesn't take the look away")
        back(app)

        // A burst, merged later in its own folder: the look with it.
        XCTAssertTrue(look.waitForExistence(timeout: 15) && look.label == "Look " + Self.name, "the look was forgotten: \(look.label)")
        mode.tap()
        app.buttons["photo.burst"].tap()
        shutter.tap()
        let last = app.buttons["photo.last"], merged = Date().addingTimeInterval(120)
        while Date() < merged, last.label != "Open the merged photo" { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(last.label, "Open the merged photo", "the burst did not merge")
        try opens(app, exposure: "0.70", "a burst taken with a look")
        back(app)

        // Developed again: a photo as before.
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        mode.tap()
        app.buttons["photo.single"].tap()
        choose(app, "Developed")
        shutter.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        try opens(app, exposure: "0.00", "a photo taken without a look")
        XCTAssertFalse(app.buttons["Undo"].firstMatch.isEnabled, "something to undo on a new photo")

        // The preset goes; the camera is Developed whatever was chosen.
        XCTAssertTrue(app.reachGroup(history))
        if !history.isSelected { history.tap() }
        app.buttons["history.more"].tap()
        app.buttons["Delete a preset"].tap()
        app.buttons[Self.name].firstMatch.tap()
        app.buttons["Delete the preset"].firstMatch.tap()
    }

    @MainActor
    private func choose(_ app: XCUIApplication, _ name: String) {
        app.buttons["photo.look"].tap()
        XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 5), "no \(name) in Look's menu")
        app.buttons[name].firstMatch.tap()
    }

    /// The last shot opened in the editor, its Exposure at `exposure`.
    @MainActor
    private func opens(_ app: XCUIApplication, exposure: String, _ what: String) throws {
        let last = app.buttons["photo.last"]
        XCTAssertTrue(last.waitForExistence(timeout: 30), "\(what): nothing came")
        last.tap()
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "\(what) did not open")
        XCTAssertTrue(waits(app, exposure: exposure), "\(what) opened at another exposure: \(app.descendants(matching: .any)["slider.Exposure"].value ?? "none")")
        keep(app, what)
    }

    @MainActor
    private func waits(_ app: XCUIApplication, exposure: String) -> Bool {
        let light = app.buttons["group.light"]
        guard app.reachGroup(light) else { return false }
        if !light.isSelected { light.tap() }
        let slider = app.descendants(matching: .any)["slider.Exposure"]
        guard slider.waitForExistence(timeout: 10) else { return false }
        let until = Date().addingTimeInterval(8)
        while Date() < until, !((slider.value as? String) ?? "").contains(exposure) { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        return ((slider.value as? String) ?? "").contains(exposure)
    }

    @MainActor
    private func back(_ app: XCUIApplication) {
        let b = app.buttons["Back to the camera"]
        XCTAssertTrue(b.waitForExistence(timeout: 5), "no way back to the camera")
        b.tap()
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
