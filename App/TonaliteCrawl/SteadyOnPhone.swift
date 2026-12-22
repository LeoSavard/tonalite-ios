// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Steadying a clip on the iPhone itself, watched: the owner's app died twice steadying a shot (2026-12-15) and the
// phone kept no report of it. The app is launched with `-steady.log YES` (ClipEditor.swift's SteadyLog), the first
// clip's own page opened, "Steady the picture" turned on, and the app watched until the steadying is kept, the app is
// gone, or twenty minutes pass; what the screen showed and when is printed (STEADY lines). The app's diary is in its
// Documents/steady-log.txt, read on the Mac (`devicectl device copy from`). Only on a phone, and only when asked:
// TONALITE_PHONE_STEADY=1 (TEST_RUNNER_TONALITE_PHONE_STEADY for xcodebuild), or `picture` for the picture measured
// even where the take has its motion (the app's `-steady.byPicture YES`): the path the owner's app died on; or
// `play`, for the first clip played as it is edited for half a minute (the app's `-steady.play YES`), the app's
// memory in the diary every second (the owner, 2026-12-15: the app dies every time the 14 s clip plays).

import XCTest

final class SteadyOnPhone: XCTestCase {
    override func setUpWithError() throws {
        // A simulator too, with the owner's take copied into the app's container (2026-12-15, for the crash on
        // playing: the Mac keeps a report of a simulator app's crash, the phone kept none).
        guard ["1", "picture", "play"].contains(ProcessInfo.processInfo.environment["TONALITE_PHONE_STEADY"] ?? "") else {
            throw XCTSkip("not asked (TONALITE_PHONE_STEADY=1, picture or play)")
        }
        continueAfterFailure = true
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The first clip played by its Play button, as a person does, and left while the player's controls hide (the
    /// owner's report, 2026-12-16: the playback stops when they do). The player's diary says whether it went on.
    @MainActor
    func testPlayingByTheButton() throws {
        guard ProcessInfo.processInfo.environment["TONALITE_PHONE_STEADY"] == "play" else { throw XCTSkip("not asked (play)") }
        let app = XCUIApplication()
        app.launchArguments = ["-steady.log", "YES"]
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        guard videos.waitForExistence(timeout: 20) else { return XCTFail("no Videos button") }
        videos.tap()
        let clip = app.buttons["videos.clip.0"].firstMatch
        guard clip.waitForExistence(timeout: 20) else { return XCTFail("no clip on the phone") }
        clip.tap()
        guard app.descendants(matching: .any)["clip.steady"].firstMatch.waitForExistence(timeout: 20) else {
            return XCTFail("the clip's page did not open")
        }
        // The picture, under the navigation bar: a tap shows the player's controls.
        let grade = app.buttons["clip.grade"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: grade.frame.minY * 0.45))
        picture.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        for b in app.buttons.allElementsBoundByIndex.prefix(30) { print("STEADY button: \(b.identifier) / \(b.label)") }
        let play = app.buttons.matching(NSPredicate(format: "label == 'Play' OR identifier == 'Play'")).firstMatch
        guard play.waitForExistence(timeout: 10) else { return XCTFail("no Play button") }
        print("STEADY tapping Play")
        play.tap()
        keep(app, "playing, controls shown")
        RunLoop.current.run(until: Date().addingTimeInterval(10))
        keep(app, "ten seconds later, controls hidden")
        print("STEADY 10 s after Play")
    }

    @MainActor
    func testPlayingTheFirstClip() throws {
        guard ProcessInfo.processInfo.environment["TONALITE_PHONE_STEADY"] == "play" else { throw XCTSkip("not asked (play)") }
        let app = XCUIApplication()
        app.launchArguments = ["-steady.log", "YES", "-steady.play", "YES"]
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        guard videos.waitForExistence(timeout: 20) else { return XCTFail("no Videos button") }
        videos.tap()
        let clip = app.buttons["videos.clip.0"].firstMatch
        guard clip.waitForExistence(timeout: 20) else { return XCTFail("no clip on the phone") }
        print("STEADY clip: \(clip.label)")
        clip.tap()
        let toggle = app.descendants(matching: .any)["clip.steady"].firstMatch
        guard toggle.waitForExistence(timeout: 20) else { return XCTFail("the clip's page did not open") }
        keep(app, "playing")
        let started = Date()
        while Date().timeIntervalSince(started) < 30 {
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let t = Int(Date().timeIntervalSince(started))
            guard app.state == .runningForeground else {
                print("STEADY \(t) s: the app is gone while playing (state \(app.state.rawValue))")
                XCTFail("the app died after \(t) s of playing")
                return
            }
        }
        print("STEADY 30 s: still playing")
        keep(app, "after half a minute")
    }

    @MainActor
    func testSteadyingTheFirstClip() throws {
        guard ProcessInfo.processInfo.environment["TONALITE_PHONE_STEADY"] != "play" else { throw XCTSkip("playing asked, not steadying") }
        let app = XCUIApplication()
        app.launchArguments = ["-steady.log", "YES"]
        if ProcessInfo.processInfo.environment["TONALITE_PHONE_STEADY"] == "picture" { app.launchArguments += ["-steady.byPicture", "YES"] }
        app.launch()
        let videos = app.buttons["home.videos"].firstMatch
        guard videos.waitForExistence(timeout: 20) else { return XCTFail("no Videos button") }
        videos.tap()
        let clip = app.buttons["videos.clip.0"].firstMatch
        guard clip.waitForExistence(timeout: 20) else { return XCTFail("no clip on the phone") }
        print("STEADY clip: \(clip.label)")
        clip.tap()
        let toggle = app.descendants(matching: .any)["clip.steady"].firstMatch
        guard toggle.waitForExistence(timeout: 20) else { return XCTFail("the clip's page did not open") }
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        let how = app.descendants(matching: .any)["clip.steady.how"]
        let progress = app.descendants(matching: .any)["clip.steady.progress"]
        if how.firstMatch.exists || (toggle.value as? String) == "1" {
            // Steadied already: forgotten first, so that the measure runs.
            toggle.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        keep(app, "before")
        let started = Date()
        toggle.tap()
        var last = ""
        while Date().timeIntervalSince(started) < 20 * 60 {
            RunLoop.current.run(until: Date().addingTimeInterval(5))
            let t = Int(Date().timeIntervalSince(started))
            guard app.state == .runningForeground else {
                print("STEADY \(t) s: the app is gone (state \(app.state.rawValue))")
                XCTFail("the app died after \(t) s")
                return
            }
            if how.firstMatch.exists {
                print("STEADY \(t) s: kept — \(how.firstMatch.label)")
                keep(app, "steadied")
                return
            }
            let now = progress.firstMatch.exists ? "measuring, \(progress.firstMatch.value ?? "?")" : "no progress shown"
            if now != last {
                print("STEADY \(t) s: \(now)")
                last = now
            }
            if let problem = app.staticTexts.allElementsBoundByIndex.first(where: { $0.label.hasPrefix("The clip could not be steadied") }) {
                print("STEADY \(t) s: \(problem.label)")
                keep(app, "failed")
                XCTFail(problem.label)
                return
            }
        }
        keep(app, "twenty minutes")
        XCTFail("not steadied after twenty minutes")
    }
}
