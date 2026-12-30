// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The photo editor held sideways (the owner, 2026-12-29: "poor use of space in the photo editor in landscape"): with no tool open
// the photo has the screen's whole height and all of its width but the strip's and the bar's; with one, all the column leaves.
// Turned either way and for either hand: the island's end is kept clear, the other to the corners' curve alone, and turned
// straight from one to the other the two change over.
// TONALITE_CRAWL_PHOTOS: the first photo any.

import XCTest

final class EditorSidewaysCrawl: XCTestCase {
    override func setUp() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }
    override func tearDown() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }

    @MainActor
    func testThePhotoHasTheScreen() throws {
        continueAfterFailure = false
        guard let photo = ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"]?.split(separator: ":").first.map(String.init)
        else { throw XCTSkip("no photo given") }
        for hand in ["right", "left"] {
            let app = XCUIApplication()
            app.launchArguments = ["-TonaliteOpenFile", photo, "-handedness", hand]
            app.launch()
            guard app.buttons["group.light"].waitForExistence(timeout: 180) else { throw XCTSkip("the photo didn't open in 3 minutes") }
            let picture = app.descendants(matching: .any)["photo"], light = app.buttons["group.light"]
            let back = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Back to'")).firstMatch
            for (turn, name) in [(UIDeviceOrientation.landscapeLeft, "left"), (.landscapeRight, "right"), (.landscapeLeft, "left again")] {
                XCUIDevice.shared.orientation = turn
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                // Turned to the left, the phone's top is at the screen's left.
                let islandLeft = turn == .landscapeLeft, screen = app.frame, at = "\(hand) hand, turned \(name)"
                func clear(_ frame: CGRect, _ what: String) {
                    XCTAssertGreaterThanOrEqual(frame.minX, islandLeft ? 58 : 20, "\(at): \(what) is under the screen's left end, \(frame)")
                    XCTAssertLessThanOrEqual(frame.maxX, screen.width - (islandLeft ? 20 : 58), "\(at): \(what) is under the screen's right end, \(frame)")
                }
                // A tool open: its column, the strip and the photo, side by side.
                if !light.isSelected { light.tap() }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                keep(app, "the editor, \(at), Light open")
                let slider = app.descendants(matching: .any)["slider.Exposure"]
                XCTAssertTrue(slider.waitForExistence(timeout: 5), "\(at): Light has no sliders")
                let beside = picture.frame
                XCTAssertGreaterThan(beside.width, 440, "\(at): beside a tool the photo has \(beside.size)")
                XCTAssertFalse(beside.intersects(slider.frame) || beside.intersects(light.frame), "\(at): the photo is under the tools")
                XCTAssertEqual(slider.frame.midX > beside.midX, hand == "right", "\(at): the tools are not on the hand's side")
                for (frame, what) in [(beside, "the photo"), (light.frame, "the strip"), (slider.frame, "a slider"), (back.frame, "the way back")] { clear(frame, what) }
                // Closed: the photo from the top to the foot, the bar's buttons still there.
                light.tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                keep(app, "the editor, \(at), no tool open")
                let whole = picture.frame
                XCTAssertFalse(slider.exists, "\(at): the tool is still open")
                XCTAssertEqual(whole.height, screen.height, accuracy: 1, "\(at): the photo has \(whole.size) of \(screen.size)")
                XCTAssertGreaterThan(whole.width, 660, "\(at): the photo has \(whole.size) of \(screen.size)")
                for label in ["Undo", "Redo", "Export"] {
                    let b = app.buttons[label].firstMatch
                    XCTAssertTrue(b.exists, "\(at): no \(label)")
                    XCTAssertFalse(b.frame.intersects(whole), "\(at): \(label) is over the photo")
                    clear(b.frame, label)
                }
                XCTAssertTrue(back.isHittable, "\(at): no way back")
                for (frame, what) in [(whole, "the photo"), (light.frame, "the strip"), (back.frame, "the way back")] { clear(frame, what) }
            }
            XCUIDevice.shared.orientation = .portrait
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            app.terminate()
        }
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
