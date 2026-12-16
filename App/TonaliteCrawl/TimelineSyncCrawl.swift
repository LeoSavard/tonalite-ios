// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline shared with a real server (TimelineSync.swift; docs/TIMELINES-ON-SERVER.md step 5): made here with a
// clip the server hasn't got, it is saved there (the line says so, and what isn't there); renamed on the server as if
// on another device (TONALITE_SYNC_STEP=renamed, after dev/crawl's caller renames it there), it comes back renamed;
// deleted here, it goes there too. Asked by TONALITE_LIVE_DEVICE, TONALITE_LIVE_SERVER and TONALITE_SYNC_STEP
// (TEST_RUNNER_… for xcodebuild): the caller sets the simulator's own timelines aside first and checks the server
// between the steps. Skipped otherwise.

import XCTest

final class TimelineSyncCrawl: XCTestCase {
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func launch() throws -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        guard let device = env["TONALITE_LIVE_DEVICE"], let server = env["TONALITE_LIVE_SERVER"], !device.isEmpty, !server.isEmpty,
              env["TONALITE_SYNC_STEP"] != nil else { throw XCTSkip("no sync test asked") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteDevice", device, "-TonaliteServer", server, "-TonaliteSync", "YES"]
        app.launch()
        return app
    }

    @MainActor
    func testShare() throws {
        let app = try launch()
        let step = ProcessInfo.processInfo.environment["TONALITE_SYNC_STEP"] ?? ""
        app.buttons["home.videos"].firstMatch.tap()
        switch step {
        case "make":
            app.buttons["videos.newTimeline"].tap()
            let field = app.alerts.textFields.firstMatch
            if field.waitForExistence(timeout: 3) {
                field.tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "Sync test")
            }
            app.buttons["Create"].firstMatch.tap()
            XCTAssertTrue(app.buttons["video.addVideo"].waitForExistence(timeout: 10))
            app.buttons["video.addVideo"].tap()
            app.buttons["video.add.clips"].firstMatch.tap()
            let plus = app.buttons.matching(identifier: "video.add").firstMatch
            XCTAssertTrue(plus.waitForExistence(timeout: 15), "no clip to add")
            plus.tap()
            app.buttons["Done"].firstMatch.tap()
            let line = app.buttons["video.sync"]
            let saved = NSPredicate(format: "label BEGINSWITH 'On your server'")
            expectation(for: saved, evaluatedWith: line)
            waitForExpectations(timeout: 60)
            print("SYNC line: \(line.label)")
            keep(app, "A timeline shared, a clip not there")
            if line.isEnabled {
                line.tap()
                XCTAssertTrue(app.navigationBars["Not on your server yet"].waitForExistence(timeout: 5))
                keep(app, "What isn't on your server, and how it gets there")
                app.buttons["Done"].firstMatch.tap()
            }
        case "renamed":
            let renamed = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sync test, renamed'")).firstMatch
            XCTAssertTrue(renamed.waitForExistence(timeout: 60), "the name changed on the server didn't come here")
            keep(app, "Renamed on the server, here")
            renamed.tap()
            XCTAssertTrue(app.buttons["video.project"].waitForExistence(timeout: 10))
            app.buttons["video.project"].tap()
            app.buttons["video.delete"].firstMatch.tap()
            app.buttons["Delete the timeline"].firstMatch.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        default:
            XCTFail("unknown step \(step)")
        }
    }
}
