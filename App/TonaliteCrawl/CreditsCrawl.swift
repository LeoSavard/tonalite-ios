// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The credits (App/Tonalite/CreditsView.swift): shown at start (asked for with `-TonaliteCreditsAtStart YES`), a
// licence opened, Continue; and Settings → Credits. `TONALITE_CRAWL_ONLY=CreditsCrawl dev/crawl`.
//
// Every other test's app starts without them: this bundle's principal class (`CrawlStart`, the target's
// NSPrincipalClass) has each launch add `-TonaliteCreditsAtStart NO` unless the test names the argument itself, as
// the web's credits never cover a page under automation unless asked.

import ObjectiveC
import XCTest

@objc(CrawlStart)
final class CrawlStart: NSObject {
    override init() {
        super.init()
        guard let original = class_getInstanceMethod(XCUIApplication.self, #selector(XCUIApplication.launch)),
              let instead = class_getInstanceMethod(XCUIApplication.self, #selector(XCUIApplication.tonaliteLaunch))
        else { return }
        method_exchangeImplementations(original, instead)
    }
}

extension XCUIApplication {
    /// `launch`, swapped in by `CrawlStart`: the credits left out unless the test asks.
    @objc func tonaliteLaunch() {
        if !launchArguments.contains("-TonaliteCreditsAtStart") { launchArguments += ["-TonaliteCreditsAtStart", "NO"] }
        tonaliteLaunch()  // the original, after the swap
    }
}

final class CreditsCrawl: XCTestCase {
    @MainActor
    func testShownAtStartWithALicence() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteCreditsAtStart", "YES"]
        app.launch()
        let go = app.buttons["credits.continue"]
        XCTAssertTrue(go.waitForExistence(timeout: 30), "the credits at start\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["credits.app"].exists, "Tonalité first")
        keep(app, "at start")

        // The search keeps what matches: Inter alone under the OFL.
        let search = app.textFields["credits.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("OFL\n")
        XCTAssertTrue(app.buttons["credits.project.inter"].waitForExistence(timeout: 5), "Inter, under the OFL")
        XCTAssertFalse(app.buttons["credits.project.vkdt"].exists, "vkdt doesn't match")

        // A licence whose text goes with the app: vkdt's BSD-2-Clause (found by the search, so it sits above Continue).
        app.buttons["Clear the search"].tap()
        search.tap()
        search.typeText("BSD-2\n")
        let vkdt = app.buttons["credits.project.vkdt"]
        XCTAssertTrue(vkdt.waitForExistence(timeout: 5))
        vkdt.tap()
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Redistribution and use'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), "vkdt's licence text\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Copyright 2019 Johannes Hanika"].exists)
        keep(app, "vkdt's licence")
        app.buttons["BackButton"].firstMatch.tap()

        go.tap()
        XCTAssertTrue(go.waitForNonExistence(timeout: 10), "Continue closes them")
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10), "Home behind")
    }

    @MainActor
    func testInSettings() throws {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "Home, without the credits\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["credits.continue"].exists)
        settings.tap()
        let entry = app.buttons["settings.credits"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        scrollTo(entry, in: app)
        entry.tap()
        XCTAssertTrue(app.buttons["credits.app"].waitForExistence(timeout: 10), "\(app.debugDescription)")
        XCTAssertFalse(app.buttons["credits.continue"].exists, "no Continue in Settings")

        // colour-science's BSD-3-Clause, as NOTICE has it.
        let colour = app.buttons["credits.project.colour-science"]
        scrollTo(colour, in: app)
        colour.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Neither the name of the copyright holder'"))
            .firstMatch.waitForExistence(timeout: 10), "colour-science's licence text\n\(app.debugDescription)")
        keep(app, "colour-science's licence")
        app.buttons["BackButton"].firstMatch.tap()

        // Tonalité's own: its NOTICE and the Apache licence.
        let own = app.buttons["credits.app"]
        scrollTo(own, in: app, up: true)
        own.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Tonalité for iPhone'"))
            .firstMatch.waitForExistence(timeout: 10), "NOTICE\n\(app.debugDescription)")
        keep(app, "Tonalité's notice")
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, up: Bool = false) {
        for _ in 0..<12 where !(element.exists && element.isHittable) {
            up ? app.swipeDown() : app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "\(element) on screen\n\(app.debugDescription)")
    }

    /// A screenshot kept even when the test passes.
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
