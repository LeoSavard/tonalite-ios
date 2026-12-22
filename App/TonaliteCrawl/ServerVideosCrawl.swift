// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Your server's videos against a real server (ServerVideos.swift; tonality-editor's ClipBrowser.svelte), read only:
// the app paired as the Mac's own device as it opens (YourServer's `-TonaliteDevice`, Debug only), From your server
// offered on Videos without a visit to Settings (the owner's report, 2026-12-16), the clips listed with the server's
// tags, a tag chosen from its menu and chosen again to turn it off, and a tag's value offered as the search is typed. Nothing is
// opened or saved. Asked by TONALITE_LIVE_DEVICE=<device.json> and TONALITE_LIVE_SERVER=<address>
// (TEST_RUNNER_… for xcodebuild); skipped otherwise.

import XCTest

final class ServerVideosCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testTagsAndSearch() throws {
        let env = ProcessInfo.processInfo.environment
        guard let device = env["TONALITE_LIVE_DEVICE"], let server = env["TONALITE_LIVE_SERVER"], !device.isEmpty, !server.isEmpty else {
            throw XCTSkip("no server asked (TONALITE_LIVE_DEVICE, TONALITE_LIVE_SERVER)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteDevice", device, "-TonaliteServer", server]
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        // Offered without Settings → Your server → Check again: the app asked the server as it opened.
        let fromServer = app.buttons["videos.server"].firstMatch
        XCTAssertTrue(fromServer.waitForExistence(timeout: 30), "From your server isn't offered: the app didn't ask the server as it opened")
        fromServer.tap()
        let first = app.descendants(matching: .any)["server.videos.clip.0"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 60), "no clip listed")
        keep(app, "Your server's videos, with their tags")

        // A tag: the list is the clips with it; chosen again, off.
        let resolution = app.buttons["server.videos.tag.resolution"].firstMatch
        XCTAssertTrue(resolution.waitForExistence(timeout: 10), "no Resolution tag")
        resolution.tap()
        let value = app.buttons.matching(NSPredicate(format: "label CONTAINS ' · '")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5), "the tag's menu lists no values")
        let picked = value.label.components(separatedBy: " · ").first ?? ""
        value.tap()
        let header = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'with these'")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 30), "the list doesn't say it shows the clips with a tag")
        XCTAssertEqual(resolution.label, "Resolution: \(picked)", "the tag's chip doesn't show the value chosen")
        keep(app, "A tag chosen")
        resolution.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", picked + " · ")).firstMatch.tap()
        XCTAssertTrue(app.buttons["server.videos.tag.resolution"].firstMatch.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(app.buttons["server.videos.tag.resolution"].firstMatch.label, "Resolution", "the tag chosen again stayed on")

        // Typed, a tag's value is offered.
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field")
        field.tap()
        field.typeText("landsc")
        let suggestion = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Orientation: landscape'")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10), "typing a tag's value doesn't offer the tag")
        keep(app, "A tag offered as the search is typed")
        suggestion.tap()
        let orientation = app.buttons["server.videos.tag.orientation"].firstMatch
        XCTAssertTrue(orientation.waitForExistence(timeout: 30), "no Orientation tag")
        XCTAssertEqual(orientation.label, "Orientation: landscape", "the tag offered wasn't chosen")
        keep(app, "The tag offered, chosen")
    }
}
