// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Back by a swipe from the screen's left edge where iOS gives none (Capture's BackSwipe.swift), and the cameras' way back
// answering under itself: what the owner's own use, recorded on 27 and 28 December 2026, showed doing nothing.
//   TONALITE_CRAWL_ONLY=BackSwipeCrawl dev/crawl <photo>

import XCTest

final class BackSwipeCrawl: XCTestCase {
    /// A finger from `x` points in, moved `by` points to the right halfway down the screen (or at `height` of it).
    @MainActor
    private func swipe(_ app: XCUIApplication, from x: Double = 8, by: Double = 220, height: Double = 0.45, slow: Bool = false) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: height)).withOffset(CGVector(dx: x, dy: 0))
        start.press(forDuration: slow ? 0.1 : 0.01, thenDragTo: start.withOffset(CGVector(dx: by, dy: 0)),
                    withVelocity: slow ? 90 : 1200, thenHoldForDuration: 0)
    }

    @MainActor
    func testTheCameras() throws {
        continueAfterFailure = false
        for mode in ["photo", "video"] {
            let app = XCUIApplication()
            // The video camera's own screen, with no camera behind it.
            app.launchArguments = ["-camera.mode", mode, "-photo.panorama", "NO"] + (mode == "video" ? ["-TonaliteVideoScreen"] : [])
            app.launch()
            let camera = app.buttons["camera.open"], close = app.buttons["camera.close"]
            XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
            camera.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 15), "\(mode): the camera did not open")
            // Slowly, as a slider is moved, or from the picture's middle: nothing.
            swipe(app, slow: true)
            swipe(app, from: 150, by: 200)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertTrue(close.exists, "\(mode): a slow drag, or one from the middle, closed the camera")
            swipe(app)
            XCTAssertTrue(close.waitForNonExistence(timeout: 5), "\(mode): the swipe from the edge did not close the camera")
            // Where every other screen's way back is.
            camera.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 15))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 39, dy: 65)).tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5), "\(mode): a tap under the way back did nothing")
            app.terminate()
        }
    }

    @MainActor
    func testThePhotoInTheEditor() throws {
        continueAfterFailure = false
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":")
        guard let first = photos.first else { throw XCTSkip("no photo given (TONALITE_CRAWL_PHOTOS)") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", String(first)]
        app.launch()
        let photo = app.descendants(matching: .any)["photo"].firstMatch, home = app.buttons["camera.open"]
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "the photo did not open")
        // Zoomed, the finger moves the photo.
        photo.doubleTap()
        XCTAssertTrue((photo.value as? String ?? "").hasPrefix("Zoomed to"))
        swipe(app, height: 0.3)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(photo.exists, "zoomed, the swipe left the photo")
        photo.doubleTap()
        XCTAssertEqual(photo.value as? String, "Fitted")
        // A slider taken from its left end is moved, and that is all.
        swipe(app, from: 20, by: 150, height: 0.68, slow: true)
        XCTAssertTrue(photo.exists, "a slider moved left the photo")
        swipe(app, height: 0.3)
        XCTAssertTrue(home.waitForExistence(timeout: 10), "the swipe from the edge did not leave the photo")
    }

    @MainActor
    func testADevelopWatched() throws {
        continueAfterFailure = false
        guard let take = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_TAKE"], !take.isEmpty else {
            throw XCTSkip("no stand-in take (dev/crawl makes one: TONALITE_STAND_IN_TAKE)")
        }
        let s = try StandIn(self, "back-swipe", takes: [(URL(fileURLWithPath: take), "run-20261220-101500-camera/take-01")], longer: 30)
        XCTAssertTrue(s.openVideos(), "Videos did not open")
        XCTAssertTrue(s.reach(s.element("home.takes")))
        s.element("home.takes").tap()
        XCTAssertTrue(s.tap("takes.develop") && s.tap("develop.start"), "the take is not offered to develop")
        XCTAssertTrue(s.tap("takes.develop.watch", within: 15), "no develop to watch")
        let leave = s.element("working.leave")
        XCTAssertTrue(leave.waitForExistence(timeout: 5), "the develop is not on its screen")
        swipe(s.app)
        XCTAssertTrue(leave.waitForNonExistence(timeout: 5), "the swipe from the edge did not leave the develop")
        XCTAssertTrue(s.element("takes.develop.pause").waitForExistence(timeout: 5), "the develop did not go on")
    }
}
