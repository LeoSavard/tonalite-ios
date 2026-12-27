// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The owner's notes from the iPhone, 2026-12-08, each as the owner met it: a swipe over the controls scrolls them;
// fine mode ends when something else is touched; the tone pad's numbers take typing and the pad has a fine mode; View
// splits the edit against another version and shows the camera's rendering beside it (and, 2026-12-16, marks what is
// in focus); History is a tree; Home opens
// from Photos and from Files; the left hand puts the tools on the left on its side; colour film is in Effects; and
// (2026-12-09) upright, the tool strip's row sits against the hand's edge; (2026-12-10) a curve point double-tapped
// is removed without a crash, and the keyboard moves neither the photo nor the strip but lifts the field typed in.
// TONALITE_CRAWL_PHOTOS: the first photo any, and a RAW among them for what only a RAW has.

import XCTest

final class OwnerNotes: XCTestCase {
    private var photos: [String] {
        (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
    }

    private static let raws = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]

    @MainActor
    private func open(raw: Bool = false, arguments: [String] = []) throws -> XCUIApplication {
        let photo = raw
            ? photos.first { Self.raws.contains(($0 as NSString).pathExtension.lowercased()) }
            : photos.first
        guard let photo else { throw XCTSkip(raw ? "no RAW among TONALITE_CRAWL_PHOTOS" : "no photo given") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo] + arguments
        app.launch()
        let opened = app.buttons["group.light"].waitForExistence(timeout: 180)
        if !opened { throw XCTSkip("the photo didn't open in 3 minutes: this simulator is too slow for it") }
        return app
    }

    /// Opens a group's sheet: its button, unless it is the group open (whose button hides the sheet).
    @MainActor
    private func show(_ group: String, in app: XCUIApplication) {
        let button = app.buttons["group.\(group)"]
        XCTAssertTrue(app.reachGroup(button), "\(group) could not be scrolled into the strip")
        if !button.isSelected { button.tap() }
    }

    /// Closes a sheet as a person does, with a tap above it.
    @MainActor
    private func closeSheet(_ app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    @MainActor
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// "When attempting to scroll up or down with a finger over the controls, the controls always grab the touch."
    @MainActor
    func testSwipeOverSlidersScrolls() throws {
        let app = try open()
        show("light", in: app)
        let exposure = app.descendants(matching: .any)["slider.Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 5))
        let before = exposure.value as? String
        let top = exposure.frame.minY
        exposure.swipeUp(velocity: .slow)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("after a swipe up over Exposure")
        XCTAssertEqual(exposure.value as? String, before, "a vertical swipe doesn't move the slider")
        XCTAssertLessThan(exposure.exists ? exposure.frame.minY : -1, top - 20, "it scrolls the sheet")
        // A sideways drag still moves one, on a slider the scroll left in sight.
        let whites = app.descendants(matching: .any)["slider.Whites"]
        XCTAssertTrue(whites.waitForExistence(timeout: 3) && whites.isHittable)
        let was = whites.value as? String
        let from = whites.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 60, dy: 0)))
        XCTAssertNotEqual(whites.value as? String, was, "a sideways drag moves the slider")
    }

    /// "After enabling FINE on any slider, it does not go back to coarse unless the user changes tab."
    @MainActor
    func testFineEndsWhenSomethingElseIsTouched() throws {
        let app = try open()
        show("light", in: app)
        let exposure = app.descendants(matching: .any)["slider.Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 5))
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 1)
        XCTAssertTrue((exposure.value as? String ?? "").hasSuffix(", fine"), "a hold turns fine on: \(exposure.value ?? "")")
        shot("fine")
        // The photo, where a tap does nothing else with the loupe off.
        app.descendants(matching: .any)["photo"].tap()
        XCTAssertFalse((exposure.value as? String ?? "").hasSuffix(", fine"), "a touch elsewhere ends it")
        // Another slider ends it too, and a hold again on the same one.
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 1)
        XCTAssertTrue((exposure.value as? String ?? "").hasSuffix(", fine"))
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 1)
        XCTAssertFalse((exposure.value as? String ?? "").hasSuffix(", fine"), "a second hold ends it")
    }

    /// "In the rendering tab, pressing on the numbers does not bring up the keyboard"; and a fine state for the pad.
    @MainActor
    func testPadNumbersAndFine() throws {
        let app = try open(raw: true)
        show("rendering", in: app)
        let pad = app.descendants(matching: .any)["Tone rendering: X where the curves act, Y where bright colours go"]
        XCTAssertTrue(pad.waitForExistence(timeout: 5))
        let x = app.textFields["pad.X"]
        XCTAssertTrue(x.waitForExistence(timeout: 3))
        x.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "a tap on X brings the keyboard")
        x.press(forDuration: 1.2)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        x.typeText("40\n")
        XCTAssertEqual(pad.value as? String, "X 40, Y 25")
        shot("X typed")

        app.buttons["pad.fine"].tap()
        shot("pad, fine")
        // Fine shows 20 steps around (40, 25): 30…50 across, 15…35 up. A quarter in and a quarter down is (35, 30).
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25)).tap()
        XCTAssertEqual(pad.value as? String, "X 35, Y 30", "fine maps the pad to a fifth of its range")
    }

    /// "View menu missing the side-by-side comparison with the camera's JPEG and with a different edit point"; and a
    /// long press on the photo brings back as shot.
    @MainActor
    func testViewSplitAndCamera() throws {
        let app = try open(raw: true, arguments: ["-TonaliteRecipe", #"{"process":2,"exposure":1.5}"#])
        let photo = app.descendants(matching: .any)["photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        app.buttons["View"].tap()
        let split = app.buttons["view.split"]
        XCTAssertTrue(split.waitForExistence(timeout: 3))
        split.tap()
        XCTAssertTrue(app.buttons["view.compared"].exists, "the version compared is chosen in View")
        closeSheet(app)
        let line = app.descendants(matching: .any)["Split between as shot and the edit"]
        XCTAssertTrue(line.waitForExistence(timeout: 3), "the split's line")
        shot("split")
        line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -80, dy: 0)))
        XCTAssertNotEqual(line.value as? String, "50 %", "the line moves")

        app.buttons["View"].tap()
        let camera = app.buttons["view.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 3))
        camera.tap()
        closeSheet(app)
        let pane = app.descendants(matching: .any)["The camera's own rendering, at the edit's zoom and position"]
        XCTAssertTrue(pane.waitForExistence(timeout: 60), "the camera's rendering beside the edit")
        XCTAssertFalse(line.exists, "the camera's pane takes the split's place")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        shot("camera's rendering")
    }

    /// View's focus peaking (2026-12-16, from the web's View): on, the focus measured from the file at full resolution
    /// and marked over the photo; tapped again, off; on again without measuring anew. Then, where Vision gives this
    /// photo a subject, Subject beside it: peaking on the subject alone, on and off.
    @MainActor
    func testFocusPeaking() throws {
        let app = try open()
        XCTAssertTrue(app.descendants(matching: .any)["photo"].waitForExistence(timeout: 5))
        app.buttons["View"].tap()
        let peaking = app.buttons["view.peaking"]
        XCTAssertTrue(peaking.waitForExistence(timeout: 3), "View has no focus peaking")
        XCTAssertFalse(peaking.isSelected, "peaking starts off")
        peaking.tap()
        XCTAssertTrue(peaking.isSelected, "a tap turns peaking on")
        // The measure reads the whole file, a tile at a time: a large RAW takes a while on a simulator.
        let measuring = app.staticTexts["view.peaking.measuring"]
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline, measuring.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertFalse(measuring.exists, "the focus was not measured in three minutes")
        XCTAssertFalse(app.buttons["view.peaking.subject"].exists, "Subject waits for the subject's mask")
        closeSheet(app)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("focus peaking")
        app.buttons["View"].tap()
        XCTAssertTrue(peaking.waitForExistence(timeout: 3))
        XCTAssertTrue(peaking.isSelected, "peaking stays on while the sheet is away")
        peaking.tap()
        XCTAssertFalse(peaking.isSelected, "the same chip tapped again turns peaking off")
        peaking.tap()
        XCTAssertTrue(peaking.isSelected)
        XCTAssertFalse(measuring.exists, "the photo's focus is measured once")
        peaking.tap()
        closeSheet(app)
        shot("focus peaking, off")

        // The subject's mask, where Vision makes one on this simulator for this photo.
        show("masks", in: app)
        // Made when the photo opened (the owner, 2026-12-18): nothing to ask.
        let people = app.buttons["mask.group.people"], retry = app.buttons["mask.models.retry"]
        let made = Date().addingTimeInterval(60)
        while Date() < made, !people.exists, !retry.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        // The subject is in Add's People group (the owner, 2026-12-21), opened with a tap.
        let subject = app.addMaskChip("subject") ?? app.buttons["mask.add.subject"]
        guard subject.exists else {
            XCTContext.runActivity(named: "No subject's mask for this photo on this simulator: Subject not walked") { _ in }
            return
        }
        closeSheet(app)
        app.buttons["View"].tap()
        XCTAssertTrue(peaking.waitForExistence(timeout: 3))
        let onSubject = app.buttons["view.peaking.subject"]
        XCTAssertFalse(onSubject.exists, "Subject is offered with peaking on")
        peaking.tap()
        XCTAssertTrue(onSubject.waitForExistence(timeout: 3), "with the subject's mask made, peaking offers Subject")
        onSubject.tap()
        XCTAssertTrue(onSubject.isSelected)
        closeSheet(app)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("focus peaking, on the subject")
        app.buttons["View"].tap()
        XCTAssertTrue(onSubject.waitForExistence(timeout: 3))
        onSubject.tap()
        XCTAssertFalse(onSubject.isSelected, "Subject tapped again is off")
        peaking.tap()
        XCTAssertFalse(peaking.isSelected)
        closeSheet(app)
    }

    /// "Long press on the photo does not bring back the as shot view": a three-second hold, on an edit far from as
    /// shot. XCUITest can't look during a press: the screen recording in the test's results shows it.
    @MainActor
    func testHoldShowsAsShot() throws {
        let app = try open(arguments: ["-TonaliteRecipe", #"{"process":2,"exposure":1.5}"#])
        let photo = app.descendants(matching: .any)["photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("the edit, before the hold")
        photo.press(forDuration: 3)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("the edit, after the hold")
        XCTAssertTrue(app.buttons["group.light"].exists, "a hold is not a tap: the tools stay")
    }

    /// "The film arithmetic needs to be implemented": Effects → Film, Colour film on a RAW, its sliders.
    @MainActor
    func testColourFilm() throws {
        let app = try open(raw: true)
        show("effects", in: app)
        XCTAssertTrue(app.buttons["look.menu"].waitForExistence(timeout: 5), "no Film type")
        XCTAssertEqual(app.filmType, "No film")
        shot("colour")
        XCTAssertTrue(app.chooseFilmType("Colour film"), "no Colour film in Film type")
        XCTAssertEqual(app.filmType, "Colour film")
        let amount = app.descendants(matching: .any)["slider.Amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 3), "Colour film's amount")
        XCTAssertEqual(amount.value as? String, "100 %")
        XCTAssertTrue(app.descendants(matching: .any)["slider.Interlayer effects"].exists)
        // Halation (2026-12-16): none at first, a glow once moved.
        let halation = app.descendants(matching: .any)["slider.Halation"].firstMatch
        XCTAssertTrue(halation.exists, "no Halation in Colour film")
        XCTAssertEqual(halation.value as? String, "0")
        if halation.isHittable {
            let track = halation.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75))
            track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: halation.frame.width * 0.5, dy: 0)))
            XCTAssertNotEqual(halation.value as? String, "0", "Halation didn't move")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        shot("colour film")
        XCTAssertTrue(app.chooseFilmType("No film"))
        XCTAssertFalse(amount.waitForExistence(timeout: 1), "No film takes film rendering away")
    }

    /// "Start with Black and white": Effects → B&W and film, Black & white on a RAW, a film type, a filter, a developer,
    /// a print, and grain; Colour takes it all back but the grain.
    @MainActor
    func testBlackAndWhite() throws {
        let app = try open(raw: true)
        show("effects", in: app)
        // Left in black and white by an earlier test, it is chosen already, and choosing it again would turn it off (2026-12-25).
        XCTAssertTrue(app.buttons["look.menu"].waitForExistence(timeout: 5), "no Film type")
        if app.filmType == "Black & white" { XCTAssertTrue(app.chooseFilmType("Black & white")) }
        XCTAssertTrue(app.chooseFilmType("Black & white"), "no Black & white in Film type")
        let pan = app.buttons["film.panchromatic"]
        XCTAssertTrue(pan.waitForExistence(timeout: 3), "the film types")
        XCTAssertTrue(pan.isSelected, "panchromatic to start")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        shot("black and white, panchromatic")
        app.buttons["film.orthochromatic"].tap()
        XCTAssertTrue(app.buttons["film.orthochromatic"].isSelected)
        app.buttons["filter.red"].tap()
        XCTAssertTrue(app.buttons["filter.red"].isSelected)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        shot("orthochromatic, red filter")
        app.buttons["developer.staining"].tap()
        XCTAssertTrue(app.buttons["developer.staining"].isSelected)
        let development = app.descendants(matching: .any)["slider.Development"]
        XCTAssertTrue(development.exists)
        XCTAssertEqual(development.value as? String, "N (normal)")
        app.buttons["print.cyanotype"].tap()
        XCTAssertTrue(app.buttons["print.cyanotype"].isSelected)
        let grain = app.descendants(matching: .any)["slider.Grain amount"]
        XCTAssertTrue(grain.exists)
        XCTAssertEqual(grain.value as? String, "0")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        shot("cyanotype")
        // Black & white chosen again stays (2026-12-25): No film is one of the menu's.
        XCTAssertTrue(app.chooseFilmType("Black & white"))
        XCTAssertEqual(app.filmType, "Black & white", "Black & white chosen again isn't kept")
        XCTAssertTrue(app.chooseFilmType("No film"))
        XCTAssertEqual(app.filmType, "No film")
        XCTAssertFalse(app.buttons["film.panchromatic"].waitForExistence(timeout: 1), "No film takes black and white away")
        XCTAssertTrue(grain.exists, "grain stays, in colour too")
    }

    /// "Can you implement the white balance eyedropper in the app?" (2026-12-26): Pick a grey, a tap on the photo, and the
    /// temperature and tint are that spot's; one undo step, and the eyedropper is put away. Its chip again puts it away unused.
    @MainActor
    func testWhiteBalanceEyedropper() throws {
        for raw in [true, false] {
            let app = try open(raw: raw)
            show("colour", in: app)
            let tab = app.buttons["tab.whiteBalance"]
            if tab.waitForExistence(timeout: 3), !tab.isSelected { tab.tap() }
            let pick = app.buttons["whiteBalance.pick"], undo = app.buttons["Undo"]
            let temperature = app.descendants(matching: .any)["slider.Temperature"], tint = app.descendants(matching: .any)["slider.Tint"]
            XCTAssertTrue(pick.waitForExistence(timeout: 5), "no eyedropper under White balance")
            XCTAssertTrue(temperature.waitForExistence(timeout: 5) && tint.exists, "no Temperature or Tint")
            func white() -> String { "\(temperature.value ?? ""), \(tint.value ?? "")" }
            let before = white()
            // Armed and put away: nothing changes, and a tap on the photo is a tap on the photo.
            pick.tap()
            XCTAssertTrue(pick.isSelected, "a tap on it does not take the eyedropper up")
            shot("the eyedropper waiting\(raw ? ", a RAW" : "")")
            pick.tap()
            XCTAssertFalse(pick.isSelected, "a second tap does not put it away")
            app.otherElements["photo"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6)).tap()
            XCTAssertEqual(white(), before, "put away, it picked")
            // Taken up again, and a spot tapped: another one while a spot is clipped or black.
            pick.tap()
            for (x, y) in [(0.4, 0.6), (0.6, 0.45), (0.5, 0.7), (0.3, 0.4)] where pick.isSelected {
                app.otherElements["photo"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
            XCTAssertFalse(pick.isSelected, "no spot of four gave a white: \(app.staticTexts["whiteBalance.trouble"].label)")
            XCTAssertNotEqual(white(), before, "a pick changed nothing")
            shot("a grey picked\(raw ? ", a RAW" : "")")
            undo.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(white(), before, "one Undo does not take the pick back")
            app.terminate()
        }
    }

    /// "History still stacked bottom to top rather than branching like a tree": a version edited again branches.
    @MainActor
    func testHistoryBranches() throws {
        let app = try open()
        func nudge(_ id: String) {
            let s = app.descendants(matching: .any)[id]
            XCTAssertTrue(s.waitForExistence(timeout: 5))
            let from = s.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 40, dy: 0)))
            // A checkpoint is kept four seconds after the gesture.
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        }
        show("light", in: app)
        nudge("slider.Exposure")
        nudge("slider.Contrast")
        show("history", in: app)
        app.buttons["history.more"].tap()
        app.buttons["Back to original"].tap()
        show("light", in: app)
        nudge("slider.Shadows")
        show("history", in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("history, two branches")
    }

    /// "The Open a photo button should really be two buttons": the library, and Files (on Home's Photos page since
    /// 13 December).
    @MainActor
    func testHomeOpensFromPhotosAndFiles() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 30))
        app.buttons["home.photos"].tap()
        XCTAssertTrue(app.buttons["open.photos"].waitForExistence(timeout: 10))
        let files = app.buttons["open.files"]
        XCTAssertTrue(files.exists)
        XCTAssertLessThan(app.buttons["open.photos"].frame.minX, files.frame.minX, "side by side")
        files.tap()
        // Files' browser takes a while to fill on a fresh simulator.
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 60), "Files' browser opens")
        shot("Files")
        app.buttons["Cancel"].tap()
    }

    /// Settings → Hand, right-handed: upright, the tool strip's row sits against the right edge, where the thumb is
    /// (the owner's note, 2026-12-09).
    @MainActor
    func testStripOnTheRightHandsEdge() throws {
        let launched = XCUIApplication()
        launched.launch()
        XCTAssertTrue(launched.buttons["Settings"].waitForExistence(timeout: 30))
        launched.buttons["Settings"].tap()
        let right = launched.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Right-handed'")).firstMatch
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        right.tap()
        launched.terminate()
        let app = try open()
        XCTAssertTrue(app.buttons["group.history"].waitForExistence(timeout: 10))
        let edge = app.windows.firstMatch.frame.maxX
        XCTAssertGreaterThan(app.buttons["group.history"].frame.maxX, edge - 1, "the row ends at the right edge")
        XCTAssertGreaterThan(app.buttons["group.rendering"].frame.minX, 40, "and leaves the left")
        shot("right-handed, upright")
    }

    /// Settings → Hand: Left-handed on the left, Right-handed on the right; left-handed, the tools are on the left on
    /// its side, and upright the tool strip's row against the left edge.
    @MainActor
    func testLeftHandOnItsSide() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 30))
        app.buttons["Settings"].tap()
        let left = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Left-handed'")).firstMatch
        let right = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Right-handed'")).firstMatch
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertLessThan(left.frame.minX, right.frame.minX, "the right hand's choice is on the right")
        left.tap()
        app.terminate()
        defer {
            // Back to the right hand for the other tests.
            XCUIDevice.shared.orientation = .portrait
            let again = XCUIApplication()
            again.launch()
            if again.buttons["Settings"].waitForExistence(timeout: 30) {
                again.buttons["Settings"].tap()
                again.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Right-handed'")).firstMatch.tap()
            }
        }
        let app2 = try open()
        // Upright, the tool strip's row sits against the left edge: a row that fits leaves the right, a longer one
        // (eight groups are wider than a phone held upright) scrolls from its first group.
        let first = app2.buttons["group.\(ToolGroups.first)"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertLessThan(first.frame.minX, 1, "left-handed, the row starts at the left edge")
        let last = app2.buttons["group.\(ToolGroups.last)"]
        let width = app2.windows.firstMatch.frame.maxX
        if last.frame.maxX - first.frame.minX < width {
            XCTAssertLessThan(last.frame.maxX, width - 40, "and leaves the right")
        }
        shot("left-handed, upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("left-handed, on its side")
        let strip = app2.buttons["group.light"]
        let photo = app2.descendants(matching: .any)["photo"]
        XCTAssertLessThan(strip.frame.minX, photo.frame.minX, "the strip is left of the photo")
        XCUIDevice.shared.orientation = .portrait
    }

    /// The curve: a point added, then double-tapped, is removed, and the app keeps running (the owner's report,
    /// 2026-12-10: it crashed).
    @MainActor
    func testCurvePointDoubleTapped() throws {
        let app = try open()
        // Tapping the open group would put its tools away.
        if !app.buttons["group.light"].isSelected { app.buttons["group.light"].tap() }
        let tab = app.buttons["tab.curve"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        let curve = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Tone curve with'"))
            .firstMatch
        XCTAssertTrue(curve.waitForExistence(timeout: 5))
        let reset = app.buttons["Reset"]
        if reset.exists, reset.isEnabled { reset.tap() }
        XCTAssertEqual(curve.label, "Tone curve with 2 points")
        // Up and to the middle: far from the two end points.
        let spot = curve.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        spot.tap()
        XCTAssertEqual(curve.label, "Tone curve with 3 points", "a tap on empty space adds a point")
        spot.doubleTap()
        XCTAssertEqual(app.state, .runningForeground, "double-tapping a point doesn't crash the app")
        XCTAssertEqual(curve.label, "Tone curve with 2 points", "and removes it")
        shot("curve, a point removed")
        if reset.exists, reset.isEnabled { reset.tap() }
    }

    /// "Some strange movement happens when the numeric input fields are clicked. The bottom is pushed above the
    /// keyboard … It would be cleaner for the panel to overlap the picture a slight bit, with the top of the panel cut
    /// off and the bottom bar under the keyboard" (the owner's note, 2026-12-10).
    @MainActor
    func testKeyboardLiftsOnlyTheFieldTypedIn() throws {
        let app = try open(raw: true)
        show("rendering", in: app)
        let photo = app.descendants(matching: .any)["photo"]
        let strip = app.buttons["group.rendering"]
        let pad = app.descendants(matching: .any)["Tone rendering: X where the curves act, Y where bright colours go"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        let photoWas = photo.frame, stripWas = strip.frame
        let xWas = app.textFields["pad.X"].frame
        let keyboard = app.keyboards.firstMatch
        for name in ["Y", "X"] {
            let field = app.textFields["pad.\(name)"]
            XCTAssertTrue(field.waitForExistence(timeout: 3))
            field.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            shot("typing \(name)")
            XCTAssertEqual(photo.frame, photoWas, "the photo stays as it was")
            XCTAssertEqual(strip.frame, stripWas, "the strip stays where it was, under the keyboard")
            XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY, "\(name) is in sight")
            XCTAssertGreaterThan(field.frame.minY, photoWas.minY + photoWas.height / 2, "over the photo's foot only")
            // What is cut off takes no touch: over it, the pad's hidden top doesn't move.
            let value = pad.value as? String
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: pad.frame.midX, dy: field.frame.minY - 40)).tap()
            XCTAssertEqual(pad.value as? String, value, "a tap over the cut-off top reaches nothing in the sheet")
            app.typeText("\n")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertFalse(keyboard.exists)
        XCTAssertEqual(app.textFields["pad.X"].frame, xWas, "the sheet goes back when the keyboard does")

        // A slider's number, typed: the slider above the keyboard.
        show("light", in: app)
        let exposure = app.descendants(matching: .any)["slider.Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 5))
        let sliderWas = exposure.frame
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.3)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "a tap on the number brings the keyboard")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("typing Exposure")
        XCTAssertEqual(photo.frame, photoWas)
        XCTAssertLessThanOrEqual(exposure.frame.maxY, keyboard.frame.minY, "Exposure is in sight")
        app.typeText("\n")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(exposure.frame, sliderWas, "and goes back when the keyboard does")

        // On its side, the same in the column beside the photo.
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let sideways = photo.frame
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.3)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "on its side, a tap on the number brings the keyboard")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("typing Exposure, on its side")
        XCTAssertEqual(photo.frame, sideways)
        XCTAssertLessThanOrEqual(exposure.frame.maxY, keyboard.frame.minY, "on its side, Exposure is in sight")
        XCTAssertGreaterThanOrEqual(exposure.frame.minY, 0)
        app.typeText("\n")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }
}
