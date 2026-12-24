// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A piece's own level and the timeline's level meter (the owner, 2026-12-21; VideoEditor.swift's LevelRow,
// LevelMeter.swift; the server's S-27): a clip in the storyline, chosen, its Level slider dragged down and
// History naming it "Level"; played, the meter beside the timeline (the owner, 2026-12-23) reads a level; dragged again while playing, the
// playing goes on (heard while sliding, 2026-12-22: the mix set again, not the timeline). The timeline is deleted after.

import XCTest

final class LevelCrawl: XCTestCase {
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The playhead's and the timeline's seconds, from "Playhead at m:ss of m:ss" (or with tenths).
    @MainActor
    private func times(_ app: XCUIApplication) -> [Double] {
        let label = app.descendants(matching: .any)["video.time"].firstMatch.label
        return label.components(separatedBy: CharacterSet(charactersIn: " ")).compactMap { word in
            let parts = word.split(separator: ":").compactMap { Double($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }
    }
    @MainActor private func seconds(_ app: XCUIApplication) -> Double? { times(app).first }
    @MainActor private func length(_ app: XCUIApplication) -> Double? { times(app).dropFirst().first }

    @MainActor
    func testAPiecesLevelAndTheMeter() throws {
        let app = XCUIApplication()
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        XCTAssertTrue(videos.waitForExistence(timeout: 30), "no Videos button")
        videos.tap()
        guard app.buttons["videos.clip.0"].waitForExistence(timeout: 20) else { throw XCTSkip("no clip on this phone") }
        app.buttons["videos.newTimeline"].tap()
        app.buttons["Create"].firstMatch.tap()
        XCTAssertTrue(app.buttons["video.addVideo"].waitForExistence(timeout: 10), "the new timeline did not open")
        defer {
            app.buttons["video.project"].tap()
            app.buttons["video.delete"].firstMatch.tap()
            app.buttons["Delete the timeline"].firstMatch.tap()
        }
        XCTAssertTrue(TimelineImport.intoStoryline(app, [0]), "the clip couldn't be put in the storyline")
        let meter = app.descendants(matching: .any)["video.meter"].firstMatch
        XCTAssertTrue(meter.waitForExistence(timeout: 5), "no level meter beside the timeline")
        // Beside the timeline, not the picture (the owner, 2026-12-23): level with its rows.
        let rows = app.descendants(matching: .any)["video.timeline"].firstMatch
        XCTAssertTrue(meter.frame.midY > rows.frame.minY && meter.frame.midY < rows.frame.maxY,
                      "the meter isn't beside the timeline: \(meter.frame) against \(rows.frame)")
        let item = app.buttons["video.item.0"]
        if !item.isSelected { item.tap() }
        let level = app.descendants(matching: .any)["slider.Level"].firstMatch
        XCTAssertTrue(level.waitForExistence(timeout: 5), "no Level slider for the chosen clip")
        XCTAssertEqual(level.value as? String, "0 dB")
        // Dragged left a sixth of its width: some dB down (the slider moves from where it is, by the drag).
        let track = level.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: -level.frame.width / 6, dy: 0)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let down = level.value as? String ?? ""
        XCTAssertTrue(down.hasPrefix("−") && down.hasSuffix("dB"), "the Level slider didn't come down: \(down)")
        keep(app, "A clip brought down")
        // Read while it plays (the simulator's clip is two seconds long: read at two, it had ended).
        app.buttons["video.play"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        keep(app, "Playing, the meter reading")
        let words = meter.value as? String ?? ""
        XCTAssertTrue(words.hasPrefix("Left") && !words.contains("peak −∞"), "the meter read nothing while playing: \(words)")
        // Dragged while playing (the owner, 2026-12-22: heard while sliding): the timeline goes on playing through the
        // drag and after it, the playhead on from where it was, not made again from its start.
        let before = seconds(app)
        track.press(forDuration: 0.02, thenDragTo: track.withOffset(CGVector(dx: level.frame.width / 12, dy: 0)))
        let after = seconds(app)
        let playing = app.buttons["video.play"].label
        if playing == "Pause" { app.buttons["video.play"].tap() }
        let note = XCTAttachment(string: "dragged while playing: the playhead at \(before ?? -1) s, then \(after ?? -1) s; \(playing)")
        note.name = "Dragged while playing"
        note.lifetime = .keepAlways
        add(note)
        if let before, let after, let length = length(app), after < length - 0.1 {
            XCTAssertEqual(playing, "Pause", "the drag stopped the playing")
            XCTAssertGreaterThan(after, before, "the playhead went back: the timeline was made again")
        }
        app.buttons["video.history"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Level'")).firstMatch.waitForExistence(timeout: 5),
                      "History doesn't name the level")
        app.buttons["Done"].firstMatch.tap()
    }
}
