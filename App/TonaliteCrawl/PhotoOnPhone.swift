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

    /// Opens photo mode with one camera and no depth; true once its shutter is ready.
    private func openOneCamera(_ name: String) -> Bool {
        app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.threeCameras", "NO", "-photo.depth", "NO"]
        app.launch()
        let open = app.buttons["camera.open"]
        guard open.waitForExistence(timeout: 20) else { XCTFail("\(name): no camera button"); return false }
        open.tap()
        allowIfAsked()
        let shutter = app.buttons["camera.shutter"]
        let started = Date()
        while !(shutter.exists && shutter.isEnabled) && Date().timeIntervalSince(started) < 30 {
            allowIfAsked()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        guard shutter.isEnabled else { XCTFail("\(name): the camera never got ready"); return false }
        return true
    }

    private func choose(_ menu: String, _ value: String) {
        app.buttons[menu].tap()
        let v = app.buttons["\(menu).\(value)"]
        XCTAssertTrue(v.waitForExistence(timeout: 3), "no \(menu) \(value)")
        v.tap()
    }

    /// Long exposures (docs/PHOTO-MODE.md, "Long exposures"): 2 s to the end; 8 s stopped after 2.5 s; and a short
    /// exposure by hand, 1/250 at ISO 400.
    func testLongExposures() {
        guard openOneCamera("long exposures") else { return }
        say("long exposures, open")
        choose("photo.shutterSpeed", "1/250")
        choose("photo.iso", "400")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        keep("1/250 at ISO 400, the picture")
        var last = app.buttons["photo.last"]
        app.buttons["camera.shutter"].tap()
        XCTAssertTrue(last.waitForExistence(timeout: 20), "1/250: no shot")
        say("1/250 at ISO 400, taken")
        // Both back to the camera's own, then 2 s alone (its ISO keeping the brightness).
        choose("photo.iso", "400")
        choose("photo.shutterSpeed", "2 s")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        for (name, stopAfter) in [("2 s", nil), ("8 s, stopped", 6)] as [(String, Double?)] {
            if name.hasPrefix("8") { choose("photo.shutterSpeed", "8 s") }
            let before = app.buttons["photo.last"].exists ? app.buttons["photo.last"].label : ""
            let pressed = Date()
            app.buttons["camera.shutter"].tap()
            let exposing = app.staticTexts["photo.exposing"]
            XCTAssertTrue(exposing.waitForExistence(timeout: 5), "\(name): no progress shown")
            var seen: [String] = []
            while exposing.exists && Date().timeIntervalSince(pressed) < 30 {
                if exposing.exists { seen.append(exposing.label) }
                if let s = stopAfter, Date().timeIntervalSince(pressed) > s, app.buttons["camera.shutter"].label.hasPrefix("Stop") {
                    keep("\(name), during")
                    app.buttons["camera.shutter"].tap()
                    print(String(format: "PHOTO %@: stopped at %.1f s", name, Date().timeIntervalSince(pressed)))
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            }
            print(String(format: "PHOTO %@: done after %.1f s; progress: %@", name, Date().timeIntervalSince(pressed),
                         Array(Set(seen)).sorted().joined(separator: " / ")))
            last = app.buttons["photo.last"]
            XCTAssertTrue(last.waitForExistence(timeout: 20), "\(name): no shot")
            _ = before
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            say("\(name), taken")
            keep("\(name), taken")
        }
        app.buttons["camera.close"].tap()
        app.terminate()
    }

    func testThreeShots() {
        shot("main, depth", three: false, depth: true)
        shot("three cameras, depth", three: true, depth: true)
        shot("three cameras, no depth", three: true, depth: false)
    }
}
