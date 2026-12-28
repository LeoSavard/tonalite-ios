// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A drive as the library (the owner, 2026-12-17; Storage.swift): with a folder standing in for a drive (DEBUG's
// `-TonaliteDrive`), Settings → Library says new files go to it; the phone's clips are still there to edit.

import XCTest

final class DriveCrawl: XCTestCase {
    @MainActor
    func testAFolderStandsInForADrive() throws {
        let drive = NSTemporaryDirectory() + "tonalite-drive-crawl"
        let app = XCUIApplication()
        app.launchArguments += ["-TonaliteDrive", drive]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "no Settings")
        settings.tap()
        let where_ = app.staticTexts["settings.library.where"].firstMatch
        for _ in 0..<6 where !where_.exists { app.swipeUp() }
        XCTAssertTrue(where_.waitForExistence(timeout: 5), "no Library in Settings")
        XCTAssertTrue(where_.label.contains("tonalite-drive-crawl"), "the library: \(where_.label)")
        // The room left there (the owner, 2026-12-28).
        let room = app.staticTexts["settings.library.room"].firstMatch
        XCTAssertTrue(room.waitForExistence(timeout: 10) && room.label.contains(" free of "), "the room on the drive: \(room.exists ? room.label : "not said")")
        // What is on the phone can move to it (not pressed here: the simulator's clips are the other tests').
        let move = app.buttons["settings.library.move"].firstMatch
        XCTAssertTrue(move.waitForExistence(timeout: 10), "no Move to the drive")
        XCTAssertTrue(move.label.hasPrefix("Move this iPhone"), "the move: \(move.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Settings, the library on a drive"
        shot.lifetime = .keepAlways
        add(shot)
        // The phone's own clips are still in the library.
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["home.videos"].firstMatch.tap()
        XCTAssertTrue(app.buttons["videos.clip.0"].waitForExistence(timeout: 20), "the phone's clips are gone with a drive")
    }
}
