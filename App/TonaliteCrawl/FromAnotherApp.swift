// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo shared to Tonalité from another app, through the real share sheet: the Files app shares a file the way
// Immich's share menu does (a file, whatever its name says). dev/crawl puts TONALITE_CRAWL_SHARED (a file name) into
// Files' On My iPhone: a crawl photo under an extension that doesn't match it, as an app may name a RAW .JPG; and
// TONALITE_CRAWL_SHARED_LUT, a small `.cube`, for a look shared the same way.

import XCTest

final class FromAnotherApp: XCTestCase {
    @MainActor
    func testShareFromFiles() throws {
        guard let name = ProcessInfo.processInfo.environment["TONALITE_CRAWL_SHARED"], !name.isEmpty else {
            throw XCTSkip("no shared file given (TONALITE_CRAWL_SHARED)")
        }
        let stem = (name as NSString).deletingPathExtension
        guard try share(stem) else { return }

        let app = XCUIApplication()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "the share sheet didn't open Tonalité")
        // A large RAW takes a while to decode on a simulator (OnThePhoto.open).
        if !app.buttons["group.light"].waitForExistence(timeout: 120) {
            throw XCTSkip("the shared photo didn't open in 2 minutes: this simulator is too slow for it")
        }
        // Named for what it holds, not for the extension it came with.
        let title = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", stem + ".")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "\(app.debugDescription)")
        let named = title.label
        XCTAssertNotEqual(
            (named as NSString).pathExtension.lowercased(), (name as NSString).pathExtension.lowercased(),
            "\(named) keeps the extension it came with")
        add(XCTAttachment(screenshot: app.screenshot()))

        // Not in the library: Export says where its edit is, and offers no save into Photos.
        app.buttons["Export"].tap()
        XCTAssertTrue(app.staticTexts["A shared photo"].waitForExistence(timeout: 10), "\(app.debugDescription)")
        XCTAssertFalse(app.staticTexts["The photo in Photos"].exists)
        app.buttons["Close"].firstMatch.tap()

        // An edit, kept: back home, the photo is in Recent, and opens with it.
        let exposure = app.descendants(matching: .any)["slider.Exposure"].firstMatch
        XCTAssertTrue(exposure.waitForExistence(timeout: 10))
        let track = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: exposure.frame.width * 0.2, dy: 0)))
        let edited = exposure.value as? String
        XCTAssertNotEqual(edited, "0.00 EV")
        app.buttons["Back to Tonalité"].tap()
        // Recent is on Home's Photos page.
        let photos = app.buttons["home.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 10))
        photos.tap()
        let tile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", named)).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "Recent doesn't list it\n\(app.debugDescription)")
        tile.tap()
        XCTAssertTrue(exposure.waitForExistence(timeout: 60), "it didn't open from Recent")
        XCTAssertEqual(exposure.value as? String, edited, "its edit didn't come back")

        // Selected in Recent and exported through its edit (BatchExport): one photo into Photos.
        // Back goes where the photo was opened from: Home's Photos page this time.
        app.buttons["Back to Tonalité"].tap()
        let select = app.buttons["recent.select"]
        if !select.waitForExistence(timeout: 5) {
            XCTAssertTrue(photos.waitForExistence(timeout: 10))
            photos.tap()
        }
        XCTAssertTrue(select.waitForExistence(timeout: 10), "Recent has no Select")
        select.tap()
        let ticked = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", named)).firstMatch
        XCTAssertTrue(ticked.waitForExistence(timeout: 5))
        ticked.tap()
        let export = app.buttons["selection.export"]
        XCTAssertTrue(export.waitForExistence(timeout: 5), "the selection bar has no Export to Photos")
        export.tap()
        // Photos' permission, if iOS asks (adding to the library), whenever it asks and until it has its answer: a tap
        // while the alert slides in is lost, and the batch then waits for the answer for as long as it takes
        // ("Exporting… 0 of 1" for three minutes, 2026-12-16).
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(
            NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow", "OK", "Allow Access to All Photos"])).firstMatch
        let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Exported 1 of 1'")).firstMatch
        let exported = Date().addingTimeInterval(180)
        while !result.exists, Date() < exported {
            if allow.exists, allow.isHittable { allow.tap() }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(
            result.exists, "the batch didn't export it\n\(app.debugDescription)\n\(springboard.alerts.debugDescription)")
        add(XCTAttachment(screenshot: app.screenshot()))
    }

    /// Shares the file named `stem` from Files' On My iPhone to Tonalité, through the share sheet; false (the test
    /// failed) if the sheet doesn't offer it.
    @MainActor
    private func share(_ stem: String) throws -> Bool {
        // Tonalité starts from the share, as from Immich when it isn't running (and in its first state, whatever an
        // earlier test left).
        XCUIApplication().terminate()
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        let file = files.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", stem)).firstMatch
        if !file.waitForExistence(timeout: 5) {
            // Files opens where it was left; otherwise Browse, then On My iPhone. (Tapping Browse twice crashed the
            // simulator's Files, 2026-12-08.)
            let onMyPhone = files.staticTexts["On My iPhone"].firstMatch
            if !onMyPhone.waitForExistence(timeout: 3) { files.tabBars.buttons["Browse"].firstMatch.tap() }
            XCTAssertTrue(onMyPhone.waitForExistence(timeout: 10), "Files: no On My iPhone\n\(files.debugDescription)")
            onMyPhone.tap()
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10), "Files: no \(stem)\n\(files.debugDescription)")
        file.press(forDuration: 1.2)
        let share = files.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "Files: no Share\n\(files.debugDescription)")
        share.tap()
        // The app row of the share sheet: the one hittable element named Tonalité.
        let offered = files.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Tonalité"))
        func find(for seconds: Double) -> XCUIElement? {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let hit = offered.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) { return hit }
                Thread.sleep(forTimeInterval: 1)
            }
            return nil
        }
        var target = find(for: 30)
        // A file of a type only the app declares (a `.cube`) may have no app row: the apps are under More.
        let more = files.buttons["More"].firstMatch
        if target == nil, more.exists {
            more.tap()
            target = find(for: 10)
        }
        guard let target else {
            add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
            XCTFail("the share sheet doesn't offer Tonalité\n\(files.debugDescription)")
            return false
        }
        target.tap()

        return true
    }

    /// A look's `.cube` shared from Files (TONALITE_CRAWL_SHARED_LUT): kept with the LUTs, and said so.
    @MainActor
    func testShareALut() throws {
        guard let name = ProcessInfo.processInfo.environment["TONALITE_CRAWL_SHARED_LUT"], !name.isEmpty else {
            throw XCTSkip("no shared LUT given (TONALITE_CRAWL_SHARED_LUT)")
        }
        let stem = (name as NSString).deletingPathExtension
        guard try share(stem) else { return }
        let app = XCUIApplication()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "the share sheet didn't open Tonalité")
        let said = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "“\(stem)” is in your LUTs")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 15), "no word that the LUT was kept\n\(app.debugDescription)")
        add(XCTAttachment(screenshot: app.screenshot()))
        app.alerts.buttons.firstMatch.tap()
    }
}
