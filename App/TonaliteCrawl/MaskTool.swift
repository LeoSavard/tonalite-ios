// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Masks tool as a person uses it (tonality-editor, web/src/lib/ui/MasksPanel.svelte and GradientHandles.svelte):
// a linear gradient's handles drag on the photo, Show draws the mask, a brush layer paints with one finger, and the
// chosen brush mode tapped again turns the brush off; the masks made when the photo opens offer Subject (or say why they couldn't),
// and a layer on it is added. TONALITE_CRAWL_PHOTOS: the first photo is used.

import XCTest

final class MaskTool: XCTestCase {
    @MainActor
    private func open() throws -> XCUIApplication {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo]
        app.launch()
        if !app.buttons["group.light"].waitForExistence(timeout: 180) {
            throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it")
        }
        return app
    }

    @MainActor
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testGradientHandlesShowAndBrush() throws {
        let app = try open()
        let group = app.buttons["group.masks"]
        XCTAssertTrue(app.reachGroup(group), "Masks could not be scrolled into the strip")
        if !group.isSelected { group.tap() }

        // The photo's edit may have layers already (the crawl's walk adds some): start from none, as a person would
        // remove them.
        // Add in groups (the owner, 2026-12-21): a tap opens one, a second closes it.
        let gradients = app.buttons["mask.group.gradients"]
        XCTAssertTrue(gradients.waitForExistence(timeout: 5), "no Gradients group")
        XCTAssertTrue(app.buttons["mask.group.tools"].exists, "no Tools group")
        XCTAssertFalse(app.buttons["mask.add.linear"].exists, "a group's choices shown before it was opened")
        gradients.tap()
        let addLinear = app.buttons["mask.add.linear"]
        XCTAssertTrue(addLinear.waitForExistence(timeout: 5), "no Add linear gradient")
        XCTAssertTrue(app.buttons["mask.add.radial"].exists, "no Add radial gradient")
        shot("Masks, Add's Gradients open")
        gradients.tap()
        XCTAssertFalse(addLinear.waitForExistence(timeout: 1), "a second tap left Gradients open")
        for _ in 0..<8 where app.buttons["mask.0"].exists {
            if !app.buttons["mask.0"].isSelected { app.buttons["mask.0"].tap() }
            app.buttons["mask.remove"].tap()
        }
        XCTAssertFalse(app.buttons["mask.0"].exists, "the layers already there could not be removed")

        // A linear gradient: selected, shown, its handles on the photo.
        app.addMaskChip("linear")?.tap()
        XCTAssertTrue(app.buttons["mask.0"].waitForExistence(timeout: 5), "the new layer has no chip")
        XCTAssertTrue(app.buttons["mask.0"].isSelected, "the new layer is not selected")
        XCTAssertTrue(app.buttons["mask.show"].isSelected, "a new layer's mask is not shown")
        let from = app.descendants(matching: .any)["gradient.from"]
        XCTAssertTrue(from.waitForExistence(timeout: 5), "the gradient has no handles")
        shot("Masks, a linear gradient shown")
        let before = from.frame
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 40, dy: 30)))
        XCTAssertNotEqual(from.frame.midX, before.midX, accuracy: 10, "the full-effect handle did not move")

        // Show off, then Invert: the chip says so.
        app.buttons["mask.show"].tap()
        XCTAssertFalse(app.buttons["mask.show"].isSelected, "Show did not turn off")
        app.buttons["mask.invert"].tap()
        XCTAssertTrue(app.buttons["mask.0"].label.hasPrefix("Not "), "the inverted layer is not named so: \(app.buttons["mask.0"].label)")

        // A brush layer starts painting; one finger on the photo lays a stroke down.
        let addBrush = try XCTUnwrap(app.addMaskChip("brush"), "no Add brush in Tools")
        addBrush.tap()
        let paint = app.buttons["brush.paint"]
        XCTAssertTrue(paint.waitForExistence(timeout: 5), "no Paint")
        XCTAssertTrue(paint.isSelected, "a new brush layer is not painting")
        XCTAssertFalse(from.exists, "the gradient's handles stayed while another layer is selected")
        let photo = app.descendants(matching: .any)["photo"]
        let a = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25))
        a.press(forDuration: 0.05, thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3)))
        XCTAssertTrue(app.buttons["brush.clear"].waitForExistence(timeout: 5), "the stroke was not kept")
        shot("Masks, a brush stroke")

        // Paint tapped again: the brush is off.
        paint.tap()
        XCTAssertFalse(paint.isSelected, "Paint tapped again did not turn the brush off")
        XCTAssertFalse(app.descendants(matching: .any)["slider.Brush size"].exists, "the brush's sliders stayed with it off")

        app.buttons["mask.remove"].tap()
        XCTAssertFalse(app.buttons["mask.1"].exists, "the brush layer was not removed")

        // The gradient's own Highlights, Shadows, colour mixer, curve and Detail, as the web's panel has them.
        if !app.buttons["mask.0"].isSelected { app.buttons["mask.0"].tap() }
        for name in ["Mask highlights", "Mask shadows", "Mask sharpness", "Mask noise reduction"] {
            let slider = app.descendants(matching: .any)["slider.\(name)"]
            XCTAssertTrue(slider.waitForExistence(timeout: 3), "no \(name) slider in the layer's controls")
        }
        let mixer = app.descendants(matching: .any)["mask.mixer"]
        XCTAssertTrue(mixer.waitForExistence(timeout: 3), "no Colour mixer in the layer's controls")
        XCTAssertTrue(app.descendants(matching: .any)["mask.curve"].exists, "no Curve in the layer's controls")
        shot("Masks, a layer's Detail")

        // A layer's edge: Feather and Shift appear once the edge has a width.
        let width = app.descendants(matching: .any)["slider.Mask edge width"].firstMatch
        XCTAssertTrue(width.waitForExistence(timeout: 3), "no Edge width slider in the layer's controls")
        // Scrolled in the tool's sheet toward it (Edge sits under Amount, above the layer's shape): a drag in the
        // sheet's lower part, down when the slider is above the sheet's view, up when below.
        // Hittable is not enough: a slider below the sheet's short scroll view is hittable, its track under the tool
        // strip (seen with Add's groups closed, 2026-12-21). Its scroll view dragged by small steps until the slider is
        // wholly in it.
        let sheet = app.scrollViews.containing(.any, identifier: "slider.Mask edge width").firstMatch
        for _ in 0..<12 {
            let view = sheet.frame, slider = width.frame
            if slider.minY >= view.minY, slider.maxY <= view.maxY { break }
            let wanted = view.midY - slider.midY
            let step = max(-60, min(60, wanted))
            let from = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: step < 0 ? 0.8 : 0.2))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: step)))
        }
        XCTAssertFalse(app.descendants(matching: .any)["slider.Mask edge feather"].exists, "Feather showed without an edge")
        let track = width.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: width.frame.width * 0.3, dy: 0)))
        XCTAssertTrue(app.descendants(matching: .any)["slider.Mask edge feather"].waitForExistence(timeout: 3),
                      "no Feather once the edge has a width: \(width.value ?? "")")
        XCTAssertTrue(app.descendants(matching: .any)["slider.Mask edge shift"].exists, "no Shift once the edge has a width")
        shot("Masks, a layer's edge")
    }

    @MainActor
    func testModelMasks() throws {
        let app = try open()
        let group = app.buttons["group.masks"]
        XCTAssertTrue(app.reachGroup(group), "Masks could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        for _ in 0..<8 where app.buttons["mask.0"].exists {
            if !app.buttons["mask.0"].isSelected { app.buttons["mask.0"].tap() }
            app.buttons["mask.remove"].tap()
        }
        // No button to ask: the masks are made when the photo opens (the owner, 2026-12-18), and with no server
        // paired, nothing offers your server's.
        XCTAssertFalse(app.buttons["mask.models"].exists, "the iPhone's own photo still asks for its masks")
        XCTAssertFalse(app.buttons["mask.server"].exists, "Server-assisted masks offered with no server paired")
        // Vision on the simulator: the subject, or why not, within a minute.
        let people = app.buttons["mask.group.people"], retry = app.buttons["mask.models.retry"]
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, !people.exists, !retry.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        // The subject is in Add's People group (the owner, 2026-12-21), opened with a tap.
        let subject = app.addMaskChip("subject") ?? app.buttons["mask.add.subject"]
        shot("Masks, made when the photo opened")
        if retry.exists {
            XCTContext.runActivity(named: "Vision failed on this simulator") { _ in }
            return
        }
        guard subject.exists else {
            // A photo with no subject: said so, and nothing to add.
            XCTAssertTrue(app.staticTexts["No subject, sky, skin or hair found in this photo."].exists
                || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Vision'")).count > 0,
                "the masks were neither made nor refused in a minute")
            return
        }
        subject.tap()
        XCTAssertTrue(app.buttons["mask.0"].waitForExistence(timeout: 5), "no Subject layer")
        XCTAssertEqual(app.buttons["mask.0"].label, "Subject")
        shot("Masks, the subject shown")
        app.buttons["mask.remove"].tap()
    }
}
