// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Photo mode on the iPhone itself (docs/PHOTO-MODE.md, "The first shots on the iPhone"): three shots, the main camera
// with depth, three cameras with depth, three cameras without, each one's screen and what it says kept as the test's
// attachments and printed. The shots stay in the app's Documents/Shots, to be read on the Mac (`devicectl device copy
// from`). Only on a phone, and only when asked: TONALITE_PHONE_PHOTO=1 (TEST_RUNNER_TONALITE_PHONE_PHOTO for
// xcodebuild).

import XCTest

final class PhotoOnPhone: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("the iPhone's own cameras: a phone only")
        #else
        guard ProcessInfo.processInfo.environment["TONALITE_PHONE_PHOTO"] == "1" else { throw XCTSkip("not asked (TONALITE_PHONE_PHOTO=1)") }
        continueAfterFailure = true
        #endif
    }

    /// The camera's permission, if iOS asks: only an alert about the camera or the microphone is answered (Allow);
    /// any other is printed and left for the owner.
    private func allowIfAsked() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 1) else { return }
        let text = alert.staticTexts.allElementsBoundByIndex.map { $0.label }.joined(separator: " | ")
        print("PHOTO alert: " + text + " | buttons: " + alert.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: ", "))
        let lower = text.lowercased()
        guard lower.contains("camera") || lower.contains("microphone") else { return }
        let allow = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK", "Allow While Using App"])).firstMatch
        if allow.exists { allow.tap() }
    }

    private func keep(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// What the screen says, printed for the log.
    private func say(_ name: String) {
        let texts = app.staticTexts.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }
        print("PHOTO \(name): " + texts.joined(separator: " | "))
    }

    private func shot(_ name: String, three: Bool, depth: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.threeCameras", three ? "YES" : "NO", "-photo.depth", depth ? "YES" : "NO"]
        app.launch()
        let open = app.buttons["camera.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 20), "\(name): no camera button")
        open.tap()
        allowIfAsked()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10), "\(name): no shutter")
        let started = Date()
        while !shutter.isEnabled && Date().timeIntervalSince(started) < 30 {
            allowIfAsked()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        print(String(format: "PHOTO %@: ready after %.1f s", name, Date().timeIntervalSince(started)))
        say("\(name), open")
        keep("\(name), open")
        guard shutter.isEnabled else { return XCTFail("\(name): the camera never got ready") }
        RunLoop.current.run(until: Date().addingTimeInterval(2))  // exposure settles
        let pressed = Date()
        shutter.tap()
        let last = app.buttons["photo.last"]
        let came = last.waitForExistence(timeout: 60)
        print(String(format: "PHOTO %@: shot after %.1f s", name, Date().timeIntervalSince(pressed)))
        say("\(name), taken")
        keep("\(name), taken")
        XCTAssertTrue(came, "\(name): no shot came")
        app.buttons["camera.close"].tap()
        app.terminate()
    }

    func testThreeShots() {
        shot("main, depth", three: false, depth: true)
        shot("three cameras, depth", three: true, depth: true)
        shot("three cameras, no depth", three: true, depth: false)
    }
}
