// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings, Test this phone (App/Tonalite/PhoneTest*.swift; docs/PHONE-TEST.md), with the simulator's made-up camera: the camera's
// own run to its end, its photos gone after it and the camera as it was; the drive's, with a folder that stands in for one and pulls
// itself out; a step tried over the camera and answered; a question from
// a plan put in Files; and the report with all of it. What a real camera does, only the phone shows: that is what the page is for.

import XCTest

final class PhoneTestCrawl: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor private func launch(_ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-phoneTest.short", "YES"] + more
        app.launch()
        return app
    }

    @MainActor private func page(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "Home\n\(app.debugDescription)")
        settings.tap()
        let test = app.buttons["settings.test"]
        XCTAssertTrue(test.waitForExistence(timeout: 10), "no Test this phone in Settings")
        reach(test, in: app)
        test.tap()
        XCTAssertTrue(app.buttons["test.start"].waitForExistence(timeout: 10), "its page didn't come\n\(app.debugDescription)")
    }

    @MainActor private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<16 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) out of reach\n\(app.debugDescription)")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        (a.name, a.lifetime) = (name, .keepAlways)
        add(a)
    }

    @MainActor func testTheCameraTriesItself() {
        let app = launch(["-phoneTest.fresh", "YES"])
        /// The photo camera from Home, then back there.
        func atTheCamera(_ body: (XCUIElement) -> Void) {
            app.buttons["home.photos"].tap()
            let button = app.buttons["photos.camera"]
            XCTAssertTrue(button.waitForExistence(timeout: 20))
            button.tap()
            let tele = app.buttons["photo.lens.telephoto"]
            XCTAssertTrue(tele.waitForExistence(timeout: 20), "no lenses\n\(app.debugDescription)")
            body(tele)
            app.buttons["camera.close"].tap()
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            app.navigationBars.buttons.firstMatch.tap()
        }
        // The lens of whoever holds the phone: the same after.
        atTheCamera { tele in
            // A tap while the screen still slides in is lost.
            for _ in 0..<5 where !tele.isSelected { tele.tap(); RunLoop.current.run(until: Date().addingTimeInterval(1)) }
            XCTAssertTrue(tele.isSelected, "the telephoto isn't chosen")
        }
        page(app)
        keep(app, "Test this phone")
        app.buttons["test.start"].tap()
        XCTAssertTrue(app.staticTexts["test.doing"].waitForExistence(timeout: 10), "it doesn't say what it does")
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 30), "the camera didn't come")
        keep(app, "Testing the camera")
        let ended = app.staticTexts["test.ended"]
        XCTAssertTrue(ended.waitForExistence(timeout: 420), "it never ended\n\(app.debugDescription)")
        XCTAssertTrue(ended.label.hasSuffix("done"), ended.label)
        reach(ended, in: app)
        keep(app, "What it found")
        for name in ["Leaving the camera", "Low light at once", "Changing lens", "Two lenses at once", "Changing mode", "Photo to video", "Burst", "Changing lens while it merges", "The print’s camera",
                     "Merging", "Memory"] {
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
            XCTAssertTrue(row.exists, "nothing of \(name)\n\(app.debugDescription)")
        }
        for _ in 0..<2 { app.navigationBars.buttons.firstMatch.tap(); RunLoop.current.run(until: Date().addingTimeInterval(1)) }
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 10), "not back on Home")
        atTheCamera { tele in XCTAssertTrue(tele.isSelected, "the lens was not put back") }
    }

    /// The owner, 2027-01-02: "Add a test to the on-device suite that tests the external drive discovery, failure recovery after
    /// disconnecting the drive whilst its working".
    @MainActor func testTheDriveTriesItself() throws {
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("drive-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: top) }
        let drive = top.appendingPathComponent("drive"), phone = top.appendingPathComponent("phone")
        let app = launch(["-phoneTest.fresh", "YES", "-TonaliteLibrary", phone.path, "-TonaliteDrive", drive.path])
        page(app)
        let start = app.buttons["test.drive.start"]
        reach(start, in: app)
        keep(app, "The drive, with you")
        start.tap()
        XCTAssertTrue(app.staticTexts["test.prompt"].waitForExistence(timeout: 120), "nothing is asked of the person\n\(app.debugDescription)")
        keep(app, "Asked to pull the drive out")
        let ended = app.staticTexts["test.drive.ended"]
        XCTAssertTrue(ended.waitForExistence(timeout: 600), "it never ended\n\(app.debugDescription)")
        XCTAssertTrue(ended.label.hasSuffix("done"), ended.label)
        reach(ended, in: app)
        keep(app, "What the drive's test found")
        let said = (try? String(contentsOf: phone.appendingPathComponent("Tests/answers.json"), encoding: .utf8)) ?? ""
        let all = XCTAttachment(string: said)
        (all.name, all.lifetime) = ("The drive's answers", .keepAlways)
        add(all)
        XCTAssertFalse(said.contains("\"passed\" : false"), said)
        XCTAssertTrue(said.contains("while photos merge"), said)
        // Nothing of it stays, on either side.
        for shots in [phone, drive].map({ $0.appendingPathComponent("Shots").path }) {
            XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: shots)) ?? [], [], shots)
        }
    }

    @MainActor func testAStepIsTriedAndAnswered() throws {
        let plan = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString).json")
        try Data("""
        {"steps": [{"id": "asked", "kind": "question", "title": "A question of its own", "lines": ["Put in Files, with no new build."],
                    "asks": [{"id": "ok", "text": "Is it here?", "choices": ["Yes", "No"]}]}]}
        """.utf8).write(to: plan)
        defer { try? FileManager.default.removeItem(at: plan) }
        let app = launch(["-phoneTest.fresh", "YES", "-phoneTest.plan", plan.path])
        page(app)
        let step = app.buttons["test.step.lens-change"]
        reach(step, in: app)
        XCTAssertEqual(step.value as? String, "Not yet")
        step.tap()
        XCTAssertTrue(app.buttons["test.go"].waitForExistence(timeout: 5), "what to do isn't said")
        keep(app, "What to do")
        app.buttons["test.go"].tap()
        let done = app.buttons["test.done"]
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 20), "the camera didn't come")
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the step isn't over the camera\n\(app.debugDescription)")
        keep(app, "A step over the camera")
        // It moves out of the way.
        let was = done.frame
        done.coordinate(withNormalizedOffset: CGVector(dx: -1.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        XCTAssertGreaterThan(done.frame.minY, was.minY + 60, "it stays where it was")
        done.tap()
        XCTAssertTrue(app.buttons["test.speed.Almost"].waitForExistence(timeout: 5), "nothing is asked\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["test.save"].isEnabled, "an empty answer can be kept")
        app.buttons["test.speed.Almost"].tap()
        keep(app, "What is asked")
        // On to the next one, in the same sheet; then left.
        let save = app.buttons["test.save"], title = app.staticTexts["test.title"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let next = Date().addingTimeInterval(5)
        while Date() < next, title.label == "Changing lens" { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertNotEqual(title.label, "Changing lens", "no next step")
        XCTAssertTrue(app.buttons["test.go"].exists, "the next one doesn't say what to do")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForNonExistence(timeout: 10), "the camera stays once the test is left")
        XCTAssertTrue(step.waitForExistence(timeout: 5))
        XCTAssertEqual(step.value as? String, "Answered")
        // The question of the plan in Files.
        let asked = app.buttons["test.step.asked"]
        reach(asked, in: app)
        asked.tap()
        XCTAssertTrue(app.buttons["test.ok.Yes"].waitForExistence(timeout: 5), "its answers aren't there")
        app.buttons["test.ok.Yes"].tap()
        keep(app, "A question")
        app.buttons["test.enough"].tap()
        XCTAssertTrue(asked.waitForExistence(timeout: 5))
        // The report says it.
        let make = app.buttons["settings.report"]
        reach(make, in: app)
        make.tap()
        let made = app.staticTexts["settings.report.made"]
        XCTAssertTrue(made.waitForExistence(timeout: 20), "no report")
        XCTAssertTrue(((made.value as? String) ?? "").contains("Test this phone: "), "the answers aren't in the report: \(made.value ?? "")")
    }
}
