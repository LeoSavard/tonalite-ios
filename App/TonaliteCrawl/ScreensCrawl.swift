// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The screens, sheets and menus that the walk (Crawl.swift) and the feature tests didn't reach (docs/TESTING.md, "The
// app's screens", lists every one and what reaches it): the import menu's sources, the waiting area's Clear and its
// drags into, over and under the storyline, the timeline's settings with the SDR A/B of an HDR timeline, its History
// page and that page's menus, an export and the exports list, the Videos page's names and long-press menu, Settings'
// Library with a drive, the camera's settings, Photos' Recent and a clip's own page. Odd text goes into every text field
// met on the way. Each test runs
// on a stand-in library of its own (StandIn.swift), so it may remove and export what it likes.
//
//   TONALITE_CRAWL_ONLY=ScreensCrawl dev/crawl

import XCTest

final class ScreensCrawl: XCTestCase {
    /// Text a name's field may not expect.
    private static let oddNames = ["🎬👩🏽‍🚀 مرحبا שלום", String(repeating: "A very long name ", count: 20), "a/b:c\\d\"e'f", "   "]

    // MARK: The import menu and the waiting area

    @MainActor
    func testTheImportMenu() throws {
        let s = try StandIn(self, "screens-import")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCTAssertTrue(s.tap("video.addVideo"), "no +")
        for id in ["video.import.photos", "video.import.takes", "video.import.files", "video.title"] {
            XCTAssertTrue(s.element(id).waitForExistence(timeout: 5), "the + menu has no \(id)")
        }
        XCTAssertFalse(s.element("video.import.server").exists, "Import from your server is offered though no server is paired")
        s.keep(self, "The import menu")

        // Photos' picker and Files', each opened and cancelled: nothing waits, the page is as it was.
        s.tap("video.import.photos")
        XCTAssertTrue(s.cancelPicker(), "Photos' picker didn't open, or couldn't be cancelled")
        XCTAssertTrue(s.tap("video.addVideo") && s.tap("video.import.files"), "no Import from Files")
        XCTAssertTrue(s.cancelPicker(), "Files' picker didn't open, or couldn't be cancelled")
        XCTAssertFalse(s.element("video.waiting.0").exists, "something waits after two cancelled pickers")
        XCTAssertTrue(s.element("video.play").isHittable, "the page isn't back after the pickers")

        // The takes: two chosen wait; Clear lets them go.
        XCTAssertTrue(TimelineImport.fromTakes(app, [0, 1]), "nothing waits after importing from the takes")
        XCTAssertTrue(s.element("video.waiting.1").exists, "the second clip doesn't wait")
        s.keep(self, "Two clips waiting")
        XCTAssertTrue(s.tap("video.waiting.clear"), "no Clear")
        XCTAssertTrue(s.element("video.waiting.0").waitForNonExistence(timeout: 5), "Clear left something waiting")

        // Text: a title waits; let go on the storyline it lies over it.
        XCTAssertTrue(s.tap("video.addVideo") && s.tap("video.title"), "no Text in the + menu")
        XCTAssertTrue(s.element("video.waiting.0").waitForExistence(timeout: 5), "no title waits")
        let overlays = s.count("video.overlay.")
        carry(s, to: CGPoint(x: s.element("video.timeline").frame.midX + 30, y: app.buttons["video.item.0"].frame.midY))
        XCTAssertEqual(s.count("video.overlay."), overlays + 1, "the title let go on the storyline isn't over it")
        XCTAssertEqual(s.count("video.item."), 3, "the storyline changed when a title was let go on it")
        XCTAssertNotNil(s.clock(), "the time doesn't read as a time: \(s.element("video.time").label)")
    }

    @MainActor
    func testFromTheWaitingAreaOntoTheTimeline() throws {
        let s = try StandIn(self, "screens-waiting")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCTAssertTrue(app.buttons["video.overlay.2"].waitForExistence(timeout: 10), "the stand-in timeline's overlays are not shown")
        XCTAssertTrue(TimelineImport.fromTakes(app, [0, 1, 2]), "nothing waits after importing")
        let timeline = s.element("video.timeline").frame
        let story = app.buttons["video.item.0"].frame.midY
        let length = s.clock()?.length ?? 0

        // Into the storyline, at its end.
        carry(s, to: CGPoint(x: timeline.maxX - 12, y: story))
        XCTAssertTrue(app.buttons["video.item.3"].waitForExistence(timeout: 5), "the clip let go on the storyline isn't in it")
        XCTAssertGreaterThan(s.clock()?.length ?? 0, length, "the timeline isn't longer with a fourth clip")

        // Others wait: the timeline stays where it is, for the next one to be let go where it is seen.
        XCTAssertEqual(s.element("video.timeline").frame, timeline, "the timeline moved with clips still waiting")

        // Over it: on the ruler, a lane of its own above the others.
        carry(s, to: CGPoint(x: timeline.midX + 30, y: timeline.minY + 6))
        XCTAssertEqual(s.count("video.overlay."), 4, "the clip let go above the lanes isn't an overlay")
        XCTAssertTrue(overlayLabels(s).contains { $0.contains("lane 3") }, "no overlay on a third lane: \(overlayLabels(s))")

        // Under it: at the timeline's foot.
        carry(s, to: CGPoint(x: timeline.midX + 30, y: timeline.maxY - 5))
        XCTAssertEqual(s.count("video.overlay."), 5, "the clip let go under the storyline isn't an overlay")
        XCTAssertEqual(overlayLabels(s).filter { $0.contains("under the storyline") }.count, 2, "the lanes under: \(overlayLabels(s))")
        s.keep(self, "Lanes over and under the storyline")
        XCTAssertFalse(s.element("video.waiting.0").exists, "a placed clip still waits")

        // Let go off the timeline: it waits still, nothing is placed.
        XCTAssertTrue(TimelineImport.fromTakes(app, [0]), "nothing waits after importing again")
        carry(s, to: CGPoint(x: s.element("video.viewer").frame.midX, y: s.element("video.viewer").frame.midY))
        XCTAssertTrue(s.element("video.waiting.0").exists, "a clip let go off the timeline is lost")
        XCTAssertEqual(s.count("video.overlay."), 5, "a clip let go off the timeline was placed")
        XCTAssertEqual(s.count("video.item."), 4, "a clip let go off the timeline went into the storyline")

        // It all plays: the playhead moves, the page stays.
        s.tap("video.play")
        s.pause(1.5)
        s.tap("video.play")
        XCTAssertGreaterThan(s.clock()?.at ?? 0, 0, "the timeline didn't play: \(s.element("video.time").label)")
    }

    // MARK: The timeline's settings

    @MainActor
    func testTheTimelineSettings() throws {
        let s = try StandIn(self, "screens-settings")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCTAssertTrue(s.tap("video.settings") && s.element("timeline.done").waitForExistence(timeout: 5), "the settings didn't open")

        // An HDR timeline (as a new one is) offers the A/B for its SDR clips; an SDR one has no use for it.
        let ab = app.buttons["timeline.sdrAB"].firstMatch
        XCTAssertTrue(s.reach(ab), "an HLG timeline has no SDR A/B")
        s.choose("timeline.sdrAB", "B: as on an SDR screen")
        XCTAssertTrue(ab.label.contains("B: as on an SDR screen") || (ab.value as? String)?.contains("B:") == true, "the A/B after B: \(ab.label)")
        s.keep(self, "The SDR A/B of an HDR timeline")
        s.choose("timeline.colour", "Rec. 709")
        XCTAssertTrue(ab.waitForNonExistence(timeout: 3), "a Rec. 709 timeline still offers the SDR A/B")
        s.choose("timeline.colour", "Rec. 2100 PQ")
        XCTAssertTrue(s.reach(ab), "a PQ timeline has no SDR A/B")
        // H.264 is 8-bit: with HDR the page says so.
        s.choose("timeline.videoCodec", "H.264")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'H.264 is 8-bit'")).firstMatch.waitForExistence(timeout: 3),
                      "nothing says H.264 can't hold an HDR timeline")
        s.choose("timeline.colour", "Rec. 709")
        s.choose("timeline.audioCodec", nil)
        s.choose("timeline.sampleRate", nil)

        // A size of one's own, with what a size's field may not expect.
        s.choose("timeline.shape", "Custom")
        let width = app.textFields["timeline.width"].firstMatch, height = app.textFields["timeline.height"].firstMatch
        XCTAssertTrue(s.reach(width), "Custom shows no width")
        for (w, h) in [("", "720"), ("0", "0"), ("99999999999999999999", "5"), ("-40", "1e9"), ("🎬", "½"), ("12345", "17"), ("1281", "721")] {
            width.tap()
            s.retype(w)
            height.tap()
            s.retype(h)
            XCTAssertTrue(s.tap("timeline.applySize"), "no Apply the size")
            s.pause(0.4)
            XCTAssertEqual(app.state, .runningForeground, "the app stopped on a size of “\(w)” × “\(h)”")
            // What the fields show after is a size the app can make: whole numbers within its limits.
            if let gotW = Int(width.value as? String ?? ""), let gotH = Int(height.value as? String ?? ""), Int(w) != nil, Int(h) != nil {
                XCTAssertTrue((16...8192).contains(gotW) && (16...8192).contains(gotH), "“\(w)” × “\(h)” became \(gotW) × \(gotH)")
            }
        }
        s.choose("timeline.fps", nil)
        s.choose("timeline.fill", nil)
        s.keep(self, "A custom size")
        XCTAssertTrue(s.tap("timeline.done"), "no Done")

        // Back on the page: the picture and the timeline are there, and it plays.
        XCTAssertTrue(s.element("video.viewer").waitForExistence(timeout: 5), "no picture after the settings")
        XCTAssertNotNil(s.clock(), "the time doesn't read as a time: \(s.element("video.time").label)")
        XCTAssertTrue(app.buttons["video.play"].isEnabled && app.buttons["video.play"].isHittable, "Play can't be pressed after the settings")
        s.tap("video.play")
        s.pause(1.2)
        s.tap("video.play")
        XCTAssertEqual(app.state, .runningForeground, "the app stopped playing a timeline of a custom size")
    }

    // MARK: The timeline's History

    @MainActor
    func testTheTimelineHistory() throws {
        let s = try StandIn(self, "screens-history")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        // Two changes: two versions after the first.
        let remove = app.buttons["video.remove"]
        XCTAssertTrue(app.buttons["video.item.2"].waitForExistence(timeout: 10), "the stand-in timeline's clips are not shown")
        app.buttons["video.item.2"].tap()
        remove.tap()
        XCTAssertTrue(app.buttons["video.item.2"].waitForNonExistence(timeout: 3), "the clip stayed")
        app.buttons["video.overlay.0"].tap()
        remove.tap()
        s.pause(0.8)
        XCTAssertEqual(s.count("video.overlay."), 2, "the overlay stayed")

        XCTAssertTrue(s.tap("video.history") && app.navigationBars["History"].waitForExistence(timeout: 8), "History didn't open")
        let rows = app.descendants(matching: .any).matching(identifier: "version.row")
        XCTAssertGreaterThanOrEqual(rows.count, 3, "History lists \(rows.count) versions after two changes")
        s.keep(self, "The timeline's History")

        // The ⋯ of a version: Open, Name…, Delete later versions….
        let menus = app.buttons.matching(identifier: "version.menu")
        XCTAssertGreaterThanOrEqual(menus.count, 3, "not every version has a ⋯")
        menus.element(boundBy: 0).tap()
        for label in ["Open", "Name…", "Delete later versions…"] {
            XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 4), "the version's menu has no “\(label)”")
        }
        s.keep(self, "A version's menu")
        // Named, with a name of every kind.
        app.buttons["Name…"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Name this version"].waitForExistence(timeout: 5), "no alert to name the version")
        app.typeText(Self.oddNames[0])
        app.alerts.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '🎬'")).firstMatch.waitForExistence(timeout: 5),
                      "the version's name isn't shown")
        for name in Self.oddNames.dropFirst() {
            menus.element(boundBy: 0).tap()
            let rename = app.buttons.matching(NSPredicate(format: "label IN {'Name…', 'Rename…'}")).firstMatch
            XCTAssertTrue(rename.waitForExistence(timeout: 4), "no Name… or Rename… in the version's menu")
            rename.tap()
            XCTAssertTrue(app.alerts["Name this version"].waitForExistence(timeout: 5), "no alert to rename the version")
            s.retype(name)
            app.alerts.buttons["Save"].firstMatch.tap()
            s.pause(0.5)
            XCTAssertEqual(app.state, .runningForeground, "the app stopped on a version named “\(name.prefix(20))”")
        }
        XCTAssertGreaterThanOrEqual(rows.count, 3, "a version went with its name")

        // Held: the same menu. An earlier version opened is the timeline again.
        var opened = false
        for n in 0..<rows.count where !opened {
            rows.element(boundBy: n).press(forDuration: 1.0)
            let open = app.buttons["Open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 4), "holding a version shows no menu")
            if open.isEnabled {
                open.tap()
                opened = true
            } else {
                s.dismissMenu(open)
            }
        }
        XCTAssertTrue(opened, "no version but the current one can be opened")
        s.pause(0.8)
        // Delete later versions…, where a version has some after it.
        var deleted = false
        for n in 0..<menus.count where !deleted {
            menus.element(boundBy: n).tap()
            let later = app.buttons["Delete later versions…"].firstMatch
            XCTAssertTrue(later.waitForExistence(timeout: 4), "the version's menu didn't open")
            if later.isEnabled {
                later.tap()
                let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete ' AND label ENDSWITH ' versions'")).firstMatch
                XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before deleting the later versions")
                confirm.tap()
                deleted = true
            } else {
                s.dismissMenu(later)
            }
        }
        XCTAssertTrue(deleted, "no version has later versions to delete")
        s.pause(0.8)
        XCTAssertLessThan(rows.count, 4, "the later versions stayed")
        app.buttons["Done"].firstMatch.tap()
        // The page shows the version opened: more than the two clips and two overlays of the last change.
        XCTAssertTrue(s.element("video.timeline").waitForExistence(timeout: 5), "the page is gone after History")
        XCTAssertTrue(s.count("video.overlay.") == 3 || s.count("video.item.") == 3, "the page doesn't show the version opened")
        XCTAssertNotNil(s.clock(), "the time doesn't read as a time: \(s.element("video.time").label)")
    }

    // MARK: An export and the exports list

    @MainActor
    func testAnExportAndTheExportsList() throws {
        let s = try StandIn(self, "screens-export")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        // Small and in SDR, which a simulator can encode.
        XCTAssertTrue(s.smallAndSDR(), "the timeline's settings couldn't be set")

        // Nothing exported yet.
        XCTAssertTrue(s.tap("video.project") && s.tap("video.exports"), "no Exports in the ⋯ menu")
        XCTAssertTrue(app.staticTexts["Nothing exported yet."].waitForExistence(timeout: 5), "the exports list of a new timeline")
        app.buttons["Done"].firstMatch.tap()

        let export = app.buttons["video.export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5) && export.isEnabled, "Export can't be pressed")
        export.tap()
        if let said = s.exportEnds() { return XCTFail("the export: \(said)") }
        let made = (try? FileManager.default.contentsOfDirectory(atPath: s.library.appendingPathComponent("Exports").path)) ?? []
        XCTAssertEqual(made.filter { $0.hasSuffix(".mov") }.count, 1, "the exports folder after one export: \(made)")

        // The list: the film, played and shared.
        XCTAssertTrue(s.tap("video.project") && s.tap("video.exports"), "no Exports in the ⋯ menu")
        let play = app.buttons["export.play"].firstMatch, share = app.buttons["export.share"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5) && share.exists, "the export isn't listed")
        s.keep(self, "The exports list")
        play.tap()
        // The player's sheet covers the list.
        var covered = false
        for _ in 0..<20 where !covered {
            s.pause(0.25)
            covered = !share.isHittable
        }
        XCTAssertTrue(covered, "Play opened no player over the exports list")
        s.pause(1.5)
        XCTAssertEqual(app.state, .runningForeground, "the app stopped playing an export")
        s.keep(self, "An export played")
        XCTAssertFalse(app.otherElements["ActivityListView"].exists, "Play opened the share sheet too")
        // The player's sheet let go by a swipe down; never a swipe once the list is back, which would let the list go.
        for _ in 0..<3 where !share.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
            s.pause(1.2)
        }
        XCTAssertTrue(share.exists && share.isHittable, "the exports list isn't back after the player")
        share.tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 15), "the share sheet didn't open")
        let close = app.buttons["header.closeButton"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() } else { app.buttons["Close"].firstMatch.tap() }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), "the share sheet stayed")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(s.element("video.play").waitForExistence(timeout: 5), "the page is gone after the exports")
    }

    // MARK: The Videos page

    @MainActor
    func testTheVideosPage() throws {
        let s = try StandIn(self, "screens-videos")
        let app = s.app
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        // The row of cards is lazy: the cards in the tree are the ones near the screen, so the count of timelines is
        // the library's own files.
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'videos.timeline.'"))
        let folder = s.library.appendingPathComponent("Projects")
        func timelines() -> Int {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.count
        }
        XCTAssertEqual(cards.count, 1, "the stand-in library's one timeline")
        XCTAssertEqual(timelines(), 1, "the stand-in library's one timeline, in its folder")

        // New timelines under names of every kind: each opens, its page whole, and has a card with a name.
        for (n, name) in Self.oddNames.enumerated() {
            XCTAssertTrue(s.tap("videos.newTimeline") && app.alerts.firstMatch.waitForExistence(timeout: 5), "nothing asks the new timeline's name")
            s.retype(name)
            app.alerts.buttons["Create"].firstMatch.tap()
            XCTAssertTrue(s.element("video.timeline").waitForExistence(timeout: 10), "a timeline named “\(name.prefix(20))” didn't open")
            for id in ["video.play", "video.addVideo", "video.project", "video.settings"] {
                XCTAssertTrue(s.element(id).isHittable, "\(id) can't be reached on a timeline named “\(name.prefix(20))”")
            }
            XCTAssertNotNil(s.clock(), "the time of an empty timeline: \(s.element("video.time").label)")
            if n == 1 { s.keep(self, "A timeline with a very long name") }
            // Renamed in turn, from the ⋯ menu.
            XCTAssertTrue(s.tap("video.project") && s.tap("video.rename"), "no Rename in the ⋯ menu")
            XCTAssertTrue(app.alerts["Name of the timeline"].waitForExistence(timeout: 5), "nothing asks the name")
            s.retype(Self.oddNames[(n + 1) % Self.oddNames.count])
            app.alerts.buttons["Rename"].firstMatch.tap()
            s.pause(0.5)
            XCTAssertTrue(s.element("video.play").isHittable, "the page after a rename")
            app.buttons.matching(identifier: "BackButton").firstMatch.tap()
            XCTAssertTrue(s.element("videos.newTimeline").waitForExistence(timeout: 10), "no way back to Videos")
            XCTAssertEqual(timelines(), n + 2, "the library's timelines after \(n + 1) new ones")
            XCTAssertGreaterThanOrEqual(cards.count, min(n + 2, 2), "the timelines shown after \(n + 1) new ones")
        }
        for card in cards.allElementsBoundByIndex { XCTAssertFalse(card.label.trimmingCharacters(in: .whitespaces).isEmpty, "a timeline's card has no name") }
        s.keep(self, "Timelines with odd names")

        // Held: Delete the timeline, asked once more.
        let before = timelines()
        cards.element(boundBy: 0).press(forDuration: 1.0)
        let delete = app.buttons["Delete the timeline"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "holding a timeline's card shows no menu")
        delete.tap()
        let confirm = app.buttons["Delete the timeline"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before deleting a timeline")
        confirm.tap()
        s.pause(1)
        XCTAssertEqual(timelines(), before - 1, "the timeline wasn't deleted")

        // The clips: one held (no menu without a server, and no harm), one opened.
        let clip = app.buttons["videos.clip.0"].firstMatch
        for _ in 0..<4 where !clip.isHittable { app.swipeUp() }
        XCTAssertTrue(clip.waitForExistence(timeout: 5), "the stand-in library's clips are not listed")
        clip.press(forDuration: 1.0)
        s.pause(0.5)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14)).tap()
        s.pause(0.8)
        XCTAssertEqual(app.state, .runningForeground, "the app stopped when a clip was held")
    }

    @MainActor
    func testUndoRedoAndSplit() throws {
        let s = try StandIn(self, "screens-undo")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        let undo = app.buttons["video.undo"], redo = app.buttons["video.redo"]
        XCTAssertTrue(app.buttons["video.item.2"].waitForExistence(timeout: 10), "the stand-in timeline's clips are not shown")
        // Undo may be on with nothing done here: it goes back along the timeline's versions after the page was opened
        // again (the web's 5e3dd4a, 2026-12-22), and the stand-in timeline has some.
        XCTAssertFalse(redo.isEnabled, "Redo is on with nothing undone")
        // Cut at the very start: refused, in words.
        app.buttons["video.item.0"].tap()
        s.tap("video.split")
        XCTAssertTrue(app.alerts["Can’t do that"].waitForExistence(timeout: 5), "a cut at a clip's first frame says nothing")
        app.alerts.buttons["OK"].firstMatch.tap()
        // Played for a moment, then cut: four clips. Undo: three. Redo: four. The playhead has gone as far as the
        // time between the two presses and no farther, however long the Mac took over them (3.8 s once, busy with
        // another build, where 1.5 s was meant: so no fixed place is asked of it).
        let began = Date()
        s.tap("video.play")
        s.pause(1)
        s.tap("video.play")
        let played = Date().timeIntervalSince(began)
        s.pause(0.5)
        let at = s.clock()?.at ?? 0, length = s.clock()?.length ?? 0
        XCTAssertTrue(at > 0.2 && at <= played + 0.3 && at < length,
                      "the playhead after at most \(String(format: "%.1f", played)) s of play: \(s.element("video.time").label)")
        s.pause(0.6)
        XCTAssertEqual(s.clock()?.at ?? -1, at, accuracy: 0.011, "the playhead moves after Pause")
        s.tap("video.split")
        // Stopped by chance within a frame of where two clips meet, there is nothing to cut, and the page says so (2026-12-25,
        // on a busy Mac): played a little farther, then cut.
        if app.alerts["Can’t do that"].waitForExistence(timeout: 2) {
            app.alerts.buttons["OK"].firstMatch.tap()
            s.tap("video.play")
            s.pause(0.4)
            s.tap("video.play")
            s.pause(0.5)
            s.tap("video.split")
        }
        XCTAssertTrue(app.buttons["video.item.3"].waitForExistence(timeout: 5), "the cut made no fourth clip")
        XCTAssertTrue(undo.isEnabled, "Undo is off after a cut")
        undo.tap()
        XCTAssertTrue(app.buttons["video.item.3"].waitForNonExistence(timeout: 5), "Undo left the cut")
        XCTAssertTrue(redo.isEnabled, "Redo is off after Undo")
        redo.tap()
        XCTAssertTrue(app.buttons["video.item.3"].waitForExistence(timeout: 5), "Redo didn't cut again")
        // Undo and Redo pressed fast, many times: the storyline is one of the two, and the page holds.
        for _ in 0..<6 {
            if undo.isEnabled { undo.tap() }
            if redo.isEnabled { redo.tap() }
        }
        s.pause(0.8)
        XCTAssertTrue([3, 4].contains(s.count("video.item.")), "the storyline after Undo and Redo: \(s.count("video.item.")) clips")
        XCTAssertNotNil(s.clock(), "the time doesn't read as a time: \(s.element("video.time").label)")
    }

    // MARK: Settings

    @MainActor
    func testSettingsLibraryWithADrive() throws {
        let drive = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("tonalite-stress/drive-screens", isDirectory: true)
        try? FileManager.default.removeItem(at: drive)
        addTeardownBlock { try? FileManager.default.removeItem(at: drive) }
        let s = try StandIn(self, "screens-library", arguments: ["-TonaliteDrive", drive.path])
        let app = s.app
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 40), "no Settings")
        settings.tap()
        // The build at the top (the owner, 2026-12-19), stamped by dev/stamp or Xcode Cloud.
        let build = app.staticTexts["settings.build"].firstMatch
        XCTAssertTrue(build.waitForExistence(timeout: 5), "no build line at the top of Settings")
        XCTAssertTrue(build.label.hasPrefix("Version "), "the build line: \(build.label)")
        let where_ = app.staticTexts["settings.library.where"].firstMatch
        for _ in 0..<8 where !where_.exists { app.swipeUp() }
        XCTAssertTrue(where_.waitForExistence(timeout: 5), "no Library in Settings")
        XCTAssertTrue(where_.label.contains("drive-screens"), "the library: \(where_.label)")

        // Another folder: Files' picker, cancelled; the drive stays.
        let choose = app.buttons["settings.library.choose"].firstMatch
        XCTAssertTrue(s.reach(choose), "no Choose another folder")
        choose.tap()
        XCTAssertTrue(s.cancelPicker(), "Files' picker for a folder didn't open, or couldn't be cancelled")
        XCTAssertTrue(where_.label.contains("drive-screens"), "the library after a cancelled picker: \(where_.label)")

        // What is on the phone moved to the drive, asked first: the files are there, and the timeline still finds them.
        let move = app.buttons["settings.library.move"].firstMatch
        XCTAssertTrue(s.reach(move), "no Move to the drive")
        move.tap()
        // The question's own button ("Move 333 KB"), not the page's under it.
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Move ' AND identifier != 'settings.library.move'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before the move")
        s.keep(self, "Before the move to the drive")
        confirm.tap()
        XCTAssertTrue(move.waitForNonExistence(timeout: 60), "the move didn't end: \(move.exists ? move.label : "")")
        let moved = (try? FileManager.default.contentsOfDirectory(atPath: drive.appendingPathComponent("Videos").path)) ?? []
        XCTAssertEqual(moved.filter { $0.hasSuffix(".mov") }.count, 3, "the drive's Videos after the move: \(moved)")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: s.library.appendingPathComponent("Videos").path)) ?? []
        XCTAssertTrue(left.filter { $0.hasSuffix(".mov") }.isEmpty, "the phone's Videos after the move: \(left)")
        app.buttons.matching(identifier: "BackButton").firstMatch.tap()
        XCTAssertTrue(s.openTimeline(), "the timeline didn't open after the move")
        XCTAssertTrue(app.buttons["video.item.2"].waitForExistence(timeout: 10), "the timeline lost its clips in the move")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'missing'")).firstMatch.exists, "clips are said to be missing after the move")
        s.tap("video.play")
        s.pause(1.2)
        s.tap("video.play")
        XCTAssertGreaterThan(s.clock()?.at ?? 0, 0, "the timeline doesn't play from the drive: \(s.element("video.time").label)")
        app.buttons.matching(identifier: "BackButton").firstMatch.tap()
        XCTAssertTrue(s.element("videos.newTimeline").waitForExistence(timeout: 10), "no way back to Videos")
        app.buttons.matching(identifier: "BackButton").firstMatch.tap()

        // Use this iPhone: the drive let go.
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "no way back to Home")
        settings.tap()
        for _ in 0..<8 where !where_.exists { app.swipeUp() }
        let phone = app.buttons["settings.library.phone"].firstMatch
        XCTAssertTrue(s.reach(phone), "no Use this iPhone")
        phone.tap()
        s.pause(0.5)
        XCTAssertFalse(where_.label.contains("drive-screens"), "the library after Use this iPhone: \(where_.label)")
        XCTAssertFalse(phone.exists, "Use this iPhone stays with no drive")
    }

    @MainActor
    func testTheCameraSettings() throws {
        let s = try StandIn(self, "screens-camera")
        let app = s.app
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 40), "no Settings")
        settings.tap()
        let camera = s.element("settings.camera")
        for _ in 0..<8 where !camera.exists || !camera.isHittable { app.swipeUp() }
        XCTAssertTrue(camera.waitForExistence(timeout: 5), "no Camera in Settings")
        camera.tap()
        // Where takes are developed: each choice in turn.
        let develop = app.buttons["camera.developWhere"].firstMatch
        XCTAssertTrue(s.reach(develop), "no Develop in the camera's settings")
        for _ in 0..<3 { s.choose("camera.developWhere", nil) }
        s.keep(self, "The camera's settings")
        // Reset to defaults: pressed, and pressed again.
        let reset = app.buttons["camera.reset"].firstMatch
        XCTAssertTrue(s.reach(reset), "no Reset to defaults")
        reset.tap()
        reset.tap()
        s.pause(0.5)
        XCTAssertEqual(app.state, .runningForeground, "the app stopped on Reset to defaults")
        app.buttons.matching(identifier: "BackButton").firstMatch.tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 5), "no way back to Settings")
    }

    // MARK: Photos' Recent and a clip's page

    @MainActor
    func testPhotosRecent() throws {
        let s = try StandIn(self, "screens-recent", recent: 3)
        let app = s.app
        XCTAssertTrue(s.tap("home.photos", within: 40) && s.element("open.photos").waitForExistence(timeout: 10), "Photos didn't open")
        let tiles = app.buttons.matching(identifier: "recent.photo")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), "Recent is empty on a library with three photos")
        XCTAssertEqual(tiles.count, 3, "Recent's photos")
        // Held: Remove from Recent.
        tiles.element(boundBy: 0).press(forDuration: 1.0)
        let forget = app.buttons["Remove from Recent"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "holding a photo of Recent shows no menu")
        s.keep(self, "A recent photo's menu")
        forget.tap()
        s.pause(1)
        XCTAssertEqual(tiles.count, 2, "Recent after one was removed")
        // One opened, then closed: it is first in Recent, and there are two still.
        tiles.element(boundBy: 1).tap()
        let tools = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 60), "a photo of Recent didn't open")
        let back = app.buttons["Back to Tonalité"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "no way back from the photo")
        back.tap()
        XCTAssertTrue(s.element("open.photos").waitForExistence(timeout: 10), "Photos isn't back")
        XCTAssertEqual(tiles.count, 2, "Recent after a photo was opened and closed")
        // Select: one ticked, then Cancel.
        XCTAssertTrue(s.tap("recent.select"), "no Select")
        tiles.element(boundBy: 0).tap()
        XCTAssertTrue(tiles.element(boundBy: 0).isSelected, "a photo tapped under Select isn't ticked")
        s.keep(self, "A photo ticked in Recent")
        XCTAssertTrue(s.tap("recent.select"), "no Cancel")
        XCTAssertFalse(tiles.element(boundBy: 0).isSelected, "Cancel left a photo ticked")
    }

    @MainActor
    func testAClipsPage() throws {
        let s = try StandIn(self, "screens-clip")
        let app = s.app
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        // The two ways in: Photos' picker and Files', each opened and cancelled.
        XCTAssertTrue(s.tap("video.add.photos"), "no From Photos on the Videos page")
        XCTAssertTrue(s.cancelPicker(), "Photos' picker didn't open, or couldn't be cancelled")
        XCTAssertTrue(s.tap("video.add.files"), "no From Files on the Videos page")
        XCTAssertTrue(s.cancelPicker(), "Files' picker didn't open, or couldn't be cancelled")

        // A clip's own page: its sound off and on, its menu, the video deleted after a question.
        let clip = app.buttons["videos.clip.0"].firstMatch
        XCTAssertTrue(s.reach(clip), "the stand-in library's clips are not listed")
        // The grid is lazy: the clips in the tree are those near the screen, so their count is the library's own files.
        func videos() -> Int {
            ((try? FileManager.default.contentsOfDirectory(atPath: s.library.appendingPathComponent("Videos").path)) ?? []).filter { !$0.hasPrefix(".") }.count
        }
        XCTAssertEqual(videos(), 3, "the stand-in library's clips")
        clip.tap()
        let mute = s.element("clip.mute")
        XCTAssertTrue(mute.waitForExistence(timeout: 15), "the clip's page didn't open")
        mute.tap()
        mute.tap()
        s.keep(self, "A clip's page")
        XCTAssertTrue(s.tap("clip.menu"), "the clip's page has no menu")
        let delete = app.buttons["Delete this video"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "the clip's menu has no Delete this video")
        delete.tap()
        let confirm = app.buttons["Delete the video"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "nothing asks before a video is deleted")
        confirm.tap()
        XCTAssertTrue(s.element("videos.newTimeline").waitForExistence(timeout: 10), "the Videos page isn't back after the video was deleted")
        s.pause(1)
        XCTAssertEqual(videos(), 2, "the clips after one was deleted")

        // The timeline that used it (the video is taken out of it) opens still, and the page holds.
        app.swipeDown()
        XCTAssertTrue(s.tap("videos.timeline.0") && s.element("video.timeline").waitForExistence(timeout: 20), "the timeline of a deleted clip didn't open")
        s.pause(1.5)
        XCTAssertEqual(app.state, .runningForeground, "the app stopped on a timeline whose clip was deleted")
        XCTAssertNotNil(s.clock(), "the time doesn't read as a time: \(s.element("video.time").label)")
        s.keep(self, "A timeline whose clip was deleted")
        let play = app.buttons["video.play"].firstMatch
        if play.isEnabled {
            play.tap()
            s.pause(1.5)
            XCTAssertEqual(app.state, .runningForeground, "the app stopped playing a timeline whose clip was deleted")
            if play.exists { play.tap() }
        }
        XCTAssertTrue(s.element("video.timeline").exists, "the page is gone")
    }

    // MARK: Helpers

    /// The first waiting piece held and carried to `point` of the screen.
    @MainActor
    private func carry(_ s: StandIn, to point: CGPoint) {
        let piece = s.element("video.waiting.0")
        guard piece.waitForExistence(timeout: 10) else { return XCTFail("nothing waits to be carried") }
        let origin = s.app.coordinate(withNormalizedOffset: .zero)
        piece.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: origin.withOffset(CGVector(dx: point.x, dy: point.y)))
        s.pause(1)
    }

    @MainActor
    private func overlayLabels(_ s: StandIn) -> [String] {
        s.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video.overlay.'")).allElementsBoundByIndex.map(\.label)
    }
}
