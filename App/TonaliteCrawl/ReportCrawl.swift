// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings → Report a problem (App/Tonalite/Diagnostics.swift): the app is stopped on purpose, by a trap and by an
// exception nobody catches, and the report made at its next start says so. `TONALITE_CRAWL_ONLY=ReportCrawl dev/crawl`.

import XCTest

final class ReportCrawl: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Starts the app, makes the report and gives what it held (Diagnostics.marks).
    @MainActor
    private func report() throws -> String {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "Home\n\(app.debugDescription)")
        settings.tap()
        let make = app.buttons["settings.report"]
        XCTAssertTrue(make.waitForExistence(timeout: 10), "\(app.debugDescription)")
        scrollTo(make, in: app)
        make.tap()
        let made = app.staticTexts["settings.report.made"]
        XCTAssertTrue(made.waitForExistence(timeout: 20), "the report is made\n\(app.debugDescription)")
        XCTAssertTrue(made.label.contains("Tonalite-report-"), made.label)
        let marks = (made.value as? String) ?? ""
        app.terminate()
        return marks
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
        XCTAssertTrue(element.isHittable, "\(element) on screen\n\(app.debugDescription)")
    }

    /// The app started so that it stops at once; it is gone when this returns. XCTest counts an app that stops as
    /// a failure of the test, whenever it comes to know of it: that one failure is meant, and no other is let by.
    @MainActor
    private func stop(by how: String) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        options.issueMatcher = { $0.compactDescription.contains("crashed in") }
        XCTExpectFailure("the app is stopped on purpose", options: options)
        let app = XCUIApplication()
        app.launchArguments += ["-diagnostics.stop", how]
        app.launch()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 30), "stopped by \(how)")
    }

    @MainActor
    func testAReportIsMade() throws {
        let marks = try report()
        XCTAssertTrue(marks.contains("—— start"), marks)
    }

    @MainActor
    func testATrapIsInTheNextReport() throws {
        stop(by: "trap")
        let marks = try report()
        XCTAssertTrue(marks.contains("SIGNAL ("), marks)
        XCTAssertTrue(marks.contains("did not close by itself"), marks)
    }

    @MainActor
    func testAnExceptionIsInTheNextReport() throws {
        stop(by: "exception")
        let marks = try report()
        XCTAssertTrue(marks.contains("EXCEPTION "), marks)
        XCTAssertTrue(marks.contains("stopped on purpose, for the test"), marks)
    }
}
