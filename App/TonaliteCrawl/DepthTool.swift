// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Depth tool as a person meets it (tonality-editor, web/src/lib/modules/depth/DepthSection.svelte): in Effects,
// beside B&W and film; a photo without a depth map says so, one with a map offers Lens blur (Focus distance, Depth of
// field and Tap to focus once it blurs) and Haze. TONALITE_CRAWL_PHOTOS: each photo is opened in turn until one with
// a map is found; the first shows the panel either way.

import XCTest

final class DepthTool: XCTestCase {
    @MainActor
    func testDepthPanel() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard !photos.isEmpty else { throw XCTSkip("no TONALITE_CRAWL_PHOTOS") }
        for (n, photo) in photos.enumerated() {
            let app = XCUIApplication()
            app.launchArguments = ["-TonaliteOpenFile", photo]
            app.launch()
            if !app.buttons["group.light"].waitForExistence(timeout: 180) {
                throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
            }
            let group = app.buttons["group.effects"]
            XCTAssertTrue(app.reachGroup(group), "Effects could not be scrolled into the strip")
            if !group.isSelected { group.tap() }
            let tab = app.buttons["tab.depth"]
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "no Depth tab in Effects")
            tab.tap()
            let none = app.descendants(matching: .any)["depth.none"]
            let amount = app.descendants(matching: .any)["slider.Lens blur amount"]
            let deadline = Date().addingTimeInterval(15)
            while !none.exists, !amount.exists, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
            XCTAssertTrue(none.exists || amount.exists, "the Depth panel shows neither its controls nor why not")
            if n == 0 { shot(app, "Depth, the first photo") }
            guard amount.exists else { continue }

            XCTAssertTrue(app.descendants(matching: .any)["slider.Haze"].exists, "no Haze with a depth map")
            let track = amount.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            // The blur a run before this one left on the same photo: its edit is kept.
            if app.buttons["depth.pick"].exists {
                track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: -amount.frame.width, dy: 0)))
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
            XCTAssertFalse(app.buttons["depth.pick"].exists, "Tap to focus showed without a blur")
            track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: amount.frame.width * 0.3, dy: 0)))
            XCTAssertTrue(app.buttons["depth.pick"].waitForExistence(timeout: 3), "no Tap to focus once the photo blurs")
            XCTAssertTrue(app.descendants(matching: .any)["slider.Focus distance"].exists, "no Focus distance")
            XCTAssertTrue(app.descendants(matching: .any)["slider.Depth of field"].exists, "no Depth of field")
            app.buttons["depth.pick"].tap()
            app.descendants(matching: .any)["photo"].firstMatch.tap()
            XCTAssertFalse(app.buttons["depth.pick"].isSelected, "Tap to focus stayed on after a tap on the photo")
            shot(app, "Depth, lens blur")
            return
        }
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
