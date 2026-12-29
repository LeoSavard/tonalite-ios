// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The two cameras' screens (the owner, 2026-12-25): Back from the editor is the camera, as it was left; Mode is Single, HDR
// or Burst, and away with Three cameras; the way back is in one place in photo and in video, and each has the other's
// button; the row of the record button has one middle.
//   TONALITE_CRAWL_ONLY=CameraScreensCrawl dev/crawl

import XCTest

final class CameraScreensCrawl: XCTestCase {
    // A test that fails while the phone lies on its side leaves the next one an upright phone (a `defer` does not run then).
    override func setUp() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }
    override func tearDown() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }

    @MainActor
    func testBackFromTheEditorIsTheCameraAsItWasLeft() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"], mode = app.buttons["photo.series"], three = app.buttons["photo.threeCameras"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 15), "no shutter")
        // Three cameras: nothing else to choose. Off, Mode is there.
        if !three.isSelected { three.tap() }
        XCTAssertTrue(gone(mode), "Mode is offered beside Three cameras")
        app.buttons["photo.info"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["photo.explained"].firstMatch.waitForExistence(timeout: 3), "the glyph explains nothing")
        keep(app, "Three cameras, explained")
        app.buttons["photo.info"].tap()
        three.tap()
        XCTAssertTrue(mode.waitForExistence(timeout: 5), "no Mode")
        for (id, name) in [("photo.burst", "Burst"), ("photo.burst", "Burst"), ("photo.single", "Single"), ("photo.single", "Single")] {
            mode.tap()
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 3), "the menu has no \(name)")
            if name == "Burst" { keep(app, "Mode, open") }
            app.buttons[id].tap()
            XCTAssertEqual(mode.label, "Mode \(name)", "chosen, or chosen again, \(name) is not what stands")
        }
        app.buttons["photo.iso"].tap()
        app.buttons["photo.iso.400"].tap()
        app.buttons["photo.info"].tap()
        keep(app, "Single, explained")
        app.buttons["photo.info"].tap()
        // A tap on the picture brings the focus slider at the thumb's edge; moved, it stays, with Auto; let be, it goes.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)).tap()
        let slider = app.descendants(matching: .any)["focus.slider"].firstMatch, auto = app.buttons["focus.auto"], lock = app.buttons["focus.lock"]
        XCTAssertTrue(slider.waitForExistence(timeout: 3), "a tap brought no focus slider")
        XCTAssertGreaterThan(slider.frame.midX, app.frame.width * 0.8, "it is not at the edge")
        // Auto over it, Lock under it (the owner, 2026-12-28). Locked, it stays, through a tap on the picture too; Lock again lets go.
        XCTAssertTrue(auto.isSelected && !lock.isSelected, "the camera's own focus is not what is lit")
        XCTAssertLessThan(auto.frame.maxY, lock.frame.minY - 150, "Auto and Lock are not at the slider's two ends")
        keep(app, "the focus slider, on Auto")
        lock.tap()
        XCTAssertTrue(lock.isSelected && !auto.isSelected, "Lock is not lit")
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        XCTAssertTrue(slider.exists, "locked, it left")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).tap()
        XCTAssertTrue(lock.isSelected, "a tap on the picture unlocked the focus")
        keep(app, "the focus slider, locked")
        lock.tap()
        XCTAssertTrue(auto.isSelected && !lock.isSelected, "Lock again did not let go")
        let knob = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        knob.press(forDuration: 0.05, thenDragTo: knob.withOffset(CGVector(dx: 0, dy: 60)))
        XCTAssertTrue(lock.isSelected, "moved, the focus is not locked")
        XCTAssertTrue((slider.value as? String ?? "").hasSuffix("locked"), "\(slider.value ?? "")")
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        XCTAssertTrue(slider.exists, "moved by hand, it left")
        keep(app, "the focus slider")
        auto.tap()
        let until = Date().addingTimeInterval(8)
        while Date() < until, slider.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertFalse(slider.exists, "let be, it stays")
        app.buttons["camera.shutter"].tap()
        let last = app.buttons["photo.last"]
        XCTAssertTrue(last.waitForExistence(timeout: 30), "no photo came")
        last.tap()
        let back = app.buttons["Back to the camera"]
        XCTAssertTrue(back.waitForExistence(timeout: 30), "the editor does not go back to the camera")
        back.tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10), "Back is not the camera")
        XCTAssertEqual(app.buttons["photo.iso"].label, "ISO 400", "the ISO was forgotten")
        XCTAssertTrue(last.waitForExistence(timeout: 3), "the last photo was forgotten")
        keep(app, "photo mode, back from the editor")
        // Closed and opened again.
        app.buttons["camera.close"].tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 10), "closing the camera is not Home")
        camera.tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["photo.iso"].label, "ISO 400", "the ISO was forgotten once the camera was closed")
        app.buttons["photo.iso"].tap()
        app.buttons["photo.iso.auto"].tap()
        app.buttons["camera.close"].tap()
        // A photo opened from the library goes back there.
        app.buttons["home.photos"].tap()
        let shot = app.buttons.matching(identifier: "library.shot").firstMatch
        XCTAssertTrue(shot.waitForExistence(timeout: 15), "the library lists nothing")
        shot.tap()
        XCTAssertTrue(app.buttons["Back to Tonalité"].waitForExistence(timeout: 30), "a photo of the library goes back to the camera")
    }

    /// Held sideways, the picture lies down with the phone and is what the screen is for; the controls beside it, at the hand's
    /// edge, none off the screen (the owner, 2026-12-25: it was no larger than a stamp).
    @MainActor
    func testPhotoModeSideways() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.threeCameras", "NO", "-photo.series", ""]
        app.launch()
        let camera = app.buttons["camera.open"], shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        for (side, turn) in [("left", UIDeviceOrientation.landscapeLeft), ("right", .landscapeRight)] {
            XCUIDevice.shared.orientation = turn
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let screen = app.frame
            XCTAssertGreaterThan(screen.width, screen.height, "the phone did not turn")
            let picture = app.otherElements["photo.picture"].firstMatch.frame
            XCTAssertGreaterThan(picture.height, screen.height * 0.9, "the picture is \(picture.size) of \(screen.size)")
            XCTAssertGreaterThan(picture.width, picture.height * 1.3, "the picture stands upright in a screen that lies")
            for id in ["photo.panorama", "photo.threeCameras", "photo.depth", "photo.shutterSpeed", "photo.iso", "photo.look", "photo.scopes", "photo.series", "camera.shutter",
                       "camera.mode.video", "camera.close"] {
                let f = app.buttons[id].frame
                XCTAssertTrue(app.buttons[id].isHittable && screen.contains(f), "\(id) is not to be reached at \(f)")
                XCTAssertFalse(f.intersects(picture.insetBy(dx: 2, dy: 2)), "\(id) is over the picture")
            }
            // The lenses stand beside the shutter, on the picture's side of it: where the thumb that presses it is.
            for lens in ["ultraWide", "main", "telephoto"] {
                let b = app.buttons["photo.lens.\(lens)"], f = b.frame, s = shutter.frame
                XCTAssertTrue(b.isHittable && screen.contains(f), "\(lens) is not to be reached at \(f)")
                XCTAssertFalse(f.intersects(picture.insetBy(dx: 2, dy: 2)), "\(lens) is over the picture")
                XCTAssertLessThan(hypot(f.midX - s.midX, f.midY - s.midY), 130, "\(lens) is far from the shutter")
            }
            // Beside the edge with no island, no strip is left empty.
            if turn == .landscapeLeft {
                let edge = ["photo.scopes", "photo.series"].map { app.buttons[$0].frame.maxX }.max() ?? 0
                XCTAssertGreaterThan(edge, screen.width - 40, "an empty strip at the right")
            }
            keep(app, "photo mode, turned \(side)")
            // The focus slider, with Auto and Lock at its ends, stands within the picture's height.
            app.otherElements["photo.picture"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).tap()
            let auto = app.buttons["focus.auto"], lock = app.buttons["focus.lock"]
            XCTAssertTrue(auto.waitForExistence(timeout: 3), "a tap brought no focus slider")
            keep(app, "the focus slider, turned \(side)")
            for (name, button) in [("Auto", auto), ("Lock", lock)] {
                let f = button.frame
                XCTAssertTrue(picture.contains(f), "\(name) at \(f) does not fit the picture at \(picture)")
            }
            // Reached by a finger: Lock, then Auto.
            lock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(lock.isSelected, "Lock does not answer, turned \(side)")
            auto.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(auto.isSelected, "Auto does not answer, turned \(side)")
            XCTAssertTrue(auto.isHittable && lock.isHittable, "something lies over Auto or Lock, turned \(side)")
            XCTAssertTrue(auto.waitForNonExistence(timeout: 10), "on Auto, the slider stays")
        }
        app.buttons["photo.series"].tap()
        XCTAssertTrue(app.buttons["photo.hdr"].waitForExistence(timeout: 3) && app.buttons["photo.hdr"].isHittable, "Mode's menu is out of reach")
        keep(app, "photo mode sideways, Mode open")
        app.buttons["photo.single"].tap()
        app.buttons["photo.lens.telephoto"].tap()
        XCTAssertTrue(app.buttons["photo.lens.telephoto"].isSelected, "the lens by the shutter is not chosen")
        app.buttons["photo.lens.main"].tap()
        shutter.tap()
        XCTAssertTrue(app.buttons["photo.last"].waitForExistence(timeout: 30), "no photo came")
        keep(app, "photo mode sideways, a photo taken")
        app.buttons["photo.panorama"].tap()
        XCTAssertTrue(app.buttons["photo.panorama.options"].waitForExistence(timeout: 5), "no Options")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        for id in ["panorama.lens.main", "photo.panorama", "photo.panorama.options", "camera.shutter", "panorama.survey", "camera.close"] {
            XCTAssertTrue(app.buttons[id].isHittable && app.frame.contains(app.buttons[id].frame), "a panorama's \(id) is not to be reached")
        }
        keep(app, "a panorama sideways")
        app.buttons["photo.panorama.options"].tap()
        XCTAssertTrue(app.buttons["photo.panorama.hold"].waitForExistence(timeout: 3), "the options did not open")
        keep(app, "a panorama sideways, its options")
        app.buttons["photo.panorama.options"].tap()
        shutter.tap()
        XCTAssertTrue(app.buttons["panorama.done"].waitForExistence(timeout: 30), "no frame came")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "a panorama sideways, a frame taken")
        app.buttons["panorama.done"].tap()
        app.buttons["photo.panorama"].tap()
    }

    /// What a setting does is said over the picture once it is chosen and its menu closed, once since the app opened, and goes
    /// by itself (the owner, 2026-12-26); not at the menus' foot.
    @MainActor
    func testASettingIsExplainedOnceItIsChosen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteVideoScreen", "-photo.panorama", "NO", "-photo.threeCameras", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"], note = app.descendants(matching: .any)["camera.note"].firstMatch
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.press(forDuration: 1)
        XCTAssertTrue(app.buttons["camera.mode.video"].waitForExistence(timeout: 5), "the camera button's menu has no Video")
        app.buttons["camera.mode.video"].tap()
        func control(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch }
        func leaves() -> Bool {
            let until = Date().addingTimeInterval(15)
            while Date() < until, note.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
            return !note.exists
        }
        XCTAssertTrue(control("Shutter").waitForExistence(timeout: 15), "no Shutter in the video camera")
        // From Auto, whatever was left lit: an angle chosen where one was already is no choice. What Auto says goes first.
        control("Shutter").tap()
        XCTAssertTrue(app.buttons["Auto"].firstMatch.waitForExistence(timeout: 3), "the shutter's menu did not open")
        app.buttons["Auto"].firstMatch.tap()
        control("Shutter").tap()
        XCTAssertTrue(leaves(), "the explanation of Auto stays")
        // Looked at and closed: nothing said.
        control("Shutter").tap()
        XCTAssertTrue(app.buttons["Angle"].waitForExistence(timeout: 3), "the shutter's menu did not open")
        control("Shutter").tap()
        XCTAssertFalse(note.waitForExistence(timeout: 1.5), "a menu looked at says something")
        // Chosen: said once the menu is closed, not before, and gone by itself.
        control("Shutter").tap()
        app.buttons["Angle"].tap()
        XCTAssertFalse(note.exists, "said with the menu still open")
        keep(app, "the shutter's menu, an angle")
        control("Shutter").tap()
        XCTAssertTrue(note.waitForExistence(timeout: 2), "nothing says what an angle is")
        keep(app, "a setting explained, video")
        XCTAssertTrue(leaves(), "the explanation stays")
        // Again: known by now.
        control("Shutter").tap()
        app.buttons["Auto"].firstMatch.tap()
        control("Shutter").tap()
        control("Shutter").tap()
        app.buttons["Angle"].tap()
        control("Shutter").tap()
        XCTAssertFalse(note.waitForExistence(timeout: 1.5), "said a second time")
        control("Tools").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "the Tools menu")
        control("Tools").tap()
        // Photo mode's Mode, whose menu closes as one is chosen.
        app.buttons["camera.mode.photo"].tap()
        let mode = app.buttons["photo.series"]
        XCTAssertTrue(mode.waitForExistence(timeout: 15), "no Mode in photo mode")
        if mode.label != "Mode Single" { mode.tap(); app.buttons["photo.single"].tap() }
        mode.tap()
        keep(app, "Mode's menu")
        app.buttons["photo.burst"].tap()
        XCTAssertTrue(note.waitForExistence(timeout: 2), "nothing says what a burst is")
        keep(app, "a setting explained, photo")
        XCTAssertTrue(leaves(), "the explanation stays")
        mode.tap()
        app.buttons["photo.single"].tap()
    }

    /// Three cameras with Depth, merged: the merge has the Depth tool, as each of its photos does.
    @MainActor
    func testThreeCamerasMergedKeepTheirDepth() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"], three = app.buttons["photo.threeCameras"], depth = app.buttons["photo.depth"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 15), "no shutter")
        if !three.isSelected { three.tap() }
        if !depth.isSelected { depth.tap() }
        app.buttons["camera.shutter"].tap()
        let merge = app.buttons["photo.merge"], last = app.buttons["photo.last"]
        XCTAssertTrue(merge.waitForExistence(timeout: 30), "nothing to merge")
        merge.tap()
        let until = Date().addingTimeInterval(120)
        while Date() < until, last.label != "Open the merged photo" { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(last.label, "Open the merged photo", "the three did not merge")
        three.tap()
        last.tap()
        XCTAssertTrue(app.buttons["group.light"].waitForExistence(timeout: 60), "the merge did not open")
        let group = app.buttons["group.effects"]
        XCTAssertTrue(app.reachGroup(group), "Effects could not be scrolled into the strip")
        if !group.isSelected { group.tap() }
        app.buttons["tab.depth"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["slider.Lens blur amount"].waitForExistence(timeout: 20), "the merge has no depth to blur by")
        keep(app, "three cameras merged, Depth")
        app.buttons["Back to the camera"].tap()
    }

    @MainActor
    func testPhotoAndVideoAreOneButtonApartAndLinedUp() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // The mode is not among the arguments: it could not be changed then.
        app.launchArguments = ["-TonaliteVideoScreen"]
        app.launch()
        let camera = app.buttons["camera.open"], close = app.buttons["camera.close"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.press(forDuration: 1)
        XCTAssertTrue(app.buttons["camera.mode.photo"].waitForExistence(timeout: 5), "the camera button's menu has no Photo")
        app.buttons["camera.mode.photo"].tap()
        let shutter = app.buttons["camera.shutter"], video = app.buttons["camera.mode.video"], photo = app.buttons["camera.mode.photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        let place = close.frame, row = shutter.frame.midY
        XCTAssertEqual(video.frame.midY, row, accuracy: 1, "video's button is not level with the shutter")
        video.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "video has no way to photo mode")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "video mode")
        XCTAssertEqual(close.frame.midX, place.midX, accuracy: 1, "the way back moves")
        XCTAssertEqual(close.frame.midY, place.midY, accuracy: 1, "the way back moves")
        let record = app.buttons["Record"].frame
        XCTAssertEqual(record.midX, app.frame.midX, accuracy: 1, "the record button is not in the middle")
        XCTAssertEqual(record.midY, row, accuracy: 1, "the record button is not where the shutter is")
        for id in ["camera.light", "camera.monitor", "camera.mode.photo"] {
            XCTAssertEqual(app.buttons[id].frame.midY, record.midY, accuracy: 1, "\(id) is not level with the record button")
        }
        staysPut(app, "video mode, monitoring")
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertGreaterThan(app.buttons["Record"].frame.maxX, app.frame.width - 60, "an empty strip at the right")
        keep(app, "video mode, sideways")
        staysPut(app, "video mode, monitoring sideways")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        // Turned and back, the screen is in sight again (Capture's Turning.swift).
        XCTAssertTrue(app.buttons["Record"].isHittable, "turned back, the record button is not to be reached")
        // The lenses stand on the foot of the picture, as in photo mode; and the settings open whether or not the
        // camera started (the owner, 2026-12-27: a lens that failed could not be changed back).
        let picture = app.descendants(matching: .any)["camera.picture"].firstMatch.frame
        for lens in ["ultraWide", "main", "telephoto"] {
            let b = app.buttons["camera.lens.\(lens)"]
            XCTAssertTrue(b.exists && picture.contains(b.frame), "video has no \(lens) lens on the picture's foot")
        }
        // The lens is kept from one run to the next, whichever a run stopped half-way left lit.
        if !app.buttons["camera.lens.main"].isSelected {
            app.buttons["camera.lens.main"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
        }
        XCTAssertTrue(app.buttons["camera.lens.main"].isSelected, "the main lens is not the one lit")
        // A touch where the lens is chooses it: the camera opens again with it (and here, with no camera, fails again).
        app.buttons["camera.lens.telephoto"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let lit = NSPredicate(format: "selected == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: lit, object: app.buttons["camera.lens.telephoto"])], timeout: 10),
                       .completed, "a touch on the telephoto's button did not choose it")
        keep(app, "video mode, the telephoto chosen")
        // The front lens, whose frames stand where the others' lie: its picture has the same place on the screen, upright, and so
        // has the main lens's after it (the owner's phone, 2026-12-29: chosen with the camera open, it lay on its side).
        let shown = app.descendants(matching: .any)["camera.picture"].firstMatch
        for lens in ["front", "main"] {
            app.buttons["camera.lens.\(lens)"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: lit, object: app.buttons["camera.lens.\(lens)"])], timeout: 10),
                           .completed, "a touch on the \(lens) lens's button did not choose it")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            keep(app, "video mode, the \(lens) lens chosen")
            // Turned as its frames need, and the front one as a mirror shows it.
            XCTAssertEqual(shown.value as? String, lens == "front" ? "turned 0, mirrored" : "turned 90", "\(lens): how the picture is laid")
            XCTAssertEqual(shown.frame.height, picture.height, accuracy: 3, "\(lens): the picture is \(shown.frame.size), not \(picture.size)")
            XCTAssertEqual(shown.frame.width, picture.width, accuracy: 3, "\(lens): the picture is \(shown.frame.size), not \(picture.size)")
        }
        XCTAssertTrue(app.buttons["Settings"].firstMatch.isEnabled, "the camera's settings cannot be opened")
        photo.tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "photo mode did not come")
        app.buttons["photo.panorama"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "a panorama")
        app.buttons["photo.panorama"].tap()
    }

    /// Held sideways, the sound's level stands at the end of the screen opposite the controls (the owner, 2026-12-28), for either hand
    /// and whichever way the phone is turned: beside the Dynamic Island where that end is the phone's top, clear of it, and nearer
    /// the edge where it is the phone's foot; over nothing, and the picture as large as it can be.
    @MainActor
    func testTheLevelStandsOppositeTheControls() throws {
        continueAfterFailure = false
        for hand in ["right", "left"] {
            let app = XCUIApplication()
            app.launchArguments = ["-TonaliteVideoScreen", "-camera.mode", "video", "-handedness", hand]
            app.launch()
            let camera = app.buttons["camera.open"], close = app.buttons["camera.close"]
            XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
            camera.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 15), "the camera did not open")
            // Turned to the left, the phone's top is at the screen's left. Back to the first: turned right over, the screen keeps its size.
            for turn in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .landscapeLeft] {
                XCUIDevice.shared.orientation = turn
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                let name = "\(hand) hand, turned \(turn == .landscapeLeft ? "left" : "right")"
                keep(app, "the sound's level, \(name)")
                let level = app.descendants(matching: .any)["camera.level"].firstMatch
                XCTAssertTrue(level.exists, "\(name): no sound level")
                let bars = level.frame, screen = app.frame, picture = app.descendants(matching: .any)["camera.picture"].firstMatch.frame
                let grid = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shutter,'")).firstMatch.frame
                XCTAssertEqual(grid.midX > screen.midX, hand == "right", "\(name): the controls are not at the hand's side")
                XCTAssertEqual(bars.midX < screen.midX, hand == "right", "\(name): it is at the controls' end, \(bars)")
                let inwards = hand == "right" ? bars.minX : screen.maxX - bars.maxX
                if (turn == .landscapeLeft) == (hand == "right") {
                    XCTAssertTrue((52...60).contains(inwards), "\(name): it is not just beside the island, \(inwards) in")
                } else {
                    XCTAssertTrue((24...36).contains(inwards), "\(name): it is not at the phone's foot, \(inwards) in")
                }
                XCTAssertEqual(bars.midY, screen.midY, accuracy: 12, "\(name): it is not half-way up")
                for (what, other) in [("the picture", picture), ("the way back", close.frame), ("the settings", grid)] {
                    XCTAssertFalse(bars.intersects(other), "\(name): it is over \(what), \(bars) on \(other)")
                }
                XCTAssertGreaterThan(picture.height, screen.height * 0.95, "\(name): the picture is \(picture.size)")
            }
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
    }

    /// Held sideways, then turned right over to the other side, the video picture is upright each time, with a back lens and with the
    /// front one (the owner's phone, 2026-12-29: the front picture was upside down on one of the two sides). The screen keeps its
    /// size from one side to the other, so nothing but the turn itself says that the picture must be laid again.
    @MainActor
    func testThePictureIsUprightOnBothSides() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteVideoScreen", "-camera.mode", "video", "-handedness", "right"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        XCTAssertTrue(app.buttons["camera.close"].waitForExistence(timeout: 15), "the camera did not open")
        let shown = app.descendants(matching: .any)["camera.picture"].firstMatch
        let lit = NSPredicate(format: "selected == true")
        // The main lens last: it is kept from one run to the next.
        for (lens, left, right, up) in [("front", "turned 90, mirrored", "turned 270, mirrored", "turned 0, mirrored"),
                                        ("main", "turned 0", "turned 180", "turned 90")] {
            app.buttons["camera.lens.\(lens)"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: lit, object: app.buttons["camera.lens.\(lens)"])], timeout: 10),
                           .completed, "a touch on the \(lens) lens's button did not choose it")
            for (side, name, laid) in [(UIDeviceOrientation.landscapeLeft, "left", left), (.landscapeRight, "right", right),
                                       (.landscapeLeft, "left again", left), (.portrait, "upright", up)] {
                XCUIDevice.shared.orientation = side
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                keep(app, "video, the \(lens) lens, turned \(name)")
                XCTAssertEqual(shown.value as? String, laid, "\(lens), turned \(name): how the picture is laid")
            }
        }
    }

    /// Monitoring on, then off: the settings' grid goes and a waveform is in its place, and nothing else moves by a point (the
    /// owner, 2026-12-26: "the ui swaps sides in monitoring, and the view also becomes smaller. I would like the ui to stay
    /// put").
    @MainActor private func staysPut(_ app: XCUIApplication, _ name: String) {
        let grid = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shutter,'")).firstMatch
        let wave = app.descendants(matching: .any)["camera.monitor.waveform"].firstMatch
        let still = [app.descendants(matching: .any)["camera.picture"].firstMatch, app.buttons["Record"], app.buttons["camera.light"],
                     app.buttons["camera.monitor"], app.buttons["camera.mode.photo"], app.buttons["camera.close"]]
        XCTAssertTrue(grid.exists, "\(name): no settings to begin with")
        let first = grid.frame
        let before = still.map(\.frame)
        app.buttons["camera.monitor"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, name)
        XCTAssertEqual(still.map(\.frame), before, "\(name): something moved")
        XCTAssertFalse(grid.exists, "\(name): the settings are still there")
        XCTAssertTrue(wave.exists, "\(name): no waveform")
        // A chip takes a touch 4 points around it, which its frame here has.
        XCTAssertEqual(wave.frame.minX, first.minX, accuracy: 5, "\(name): the waveform is not where the settings were: \(wave.frame)")
        XCTAssertEqual(wave.frame.minY, first.minY, accuracy: 5, "\(name): the waveform is not where the settings were: \(wave.frame)")
        app.buttons["camera.monitor"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(grid.exists && !wave.exists, "\(name): the settings did not come back")
    }

    @MainActor private func gone(_ e: XCUIElement) -> Bool {
        let until = Date().addingTimeInterval(3)
        while Date() < until { if !e.exists { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return !e.exists
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
