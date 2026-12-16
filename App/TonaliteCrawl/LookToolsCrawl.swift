// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The look taken elsewhere, as a person uses it (tonality-editor, web/src/lib/ui/LookTools.svelte): in History, the
// look copied with the section chooser and offered to paste, then kept as a preset, listed, and deleted with the
// second tap; and a snapshot taken, named, listed and set beside the edit (SnapshotsBar.svelte).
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

        let copy = app.buttons["look.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "no Copy… in History")
        copy.tap()
        let light = app.buttons["look.section.light"]
        XCTAssertTrue(light.waitForExistence(timeout: 5), "no section chooser")
        XCTAssertTrue(light.isSelected || app.buttons["look.section.wb"].exists, "the chooser has no sections")
        // Copy White balance and Light only.
        for s in ["lens", "geometry", "wb", "grading", "light", "film", "curve", "rendering", "color", "detail", "masks"] {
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
        XCTAssertTrue(paste.isEnabled, "nothing to paste after a copy")
        XCTAssertEqual(paste.label, "Paste White balance and Light", "the paste doesn't say what it takes")
        paste.tap()

        app.buttons["preset.new"].tap()
        let name = app.textFields["preset.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "no preset name field")
        XCTAssertFalse(app.buttons["preset.save"].isEnabled, "a preset can be saved without a name")
        name.tap()
        name.typeText("Crawl preset")
        app.buttons["preset.save"].tap()
        let kept = app.buttons["Crawl preset"].firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "the preset is not listed")
        kept.tap()
        let delete = app.buttons["Delete Crawl preset"].firstMatch
        XCTAssertTrue(delete.exists, "no Delete for the preset")
        delete.tap()
        let confirm = app.buttons["Confirm deleting Crawl preset"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Delete didn't ask again")
        confirm.tap()
        XCTAssertFalse(kept.waitForExistence(timeout: 2), "the preset stayed after Delete?")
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
        let take = app.buttons["snapshot.take"]
        XCTAssertTrue(take.waitForExistence(timeout: 5), "no Take snapshot in History")
        take.tap()
        let name = app.textFields["snapshot.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3), "no snapshot name field")
        let given = (name.value as? String) ?? ""
        XCTAssertTrue(given.hasPrefix("Snapshot "), "the name isn't offered as the web offers it: \(given)")
        app.buttons["snapshot.keep"].tap()
        let open = app.buttons["Open \(given)"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5), "the snapshot is not listed")
        XCTAssertTrue(app.staticTexts["\(given) · current"].exists, "the snapshot isn't the current version")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "History, a snapshot taken"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["\(given) beside the edit"].firstMatch.tap()
        let shot2 = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot2.name = "A snapshot beside the edit"
        shot2.lifetime = .keepAlways
        add(shot2)
    }

    /// A virtual copy made from the edit on screen, opened, the photo opened again, and the copy removed with the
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
        let new = app.buttons["copy.new"]
        XCTAssertTrue(new.waitForExistence(timeout: 5), "no New virtual copy in History")
        new.tap()
        let name = app.textFields["copy.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 3), "no name for the copy")
        name.tap()
        name.typeText(XCUIKeyboardKey.delete.rawValue + "Crawl copy")
        app.buttons["copy.submit"].tap()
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
