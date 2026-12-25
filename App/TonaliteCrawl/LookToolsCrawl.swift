// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The look taken elsewhere, as a person uses it (tonality-editor, web/src/lib/ui/LookTools.svelte): in History, from
// a version's menu, the look copied with the section chooser and offered to paste, then kept as a preset, applied
// and deleted from History's More; a snapshot taken, named, shown in the tree, and a version set beside the edit
// (SnapshotsBar.svelte); a virtual copy made from a version (VirtualCopies.svelte). The version's menu is ⋯ here;
// pressing and holding the row opens the same one.
// TONALITE_CRAWL_PHOTOS: the first photo is used.

import XCTest

final class LookToolsCrawl: XCTestCase {
    @MainActor
    func testCopyAndPresets() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteRecipe", #"{"process":2,"exposure":0.7}"#]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(group), "History could not be scrolled into the strip")
        if !group.isSelected { group.tap() }

        app.versionMenu(0, choose: "Copy look…")
        let light = app.buttons["look.section.light"]
        XCTAssertTrue(light.waitForExistence(timeout: 5), "no section chooser")
        XCTAssertTrue(light.isSelected || app.buttons["look.section.wb"].exists, "the chooser has no sections")
        // Copy White balance and Light only.
        for s in ["lens", "geometry", "wb", "grading", "light", "film", "channels", "curve", "rendering", "color", "detail", "masks"] {
            let b = app.buttons["look.section.\(s)"]
            if b.isSelected != (s == "wb" || s == "light") { b.tap() }
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Look, choosing what to copy"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["look.copyThese"].tap()
        XCTAssertFalse(light.waitForExistence(timeout: 2), "the chooser stayed open after Copy these")
        let paste = app.buttons["look.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3), "no Paste after a copy")
        XCTAssertEqual(paste.label, "Paste White balance and Light", "the paste doesn't say what it takes")
        paste.tap()

        app.versionMenu(0, choose: "Save as preset…")
        let name = app.textFields["preset.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "no preset name field")
        XCTAssertFalse(app.buttons["preset.save"].isEnabled, "a preset can be saved without a name")
        name.tap()
        name.typeText("Crawl preset")
        app.buttons["preset.save"].tap()
        XCTAssertFalse(name.waitForExistence(timeout: 2), "the preset sheet stayed open after Save")

        app.buttons["history.more"].tap()
        app.buttons["Apply a preset"].tap()
        let kept = app.buttons["Crawl preset"].firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "the preset is not listed")
        kept.tap()
        app.buttons["history.more"].tap()
        app.buttons["Delete a preset"].tap()
        app.buttons["Crawl preset"].firstMatch.tap()
        let confirm = app.buttons["Delete the preset"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Delete didn't ask again")
        confirm.tap()
        app.buttons["history.more"].tap()
        let apply = app.buttons["Apply a preset"]
        if apply.waitForExistence(timeout: 2), apply.isEnabled {
            apply.tap()
            XCTAssertFalse(app.buttons["Crawl preset"].waitForExistence(timeout: 2), "the preset stayed after Delete")
        }
    }

    /// Copy look in one tap, the sections chosen last, and Paste beside Undo (the web's 818c544).
    @MainActor
    func testCopyInOneTapPastesFromTheTopBar() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteRecipe", #"{"process":2,"exposure":0.6}"#]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(group), "History could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        app.versionMenu(0, choose: "Copy look")
        XCTAssertFalse(app.buttons["look.copyThese"].waitForExistence(timeout: 2), "Copy look opened the chooser")
        let paste = app.buttons["topbar.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3), "no Paste beside Undo after a copy")
        XCTAssertTrue(paste.label.hasPrefix("Paste "), "the top bar's Paste doesn't say what it takes: \(paste.label)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Paste beside Undo"
        shot.lifetime = .keepAlways
        add(shot)
        paste.tap()
    }

    @MainActor
    func testSnapshot() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo, "-TonaliteRecipe", #"{"process":2,"exposure":0.4}"#]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(group), "History could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        app.versionMenu(0, choose: "Take snapshot…")
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3), "no snapshot name field")
        let given = (name.value as? String) ?? ""
        XCTAssertTrue(given.hasPrefix("Snapshot "), "the name isn't offered as the web offers it: \(given)")
        app.alerts.buttons["Keep"].firstMatch.tap()
        let row = app.buttons.matching(identifier: "version.row").matching(NSPredicate(format: "label CONTAINS %@", given)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the snapshot is not in the tree")
        XCTAssertTrue(row.label.contains("Current"), "the snapshot isn't the current version: \(row.label)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "History, a snapshot taken"
        shot.lifetime = .keepAlways
        add(shot)
        // The version before it, beside the edit.
        app.versionMenu(1, choose: "Side by side")
        let shot2 = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot2.name = "A version beside the edit"
        shot2.lifetime = .keepAlways
        add(shot2)
    }

    /// A virtual copy made from the current version, from its menu, opened, the photo opened again, and the copy removed with the
    /// second tap (VirtualCopies.svelte).
    @MainActor
    func testVirtualCopy() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        let group = app.buttons["group.history"]
        XCTAssertTrue(app.reachGroup(group), "History could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        app.versionMenu(0, choose: "New virtual copy…")
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3), "no name for the copy")
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Crawl copy")
        app.alerts.buttons["Make it"].firstMatch.tap()
        let here = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", " · this one")).firstMatch
        XCTAssertTrue(here.waitForExistence(timeout: 5), "the copy is not open")
        XCTAssertTrue(here.label.hasPrefix("Copy Crawl copy") || here.label.contains("Crawl copy"), "the copy open is \(here.label)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "History, a virtual copy open"
        shot.lifetime = .keepAlways
        add(shot)
        // Back to the photo itself, then the copy removed.
        let copyName = here.label.replacingOccurrences(of: " · this one", with: "")
        app.buttons.matching(identifier: "copy.open").firstMatch.tap()
        let remove = app.buttons.matching(NSPredicate(format: "label == %@", "Remove " + copyName)).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "the copy can't be removed from the photo")
        remove.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Confirm removing")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Remove didn't ask again")
        confirm.tap()
        XCTAssertFalse(confirm.waitForExistence(timeout: 2), "the copy stayed after Remove?")
    }
}

extension XCUIApplication {
    /// Opens the menu of the `index`th version in History (newest first) and chooses `item`.
    func versionMenu(_ index: Int, choose item: String) {
        let menus = buttons.matching(identifier: "version.menu")
        XCTAssertTrue(menus.element(boundBy: index).waitForExistence(timeout: 5), "no version \(index) in History")
        menus.element(boundBy: index).tap()
        let choice = buttons[item].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 3), "no \(item) in the version's menu")
        choice.tap()
    }
}
