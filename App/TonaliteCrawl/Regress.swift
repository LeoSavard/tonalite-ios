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
    /// What a box chose on the timeline stayed chosen through Undo, Redo and the History page, by its place in lists
    /// that had changed since: the bin then removed clips nobody had chosen, and stopped the app where a chosen place
    /// was past the end of its list (VideoEditor.swift, `VideoModel.restore`). Here: an overlay removed, brought back
    /// by Undo, taken in by a box with the others, removed again by Redo, then the bin.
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

        // The box: from a blank space left of the timeline's start, low, across to its upper right.
        let timeline = s.element("video.timeline")
        let from = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: last.frame.midY - timeline.frame.midY))
        from.press(forDuration: 0.7, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.16)))
        s.pause(1)
        s.keep(self, "The box chose them")
        XCTAssertTrue(last.isSelected, "the box didn't choose the last overlay")
        XCTAssertTrue(remove.label.hasPrefix("Remove the "), "the bin, with a box's choice: \(remove.label)")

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

    /// Export pressed twice at once began two exports of the same film under the same name, each writing over the
    /// other's file (VideoEditor.swift, `VideoModel.export`): on the phone, twice the memory of an export, and a film
    /// that may be cut short. Here: a double tap on Export; one export is made, without a complaint, as long as the
    /// timeline.
    @MainActor
    func testExportPressedTwice() throws {
        let s = try StandIn(self, "regress-export")
        let app = s.app
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCTAssertTrue(s.smallAndSDR(), "the timeline's settings couldn't be set")
        let length = s.clock()?.length ?? 0
        XCTAssertGreaterThan(length, 1, "the stand-in timeline's length: \(s.element("video.time").label)")
        let export = app.buttons["video.export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5) && export.isEnabled, "Export can't be pressed")
        export.doubleTap()
        XCTAssertNil(s.exportEnds(), "Export pressed twice")
        s.pause(1)
        XCTAssertEqual(app.alerts.count, 0, "an alert after the export: \(app.alerts.staticTexts.allElementsBoundByIndex.map(\.label))")
        XCTAssertEqual(app.state, .runningForeground, "the app stopped")
        let folder = s.library.appendingPathComponent("Exports", isDirectory: true)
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
}

private final class Seconds: @unchecked Sendable {
    var value = 0.0
}
