// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The library of the camera's shots on the Photos page (ShotLibrary.swift): a burst taken on the stand-in camera merges
// behind it, the shutter offered again before the merge has ended; the library then lists it, and opens it. On a library and a drive of its
// own: looked for, filtered, several chosen and moved to the drive, which is pulled out and put back with one of them gone
// (ShotLibraryView.swift); and the dark screen of the merges that waited for the camera (MergingScreen.swift).
//   TONALITE_CRAWL_ONLY=LibraryCrawl dev/crawl

import XCTest

final class LibraryCrawl: XCTestCase {
    @MainActor
    func testABurstMergesBehindTheCameraAndIsInTheLibrary() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.series", "burst", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        shutter.tap()
        let last = app.buttons["photo.last"]
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no burst came")
        XCTAssertTrue(shutter.isEnabled, "the shutter waits for the merge")
        XCTAssertNotEqual(last.label, "Open the merged photo", "merged before the shutter came back")
        keep(app, "the camera, the burst merging behind it")
        app.buttons["camera.close"].tap()
        let photos = app.buttons["home.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 10), "no Photos on Home")
        photos.tap()
        let shots = app.buttons.matching(identifier: "library.shot")
        XCTAssertTrue(shots.firstMatch.waitForExistence(timeout: 15), "the library lists nothing")
        keep(app, "the library")
        XCTAssertTrue(shots.firstMatch.label.contains("Burst"), "the newest is “\(shots.firstMatch.label)”")
        // Deleted once it is merged, after the question; the others stay.
        let bin = app.buttons["library.delete"].firstMatch
        XCTAssertTrue(bin.waitForExistence(timeout: 60), "no Delete")
        let before = shots.firstMatch.label
        try openAndBack(app, shots.firstMatch)
        XCTAssertTrue(bin.waitForExistence(timeout: 60), "no Delete after the editor")
        // The newest has its bin once it is merged: until then the first bin is another's.
        let merged = Date().addingTimeInterval(90)
        while Date() < merged, app.staticTexts["Merging"].exists || app.staticTexts["Waiting"].exists { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        let header = app.staticTexts["library.header"], held = Int(header.value as? String ?? "") ?? -1
        XCTAssertGreaterThan(held, 0, "the library does not say how many it holds")
        bin.tap()
        let sure = app.buttons["Delete"].firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 5), "deleted without a question")
        keep(app, "the question before a deletion")
        sure.tap()
        // One fewer: two bursts of one minute read alike.
        let gone = Date().addingTimeInterval(15)
        while Date() < gone, header.value as? String != "\(held - 1)" { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertEqual(header.value as? String, "\(held - 1)", "“\(before)” was not deleted")
    }

    /// The app on a library of its own, and on a drive where one is given, with photo mode set.
    @MainActor private func launch(_ library: URL, drive: URL? = nil, _ more: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteLibrary", library.path, "-camera.mode", "photo", "-photo.panorama", "NO"] + (drive.map { ["-TonaliteDrive", $0.path] } ?? []) + more
        app.launch()
        return app
    }

    @MainActor private func wait(_ seconds: Double, _ what: String, _ app: XCUIApplication, _ ok: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !ok() { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertTrue(ok(), "\(what)\n\(app.debugDescription)")
    }

    @MainActor private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) out of reach\n\(app.debugDescription)")
    }

    /// The owner, 2027-01-02: "it's getting difficult to find a specific image […] the drive icon turning yellow when the disk is absent and
    /// red if the disk is present but the file is not on it".
    @MainActor
    func testItIsSearchedChosenFromAndKeptWithoutItsDrive() throws {
        continueAfterFailure = false
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
        let library = top.appendingPathComponent("phone"), drive = top.appendingPathComponent("drive"), pulled = top.appendingPathComponent("drive-pulled")
        defer { try? FileManager.default.removeItem(at: top) }
        let app = launch(library, drive: nil, ["-photo.series", "", "-photo.lens", "main"])
        app.buttons["camera.open"].firstMatch.tap()
        let shutter = app.buttons["camera.shutter"], last = app.buttons["photo.last"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        shutter.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no photo came")
        app.terminate()
        app.launchArguments = app.launchArguments.map { $0 == "" ? "burst" : $0 } + ["-TonaliteDrive", drive.path]
        app.launch()
        app.buttons["camera.open"].firstMatch.tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        shutter.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no burst came")
        app.buttons["camera.close"].tap()
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 10))
        app.buttons["home.photos"].tap()
        // The drive there, the burst went to it: one on each.
        let header = app.staticTexts["library.header"], shots = app.buttons.matching(identifier: "library.shot")
        func held() -> String { header.value as? String ?? "" }
        wait(20, "the library doesn't hold both", app) { held() == "2" }
        wait(60, "the burst isn't merged", app) { !app.staticTexts["Merging"].exists && !app.staticTexts["Waiting"].exists && !app.staticTexts["Not merged yet"].exists }
        func places(_ s: String) -> Int { shots.allElementsBoundByIndex.count { $0.label.contains(s) } }
        XCTAssertEqual(places("On this iPhone"), 1)
        XCTAssertEqual(places("On drive"), 1, "\(shots.allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(app.staticTexts["library.month"].exists, "no month over the photos")
        // Words, then a filter.
        let search = app.textFields["library.search"]
        reach(search, in: app)
        search.tap()
        search.typeText("burst")
        wait(5, "the search finds more than the burst", app) { held() == "1" }
        XCTAssertTrue(shots.firstMatch.label.contains("Burst"), shots.firstMatch.label)
        keep(app, "the library, searched")
        app.buttons["library.search.clear"].tap()
        wait(5, "the search isn't cleared", app) { held() == "2" }
        app.swipeUp(velocity: .slow)
        let filter = app.buttons["library.filter"]
        reach(filter, in: app)
        filter.tap()
        let single = app.buttons["library.kind.photo"]
        reach(single, in: app)
        keep(app, "the library's filters")
        single.tap()
        wait(5, "the filter leaves more than the one", app) { held() == "1" }
        reach(app.buttons["library.clear"], in: app)
        app.buttons["library.clear"].tap()
        wait(5, "the filter isn't cleared", app) { held() == "2" }
        filter.tap()
        // All chosen, and the phone's one moved to the drive.
        let select = app.buttons["library.select"]
        reach(select, in: app)
        select.tap()
        XCTAssertTrue(app.buttons["library.selected.all"].waitForExistence(timeout: 5), "nothing to do with those chosen")
        app.buttons["library.selected.all"].tap()
        wait(5, "not all are chosen", app) { app.staticTexts["library.selected"].label == "2 selected" }
        keep(app, "the library, two chosen")
        app.buttons["library.selected.toDrive"].tap()
        wait(60, "the photo isn't moved to the drive", app) { places("On drive") == 2 }
        // Pulled out: still there, in yellow, with its picture; put back without one of them: that one in red.
        try FileManager.default.moveItem(at: drive, to: pulled)
        wait(20, "the library doesn't see the drive is gone", app) { places("isn’t plugged in") == 2 }
        keep(app, "the library, its drive pulled out")
        shots.firstMatch.tap()
        XCTAssertTrue(app.images["library.kept"].waitForExistence(timeout: 10), "no picture without the drive\n\(app.debugDescription)")
        keep(app, "a photo whose drive is out")
        app.buttons["library.kept.back"].tap()
        let gone = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: pulled.appendingPathComponent("Shots").path).first { $0.hasPrefix("burst") }
            ?? FileManager.default.contentsOfDirectory(atPath: pulled.appendingPathComponent("Shots").path).first)
        try FileManager.default.removeItem(at: pulled.appendingPathComponent("Shots").appendingPathComponent(gone))
        try FileManager.default.moveItem(at: pulled, to: drive)
        wait(20, "the library doesn't see the drive is back", app) { places("any more") == 1 && places("plugged") == 0 }
        keep(app, "the library, a photo gone from the drive")
        shots.matching(NSPredicate(format: "label CONTAINS 'any more'")).firstMatch.tap()
        let forget = app.buttons["library.kept.forget"]
        XCTAssertTrue(forget.waitForExistence(timeout: 10), "no way to let go of it")
        forget.tap()
        wait(10, "it stays in the library", app) { held() == "1" }
        // Chosen and deleted.
        reach(select, in: app)
        select.tap()
        app.buttons["library.selected.all"].tap()
        app.buttons["library.selected.delete"].tap()
        let sure = app.buttons["Delete 1"].firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 5), "deleted without a question")
        sure.tap()
        wait(10, "it isn't deleted", app) { app.staticTexts["What you take with Tonalité’s camera shows here."].exists }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drive.appendingPathComponent("Shots").path), [])
    }

    /// Merges that wait for the camera to be closed, then the dark screen they are watched on (the owner, 2027-01-02: "make the icon a
    /// phone display with a black screen and a progress bar").
    @MainActor
    func testTheDarkScreenOfTheMerges() throws {
        continueAfterFailure = false
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: top) }
        let app = launch(top, ["-photo.series", "burst", "-camera.mergesWhileOpen", "NO"])
        app.buttons["camera.open"].firstMatch.tap()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        for k in 1...4 {
            wait(30, "the shutter isn't ready", app) { shutter.isEnabled }
            shutter.tap()
            wait(60, "burst \(k) isn't written", app) { ((try? FileManager.default.contentsOfDirectory(atPath: top.appendingPathComponent("Shots").path)) ?? []).count == k && shutter.isEnabled }
        }
        app.buttons["camera.close"].tap()
        let dark = app.buttons["merging.dark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 10), "no way to the dark screen\n\(app.debugDescription)")
        keep(app, "Home, photos merging")
        dark.tap()
        let ended = app.staticTexts["merging.ended"]
        XCTAssertTrue(app.descendants(matching: .any)["working.progress"].firstMatch.waitForExistence(timeout: 5) || ended.exists, "the dark screen shows nothing")
        keep(app, "the dark screen")
        XCTAssertTrue(ended.waitForExistence(timeout: 180), "they never end\n\(app.debugDescription)")
        XCTAssertEqual(ended.label, "4 photos merged.")
        app.buttons["merging.back"].tap()
        XCTAssertTrue(app.buttons["home.photos"].waitForExistence(timeout: 5))
        XCTAssertFalse(dark.exists, "the button stays once nothing merges")
    }

    /// The camera left while its burst merges, and opened again: the shot it remembers is said to be merged once it is, and is
    /// not offered for a second merge (the owner's phone, 2026-12-30: one shot merged twice).
    @MainActor
    func testTheNextCameraKnowsTheLastOnesShotIsMerged() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.series", "burst", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let shutter = app.buttons["camera.shutter"], last = app.buttons["photo.last"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        shutter.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no burst came")
        app.buttons["camera.close"].tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 10), "no camera button after it closed")
        camera.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 15), "the last shot is forgotten")
        // Seen by the next camera before it is merged, or this shows nothing.
        XCTAssertNotEqual(last.label, "Open the merged photo", "merged before the camera was open again")
        let end = Date().addingTimeInterval(120)
        while Date() < end, last.label != "Open the merged photo" { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(last.label, "Open the merged photo", "the next camera does not know that it is merged")
        XCTAssertFalse(app.buttons["photo.merge"].exists, "a merged shot is offered for a merge")
        app.buttons["camera.close"].tap()
    }

    /// The app left while a burst merges, and opened again a while later: the merge is not lost, nor said to have failed
    /// (Stitch's MergeLeave.swift; the owner, 2026-12-31: "fix the merges").
    @MainActor
    func testAMergeGoesOnAfterTheAppWasAway() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.series", "burst", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let shutter = app.buttons["camera.shutter"], last = app.buttons["photo.last"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        shutter.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no burst came")
        XCTAssertNotEqual(last.label, "Open the merged photo", "merged before the app was left: this shows nothing")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended, "the app is still there")
        RunLoop.current.run(until: Date().addingTimeInterval(12))
        app.activate()
        XCTAssertTrue(last.waitForExistence(timeout: 20), "the last shot is forgotten")
        let end = Date().addingTimeInterval(120)
        while Date() < end, last.label != "Open the merged photo" { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(last.label, "Open the merged photo", "the merge did not go on once the app was back")
        app.buttons["camera.close"].tap()
    }

    /// A photo brightened in the editor is brighter in the library, now and after the app is started again (ShotPreviews.swift;
    /// the owner, 2026-12-31: previews saved "at the time of closing the editor").
    @MainActor
    func testTheLibraryShowsThePhotoAsItIsEdited() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.series", "", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 15), "no shutter")
        app.buttons["camera.shutter"].tap()
        XCTAssertTrue(app.buttons["photo.last"].waitForExistence(timeout: 60), "no photo came")
        app.buttons["camera.close"].tap()
        let photos = app.buttons["home.photos"], shot = app.buttons.matching(identifier: "library.shot").firstMatch
        /// The newest tile's picture, once it is there: how light it is, 0 to 1.
        func light(_ name: String) throws -> Double {
            XCTAssertTrue(shot.waitForExistence(timeout: 15), "the library lists nothing")
            for _ in 0..<4 where !shot.isHittable { app.swipeUp(velocity: .slow) }
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let picture = try XCTUnwrap(shot.screenshot().image.cgImage)
            let kept = XCTAttachment(screenshot: shot.screenshot())
            (kept.name, kept.lifetime) = (name, .keepAlways)
            add(kept)
            // Its middle, over the words: one pixel of all of it.
            let part = try XCTUnwrap(picture.cropping(to: CGRect(x: picture.width / 5, y: picture.height / 8, width: picture.width * 3 / 5, height: picture.height * 3 / 8)))
            var pixel = [UInt8](repeating: 0, count: 4)
            let one = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            one.interpolationQuality = .medium
            one.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255
        }
        XCTAssertTrue(photos.waitForExistence(timeout: 10), "no Photos on Home")
        photos.tap()
        let before = try light("the tile, as taken")
        shot.tap()
        let group = app.buttons["group.light"]
        XCTAssertTrue(group.waitForExistence(timeout: 60), "it did not open in the editor")
        XCTAssertTrue(app.reachGroup(group))
        if !group.isSelected { group.tap() }
        let exposure = app.descendants(matching: .any)["slider.Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "no Exposure")
        let from = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: exposure.frame.width * 0.25, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        app.buttons["Back to Tonalité"].tap()
        let after = try light("the tile, brightened")
        XCTAssertGreaterThan(after, before + 0.05, "the library shows it as it was taken")
        // Kept: the app started again reads the same.
        app.terminate()
        app.launch()
        XCTAssertTrue(photos.waitForExistence(timeout: 20))
        photos.tap()
        XCTAssertEqual(try light("the tile, the app started again"), after, accuracy: 0.02, "the edited preview is lost")
    }

    /// A photo by each lens (the owner, 2026-12-24): the library says which took it; the telephoto keeps Depth,
    /// the ultra wide puts it out, and Depth lit again brings the main lens back.
    @MainActor
    func testAPhotoIsTakenWithTheLensChosen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let tele = app.buttons["photo.lens.telephoto"], main = app.buttons["photo.lens.main"], depth = app.buttons["photo.depth"]
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 15), "no shutter")
        // Whatever an earlier run left lit.
        if app.buttons["photo.threeCameras"].isSelected { app.buttons["photo.threeCameras"].tap() }
        let mode = app.buttons["photo.series"]
        if mode.waitForExistence(timeout: 3), mode.label != "Mode Single" {
            mode.tap()
            app.buttons["photo.single"].tap()
        }
        XCTAssertTrue(tele.waitForExistence(timeout: 5), "no lenses on the picture")
        XCTAssertTrue(main.isSelected, "the camera does not open on the main lens")
        if !depth.isSelected { depth.tap() }
        tele.tap()
        XCTAssertTrue(tele.isSelected && !main.isSelected && depth.isSelected, "the telephoto chosen: lit \(tele.isSelected), depth \(depth.isSelected)")
        keep(app, "the telephoto chosen")
        app.buttons["camera.shutter"].tap()
        XCTAssertTrue(app.buttons["photo.last"].waitForExistence(timeout: 30), "no photo came")
        // The LiDAR sees too little of the ultra wide's picture: Depth is out with it, and lit brings the main lens back.
        app.buttons["photo.lens.ultraWide"].tap()
        XCTAssertTrue(!depth.isSelected, "Depth is lit with the ultra wide")
        depth.tap()
        XCTAssertTrue(main.isSelected && depth.isSelected, "Depth did not bring the main lens back")
        app.buttons["camera.close"].tap()
        app.buttons["home.photos"].tap()
        let shot = app.buttons.matching(identifier: "library.shot").firstMatch
        XCTAssertTrue(shot.waitForExistence(timeout: 15), "the library lists nothing")
        XCTAssertTrue(shot.label.contains("telephoto"), "the newest is “\(shot.label)”")
    }

    /// A burst by the telephoto: the lens chosen keeps the burst, and its merge is in the library.
    @MainActor
    func testABurstIsTakenWithTheLensChosen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "NO"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let series = app.buttons["photo.series"], tele = app.buttons["photo.lens.telephoto"]
        XCTAssertTrue(series.waitForExistence(timeout: 15), "no series chip")
        series.tap()
        let burst = app.buttons["photo.burst"]
        XCTAssertTrue(burst.waitForExistence(timeout: 5), "no Burst")
        if burst.isSelected { series.tap() } else { burst.tap() }
        tele.tap()
        XCTAssertTrue(tele.isSelected && series.isSelected, "the telephoto lit \(tele.isSelected), the burst \(series.isSelected)")
        app.buttons["camera.shutter"].tap()
        let last = app.buttons["photo.last"]
        XCTAssertTrue(last.waitForExistence(timeout: 60), "no burst came")
        let end = Date().addingTimeInterval(120)
        while Date() < end, last.label != "Open the merged photo" { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(last.label, "Open the merged photo", "the burst did not merge")
        // As it was, for the next.
        series.tap()
        if app.buttons["photo.single"].waitForExistence(timeout: 5) { app.buttons["photo.single"].tap() }
        app.buttons["camera.close"].tap()
    }

    @MainActor
    private func openAndBack(_ app: XCUIApplication, _ shot: XCUIElement) throws {
        shot.tap()
        XCTAssertTrue(app.buttons["Back to Tonalité"].waitForExistence(timeout: 30), "it did not open in the editor")
        app.buttons["Back to Tonalité"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "library.shot").firstMatch.waitForExistence(timeout: 20), "not back on the library")
    }

    /// A panorama of the stand-in camera merged as a sphere from the camera's menu, then again as a cylinder from the
    /// library's (ProjectionMenu.swift): the tile says which it shows, and offers the first to open.
    @MainActor
    func testAPanoramaIsMergedAsTheProjectionAskedForAndAgainAsAnother() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "YES"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let status = app.staticTexts["panorama.status"], shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        for n in 1...2 {
            shutter.tap()
            let came = expectation(for: NSPredicate(format: "label BEGINSWITH %@", "\(n) frame"), evaluatedWith: status)
            wait(for: [came], timeout: 30)
        }
        app.buttons["panorama.done"].tap()
        let mergeAs = app.buttons["photo.merge.as"]
        XCTAssertTrue(mergeAs.waitForExistence(timeout: 30), "the camera offers no projection")
        mergeAs.tap()
        let sphere = app.buttons["merge.as.sphere"]
        XCTAssertTrue(sphere.waitForExistence(timeout: 5), "no sphere in the menu")
        XCTAssertTrue(app.buttons["merge.as.automatic"].exists, "no Automatic in the menu")
        keep(app, "the camera's projections")
        sphere.tap()
        XCTAssertTrue(app.buttons["working.edit"].waitForExistence(timeout: 120), "no merge within 120 s")
        app.terminate()
        app.launchArguments = []
        app.launch()
        let photos = app.buttons["home.photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 20), "no Photos on Home")
        photos.tap()
        let shot = app.buttons.matching(identifier: "library.shot").firstMatch
        XCTAssertTrue(shot.waitForExistence(timeout: 15), "the library lists nothing")
        XCTAssertTrue(shot.label.contains("sphere"), "the newest is “\(shot.label)”")
        let again = app.buttons.matching(identifier: "library.merge.again").firstMatch
        for _ in 0..<3 where !(again.exists && again.isHittable) { app.swipeUp() }
        again.tap()
        let cylinder = app.buttons["merge.as.cylinder"]
        XCTAssertTrue(cylinder.waitForExistence(timeout: 5), "no cylinder to merge it again as")
        XCTAssertFalse(app.buttons["merge.as.sphere"].exists, "it is a sphere already")
        keep(app, "the library's projections")
        cylinder.tap()
        let drawn = expectation(for: NSPredicate(format: "label CONTAINS %@", "cylinder"), evaluatedWith: shot)
        wait(for: [drawn], timeout: 120)
        again.tap()
        XCTAssertTrue(app.buttons["library.open.sphere"].waitForExistence(timeout: 5), "the first merge is not offered")
        keep(app, "merged twice")
    }

    /// A panorama merged as a sphere, opened in the editor and looked around in; a frame placed in the view, sized by a
    /// corner and moved, then the result, and Reset, which gives the whole picture back (FrameOverlay.swift).
    @MainActor
    func testAPanoramaIsLookedAroundInAndCroppedWithAFrameInTheView() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-camera.mode", "photo", "-photo.panorama", "YES"]
        app.launch()
        let camera = app.buttons["camera.open"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20), "no camera button")
        camera.tap()
        let status = app.staticTexts["panorama.status"], shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "no shutter")
        for n in 1...3 {
            shutter.tap()
            let came = expectation(for: NSPredicate(format: "label BEGINSWITH %@", "\(n) frame"), evaluatedWith: status)
            wait(for: [came], timeout: 30)
        }
        app.buttons["panorama.done"].tap()
        let mergeAs = app.buttons["photo.merge.as"]
        XCTAssertTrue(mergeAs.waitForExistence(timeout: 30), "the camera offers no projection")
        mergeAs.tap()
        let sphere = app.buttons["merge.as.sphere"]
        XCTAssertTrue(sphere.waitForExistence(timeout: 5), "no sphere in the menu")
        sphere.tap()
        let edit = app.buttons["working.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 120), "no merge within 120 s")
        edit.tap()
        let look = app.buttons["photo.look"]
        XCTAssertTrue(look.waitForExistence(timeout: 60), "the editor doesn't offer to look around")
        look.tap()
        let photo = app.descendants(matching: .any)["photo"].firstMatch
        let before = photo.value as? String ?? ""
        XCTAssertTrue(before.hasPrefix("Looking"), "it says “\(before)”")
        photo.swipeLeft()
        XCTAssertNotEqual(photo.value as? String, before, "a drag turned nothing")
        keep(app, "looking around")
        app.buttons["group.crop"].tap()
        let place = app.buttons["frame.place"]
        XCTAssertTrue(place.waitForExistence(timeout: 5), "no frame to place")
        XCTAssertFalse(app.descendants(matching: .any)["frame.grip.move"].exists, "a frame nobody placed")
        place.tap()
        let corner = app.descendants(matching: .any)["frame.grip.se"].firstMatch
        XCTAssertTrue(corner.waitForExistence(timeout: 5), "the frame has no corners")
        keep(app, "a frame in the view")
        let was = corner.frame
        corner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: corner.coordinate(withNormalizedOffset: CGVector(dx: -0.5, dy: -0.5)))
        XCTAssertLessThan(corner.frame.midX, was.midX - 10, "the corner stayed")
        keep(app, "the frame made smaller")
        for shape in ["flat", "curved"] {
            let chip = app.buttons["frame.shape.\(shape)"]
            for _ in 0..<3 where !chip.isHittable { app.swipeUp() }
            chip.tap()
            XCTAssertTrue(chip.isSelected, "the frame is not \(shape)")
            keep(app, "the frame \(shape)")
        }
        let result = app.buttons["frame.result"]
        for _ in 0..<3 where !result.isHittable { app.swipeDown() }
        result.tap()
        XCTAssertTrue(app.buttons["crop.look"].waitForExistence(timeout: 5), "the result is not shown")
        keep(app, "what the frame keeps")
        let reset = app.buttons["crop.reset"]
        XCTAssertTrue(reset.isEnabled, "nothing to reset")
        reset.tap()
        app.buttons["crop.look"].tap()
        XCTAssertTrue(place.waitForExistence(timeout: 5), "the frame outlived Reset")
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
