// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library of the camera's shots on the Photos page (ShotLibrary.swift): a burst taken on the stand-in camera merges
// behind it, the shutter offered again before the merge has ended; the library then lists it, and opens it.
//   TONALITE_CRAWL_ONLY=LibraryCrawl dev/crawl

import XCTest

final class LibraryCrawl: XCTestCase {
    @MainActor
    func testABurstMergesBehindTheCameraAndIsInTheLibrary() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.series", "burst", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        shutter.tap()
        let last = app.buttons["photo.last"]
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no burst came")
        XCTAssertTrue(shutter.isEnabled, "the shutter waits for the merge")
        XCTAssertNotEqual(last.label, "Open the merged photo", "merged before the shutter came back")
        keep(app, "the camera, the burst merging behind it")
        app.buttons["camera.close"].tap()
        let photos = app.buttons["home.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 10), "no Photos on Home")
        photos.tap()
        let shots = app.buttons.matching(identifier: "library.shot")
        XCTAssertTrue(shots.firstMatch.waitForExistence(timeout: 15), "the library lists nothing")
        app.swipeUp()
        keep(app, "the library")
        XCTAssertTrue(shots.firstMatch.label.contains("Burst"), "the newest is “\(shots.firstMatch.label)”")
        shots.firstMatch.tap()
        XCTAssertTrue(app.buttons["Back to Tonalité"].waitForExistence(timeout: 30), "it did not open in the editor")
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
