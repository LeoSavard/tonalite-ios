// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The timeline page's layout (the owner, 2026-12-23; VideoEditor.swift, docs/VIDEO-EDITOR.md "The timeline's page"):
// the picture as large as its shape can use with the timeline below it given the rest, down to its least, upright and
// sideways; the level meter beside the timeline, not the picture. The sizes are written down with each screenshot.
// And full screen (FullScreenPlayer.swift): opened from the picture's corner, played and paused, the controls gone a
// few seconds into the playing and back on a tap, scrubbed, turned sideways, left by its button at the playhead it
// was left at, and by a swipe down.
// On the stand-in library's timeline (StandIn.swift, 1920 × 1080).

import XCTest

/// FullScreenPlayer.linger, the seconds the controls stay while it plays.
enum FullScreenLinger { static let seconds: Double = 3 }

final class TimelineLayoutCrawl: XCTestCase {
    @MainActor
    private func note(_ text: String, _ name: String) {
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The screen as it shows (the app's own screenshot came out mid-turn sideways).
    @MainActor
    private func keep(_ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    private func sizes(_ s: StandIn) -> String {
        func r(_ id: String) -> String {
            let e = s.element(id)
            guard e.exists else { return "\(id): none" }
            let f = e.frame
            return "\(id): x \(Int(f.minX)) y \(Int(f.minY)) w \(Int(f.width)) h \(Int(f.height))"
        }
        let w = s.app.windows.firstMatch.frame
        return (["window: w \(Int(w.width)) h \(Int(w.height))"] + ["video.viewer", "video.timeline", "video.meter"].map(r))
            .joined(separator: "\n")
    }

    @MainActor
    func testThePictureAsLargeAsItCanBe() throws {
        let s = try StandIn(self, "timeline-layout")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        let viewer = s.element("video.viewer")
        let timeline = s.element("video.timeline")
        let meter = s.element("video.meter")
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "no picture")
        s.pause(1)
        let upright = sizes(s)
        note(upright, "Upright: sizes")
        keep("The timeline page, upright")
        let window = s.app.windows.firstMatch.frame
        // Upright, the 16:9 picture is as wide as the page leaves it, and the timeline has the rows.
        XCTAssertGreaterThan(viewer.frame.width, window.width - 40, "the picture isn't as wide as the page:\n\(upright)")
        XCTAssertGreaterThanOrEqual(timeline.frame.height, 140, "the timeline is smaller than its least:\n\(upright)")
        // The meter beside the timeline, on its left (right-handed, the default), as tall as it.
        XCTAssertTrue(meter.exists, "no level meter")
        XCTAssertLessThanOrEqual(meter.frame.maxX, timeline.frame.minX + 1, "the meter isn't left of the timeline:\n\(upright)")
        XCTAssertGreaterThan(meter.frame.minY, viewer.frame.maxY, "the meter is still beside the picture:\n\(upright)")
        XCTAssertGreaterThan(meter.frame.height, timeline.frame.height * 0.5, "the meter isn't as tall as the timeline:\n\(upright)")

        XCUIDevice.shared.orientation = .landscapeLeft
        s.pause(2)
        let sideways = sizes(s)
        note(sideways, "Sideways: sizes")
        keep("The timeline page, sideways")
        let wide = s.app.windows.firstMatch.frame
        XCTAssertGreaterThan(viewer.frame.height, wide.height * 0.5, "the picture is small sideways:\n\(sideways)")
        XCTAssertTrue(timeline.isHittable, "the timeline is out of reach sideways:\n\(sideways)")
        XCTAssertTrue(s.element("video.play").isHittable, "Play is out of reach sideways:\n\(sideways)")
        // A clip chosen: its rows under the tools, the timeline still in reach.
        let item = s.app.buttons["video.item.0"]
        if item.exists, item.isHittable, !item.isSelected { item.tap() }
        s.pause(1)
        let chosen = sizes(s)
        note(chosen, "Sideways, a clip chosen: sizes")
        keep("The timeline page, sideways, a clip chosen")
        XCTAssertTrue(timeline.isHittable, "the timeline is out of reach sideways with a clip chosen:\n\(chosen)")
        // All of the column on the screen: Play under the bar, the timeline's foot above the screen's.
        XCTAssertGreaterThan(s.element("video.play").frame.minY, 40, "Play is under the bar with a clip chosen:\n\(chosen)")
        XCTAssertLessThanOrEqual(timeline.frame.maxY, wide.height, "the timeline runs off the screen with a clip chosen:\n\(chosen)")
        XCUIDevice.shared.orientation = .portrait
        s.pause(1)
        if item.exists, item.isSelected { item.tap() }
        s.pause(0.5)
    }

    @MainActor
    func testFullScreen() throws {
        let s = try StandIn(self, "timeline-full-screen")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(s.openTimeline(), "the stand-in timeline didn't open")
        XCTAssertTrue(s.tap("video.fullscreen", within: 10), "no Full screen on the picture")
        // By their kinds, not any element: quicker to find, which matters against the controls' few seconds and the
        // stand-in timeline's eight.
        let play = s.app.buttons["fullscreen.play"].firstMatch
        let picture = s.app.otherElements["fullscreen.picture"].firstMatch
        let scrubber = s.app.sliders["fullscreen.scrubber"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5), "full screen has no Play")
        XCTAssertTrue(scrubber.exists && s.element("fullscreen.close").exists && s.element("fullscreen.time").exists,
                      "full screen lacks its scrubber, its time or its way out")
        XCTAssertFalse(s.element("video.timeline").isHittable, "the timeline's page shows through full screen")
        let w = s.app.windows.firstMatch.frame
        note("window: w \(Int(w.width)) h \(Int(w.height))\npicture: \(picture.frame)", "Full screen upright: sizes")
        keep("Full screen, upright, the controls shown")
        XCTAssertGreaterThan(picture.frame.width, w.width - 2, "the picture isn't the screen's width")

        // Played: Pause, then the controls go, and a tap brings them back.
        play.tap()
        s.pause(0.6)
        XCTAssertEqual(play.label, "Pause", "full screen's Play didn't play")
        s.pause(FullScreenLinger.seconds + 0.6)
        XCTAssertFalse(play.exists, "the controls stayed while playing")
        keep("Full screen, playing, the controls gone")
        picture.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 2), "a tap didn't bring the controls back")
        // Paused where Play is. The test's own steps can outlast the controls' few seconds, after which the tap
        // brings them back first; so tapped again until the picture says it is paused.
        let at = play.frame
        let spot = s.app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: at.midX, dy: at.midY))
        for _ in 0..<3 where !((picture.value as? String)?.hasPrefix("Paused") ?? false) {
            spot.tap()
            s.pause(0.4)
        }
        XCTAssertTrue((picture.value as? String)?.hasPrefix("Paused") == true, "full screen's Pause didn't pause")
        XCTAssertTrue(play.waitForExistence(timeout: 2), "paused, the controls aren't shown")
        XCTAssertEqual(play.label, "Play", "paused, the button doesn't say Play")

        // Scrubbed to the middle: the time says so.
        XCTAssertTrue(scrubber.waitForExistence(timeout: 2), "paused, the scrubber isn't there")
        scrubber.adjust(toNormalizedSliderPosition: 0.5)
        s.pause(0.6)
        let words = scrubber.value as? String ?? ""
        let parts = words.components(separatedBy: " of ").compactMap { Monkey.seconds($0) }
        XCTAssertEqual(parts.count, 2, "the scrubber's value isn't read: \(words)")
        if parts.count == 2 { XCTAssertEqual(parts[0], parts[1] / 2, accuracy: parts[1] * 0.1, "the scrub went elsewhere: \(words)") }

        // Sideways: the picture turns and fills the height; the controls are there.
        XCUIDevice.shared.orientation = .landscapeLeft
        s.pause(2)
        let wide = s.app.windows.firstMatch.frame
        note("window: w \(Int(wide.width)) h \(Int(wide.height))\npicture: \(picture.frame)", "Full screen sideways: sizes")
        keep("Full screen, sideways, the controls shown")
        XCTAssertGreaterThan(wide.width, wide.height, "the screen didn't turn")
        XCTAssertGreaterThan(picture.frame.height, wide.height - 2, "the picture isn't the screen's height sideways")
        XCTAssertTrue(play.exists && scrubber.isHittable, "the controls are gone sideways")
        XCUIDevice.shared.orientation = .portrait
        s.pause(1.5)

        // Left by its button: back on the page, its playhead where full screen left it.
        XCTAssertTrue(s.tap("fullscreen.close"), "no way out of full screen")
        XCTAssertTrue(s.element("video.timeline").waitForExistence(timeout: 5), "not back on the timeline's page")
        s.pause(1)
        if parts.count == 2, let clock = s.clock() {
            XCTAssertEqual(clock.at, parts[0], accuracy: 0.15, "the page's playhead isn't where full screen left it")
        }
        // And by a swipe down.
        XCTAssertTrue(s.tap("video.fullscreen"), "no Full screen on the picture the second time")
        XCTAssertTrue(picture.waitForExistence(timeout: 5))
        let from = picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 300)))
        XCTAssertTrue(picture.waitForNonExistence(timeout: 5), "a swipe down didn't leave full screen")
        XCTAssertTrue(s.element("video.timeline").waitForExistence(timeout: 5), "not back on the timeline's page after the swipe")
    }
}
