// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Regression tests of the screens (docs/TESTING.md, "The app's screens"): each is a bug the stress test (Stress.swift),
// the walk or a reading of the code found, kept as the fewest steps that show it. Each fails on the app as it was before
// its fix. They run on a stand-in library (StandIn.swift):
//
//   TONALITE_CRAWL_ONLY=Regress dev/crawl

import AVFoundation
import XCTest

final class Regress: XCTestCase {
    /// Every change made on a timeline's page let go what a box had chosen, though a tap alone should (docs/
    /// VIDEO-EDITOR.md, "The box"): the page took each of its own saves for a change come in from another device,
    /// since a save stamps the timeline and the page's copy had the stamp before (VideoEditor.swift, `VideoModel.keep`).
    /// Here: a box over two overlays, one held and carried aside; both move, and both are chosen still.
    @MainActor
    func testTheBoxStaysAfterAMove() throws {
        let s = try StandIn(self, "regress-move")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        let over = app.buttons["video.overlay.0"], under = app.buttons["video.overlay.2"], bin = app.buttons["video.remove"]
        XCTAssertTrue(under.waitForExistence(timeout: 10), "the stand-in timeline's three overlays are not shown")
        let before = (over: over.label, under: under.label)
        box(s, down: under)
        s.keep(self, "The box chose them")
        XCTAssertTrue(over.isSelected && under.isSelected, "the box didn't choose the overlay over the storyline and the one under it")
        let chosen = bin.label
        XCTAssertTrue(chosen.hasSuffix(" chosen"), "the bin, with a box's choice: \(chosen)")

        // One of them held and carried forty points to the right: both move.
        let hold = over.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        hold.press(forDuration: 0.7, thenDragTo: hold.withOffset(CGVector(dx: 40, dy: 0)))
        s.pause(1.2)
        XCTAssertNotEqual(over.label, before.over, "the overlay held didn't move")
        XCTAssertNotEqual(under.label, before.under, "the other overlay chosen didn't move with it")
        s.keep(self, "After the move")
        XCTAssertTrue(over.isSelected && under.isSelected, "the box's choice was let go by the move")
        XCTAssertEqual(bin.label, chosen, "the bin after the move")
    }

    /// What a box chose on the timeline is known by its place in lists: kept through Undo, Redo or a version opened,
    /// it named other clips, the bin removed clips nobody had chosen, and a place past its list's end stopped the app
    /// (VideoEditor.swift, `VideoModel.chooseNothing`). Until the page stopped taking its own saves for another
    /// device's (the test above) that hid this: the choice was let go a moment after every change. Here: an overlay
    /// removed, brought back by Undo, taken in by a box with the others, removed again by Redo, then the bin.
    @MainActor
    func testTheBoxAfterRedo() throws {
        let s = try StandIn(self, "regress-box")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        let last = app.buttons["video.overlay.2"]
        XCTAssertTrue(last.waitForExistence(timeout: 10), "the stand-in timeline's three overlays are not shown")
        last.tap()
        let remove = app.buttons["video.remove"]
        remove.tap()
        XCTAssertFalse(last.waitForExistence(timeout: 2), "the overlay stayed")
        app.buttons["video.undo"].tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5), "Undo didn't bring the overlay back")

        box(s, down: last)
        s.keep(self, "The box chose them")
        XCTAssertTrue(last.isSelected, "the box didn't choose the last overlay")
        XCTAssertTrue(remove.label.hasSuffix(" chosen"), "the bin, with a box's choice: \(remove.label)")

        // Redo removes the last overlay again: what the box chose is of the timeline as it was.
        app.buttons["video.redo"].tap()
        XCTAssertFalse(last.waitForExistence(timeout: 2), "Redo didn't remove the overlay again")
        s.pause(0.5)
        let clips = s.count("video.item.")
        XCTAssertFalse(remove.isEnabled, "after Redo the bin still reads “\(remove.label)”: a choice made on the timeline as it was")
        if remove.isEnabled {
            remove.tap()
            s.pause(1)
        }
        XCTAssertEqual(app.state, .runningForeground, "the app stopped when the bin was pressed")
        XCTAssertEqual(s.count("video.item."), clips, "the bin removed clips nobody chose")
        XCTAssertEqual(s.count("video.overlay."), 2, "the overlays after Redo")
    }

    /// Export pressed twice at once began two exports of the same film under the same name, each removing the file
    /// the other was writing (VideoEditor.swift, `VideoModel.export`): twice the work and the memory of an export, and
    /// then “Can’t do that”, with AVFoundation's own words under it (“Cannot Save … The requested file name is already
    /// in use”). Export stays in its place until the film's composition is made, which takes longer the more pieces
    /// the timeline has: so a timeline of forty pieces here, and two presses a twentieth of a second apart. The exports
    /// folder is watched from the Mac while the export runs: one file is made, once, as long as the timeline, and
    /// nothing complains.
    @MainActor
    func testExportPressedTwice() throws {
        let s = try StandIn(self, "regress-export", crowded: true)
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCTAssertTrue(s.smallAndSDR(), "the timeline's settings couldn't be set")
        let length = s.clock()?.length ?? 0
        XCTAssertGreaterThan(length, 1, "the stand-in timeline's length: \(s.element("video.time").label)")
        let export = app.buttons["video.export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5) && export.isEnabled, "Export can't be pressed")
        let folder = s.library.appendingPathComponent("Exports", isDirectory: true)
        let watch = FolderWatch(folder)
        let at = CGPoint(x: export.frame.midX, y: export.frame.midY)
        if !Touches.play([.tap(at, held: 0.02), .tap(at, at: 0.05, held: 0.02)], named: "Export twice", orientation: .portrait) { export.doubleTap() }
        XCTAssertNil(s.exportEnds(), "Export pressed twice")
        s.pause(1.5)
        let files = watch.stop()
        XCTAssertEqual(app.alerts.count, 0, "an alert after the export: \(app.alerts.staticTexts.allElementsBoundByIndex.map(\.label))")
        XCTAssertEqual(app.state, .runningForeground, "the app stopped")
        XCTAssertEqual(files.count, 1, "the files made in the exports folder by Export pressed twice (name, file number): \(files.sorted())")
        let made = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".mov") }
        XCTAssertEqual(made.count, 1, "the exports after Export pressed twice: \(made)")
        guard let name = made.first else { return }
        // The film is whole: as long as the timeline.
        let seconds = Seconds()
        let read = expectation(description: "the export's length")
        let url = folder.appendingPathComponent(name)
        Task.detached {
            seconds.value = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            read.fulfill()
        }
        wait(for: [read], timeout: 30)
        XCTAssertEqual(seconds.value, length, accuracy: 0.2, "the export's length, of a timeline of \(length) s")
    }

    /// A photo's picture on its tile in Photos' Recent is drawn to fill the tile's box and cut to it, and a touch was
    /// not cut with it: the picture of a wide photo (a panorama) lay, unseen, over the tile beside it and took its taps,
    /// so a tap on that photo opened the panorama; and the frame VoiceOver draws round the panorama's tile ran over
    /// its neighbour and off the screen (PhotosPage.swift, `tile`). Here: a panorama second in Recent, with its
    /// picture; the photo beside it tapped in the middle of its picture; that photo opens.
    @MainActor
    func testATileBesideAWidePhoto() throws {
        let s = try StandIn(self, "regress-recent", recent: 1, panorama: true)
        let app = s.app
        XCTAssertTrue(s.tap("home.photos", within: 40) && s.element("open.photos").waitForExistence(timeout: 10), "Photos didn't open")
        let tiles = app.buttons.matching(identifier: "recent.photo")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), "Recent is empty on a library with two photos")
        XCTAssertEqual(tiles.count, 2, "Recent's photos")
        let tools = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).firstMatch
        let back = app.buttons["Back to Tonalité"].firstMatch
        // A photo opened and closed has its picture on its tile and is first in Recent. A tap at a place, as a finger's.
        func open(_ tile: XCUIElement) {
            tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            XCTAssertTrue(tools.waitForExistence(timeout: 60), "a photo of Recent didn't open")
            XCTAssertTrue(back.waitForExistence(timeout: 5), "no way back from the photo")
            back.tap()
            XCTAssertTrue(s.element("open.photos").waitForExistence(timeout: 10), "Photos isn't back")
            s.pause(1.5)
        }
        let (photo, wide) = ("stress-1.png", "stress-wide.png")
        func order() -> [String] { tiles.allElementsBoundByIndex.map(\.label) }
        // The panorama, then the other: the panorama is second, in the right column, and both have their pictures.
        open(tiles.matching(NSPredicate(format: "label == %@", wide)).firstMatch)
        XCTAssertEqual(order(), [wide, photo], "Recent after the panorama was opened")
        open(tiles.element(boundBy: 1))
        XCTAssertEqual(order(), [photo, wide], "Recent after the other photo was opened")
        s.keep(self, "A panorama beside a photo in Recent")
        // Each tile's frame is its tile: as wide as the other, and on the screen.
        let (first, second) = (tiles.element(boundBy: 0).frame, tiles.element(boundBy: 1).frame)
        XCTAssertEqual(second.width, first.width, accuracy: 1, "the panorama's tile, as VoiceOver frames it, beside the other's")
        XCTAssertTrue(app.frame.contains(second), "the panorama's tile, as VoiceOver frames it, runs off the screen: \(second)")
        // The photo beside the panorama, tapped: it opens, so it is first in Recent still.
        open(tiles.element(boundBy: 0))
        XCTAssertEqual(order(), [photo, wide], "a tap on the photo beside a panorama opened the panorama")
    }

    /// A clip graded left the frame it was graded on among the photos of Recent, one more each time (the owner,
    /// 2026-12-18): the frame was opened as a photo shared from another app is (EditorModel's `receive`). Here: a
    /// library with one photo in Recent; a clip's Grade opened and closed; Recent has its one photo still.
    @MainActor
    func testAGradedClipsFrameIsNotInRecent() throws {
        let s = try StandIn(self, "regress-grade", recent: 1)
        let app = s.app
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        let clip = app.buttons["videos.clip.0"].firstMatch
        XCTAssertTrue(s.reach(clip), "the stand-in library's clips are not listed")
        clip.tap()
        let grade = s.element("clip.grade")
        XCTAssertTrue(grade.waitForExistence(timeout: 15) && s.reach(grade), "the clip's page has no Grade")
        grade.tap()
        let tools = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 60), "the clip's frame didn't open in the photo editor")
        let back = app.buttons["Back to Tonalité"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "no way back from the clip's frame")
        back.tap()
        // Back to Home, whatever pages are under the editor.
        for _ in 0..<4 where !s.element("home.photos").waitForExistence(timeout: 3) {
            let page = app.buttons.matching(identifier: "BackButton").firstMatch
            if page.exists { page.tap() }
        }
        XCTAssertTrue(s.tap("home.photos", within: 10) && s.element("open.photos").waitForExistence(timeout: 10), "Photos didn't open")
        let tiles = app.buttons.matching(identifier: "recent.photo")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), "Recent is empty on a library with one photo")
        s.keep(self, "Recent after a clip was graded")
        XCTAssertEqual(tiles.count, 1, "a graded clip's frame is among Recent's photos")
    }

    /// Sideways, the timeline's picture was gone (the owner, 2026-12-19): the page was one column, and a phone's height
    /// left the picture none. Here: the stand-in timeline, the phone turned; the picture has a real size, beside the
    /// timeline, and plays.
    @MainActor
    func testThePictureSideways() throws {
        let s = try StandIn(self, "regress-sideways")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        s.pause(2)
        let viewer = s.element("video.viewer"), timeline = s.element("video.timeline")
        XCTAssertTrue(viewer.exists && timeline.exists, "the page lost its picture or its timeline sideways")
        s.keep(self, "The timeline sideways")
        XCTAssertGreaterThan(viewer.frame.height, 120, "the picture sideways: \(viewer.frame)")
        XCTAssertGreaterThan(viewer.frame.width, 200, "the picture sideways: \(viewer.frame)")
        XCTAssertLessThanOrEqual(viewer.frame.maxX, timeline.frame.minX + 1, "the picture isn't beside the timeline")
        XCUIDevice.shared.orientation = .portrait
        s.pause(2)
        XCTAssertGreaterThan(s.element("video.viewer").frame.height, 120, "the picture upright again: \(s.element("video.viewer").frame)")
    }

    /// The photo editor's panel went back to its first height each time the app was opened anew (the owner,
    /// 2026-12-19). Here: a photo opened, the panel's height changed, the app quit and opened again on it: the panel is
    /// as high as it was left. Put back as it was after.
    @MainActor
    func testThePanelKeepsItsHeight() throws {
        let photos = (ProcessInfo.processInfo.environment["TONALITE_CRAWL_PHOTOS"] ?? "").split(separator: ":").map(String.init)
        guard let photo = photos.first else { throw XCTSkip("no photo given") }
        func open() throws -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = ["-TonaliteOpenFile", photo]
            app.launch()
            guard app.buttons["group.light"].waitForExistence(timeout: 180) else { throw XCTSkip("the photo didn't open in 3 minutes") }
            return app
        }
        var app = try open()
        let handle = { app.buttons["Panel height"].firstMatch }
        XCTAssertTrue(handle().waitForExistence(timeout: 5), "no Panel height")
        let first = handle().frame.minY
        handle().tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let changed = handle().frame.minY
        XCTAssertNotEqual(first, changed, accuracy: 4, "a tap didn't change the panel's height")
        app.terminate()
        app = try open()
        XCTAssertTrue(handle().waitForExistence(timeout: 5), "no Panel height")
        XCTAssertEqual(handle().frame.minY, changed, accuracy: 2, "the panel's height wasn't kept when the app was opened again")
        // Back as it was: a tap goes to the next height, round the three.
        for _ in 0..<3 where abs(handle().frame.minY - first) > 2 {
            handle().tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
    }

    /// A box drawn on the timeline: from a blank space left of the timeline's start, at the height of `down` (or the
    /// timeline's foot), across to its upper right.
    @MainActor
    private func box(_ s: StandIn, down: XCUIElement) {
        let timeline = s.element("video.timeline")
        let y = min(down.frame.midY, timeline.frame.maxY - 4)
        let from = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).withOffset(CGVector(dx: 0, dy: y - timeline.frame.midY))
        from.press(forDuration: 0.7, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.16)))
        s.pause(1)
    }
}

private final class Seconds: @unchecked Sendable {
    var value = 0.0
}

/// Every film that was in a folder while it was watched, each by its name and its file number: a file removed and made
/// again under the same name counts twice.
private final class FolderWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = Set<String>()
    private var watching = true

    init(_ folder: URL) {
        let path = folder.path
        Thread.detachNewThread { [self] in
            while lock.withLock({ watching }) {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] where name.hasSuffix(".mov") {
                    guard let number = (try? FileManager.default.attributesOfItem(atPath: path + "/" + name))?[.systemFileNumber] as? NSNumber else { continue }
                    lock.withLock { _ = seen.insert("\(name) #\(number)") }
                }
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
    }

    func stop() -> Set<String> {
        lock.withLock {
            watching = false
            return seen
        }
    }
}
