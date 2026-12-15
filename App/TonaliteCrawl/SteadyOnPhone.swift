// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Steadying a clip on the iPhone itself, watched: the owner's app died twice steadying a shot (2026-12-15) and the
// phone kept no report of it. The app is launched with `-steady.log YES` (ClipEditor.swift's SteadyLog), the first
// clip's own page opened, "Steady the picture" turned on, and the app watched until the steadying is kept, the app is
// gone, or twenty minutes pass; what the screen showed and when is printed (STEADY lines). The app's diary is in its
// Documents/steady-log.txt, read on the Mac (`devicectl device copy from`). Only on a phone, and only when asked:
// TONALITE_PHONE_STEADY=1 (TEST_RUNNER_TONALITE_PHONE_STEADY for xcodebuild), or `picture` for the picture measured
// even where the take has its motion (the app's `-steady.byPicture YES`): the path the owner's app died on.

import XCTest

final class SteadyOnPhone: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("the owner's clips: a phone only")
        #else
        guard ["1", "picture"].contains(ProcessInfo.processInfo.environment["TONALITE_PHONE_STEADY"] ?? "") else {
            throw XCTSkip("not asked (TONALITE_PHONE_STEADY=1, or picture)")
        }
        continueAfterFailure = true
        #endif
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testSteadyingTheFirstClip() throws {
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
