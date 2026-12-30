// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The crawler, as Tonalité's (tonality-editor, web/scripts/crawl.mjs): it walks the app as a person would and audits
// what they meet on the way. Run by `dev/crawl` on the simulator; it writes report.json, report.md and screenshots to
// the folder in TONALITE_CRAWL_OUT, and opens the photos listed (colon-separated) in TONALITE_CRAWL_PHOTOS.
//
// 1. Pages: Home, Settings and every Glossary entry, upright and on its side; Settings → Camera, Takes and the camera
//    button in both modes (the simulator has no camera: video mode only opens and closes).
// 2. The editor, per photo: time to the first picture; every group, tab and slider; the column on the photo
//    (histogram, loupe, View, the photo alone and back); undo and redo in bursts; Export to the share sheet; away to the Home
//    screen and back; on its side.
// After each step: the app still running, no "Can't open this photo", the histogram not empty; on each screen, Xcode's
// accessibility audit (contrast, hit regions, descriptions, clipped text, traits). Never tapped: anything that
// deletes, reverts or writes to the library (`danger`).

import XCTest

final class Crawl: XCTestCase {
    @MainActor
    func testCrawl() throws {
        continueAfterFailure = true
        let crawler = Crawler()
        // Written even when a step stops the test, so what was found up to there is kept.
        addTeardownBlock { @MainActor in try crawler.writeReport() }
        crawler.pages()
        for photo in crawler.photos { crawler.editor(photo) }
    }
}

/// The owner's report (2026-12-07): leaving the photo alone must bring the tools back as they were.
final class PhotoAlone: XCTestCase {
    @MainActor
    func testToolsComeBackAsTheyWere() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":")
        let photo = try XCTUnwrap(photos.first.map(String.init), "no photo given (TONALITE_CRAWL_PHOTOS)")
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", photo]
        app.launch()
        let colour = app.buttons["group.colour"]
        XCTAssertTrue(colour.waitForExistence(timeout: 30))
        colour.tap()
        XCTAssertTrue(colour.isSelected)
        // Where a finger would press, not the button found by name: the faint button must be under the finger
        // that pressed the photo alone (the owner pressed the same place twice, 2026-12-07).
        let alone = app.buttons["The photo alone: hide everything on it and the tools"]
        XCTAssertTrue(alone.waitForExistence(timeout: 3))
        // From the window: a coordinate of the button itself would go with it.
        let spot = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: alone.frame.midX, dy: alone.frame.midY))
        spot.tap()
        let back = app.buttons["Show the tools and what was on the photo"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        spot.tap()
        add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
        XCTAssertTrue(app.buttons["View"].waitForExistence(timeout: 3), "one tap in the same place brings the tools back")
        XCTAssertTrue(app.buttons["group.colour"].isSelected, "the group that was open is open again")

        // The open group's button hides its sheet; the same button again brings it back.
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")).firstMatch
        XCTAssertTrue(tabs.exists)
        colour.tap()
        XCTAssertTrue(tabs.waitForNonExistence(timeout: 3), "the open group's button hides the sheet")
        colour.tap()
        XCTAssertTrue(tabs.waitForExistence(timeout: 3), "and brings it back")
    }
}

/// The owner's reports of 2026-12-07 on the iPhone: no zoom, a histogram empty once hidden and shown again, and a
/// ProRAW darker than Photos shows it.
final class OnThePhoto: XCTestCase {
    @MainActor
    private func open(_ index: Int = 0, skipIfSlow: Bool = false) throws -> XCUIApplication {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":")
        guard photos.count > index else { throw XCTSkip("no photo \(index + 1) given (TONALITE_CRAWL_PHOTOS)") }
        let app = XCUIApplication()
        app.launchArguments = ["-TonaliteOpenFile", String(photos[index])]
        app.launch()
        // A large RAW takes a while to decode on a simulator: an Intel Mac's never finished a 36-megapixel ProRAW
        // (10 minutes, 2026-12-08), which an iPhone opens in a second or two.
        let opened = app.buttons["group.light"].waitForExistence(timeout: skipIfSlow ? 120 : 30)
        if !opened, skipIfSlow { throw XCTSkip("the photo didn't open in 2 minutes: this simulator is too slow for it") }
        XCTAssertTrue(opened)
        return app
    }

    @MainActor
    func testPinchAndDoubleTapZoom() throws {
        let app = try open()
        let photo = app.descendants(matching: .any)["photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertEqual(photo.value as? String, "Fitted")
        photo.pinch(withScale: 3, velocity: 2)
        let zoomed = photo.value as? String ?? ""
        XCTAssertTrue(zoomed.hasPrefix("Zoomed to"), "a pinch zooms: \(zoomed)")
        add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
        photo.doubleTap()
        XCTAssertEqual(photo.value as? String, "Fitted", "a double tap when zoomed goes back to fit")
        photo.doubleTap()
        let tapped = photo.value as? String ?? ""
        XCTAssertTrue(tapped.hasPrefix("Zoomed to"), "a double tap at fit zooms in: \(tapped)")
        photo.pinch(withScale: 0.2, velocity: -2)
        XCTAssertEqual(photo.value as? String, "Fitted", "pinching back out stops at fit")
    }

    @MainActor
    func testHistogramShownAgainIsCounted() throws {
        let app = try open()
        let histogram = app.descendants(matching: .any)["histogram"]
        let button = app.buttons["Histogram"]
        if !histogram.exists { button.tap() }
        XCTAssertTrue(histogram.waitForExistence(timeout: 5))
        XCTAssertTrue(wait(10) { (histogram.value as? String) != "Nothing counted yet" }, "counted at first")
        button.tap()
        XCTAssertTrue(histogram.waitForNonExistence(timeout: 3))
        button.tap()
        XCTAssertTrue(histogram.waitForExistence(timeout: 3))
        XCTAssertTrue(wait(5) { (histogram.value as? String) != "Nothing counted yet" },
                      "counted again once shown: \(histogram.value as? String ?? "")")
    }

    /// Export: its button in the sheet's top bar, every choice in sight, and one step from the button to the file
    /// handed over (the owner's report, 2026-12-08). Share, here: Photos would add to the simulator's library, which
    /// the next crawl would walk.
    @MainActor
    func testExportIsOneStep() throws {
        let app = try open()
        app.buttons["Export"].firstMatch.tap()
        let start = app.buttons["export.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(start.frame.midY, window.minY + window.height * 0.2, "Export isn't in the sheet's top bar")
        let last = app.staticTexts.matching(NSPredicate(format: "label == 'A shared photo' OR label == 'The original in Photos'")).firstMatch
        XCTAssertTrue(last.exists, "\(app.debugDescription)")
        XCTAssertLessThan(last.frame.maxY, window.maxY - 40, "the sheet's last section is out of sight")
        app.buttons["Share"].firstMatch.tap()
        start.tap()
        XCTAssertTrue(app.buttons["Export another"].waitForExistence(timeout: 60), "no file within 60 s")
        // The share sheet opened by itself.
        let shareSheet = app.otherElements["ActivityListView"].firstMatch
        let opened = shareSheet.waitForExistence(timeout: 10)
        add(XCTAttachment(screenshot: app.screenshot()))
        XCTAssertTrue(opened, "no share sheet\n\(app.debugDescription)")
        // Closed once it has finished coming up: a tap while it slides in is lost.
        let close = app.buttons["header.closeButton"].firstMatch
        XCTAssertTrue(wait(10) { close.isHittable })
        close.tap()
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 10))
        XCTAssertTrue(wait(5) { app.buttons["Export another"].isHittable })
        let done = XCTAttachment(screenshot: app.screenshot())
        done.lifetime = .keepAlways
        add(done)
    }

    /// Export into Photos, the default: one step, through iOS's question to add photos. It adds a photo to the
    /// library, so it runs only with TONALITE_CRAWL_LIBRARY_WRITES=1, on a copy of the simulator (docs/CRAWL.md).
    @MainActor
    func testExportIntoPhotos() throws {
        guard ProcessInfo.processInfo.environment["TONALITE_CRAWL_LIBRARY_WRITES"] == "1" else {
            throw XCTSkip("adds to the simulator's library: TONALITE_CRAWL_LIBRARY_WRITES=1, on a copy")
        }
        let app = try open()
        app.buttons["Export"].firstMatch.tap()
        XCTAssertTrue(app.buttons["export.start"].waitForExistence(timeout: 10))
        app.buttons["Photos"].firstMatch.tap()
        app.buttons["export.start"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 30) { allow.tap() }
        let added = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ', into Photos.'")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 60), "\(app.debugDescription)")
        let done = XCTAttachment(screenshot: app.screenshot())
        done.lifetime = .keepAlways
        add(done)
    }

    /// With a ProRAW among the photos (dev/crawl ~/copies/IMG_1234.DNG): its tone map, on and off.
    @MainActor
    func testProRAWToneMap() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":")
        guard let i = photos.firstIndex(where: { $0.lowercased().hasSuffix(".dng") }) else { throw XCTSkip("no DNG given") }
        let app = try open(i, skipIfSlow: true)
        let histogram = app.descendants(matching: .any)["histogram"]
        if !histogram.exists { app.buttons["Histogram"].tap() }
        XCTAssertTrue(wait(10) { (histogram.value as? String) != "Nothing counted yet" })
        // The switch heads the Light tool, saved with the photo (on for a new one).
        if !app.buttons["group.light"].isSelected { app.buttons["group.light"].tap() }
        let tab = app.buttons["tab.light"]
        if tab.exists, !tab.isSelected { tab.tap() }
        let map = app.buttons["toneMap"]
        guard map.waitForExistence(timeout: 5) else { throw XCTSkip("this DNG carries no tone map") }
        // From the photo as it opened, the other way and back: each turn decodes the RAW again, so the histogram is
        // read once it has its answer, not at the tap (which read the photo before the turn, 2026-12-16).
        let was = map.isSelected
        let start = histogram.value as? String
        map.tap()
        XCTAssertTrue(wait(10) { map.isSelected != was }, "the tone map's switch did not turn")
        XCTAssertTrue(wait(30) { histogram.value as? String != start }, "the tone map changes the photo: \(start ?? "")")
        add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
        map.tap()
        XCTAssertTrue(wait(30) { histogram.value as? String == start }, "and back, it is as it was: \(start ?? "")")
    }

    @MainActor
    private func wait(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }
}

@MainActor
final class Crawler {
    struct Problem: Codable { var at: String; var kind: String; var detail: String }
    struct Audit: Codable { var at: String; var issues: [String] }
    struct PhotoTiming: Codable { var photo: String; var firstPicture: Double? }
    struct Report: Codable {
        var started: Date
        var photos: [PhotoTiming] = []
        var problems: [Problem] = []
        var audits: [Audit] = []
        var steps = 0
        var shots: [String] = []
    }

    let app = XCUIApplication()
    let out: URL?
    let photos: [String]
    private var report = Report(started: Date())
    private var arguments: [String] = []
    /// Never tapped: they lose work or write outside the app (as crawl.mjs's DANGER).
    /// "Version" is History's menu of a version, whose items include deleting.
    // Import and Export open the Files picker or the share sheet, which the walk can't leave (their own tests, LutTool,
    // StockTool and LookToolsCrawl, cover them).
    private let danger = /(?i)delete|revert|remove|reset|discard|forget|add to photos|save the edit|share|^version$|panel height|free up|save to photos|send anyway|import|export the|^export$/

    init() {
        let env = ProcessInfo.processInfo.environment
        out = env["TONALITE_CRAWL_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        photos = (env["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        if let out { try? FileManager.default.createDirectory(at: out.appendingPathComponent("shots"), withIntermediateDirectories: true) }
    }

    /// The app started with nothing open, for a part of the walk run alone.
    func start() { launch([]) }

    /// What went wrong so far, and what the audits found.
    var problems: [Problem] { report.problems }
    var audits: [Audit] { report.audits }

    // MARK: 1. Pages

    func pages() {
        launch([])
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let tag = orientation == .portrait ? "upright" : "on its side"
            look("Home, \(tag)")
            step("Settings, \(tag)") {
                tapIfThere(app.buttons["Settings"])
                look("Settings, \(tag)")
                // Every choice, then back as it was.
                for label in ["Display P3", "sRGB", "Left-handed", "Right-handed"] {
                    tapIfThere(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch)
                }
                // A toggle shows as its row, named, and its knob inside it, unnamed: only a knob outside every named
                // row is a switch with no name.
                let switches = app.switches.allElementsBoundByIndex.filter { $0.isHittable }
                let named = switches.filter { !$0.label.isEmpty && $0.label != "0" }
                for toggle in switches where !named.contains(where: { $0 == toggle }) {
                    // The knob pokes out of its row by a point or two: its centre is what counts.
                    if !named.contains(where: { $0.frame.contains(CGPoint(x: toggle.frame.midX, y: toggle.frame.midY)) }) {
                        problem("Settings, \(tag)", "unnamed", "a switch with no name at \(toggle.frame)")
                    }
                }
                for toggle in named { toggle.tap(); toggle.tap() }
                goBack()
            }
        }
        XCUIDevice.shared.orientation = .portrait
        camera()
        // Merge photos taken before (MergePhotos.swift): the sheet, its two ways in, Merge waiting for two photos.
        // Its pickers are iOS's own, out of the app: the merge itself is tested in TonaliteKit (PhotosTests) and on
        // the phone.
        // Home's two zones, each a page with its camera button (HomeView.swift).
        step("Photos") {
            guard tap("home.photos", at: "Photos") else { return }
            look("Photos")
            for id in ["open.photos", "open.files", "open.merge", "photos.camera"] where !app.buttons[id].exists {
                problem("Photos", "content", "\(id) is missing")
            }
        }
        step("Merge photos") {
            defer { goBack() }
            guard tap("open.merge", at: "Merge photos") else { return }
            guard app.buttons["merge.photos"].waitForExistence(timeout: 5) else {
                return problem("Merge photos", "content", "the sheet did not open")
            }
            look("Merge photos")
            let kinds = app.buttons["merge.kind.panorama"]
            // Merge may be under what the screen shows (a panorama has more options than fit, since 2026-12-24), and a list's
            // rows are not there until scrolled to: looked for, then back up to the choice of kind.
            @MainActor func mergeIsOff(_ kind: String) {
                let go = app.buttons["merge.go"]
                for _ in 0..<4 where !go.exists { app.swipeUp(velocity: .slow) }
                if !go.exists { problem("Merge photos", "content", "no Merge button (\(kind))") } else if go.isEnabled {
                    problem("Merge photos", "state", "Merge is on with no photos chosen (\(kind))")
                }
                // Under the title's bar it counts as hittable, and the bar takes the tap.
                let bar = app.buttons["Close"].frame.maxY
                for _ in 0..<4 where !(kinds.exists && kinds.frame.minY > bar) { app.swipeDown(velocity: .slow) }
            }
            for id in ["merge.photos", "merge.files"] where !app.buttons[id].exists {
                problem("Merge photos", "content", "\(id) is missing")
            }
            // A panorama's options, folded behind a row that says what they are.
            let options = app.descendants(matching: .any)["merge.options"].firstMatch
            if !options.exists { problem("Merge photos", "content", "the options' row is missing") }
            tapIfThere(options)
            if !app.switches["merge.ignoreRotation"].waitForExistence(timeout: 3) || !app.switches["merge.smoothTones"].exists {
                problem("Merge photos", "content", "the options are missing")
            }
            mergeIsOff("Panorama")
            // The kinds: a panorama's options for a panorama alone.
            if !app.buttons["merge.kind.panorama"].exists { problem("Merge photos", "content", "the choice of kind is missing") }
            for (kind, id) in [("HDR", "merge.kind.hdr"), ("Focus stack", "merge.kind.focusStack"), ("Printed photo", "merge.kind.print")] {
                guard app.buttons[id].exists else { problem("Merge photos", "content", "\(kind) is missing"); continue }
                app.buttons[id].tap()
                look("Merge photos, \(kind)")
                if options.exists { problem("Merge photos", "state", "\(kind) shows the panorama's options") }
                // Remove glare is the printed photo's alone, on until turned off.
                let glare = app.switches["merge.removeGlare"].firstMatch
                if glare.exists != (kind == "Printed photo") {
                    problem("Merge photos", "content", glare.exists ? "\(kind) shows Remove glare" : "Remove glare is missing")
                } else if glare.exists, glare.value as? String != "1" { problem("Merge photos", "state", "Remove glare begins off") }
                mergeIsOff(kind)
            }
            tapIfThere(app.buttons["merge.kind.panorama"])
            if !options.waitForExistence(timeout: 2) {
                problem("Merge photos", "state", "Panorama's options did not come back")
            }
            tap("Close", at: "Merge photos")
            if !app.buttons["open.merge"].waitForExistence(timeout: 5) {
                problem("Merge photos", "navigation", "Close did not return to Photos")
            }
        }
        step("Glossary") {
            tapIfThere(app.buttons["Glossary"])
            look("Glossary")
            // The list loads its rows as they scroll in: each is found by its place, scrolling on until it is there.
            var i = 0
            while true {
                let row = app.buttons["glossary.\(i)"]
                var swipes = 0
                while !row.exists && swipes < 6 { app.swipeUp(velocity: .slow); swipes += 1 }
                guard row.exists else { break }
                let name = row.label
                row.tap()
                let page = app.webViews.firstMatch
                if !page.waitForExistence(timeout: 5) {
                    problem("Glossary: \(name)", "content", "the entry's page did not appear")
                // The first page starts WebKit: 6.6 s on this Mac's simulator (2026-12-08).
                } else if !page.staticTexts.firstMatch.waitForExistence(timeout: i == 0 ? 20 : 5) {
                    problem("Glossary: \(name)", "content", "the entry's page is empty")
                }
                if i < 3 { look("Glossary: \(name)", audit: i == 0) }
                goBack()
                if !app.buttons["glossary.\(i)"].waitForExistence(timeout: 3) {
                    problem("Glossary: \(name)", "navigation", "back did not return to the list")
                    break
                }
                i += 1
            }
            if i < 40 { problem("Glossary", "content", "\(i) entries reached, expected 40") }
            tapIfThere(app.buttons["Close"])
        }
    }

    /// Photo mode's HDR, then Burst (docs/PHOTO-MODE.md, "Brackets and bursts"), from Home: the exposure row's third
    /// chip opened, the value lit, the shutter (the simulator's is the made-up chart's bracket, or its burst of
    /// eight), the merge that follows by itself, and the merge opened in the editor; then the value tapped again, a
    /// single photo as before. Then a series beside a long exposure: the one chosen last puts the other out. A part
    /// of the walk, and SeriesCrawl's test alone.
    func series() {
        for (at, value, title, what) in [("Camera, HDR", "photo.hdr", "HDR", "bracket"), ("Camera, burst", "photo.burst", "Burst", "burst")] {
            step(at) {
                let button = app.buttons["camera.open"]
                guard button.waitForExistence(timeout: 3) else { return }
                button.press(forDuration: 1.0)
                guard tap("camera.mode.photo", at: at) else { return }
                let chip = app.buttons["photo.series"]
                defer {
                    singleAgain(at)
                    tapIfThere(app.buttons["camera.close"])
                }
                // With Three cameras lit there is no Mode to choose.
                let three = app.buttons["photo.threeCameras"]
                if three.waitForExistence(timeout: 5), three.isSelected { three.tap() }
                guard chip.waitForExistence(timeout: 5) else { return problem(at, "missing", "no “photo.series” chip in photo mode") }
                let withDepth = app.buttons["photo.depth"].isSelected
                guard tap("photo.series", at: at) else { return }
                look(at + ", its menu")
                guard app.buttons[value].waitForExistence(timeout: 3) else { return problem(at, "missing", "the menu has no “\(value)”") }
                if !app.buttons[value].isSelected, !tap(value, at: at) { return }
                // Lit, the chip says which; the menu is closed; Three cameras is there, unlit; Depth is as it was.
                if !waitUntil(3, { chip.isSelected && chip.label == "Mode " + title && !app.buttons[value].exists }) {
                    problem(at, "chip", "“\(title)” chosen: the chip is “\(chip.label)”, \(chip.isSelected ? "lit" : "not lit")"
                            + (app.buttons[value].exists ? ", its menu still open" : ""))
                }
                if !app.buttons["photo.threeCameras"].exists || app.buttons["photo.threeCameras"].isSelected || app.buttons["photo.depth"].isSelected != withDepth {
                    problem(at, "chips", "beside a \(what), Three cameras is away or lit, or Depth is not as it was")
                }
                // The camera is opened again as the main one alone: the stand-in's line does not name three.
                let runs = "Stand-in camera: a made-up chart" + (withDepth ? ", with depth" : "")
                if !waitUntil(3, { app.buttons["photo.info"].value as? String == runs }) {
                    problem(at, "camera", "with a \(what) lit, the camera is not the main one alone")
                }
                look(at)
                let last = app.buttons["photo.last"], before = last.exists
                guard tap("camera.shutter", at: at) else { return }
                // The last shot of the mode before is there until this one's frames have come.
                if before { _ = waitUntil(20, { last.label != "Open the merged photo" }) }
                if !waitUntil(180, { last.exists && last.label == "Open the merged photo" }) {
                    return problem(at, "merge", "no merge of the \(what) within 180 s" + (app.staticTexts.matching(
                        NSPredicate(format: "label BEGINSWITH 'The merge failed'")).firstMatch.exists ? ": it failed"
                        : last.exists ? ": its frames came, unmerged" : ": no frame came"))
                }
                look(at + ", merged")
                last.tap()
                guard app.buttons["Back to the camera"].waitForExistence(timeout: 20) else {
                    return problem(at, "edit", "the merge did not open in the editor")
                }
                let histogram = app.descendants(matching: .any)["histogram"]
                if !(histogramCounted(histogram)) {
                    problem("A \(what) in the editor", "open", app.staticTexts["Can’t open this photo"].exists
                            ? "Can’t open this photo" : "no picture within 30 s")
                }
                look("A \(what) in the editor", audit: false)
                // Back is the camera, in the mode it was left in (the owner, 2026-12-25).
                tap("Back to the camera", at: "A \(what) in the editor")
                if !waitUntil(10, { chip.exists && chip.label == "Mode " + title }) { problem(at, "navigation", "Back from the editor was not the camera as it was left") }
            }
        }
        seriesBesideALongExposure()
    }

    /// Photo mode's Low light (docs/PHOTO-MODE.md, "Low light"): the fourth value of Mode. Lit, the flash is away; the
    /// shutter says to hold still and how far along it is, and takes the stand-in's four frames of the chart, merged
    /// behind the camera as a burst's is and opened in the editor; a second one is ended early by the shutter button,
    /// and what it has is merged all the same.
    func lowLight() {
        let at = "Camera, low light"
        step(at) {
            let button = app.buttons["camera.open"]
            guard button.waitForExistence(timeout: 3) else { return }
            button.press(forDuration: 1.0)
            guard tap("camera.mode.photo", at: at) else { return }
            let chip = app.buttons["photo.series"], shutter = app.buttons["camera.shutter"], last = app.buttons["photo.last"]
            defer {
                singleAgain(at)
                tapIfThere(app.buttons["camera.close"])
            }
            let three = app.buttons["photo.threeCameras"]
            if three.waitForExistence(timeout: 5), three.isSelected { three.tap() }
            guard chip.waitForExistence(timeout: 5) else { return problem(at, "missing", "no “photo.series” chip in photo mode") }
            guard tap("photo.series", at: at) else { return }
            look(at + ", its menu")
            guard app.buttons["photo.lowLight"].waitForExistence(timeout: 3) else { return problem(at, "missing", "the menu has no “photo.lowLight”") }
            // The four modes whole in the menu, as far from its end as from its start.
            let (single, fourth) = (app.buttons["photo.single"].frame, app.buttons["photo.lowLight"].frame)
            if fourth.maxX > app.frame.width - single.minX + 2 { problem(at, "clipped", "“Low light” ends at \(fourth.maxX), “Single” begins at \(single.minX)") }
            if !app.buttons["photo.lowLight"].isSelected, !tap("photo.lowLight", at: at) { return }
            if !waitUntil(3, { chip.isSelected && chip.label == "Mode Low light" && !app.buttons["photo.lowLight"].exists }) {
                problem(at, "chip", "“Low light” chosen: the chip is “\(chip.label)”, \(chip.isSelected ? "lit" : "not lit")")
            }
            // No flash in this mode, and no depth.
            if app.buttons["photo.flash"].exists { problem(at, "flash", "Low light lit, the flash is still offered") }
            if app.buttons["photo.depth"].exists { problem(at, "depth", "Low light lit, Depth is still offered") }
            look(at)
            /// The shutter pressed: "Hold still" at once, the shutter a stop button; `early`, that button tapped once a
            /// frame is in. Then the merge.
            @MainActor
            func take(_ what: String, early: Bool) -> Bool {
                let before = last.exists
                guard tap("camera.shutter", at: at) else { return false }
                let words = app.staticTexts["photo.frames"]
                if !waitUntil(3, { words.exists && words.label.hasPrefix("Hold still") }) {
                    problem(at, "words", "\(what): no “Hold still” within 3 s of the shutter")
                } else {
                    if shutter.label != "Stop, and keep the photos so far" { problem(at, "shutter", "\(what): while it shoots the shutter is “\(shutter.label)”") }
                    if early, waitUntil(5, { words.exists && !words.label.hasPrefix("Hold still · 0 ") }), shutter.exists { shutter.tap() }
                }
                if before { _ = waitUntil(20, { last.label != "Open the merged photo" }) }
                if !waitUntil(180, { last.exists && last.label == "Open the merged photo" }) {
                    problem(at, "merge", "\(what): no merge within 180 s" + (app.staticTexts.matching(
                        NSPredicate(format: "label BEGINSWITH 'The merge failed'")).firstMatch.exists ? ": it failed"
                        : last.exists ? ": its frames came, unmerged" : ": no frame came"))
                    return false
                }
                return true
            }
            guard take("the first", early: false) else { return }
            look(at + ", merged")
            last.tap()
            guard app.buttons["Back to the camera"].waitForExistence(timeout: 20) else { return problem(at, "edit", "the merge did not open in the editor") }
            let histogram = app.descendants(matching: .any)["histogram"]
            if !(histogramCounted(histogram)) {
                problem("Low light in the editor", "open", app.staticTexts["Can’t open this photo"].exists ? "Can’t open this photo" : "no picture within 30 s")
            }
            look("Low light in the editor", audit: false)
            tap("Back to the camera", at: "Low light in the editor")
            if !waitUntil(10, { chip.exists && chip.label == "Mode Low light" }) { return problem(at, "navigation", "Back from the editor was not the camera as it was left") }
            // Ended early by the shutter button: what it has is merged.
            _ = waitUntil(10, { shutter.exists && shutter.isEnabled })
            _ = take("one ended early", early: true)
        }
    }

    /// A long exposure is neither a bracket nor a burst: HDR is not offered a shutter of 30 s, a single photo is; Burst lit
    /// over that shutter is a burst at the camera's own.
    func seriesBesideALongExposure() {
        let at = "Camera, a series and a long exposure"
        step(at) {
            let button = app.buttons["camera.open"]
            guard button.waitForExistence(timeout: 3) else { return }
            button.press(forDuration: 1.0)
            guard tap("camera.mode.photo", at: at) else { return }
            let chip = app.buttons["photo.series"], shutter = app.buttons["photo.shutterSpeed"]
            // The shutter is the screen's own, and goes with the camera; the series is kept, so put back.
            defer {
                singleAgain(at)
                tapIfThere(app.buttons["camera.close"])
            }
            // HDR lit: the shutters it can't take are not there, and one it can leaves it lit (the owner, 2026-12-26: "it brings
            // me back to the single shot mode").
            guard tap("photo.series", at: at), tap("photo.hdr", at: at), waitUntil(3, { chip.isSelected && !app.buttons["photo.hdr"].exists }),
                  tap("photo.shutterSpeed", at: at) else { return }
            let long = app.buttons["photo.shutterSpeed.30 s"]
            guard app.buttons["photo.shutterSpeed.1/250"].waitForExistence(timeout: 3) else { return problem(at, "missing", "the Shutter menu has no 1/250") }
            if long.exists { problem(at, "long", "HDR lit, the Shutter menu offers 30 s") }
            tap("photo.shutterSpeed.1/250", at: at)
            if !waitUntil(3, { chip.label == "Mode HDR" && shutter.label == "Shutter 1/250" }) {
                problem(at, "shutter", "HDR lit, then a shutter of 1/250: the chip is “\(chip.label)”, beside “\(shutter.label)”")
            }
            // A single photo again, and a shutter of 30 s (the row's last value, whole once the row is at its end): exposed long.
            guard tap("photo.series", at: at), tap("photo.single", at: at), waitUntil(3, { !app.buttons["photo.single"].exists }),
                  tap("photo.shutterSpeed", at: at) else { return }
            guard long.waitForExistence(timeout: 3) else { return problem(at, "missing", "the Shutter menu has no 30 s") }
            let row = app.scrollViews.containing(.button, identifier: "photo.shutterSpeed.30 s").firstMatch
            // Its middle well within the row: of a value half out of it, a sliver is hittable and the tap lands
            // beside it.
            @MainActor
            func within() -> Bool {
                let (f, r) = (long.frame, row.frame)
                return long.isHittable && f.midX > r.minX + 20 && f.midX < r.maxX - 20
            }
            var swipes = 0
            while !within(), row.exists, swipes < 6 { row.swipeLeft(velocity: .slow); swipes += 1 }
            guard within() else { return problem(at, "missing", "the Shutter menu's 30 s cannot be reached: at \(long.frame) in \(row.frame)") }
            press(long)
            if !waitUntil(3, { !chip.isSelected && chip.label == "Mode Single" && shutter.label == "Shutter 30 s" }) {
                problem(at, "long", "a single photo, then a shutter of 30 s: the chip is “\(chip.label)”, \(chip.isSelected ? "lit" : "not lit"), beside “\(shutter.label)”")
            }
            // Burst lit over the long shutter: the shutter is the camera's own again.
            guard tap("photo.series", at: at), tap("photo.burst", at: at) else { return }
            if !waitUntil(3, { chip.isSelected && chip.label == "Mode Burst" && shutter.label == "Shutter auto" }) {
                problem(at, "long", "a shutter of 30 s, then Burst lit: the chip is “\(chip.label)”, \(chip.isSelected ? "lit" : "not lit"), beside “\(shutter.label)”")
            }
        }
    }

    /// Whatever series is lit in photo mode, its value tapped again: a single photo as before.
    private func singleAgain(_ at: String) {
        let chip = app.buttons["photo.series"]
        guard chip.exists, chip.isSelected else { return }
        if !app.buttons["photo.hdr"].exists, !tap("photo.series", at: at) { return }
        if app.buttons["photo.single"].waitForExistence(timeout: 2) { tap("photo.single", at: at) }
    }

    /// The camera (docs/ONE-APP.md, step 6): Settings → Camera, the camera button in both modes, Takes, and Videos: a
    /// timeline made, the take developed in Takes added to it, its clip's own edit, then the timeline deleted. The
    /// simulator has no camera: photo mode's shutter takes a made-up chart (Still's TestChart), opened in the editor,
    /// and with HDR or Burst lit the chart's bracket or burst, whose merge is opened;
    /// video mode is the stand-in camera (Camera.swift), which plays the take dev/crawl made
    /// (TONALITE_STAND_IN_TAKE) and records a copy of it. The take is then opened in Takes and developed on the
    /// simulator's GPU. Never tapped: Delete, Free up space, Share, Save to Photos.
    func camera() {
        step("Settings → Camera") {
            tapIfThere(app.buttons["Settings"])
            let link = app.buttons["settings.camera"]
            var swipes = 0
            while !(link.exists && link.isHittable) && swipes < 4 { app.swipeUp(velocity: .slow); swipes += 1 }
            if tap("settings.camera", at: "Settings → Camera") {
                look("Settings → Camera")
                goBack()
            }
            goBack()
        }
        step("Camera, photo") {
            let button = app.buttons["camera.open"]
            guard button.waitForExistence(timeout: 3) else { return problem("Camera, photo", "missing", "no camera button on Home") }
            button.press(forDuration: 1.0)
            guard tap("camera.mode.photo", at: "Camera, photo") else { return }
            // Panorama is kept between launches: a run that stopped inside the panorama step (a crash, a kill) leaves it
            // lit, which hides Three cameras and Depth (the 0.2.4 release crawl). Start from it off, as a person would.
            let panorama = app.buttons["photo.panorama"]
            if panorama.waitForExistence(timeout: 3), panorama.isSelected { tap("photo.panorama", at: "Camera, photo") }
            // So is HDR or Burst, which hides them too (a run cut off inside the series step).
            singleAgain("Camera, photo")
            look("Camera, photo")
            // Three cameras on, a shot (the simulator's is a made-up chart), then it opens in the editor.
            let three = app.buttons["photo.threeCameras"]
            let wasOn = three.exists && three.isSelected
            if !wasOn { tap("photo.threeCameras", at: "Camera, photo") }
            guard tap("camera.shutter", at: "Camera, photo") else { return }
            let last = app.buttons["photo.last"]
            guard last.waitForExistence(timeout: 20) else {
                tap("camera.close", at: "Camera, photo")
                return problem("Camera, photo", "shutter", "no shot came")
            }
            look("Camera, photo, taken")
            if !wasOn { tap("photo.threeCameras", at: "Camera, photo") }
            last.tap()
            guard app.buttons["Back to the camera"].waitForExistence(timeout: 20) else {
                return problem("Camera, photo", "edit", "the shot did not open in the editor")
            }
            let histogram = app.descendants(matching: .any)["histogram"]
            if !(histogramCounted(histogram)) {
                problem("A shot in the editor", "open", app.staticTexts["Can’t open this photo"].exists
                        ? "Can’t open this photo" : "no picture within 30 s")
            }
            look("A shot in the editor", audit: false)
            tap("Back to the camera", at: "A shot in the editor")
            if !app.buttons["camera.shutter"].waitForExistence(timeout: 10) { problem("Camera, photo", "navigation", "Back from the editor was not the camera") }
            tap("camera.close", at: "Camera, photo")
            if !button.waitForExistence(timeout: 5) { problem("Camera, photo", "navigation", "Home did not come back") }
        }
        step("Camera, panorama") {
            // Panorama on, three frames of the made-up world (the stand-in phone turns between them), Done, the merge,
            // and the merge opened in the editor; then panorama off again.
            let button = app.buttons["camera.open"]
            guard button.waitForExistence(timeout: 3) else { return }
            button.press(forDuration: 1.0)
            guard tap("camera.mode.photo", at: "Camera, panorama"), tap("photo.panorama", at: "Camera, panorama") else { return }
            defer {
                if app.buttons["photo.panorama"].exists, app.buttons["photo.panorama"].isSelected { tap("photo.panorama", at: "Camera, panorama") }
                tapIfThere(app.buttons["camera.close"])
            }
            look("Camera, panorama")
            // Its options, two taps deep: opened, looked at, closed again.
            if tap("photo.panorama.options", at: "Camera, panorama") {
                // Each direction exposed on its own, for the three taken below (the simulator's have the first's light,
                // twice and half of it): the panorama of one exposure is ServerPanoramasCrawl's.
                let vary = app.buttons["photo.panorama.vary"]
                if vary.exists, !vary.isSelected { tap("photo.panorama.vary", at: "Camera, panorama, options") }
                look("Camera, panorama, options")
                tap("photo.panorama.options", at: "Camera, panorama")
            }
            let status = app.staticTexts["panorama.status"]
            for n in 1...3 {
                guard tap("camera.shutter", at: "Camera, panorama") else { return }
                if !waitUntil(20, { status.label.hasPrefix("\(n) frame") }) {
                    return problem("Camera, panorama", "shutter", "frame \(n) did not come (\(status.label))")
                }
            }
            if !app.descendants(matching: .any)["panorama.map"].exists {
                problem("Camera, panorama, three frames", "content", "the overview of the frames taken is missing")
            }
            look("Camera, panorama, three frames")
            guard tap("panorama.done", at: "Camera, panorama"), tap("photo.merge", at: "Camera, panorama") else { return }
            // The merge on its own screen, the camera off (WorkingScreen.swift), then Open the merged photo there.
            let progress = app.descendants(matching: .any)["working.progress"]
            let edit = app.buttons["working.edit"], failed = app.descendants(matching: .any)["working.failed"]
            if progress.waitForExistence(timeout: 10) { look("Merging, the camera off", audit: false) }
            if !waitUntil(120, { edit.exists || failed.exists }) {
                return problem("Camera, panorama", "merge", "no merge within 120 s")
            }
            if failed.exists { return problem("Camera, panorama", "merge", "it failed: \(failed.label)") }
            look("Camera, panorama, merged", audit: false)
            edit.tap()
            guard app.buttons["Back to the camera"].waitForExistence(timeout: 20) else {
                return problem("Camera, panorama", "edit", "the merge did not open in the editor")
            }
            let histogram = app.descendants(matching: .any)["histogram"]
            if !(histogramCounted(histogram)) {
                problem("A panorama in the editor", "open", app.staticTexts["Can’t open this photo"].exists
                        ? "Can’t open this photo" : "no picture within 30 s")
            }
            look("A panorama in the editor", audit: false)
            // Back is the camera, where panorama is turned off.
            tap("Back to the camera", at: "A panorama in the editor")
            if !app.buttons["photo.panorama"].waitForExistence(timeout: 10) { problem("Camera, panorama", "navigation", "Back from the editor was not the camera") }
        }
        series()
        lowLight()
        let standIn = !(ProcessInfo.processInfo.environment["TONALITE_STAND_IN_TAKE"] ?? "").isEmpty
        step("Camera, video") {
            let button = app.buttons["camera.open"]
            guard button.waitForExistence(timeout: 3) else { return }
            button.press(forDuration: 1.0)
            guard tap("camera.mode.video", at: "Camera, video") else { return }
            look("Camera, video")
            if standIn, tap("camera.record", at: "Camera, video") {
                if !app.staticTexts["camera.recorded"].waitForExistence(timeout: 10) {
                    problem("Camera, video", "record", "the stand-in camera recorded nothing")
                }
            }
            tap("Close the camera", at: "Camera, video")
            if !button.waitForExistence(timeout: 5) {
                problem("Camera, video", "navigation", "closing the camera did not return to Home")
            }
        }
        step("Takes") {
            guard tap("home.videos", at: "Takes") else { return }
            defer { goBack() }
            guard tap("home.takes", at: "Takes") else { return }
            look("Takes")
            defer { goBack() }
            guard standIn else { return }
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'take.'")).firstMatch
            guard row.waitForExistence(timeout: 10) else { return problem("Takes", "content", "the take just recorded is not listed") }
            row.tap()
            look("A take")
            defer { goBack() }
            // What the film is made as is asked there, the choices of last time lit (DevelopSheet.swift).
            guard tap("take.develop", at: "A take") else { return }
            look("Develop")
            guard tap("develop.start", at: "Develop") else { return }
            // 48 small frames; the simulator's GPU is the Mac's, through Metal's simulator layer.
            let film = app.descendants(matching: .any)["take.film.developed.mov"]
            let failed = app.staticTexts["take.develop.failed"]
            let start = Date()
            while !film.exists && !failed.exists && Date().timeIntervalSince(start) < 300 {
                RunLoop.current.run(until: Date().addingTimeInterval(2))
            }
            if film.exists {
                look("A take, developed")
            } else if failed.exists {
                problem("A take", "develop", failed.label)
            } else {
                problem("A take", "develop", "no developed movie after five minutes")
            }
        }
        step("Videos") {
            guard tap("home.videos", at: "Videos") else { return }
            defer { goBack() }
            look("Videos")
            if !app.buttons["videos.camera"].exists { problem("Videos", "content", "no camera button") }
            // A timeline made, the take developed above added from the clips, chosen, edited on its own, played, and
            // the timeline deleted, as it was.
            guard tap("videos.newTimeline", at: "Videos") else { return }
            guard tap("Create", at: "Videos") else { return }
            guard app.buttons["video.addVideo"].waitForExistence(timeout: 10) else { return problem("Videos", "timeline", "the new timeline did not open") }
            look("A timeline")
            defer {
                if tap("video.project", at: "A timeline"), tap("video.delete", at: "A timeline") {
                    tap("Delete the timeline", at: "A timeline")
                    if !app.buttons["videos.newTimeline"].waitForExistence(timeout: 5) {
                        problem("A timeline", "navigation", "deleting the timeline did not return to Videos")
                    }
                }
            }
            guard standIn else { return }
            guard tap("video.addVideo", at: "A timeline"), tap("video.import.takes", at: "A timeline") else { return }
            let add = app.buttons["video.add"].firstMatch
            guard add.waitForExistence(timeout: 15) else { return problem("A timeline", "content", "the developed take is not in the clips") }
            look("Your clips")
            add.tap()
            tap("Done", at: "Your clips")
            guard app.descendants(matching: .any)["video.waiting.0"].waitForExistence(timeout: 10) else {
                return problem("A timeline", "waiting", "the clip imported doesn't wait above the timeline")
            }
            look("A clip waiting")
            TimelineImport.drag(app, to: CGVector(dx: 0.97, dy: 0.55))
            let item = app.buttons["video.item.0"]
            guard item.waitForExistence(timeout: 5) else { return problem("A timeline", "storyline", "the clip added is not in the storyline") }
            item.tap()
            if !app.descendants(matching: .any)["video.handle.start"].waitForExistence(timeout: 10) {
                return problem("A timeline", "storyline", "choosing the clip shows no brackets to trim it")
            }
            look("A timeline, a clip")
            if tap("video.editClip", at: "A timeline") {
                if app.descendants(matching: .any)["clip.level"].waitForExistence(timeout: 10) {
                    look("A clip's own edit")
                } else {
                    problem("A clip's own edit", "content", "the clip's page did not open")
                }
                goBack()
            }
            tap("video.play", at: "A timeline")
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            look("A timeline, playing", audit: false)
        }
    }

    // MARK: 2. The editor

    func editor(_ photo: String) {
        let name = (photo as NSString).lastPathComponent
        let started = Date()
        launch(["-TonaliteOpenFile", photo])
        let histogram = app.descendants(matching: .any)["histogram"]
        var first: Double?
        if histogramCounted(histogram) {
            first = Date().timeIntervalSince(started)
        } else if app.staticTexts["Can’t open this photo"].exists {
            problem(name, "open", "Can’t open this photo")
            report.photos.append(PhotoTiming(photo: name, firstPicture: nil))
            return
        } else {
            problem(name, "open", "no picture within 30 s")
        }
        report.photos.append(PhotoTiming(photo: name, firstPicture: first))
        look("\(name): opened")

        // Every group, every tab, every slider moved and put back.
        let groups = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group.'"))
        for g in 0..<groups.count {
            let group = groups.element(boundBy: g)
            guard group.exists else { continue }
            let groupName = group.identifier
            step("\(name): \(groupName)") {
                guard app.reachGroup(group) else {
                    problem("\(name): \(groupName)", "tap", "\(groupName) could not be scrolled into the strip")
                    return
                }
                if !group.isSelected { press(group) }
                let tabIDs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'"))
                    .allElementsBoundByIndex.map(\.identifier)
                for tab in tabIDs.isEmpty ? [groupName] : tabIDs {
                    if tab != groupName, !tap(tab, at: name) { continue }
                    look("\(name): \(tab)", audit: photo == photos.first)
                    sliders(in: "\(name): \(tab)")
                    choices(in: "\(name): \(tab)")
                }
            }
        }

        step("\(name): undo and redo in bursts") {
            for _ in 0..<6 { tapIfEnabled(app.buttons["Undo"]) }
            for _ in 0..<6 { tapIfEnabled(app.buttons["Redo"]) }
            for _ in 0..<3 { tapIfEnabled(app.buttons["Undo"]); tapIfEnabled(app.buttons["Redo"]) }
        }

        step("\(name): histogram and loupe") {
            tap("Histogram", at: name)
            tap("Histogram", at: name)
            tap("Loupe", at: name)
            let photoArea = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            photoArea.press(forDuration: 0.05, thenDragTo: photoArea.withOffset(CGVector(dx: 60, dy: 40)))
            look("\(name): loupe")
            tap("Loupe", at: name)
        }

        step("\(name): the photo alone, and back") {
            let open = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group.' AND selected == true")).firstMatch
            let before = open.exists ? open.identifier : nil
            tap("The photo alone: hide everything on it and the tools", at: name)
            look("\(name): the photo alone", audit: false)
            tap("Show the tools and what was on the photo", at: name)
            if !app.buttons["View"].waitForExistence(timeout: 2) {
                problem("\(name): the photo alone", "tap", "one tap on “Show the tools” did not bring them back")
                tap("Show the tools and what was on the photo", at: name)
            }
            let after = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group.' AND selected == true")).firstMatch
            let now = after.exists ? after.identifier : nil
            if now != before { problem("\(name): the photo alone", "state", "the tools came back as \(now ?? "none"), not \(before ?? "none")") }
        }

        step("\(name): View") {
            tap("View", at: name)
            look("\(name): View")
            choicesTapped(["Display P3", "sRGB"])
            dismissSheet()
        }

        step("\(name): Export") {
            tap("Export", at: name)
            look("\(name): Export")
            // Share, not Photos: the simulator's library is where the crawl's photos come from.
            choicesTapped(["TIFF, 16-bit", "1024 px", "Display P3", "JPEG", "sRGB", "Full size", "Share"])
            tap("export.start", at: name)
            if !app.buttons["Export another"].waitForExistence(timeout: 60) {
                let error = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Couldn’t'")).firstMatch
                problem("\(name): Export", "export", error.exists ? error.label : "no file within 60 s")
            } else if !app.otherElements["ActivityListView"].waitForExistence(timeout: 10) {
                problem("\(name): Export", "export", "the share sheet didn't open with the file")
            } else {
                look("\(name): exported", audit: false)
                let close = app.buttons["header.closeButton"]
                _ = waitUntil(10) { close.isHittable }
                tapIfThere(close)
            }
            tapIfThere(app.buttons["Close"])
        }

        step("\(name): away and back") {
            XCUIDevice.shared.press(.home)
            sleep(2)
            app.activate()
            if !histogram.waitForExistence(timeout: 5) {
                problem("\(name): away and back", "histogram", "not shown after coming back")
            } else if !waitUntil(10, { (histogram.value as? String) != "Nothing counted yet" }) {
                problem("\(name): away and back", "histogram", "empty after coming back")
            }
            look("\(name): back", audit: false)
        }

        step("\(name): on its side") {
            XCUIDevice.shared.orientation = .landscapeLeft
            look("\(name): on its side")
            XCUIDevice.shared.orientation = .portrait
        }

        step("\(name): back to Home") {
            tap("Back to Tonalité", at: name)
            if !app.buttons["home.photos"].waitForExistence(timeout: 5) { problem(name, "navigation", "Home did not come back") }
        }
    }

    /// Each slider dragged a quarter of the way (the other way at the end of its range), back, then double-tapped to
    /// its default.
    private func sliders(in at: String) {
        let ids = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'slider.'"))
            .allElementsBoundByIndex.map(\.identifier)
        for id in ids {
            let slider = app.descendants(matching: .any)[id]
            // The track, low in the row: its name and value are above it.
            guard reach(slider, down: 0.75) else {
                // Gone is not a problem: a slider shown only while another is set (Focus distance with Lens blur)
                // goes when the walk sets that one back.
                if slider.exists { problem(at, "slider", "\(id) could not be reached") }
                continue
            }
            let before = slider.value as? String
            let track = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: slider.frame.width * 0.25, dy: 0)))
            guard slider.exists else {
                problem(at, "slider", "\(id) went away when dragged")
                alive("\(at): \(id)")
                continue
            }
            var moved = slider.value as? String
            var back = -slider.frame.width * 0.25
            if moved == before {
                // At the top of its range already (a default can be the end, as Out-of-gamut colour's 100 is for an
                // edit stored before Clip was the start): the other way.
                track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: back, dy: 0)))
                moved = slider.value as? String
                back = -back
            }
            if moved == before { problem(at, "slider", "\(slider.label) did not move (\(before ?? "?"))") }
            track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: back, dy: 0)))
            track.doubleTap()
            alive("\(at): \(slider.label)")
        }
    }

    /// Every word button and chip on the sheet that is safe to tap.
    private func choices(in at: String) {
        let sheetTop = app.windows.firstMatch.frame.height * 0.45
        // By name, not by place: a tap can add or remove buttons, and their places with them.
        var labels: [String] = []
        // Not the strip's groups: one scrolled out of the strip has no point to tap, and asking makes XCUITest fail.
        // From one snapshot of the screen: buttons read one by one by index vanish when the sheet redraws between
        // them, and asking a gone one fails the test ("No matches found for Element at index 40", 2026-12-16). Each
        // is checked again by its name before the tap.
        let window = app.windows.firstMatch.frame
        func walk(_ e: XCUIElementSnapshot) {
            if e.elementType == .button, e.isEnabled, !e.identifier.hasPrefix("group."),
               // Nor a control's ⓘ: it opens the glossary over the sheet (crawled on its own page, GlossaryPage).
               !e.identifier.hasPrefix("tab."), !e.identifier.hasPrefix("info."),
               // Nor a version's menu in History: it would stay open over the photo's controls (its choices are
               // LookToolsCrawl's).
               e.identifier != "version.menu",
               e.frame.minY > sheetTop, window.intersects(e.frame) {
                let label = e.label
                if !label.isEmpty, label.firstMatch(of: danger) == nil, !labels.contains(label) { labels.append(label) }
            }
            e.children.forEach(walk)
        }
        if let snapshot = try? app.snapshot() { walk(snapshot) }
        // Twelve tapped at most, of those a finger can reach now.
        var tapped = 0
        for label in labels where tapped < 12 {
            // Not the strip's group of the same name (Black and white's "Colour" chip and the Colour group).
            // A label that tells a time ("2 seconds ago · Checkpoint") reads otherwise a moment later: found by the rest
            // of it, so the row isn't lost between the list being read and the tap.
            let told = label.replacing(/[\\*?]/) { "\\" + $0.output }
                .replacing(/\d+ (second|minute|hour|day)s? ago|[Jj]ust now/, with: "*")
            let b = app.buttons.matching(NSPredicate(format: "label LIKE %@ AND NOT (identifier BEGINSWITH 'group.')", told)).firstMatch
            guard b.exists, b.isHittable else { continue }
            tapped += 1
            // Scrolled partly under the strip: brought up first, or the tap lands on the group there (History, at
            // the right hand's edge).
            let strip = app.buttons["group.rendering"]
            let upright = strip.exists && strip.frame.minY > app.windows.firstMatch.frame.height / 2
            if upright, b.frame.midY > strip.frame.minY - 2, !reach(b) {
                problem(at, "choice", "“\(label)” could not be reached")
                continue
            }
            press(b)
            // A value opened for typing: submit it as it stands, as a person does before the next control. With the
            // keyboard up the sheet is squeezed and the strip rides above it, so the next control can sit under the
            // strip, which would take the tap.
            if app.keyboards.count > 0 { app.typeText("\n") }
            dismissAlerts()
            alive("\(at): \(label)")
        }
    }

    private func choicesTapped(_ labels: [String]) {
        for label in labels { tapIfThere(app.buttons[label]) }
    }

    // MARK: Checks

    /// A screen: its screenshot, and Xcode's accessibility audit of it.
    private func look(_ at: String, audit: Bool = true) {
        alive(at)
        // Let sheets and transitions finish: an audit mid-animation reports clipped text and contrast that aren't.
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        shot(at)
        guard audit else { return }
        // What a setting does, said over the cameras' picture, goes by itself after 4 to 12 s: gone while the audit looked at it, it
        // failed the whole walk (the full suite of 2026-12-30, twice).
        let note = app.staticTexts["camera.note"].firstMatch
        if note.exists { _ = note.waitForNonExistence(timeout: 15) }
        var issues: [String] = []
        // XCTest's audit gives up past its own time limit (code -56) on a screen still busy, such as a row of video
        // thumbnails being made: tried once more, then noted with the screen's issues rather than as a problem.
        for attempt in 1...2 {
            issues = []
            do {
                try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription, .textClipped, .trait, .elementDetection]) { issue in
                    let element = issue.element.map { "“\($0.label.prefix(40))” (\($0.elementType.rawValue))" } ?? "a screen element"
                    issues.append("\(issue.compactDescription): \(element)")
                    return true  // noted here, not a test failure
                }
                break
            } catch let error as NSError where error.code == -56 {
                if attempt == 2 { issues.append("The audit didn't finish in XCTest's time, twice") } else { sleep(3) }
            } catch {
                problem(at, "audit failed", "\(error)")
                break
            }
        }
        if !issues.isEmpty { report.audits.append(Audit(at: at, issues: issues)) }
    }

    /// The app still running and showing a photo it could open; relaunched after a crash.
    private func alive(_ at: String) {
        report.steps += 1
        if app.state != .runningForeground {
            problem(at, "crash", "the app stopped (state \(app.state.rawValue))")
            launch(arguments)
        } else if app.staticTexts["Can’t open this photo"].exists {
            problem(at, "open", app.staticTexts.element(boundBy: 1).label)
        }
    }

    private func step(_ at: String, _ action: () -> Void) {
        action()
        alive(at)
    }

    private func problem(_ at: String, _ kind: String, _ detail: String) {
        report.problems.append(Problem(at: at, kind: kind, detail: String(detail.prefix(400))))
    }

    private func shot(_ at: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let file = String(format: "%03d-", report.shots.count) + at.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined() + ".png"
        report.shots.append(file)
        if let out { try? png.write(to: out.appendingPathComponent("shots").appendingPathComponent(file)) }
    }

    // MARK: Driving

    private func launch(_ args: [String]) {
        var args = args
        // The simulator's stand-in camera plays this take, and Record copies it (Camera.swift).
        if let take = ProcessInfo.processInfo.environment["TONALITE_STAND_IN_TAKE"], !take.isEmpty {
            args += ["-TonaliteStandInTake", take]
        }
        arguments = args
        app.terminate()
        app.launchArguments = args
        app.launch()
    }

    /// Taps the button named `id` (its label or identifier); one that is not there is a problem, not a stop.
    @discardableResult
    private func tap(_ id: String, at: String) -> Bool {
        let button = app.buttons[id].firstMatch
        guard button.waitForExistence(timeout: 3), button.isHittable else {
            problem(at, "missing", "no “\(id)” to tap")
            return false
        }
        press(button)
        return true
    }

    private func tapIfThere(_ element: XCUIElement) {
        if element.waitForExistence(timeout: 2), element.isHittable { press(element) }
    }

    private func tapIfEnabled(_ element: XCUIElement) {
        if element.exists, element.isEnabled, element.isHittable { press(element) }
    }

    /// A tap where the element is, which can't end the crawl: an element that stopped being tappable after it was
    /// checked (an alert came, a sheet moved) is a missed tap, not the end of the walk.
    private func press(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Back one page: the top page's back button, or, where iOS's glass button gives no point to tap, the swipe
    /// from the left edge a person can make.
    private func goBack() {
        if let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.last(where: { $0.isHittable }) {
            back.tap()
            return
        }
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
    }

    /// Whether the point of `element` a touch would land on (`down`, from its top, 0…1) is on the sheet: below the
    /// tabs (the tools scroll under them, and a touch there lands on a tab) and clear of the tool strip under it.
    private func onSheet(_ element: XCUIElement, down: CGFloat = 0.5) -> Bool {
        guard element.exists, element.isHittable else { return false }
        let y = element.frame.minY + element.frame.height * down
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")).firstMatch
        if tabs.exists, y < tabs.frame.maxY + 4 { return false }
        let strip = app.buttons["group.rendering"]
        guard strip.exists, strip.frame.width < strip.frame.height * 2 else { return true }
        return strip.frame.minY > app.windows.firstMatch.frame.height / 2 ? element.frame.maxY < strip.frame.minY - 2 : true
    }

    /// Scrolls the tool sheet up a little, in the strip beside the tools that always scrolls (Settings' hand).
    /// The drag starts in the tools, between the tabs and the strip: the strip's bar reaches well above its buttons,
    /// and a drag that starts on it scrolls nothing. (SwiftUI's scroll view isn't a scroll view to XCUITest.)
    private func scrollSheet(back: Bool = false) {
        let window = app.windows.firstMatch
        let strip = app.buttons["group.rendering"]
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")).firstMatch
        let bottom = strip.exists ? strip.frame.minY - 40 : window.frame.height * 0.8
        let top = tabs.exists ? tabs.frame.maxY + 8 : bottom - 120
        let span = max(bottom - top, 60)
        let from = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: window.frame.width - 20, dy: top + span * (back ? 0.2 : 0.8)))
        // Slowly, and held at the end: a quick drag flings the tools past the one wanted.
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: span * (back ? 0.6 : -0.6))),
                   withVelocity: XCUIGestureVelocity(150), thenHoldForDuration: 0.3)
    }

    /// Scrolls the tool sheet until `element` is in view: on, or back when it is above the tabs, or not there at all
    /// (a lazy grid drops what has scrolled far out of view). Gives up when a scroll moves nothing.
    private func reach(_ element: XCUIElement, down: CGFloat = 0.5) -> Bool {
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")).firstMatch
        var back = 0
        while !element.exists, back < 8 {
            scrollSheet(back: true)
            back += 1
        }
        // Up to 40 scrolls (Black and white's long panel in a short sheet is about 25), stopping when one moves nothing.
        for _ in 0..<40 {
            guard element.exists else { return false }
            if onSheet(element, down: down) { return true }
            let before = element.frame.minY
            // Scrolled past, under the tabs: back.
            let y = element.frame.minY + element.frame.height * down
            scrollSheet(back: tabs.exists && y < tabs.frame.maxY + 4)
            if element.frame.minY == before { break }
        }
        return onSheet(element, down: down)
    }

    private func dismissSheet() {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
    }

    private func dismissAlerts() {
        for alert in app.alerts.allElementsBoundByIndex { alert.buttons.allElementsBoundByIndex.last?.tap() }
        if app.sheets.count > 0 { app.sheets.firstMatch.buttons.allElementsBoundByIndex.last?.tap() }
    }

    /// The editor's picture counted in its histogram, within 30 s: the histogram shown first where it is hidden. The
    /// editor keeps it shown or hidden from one launch to the next (EditorModel's `showHistogram`), so a simulator
    /// another test left it hidden on (Stress's taps) would otherwise read as a photo that never opened.
    private func histogramCounted(_ histogram: XCUIElement) -> Bool {
        let button = app.buttons["Histogram"]
        guard waitUntil(30, { histogram.exists || button.exists }) else { return false }
        if !histogram.exists, !button.isSelected, button.isHittable { button.tap() }
        return histogram.waitForExistence(timeout: 30) && waitUntil(30, { (histogram.value as? String) != "Nothing counted yet" })
    }

    private func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    // MARK: The report

    func writeReport() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let json = try encoder.encode(report)
        var md = "# Crawl\n\n\(report.steps) steps, \(report.photos.count) photos, \(report.problems.count) problems, "
        md += "\(report.audits.reduce(0) { $0 + $1.issues.count }) accessibility issues.\n\n"
        if !report.photos.isEmpty {
            md += "## Time to the first picture\n\n"
            for p in report.photos { md += "- \(p.photo): \(p.firstPicture.map { String(format: "%.1f s", $0) } ?? "never")\n" }
            md += "\n"
        }
        md += "## Problems\n\n" + (report.problems.isEmpty ? "None.\n" : report.problems.map { "- **\($0.kind)** at \($0.at): \($0.detail)\n" }.joined())
        md += "\n## Accessibility\n\n"
        for a in report.audits {
            md += "### \(a.at)\n\n" + a.issues.map { "- \($0)\n" }.joined() + "\n"
        }
        if let out {
            try json.write(to: out.appendingPathComponent("report.json"))
            try Data(md.utf8).write(to: out.appendingPathComponent("report.md"))
        }
        let attachment = XCTAttachment(string: md)
        attachment.name = "report.md"
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: "Crawl report") { $0.add(attachment) }
    }
}
