// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Overlays and the box (the owner, 2026-12-16; Cut/Overlay.swift, TimelineTracks.swift, TransformOverlay.swift): a
// clip in the storyline, another laid over it from the + menu at the playhead, on a lane above, the Transform tool on
// it; a pinch makes it a picture in the picture and its opacity is lowered. Then a box drawn from a blank space over
// both chooses both, and the bin removes them together. The timeline is deleted after.

import XCTest

final class OverlayCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func testOverlayAndTheBox() throws {
        let app = XCUIApplication()
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        guard app.buttons["videos.clip.1"].waitForExistence(timeout: 20) else { throw XCTSkip("fewer than two clips on this phone") }
        app.buttons["videos.newTimeline"].tap()
        app.buttons["Create"].firstMatch.tap()
        let add = app.buttons["video.addVideo"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "the new timeline did not open")
        defer {
            app.buttons["video.project"].tap()
            app.buttons["video.delete"].firstMatch.tap()
            app.buttons["Delete the timeline"].firstMatch.tap()
        }
        XCTAssertTrue(TimelineImport.intoStoryline(app, [0]), "the clip couldn't be put in the storyline")
        XCTAssertTrue(app.buttons["video.item.0"].waitForExistence(timeout: 10), "the clip is not in the storyline")

        // Imported, waiting, then dragged above the storyline: over it, on a lane of its own.
        XCTAssertTrue(TimelineImport.fromTakes(app, [1]), "nothing waits after importing")
        keep(app, "A clip waiting")
        TimelineImport.drag(app, to: CGVector(dx: 0.55, dy: 0.04))
        let overlay = app.buttons["video.overlay.0"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 10), "no overlay on the timeline")
        XCTAssertTrue(overlay.label.contains("lane 1"), "the overlay: \(overlay.label)")
        XCTAssertLessThan(overlay.frame.midY, app.buttons["video.item.0"].frame.midY, "the overlay is not above the storyline")
        XCTAssertTrue(overlay.isSelected, "the overlay laid is not chosen")
        app.buttons["video.transform"].tap()
        let outline = app.descendants(matching: .any)["transform.outline"].firstMatch
        XCTAssertTrue(outline.waitForExistence(timeout: 10), "the Transform tool is not on the new overlay")
        outline.pinch(withScale: 0.45, velocity: -1)
        let opacity = app.sliders["transform.opacity"].firstMatch
        XCTAssertTrue(opacity.waitForExistence(timeout: 5), "no opacity for the overlay")
        opacity.adjust(toNormalizedSliderPosition: 0.6)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(overlay.label.contains("% opaque"), "the opacity didn't change: \(overlay.label)")
        keep(app, "An overlay, smaller and lighter")
        app.buttons["video.transform"].tap()

        // The box, from a blank space at the timeline's lower left across both.
        let timeline = app.descendants(matching: .any)["video.timeline"].firstMatch
        let from = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.97))
        from.press(forDuration: 0.6, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.2)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        keep(app, "The box chose both")
        XCTAssertTrue(app.buttons["video.overlay.0"].isSelected, "the box didn't choose the overlay")
        XCTAssertTrue(app.buttons["video.item.0"].isSelected, "the box didn't choose the clip")
        let remove = app.buttons["video.remove"]
        XCTAssertEqual(remove.label, "Remove the 2 chosen")
        remove.tap()
        XCTAssertFalse(app.buttons["video.overlay.0"].waitForExistence(timeout: 3), "the overlay stayed")
        XCTAssertFalse(app.buttons["video.item.0"].exists, "the clip stayed")
    }
}
