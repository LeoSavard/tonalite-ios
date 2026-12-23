// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// One player for a take and a timeline (the owner, 2026-12-21; ClipEditor.swift, TimelineTracks' `take`): a clip's
// page shows the timeline's viewer, without AVKit's controls, and under it the timeline's strip of this clip alone;
// a tap on the picture plays and pauses, a drag across the strip seeks, a pinch on it scales the time. And every
// clip's sound drawn, whatever its row (the owner, 2026-12-21): the stand-in timeline's lane video has its waveform.
// On the stand-in library (StandIn.swift).

import XCTest

final class ClipPageCrawl: XCTestCase {
    /// "Paused at 0:01.20": where the clip's viewer says its playhead is, seconds.
    @MainActor
    private func at(_ viewer: XCUIElement) -> Double? {
        (viewer.value as? String)?.split(separator: " ").last.flatMap { Monkey.seconds(String($0)) }
    }

    @MainActor
    func testTheClipPlaysInTheTimelinesViewer() throws {
        let s = try StandIn(self, "clip-page")
        let app = s.app
        XCTAssertTrue(s.openVideos(), "Videos didn't open")
        // The longest of the stand-in's clips (6 s), for room to seek.
        let clips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'videos.clip.'"))
        XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 20), "the stand-in library's clips are not listed")
        let longest = (0..<clips.count).map { clips.element(boundBy: $0) }.first { $0.label.contains("stress-b") } ?? clips.firstMatch
        XCTAssertTrue(s.reach(longest))
        longest.tap()
        let viewer = s.element("clip.viewer")
        let strip = s.element("clip.timeline")
        XCTAssertTrue(viewer.waitForExistence(timeout: 20), "the clip's page has no timeline viewer")
        XCTAssertTrue(strip.exists, "the clip's page has no timeline strip under its picture")
        // The clip alone on the strip, and nothing of AVKit's over the picture.
        XCTAssertTrue(s.element("video.item.0").exists, "the clip isn't on its strip")
        XCTAssertFalse(s.element("video.item.1").exists, "the strip has more than the clip")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == 'Play' OR label == 'More'")).firstMatch.exists,
                       "AVKit's controls are still over the picture")
        XCTAssertTrue(s.element("clip.grade").exists && s.element("clip.level").exists, "the page's sections below are gone")
        s.keep(self, "The clip's page")

        // A drag across the strip seeks: right to left is later.
        func drag(_ points: CGFloat) -> Double {
            let before = at(viewer) ?? 0
            let from = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
            // Slowly, and held a moment at its end: a flick glides on.
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -points, dy: 0)),
                       withVelocity: XCUIGestureVelocity(80), thenHoldForDuration: 0.2)
            s.pause(1)
            return (at(viewer) ?? 0) - before
        }
        let wide = drag(40)
        XCTAssertGreaterThan(wide, 0.3, "dragging the strip didn't seek (\(wide) s)")
        XCTAssertTrue((viewer.value as? String)?.hasPrefix("Paused") == true, "seeking played the clip")
        // A pinch on the strip scales the time: the same drag then seeks a shorter way.
        strip.pinch(withScale: 3, velocity: 3)
        s.pause(1)
        let fine = drag(40)
        XCTAssertGreaterThan(fine, 0.02, "dragging the pinched strip didn't seek")
        XCTAssertLessThan(fine, wide / 1.8, "pinching the strip didn't scale the time (40 points: \(wide) s, then \(fine) s)")
        s.keep(self, "The clip's strip, pinched")
        let sought = at(viewer) ?? 0

        // A tap on the picture plays, a second pauses.
        viewer.tap()
        s.pause(1.5)
        XCTAssertTrue((viewer.value as? String)?.hasPrefix("Playing") == true, "a tap on the picture didn't play: \(viewer.value ?? "")")
        s.keep(self, "The clip playing")
        viewer.tap()
        s.pause(0.5)
        XCTAssertTrue((viewer.value as? String)?.hasPrefix("Paused") == true, "a second tap didn't pause: \(viewer.value ?? "")")
        XCTAssertGreaterThan(at(viewer) ?? 0, sought, "the playhead didn't move while playing")
    }

    /// The stand-in timeline (StressLibrary.swift): a video on the lane over the storyline, heard from it, draws its
    /// sound along its foot, as the storyline's clips do under their pictures.
    @MainActor
    func testEveryClipsSoundIsDrawn() throws {
        let s = try StandIn(self, "clip-waves")
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        let lane = s.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video.overlay.' AND label BEGINSWITH 'Overlay video'")).firstMatch
        XCTAssertTrue(lane.waitForExistence(timeout: 10), "the stand-in timeline has no video on a lane")
        // The peaks are read once, off the main thread.
        let drawn = NSPredicate(format: "value == 'Its sound drawn'")
        expectation(for: drawn, evaluatedWith: lane)
        waitForExpectations(timeout: 15)
        XCTAssertEqual(s.element("video.item.0").value as? String, "Its sound drawn", "the storyline's first clip has no waveform")
        s.keep(self, "A timeline, every clip's sound drawn")
    }
}
