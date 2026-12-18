// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The app's memory, watched from the tests (Stress.swift; docs/TESTING.md, "The app's screens"). On the phone the app
// has been killed for memory with no crash report (docs/VIDEO-EDITOR.md: steadying, and playing or exporting a graded
// clip, 2026-12-15), so a leak shows as nothing at all until the app is gone. The measure is the app process's
// footprint (`phys_footprint`, the figure iOS's memory limit is counted in), read from the simulator: the app there is
// a process of the Mac's, and the tests may ask the kernel about it.

import XCTest

@MainActor
enum Footprint {
    private typealias Usage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32
    /// libproc's `proc_pid_rusage`, which the iOS SDK has no header for.
    private static let usage: Usage? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage").map {
        unsafeBitCast($0, to: Usage.self)
    }

    /// The app's process, as XCTest knows it (a private property of XCUIApplication).
    static func pid(_ app: XCUIApplication) -> Int32? {
        guard app.responds(to: NSSelectorFromString("processID")) else { return nil }
        let pid = (app.value(forKey: "processID") as? NSNumber)?.int32Value ?? 0
        return pid > 0 ? pid : nil
    }

    /// The app's footprint in megabytes; nil where it can't be read (the app not running, or not on a simulator).
    static func megabytes(_ app: XCUIApplication) -> Double? {
        guard let usage, let pid = pid(app) else { return nil }
        // `rusage_info_v2`: a 16-byte UUID, then 64-bit counts; the footprint is the eighth of them.
        var info = [UInt64](repeating: 0, count: 64)
        let read = info.withUnsafeMutableBytes { usage(pid, 2, $0.baseAddress!) }
        guard read == 0, info[9] > 0 else { return nil }
        return Double(info[9]) / 1_048_576
    }

    /// The slope of the least-squares line through `values`, a step: megabytes a round where they are footprints.
    static func slope(_ values: [Double]) -> Double {
        let n = Double(values.count)
        guard n > 1 else { return 0 }
        let mx = (n - 1) / 2, my = values.reduce(0, +) / n
        var num = 0.0, den = 0.0
        for (i, v) in values.enumerated() {
            num += (Double(i) - mx) * (v - my)
            den += (Double(i) - mx) * (Double(i) - mx)
        }
        return den > 0 ? num / den : 0
    }
}

/// The same screens opened and closed again and again, the footprint read after each closing: a screen that keeps what
/// it made (a player, a renderer, its pictures) grows the app by as much at every round, and on the phone that ends
/// with the app killed. The first third of the rounds is left to the caches a screen fills once; growth that goes on
/// after it, by more than TONALITE_STRESS_MB_A_ROUND megabytes a round (3), fails the test.
///
///   TONALITE_CRAWL_ONLY=Memory dev/crawl                 # twelve rounds a screen
///   TONALITE_STRESS_ROUNDS=40 TONALITE_CRAWL_ONLY=Memory dev/crawl
final class Memory: XCTestCase {
    @MainActor
    func testOpenAndClose() throws {
        let env = ProcessInfo.processInfo.environment
        let rounds = max(6, Int(env["TONALITE_STRESS_ROUNDS"] ?? "") ?? 12)
        let limit = Double(env["TONALITE_STRESS_MB_A_ROUND"] ?? "") ?? 3
        var arguments: [String] = []
        if let take = env["TONALITE_STAND_IN_TAKE"], !take.isEmpty { arguments = ["-TonaliteStandInTake", take] }
        let s = try StandIn(self, "memory", arguments: arguments, recent: 2)
        let app = s.app
        continueAfterFailure = true
        XCTAssertTrue(s.element("home.photos").waitForExistence(timeout: 40), "Home didn't show")
        guard Footprint.megabytes(app) != nil else { throw XCTSkip("the app's footprint can't be read here") }
        var report = "## Memory over \(rounds) openings and closings of a screen\n\n"
        defer {
            print("STRESS MEMORY\n\(report)")
            if let out = env["TONALITE_CRAWL_OUT"], !out.isEmpty {
                let file = URL(fileURLWithPath: out, isDirectory: true).appendingPathComponent("stress.md")
                let before = (try? String(contentsOf: file, encoding: .utf8)) ?? "# Stress\n\n"
                try? Data((before + report + "\n").utf8).write(to: file)
            }
        }

        func shown(_ id: String, _ seconds: Double = 15) -> Bool { s.element(id).waitForExistence(timeout: seconds) }
        func back() -> Bool {
            guard let b = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.last(where: { $0.isHittable }) else { return false }
            b.tap()
            return true
        }
        func button(_ label: String) -> Bool {
            let b = app.buttons[label].firstMatch
            guard b.waitForExistence(timeout: 8) else { return false }
            b.tap()
            return true
        }
        func measure(_ name: String, _ open: () -> Bool, _ close: () -> Bool) {
            var values: [Double] = []
            for round in 1...rounds {
                guard open() else { XCTFail("\(name) didn't open, round \(round)"); break }
                s.pause(0.6)
                guard close() else { XCTFail("\(name) didn't close, round \(round)"); break }
                s.pause(1.2)
                if let mb = Footprint.megabytes(app) { values.append(mb) }
            }
            guard values.count == rounds else {
                report += "- \(name): not measured\n"
                return
            }
            let later = Array(values.dropFirst(rounds / 3))
            let slope = Footprint.slope(later), grown = (later.last ?? 0) - (later.first ?? 0)
            let leaks = slope > limit && grown > limit * Double(later.count - 1) * 0.6
            report += String(format: "- %@: %.0f MB after the first round, %.0f after the last; %+.1f MB a round over the last %d%@\n",
                             name, values[0], values[rounds - 1], slope, later.count, leaks ? " — it grows" : "")
            print("STRESS MEMORY \(name): " + values.map { String(format: "%.0f", $0) }.joined(separator: " "))
            if leaks {
                XCTFail(String(format: "%@ opened and closed %d times: the app grows by %.1f MB a round and doesn't stop (%@ MB)", name, rounds, slope,
                               values.map { String(format: "%.0f", $0) }.joined(separator: ", ")))
            }
        }

        // Photos and the photo editor.
        measure("Photos", { s.tap("home.photos") && shown("open.photos") }, { back() && shown("home.photos") })
        XCTAssertTrue(s.tap("home.photos") && shown("open.photos"), "Photos didn't open")
        let tools = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).firstMatch
        measure("the photo editor, a photo from Recent", { s.tap("recent.photo") && tools.waitForExistence(timeout: 40) },
                { button("Back to Tonalité") && shown("open.photos") })
        XCTAssertTrue(back() && shown("home.videos"), "no way back from Photos")

        // Videos, a timeline and its sheets.
        measure("Videos", { s.tap("home.videos") && shown("videos.newTimeline") }, { back() && shown("home.photos") })
        XCTAssertTrue(s.tap("home.videos") && shown("videos.newTimeline"), "Videos didn't open")
        measure("a timeline", { s.tap("videos.timeline.0") && shown("video.timeline") && shown("video.item.0") },
                { back() && shown("videos.newTimeline") })
        measure("Takes", { s.tap("home.takes") && app.navigationBars["Takes"].waitForExistence(timeout: 10) }, { back() && shown("videos.newTimeline") })
        XCTAssertTrue(s.tap("videos.timeline.0") && shown("video.timeline"), "the timeline didn't open")
        measure("the timeline's settings", { s.tap("video.settings") && shown("timeline.done") },
                { s.tap("timeline.done") && s.element("timeline.done").waitForNonExistence(timeout: 5) })
        measure("the timeline's history", { s.tap("video.history") && app.navigationBars["History"].waitForExistence(timeout: 8) },
                { button("Done") && app.navigationBars["History"].waitForNonExistence(timeout: 5) })
        measure("the timeline played for a second", { s.tap("video.play") }, { s.pause(1); return s.tap("video.play") })
        XCTAssertTrue(back() && shown("videos.newTimeline") && back() && shown("home.photos"), "no way back from the timeline")

        // The camera and Settings.
        measure("the camera", { s.tap("camera.open") && (shown("camera.close", 20) || app.buttons["Close the camera"].exists) },
                { (s.tap("camera.close", within: 1) || button("Close the camera")) && shown("home.photos") })
        measure("Settings", { button("Settings") && app.navigationBars["Settings"].waitForExistence(timeout: 8) },
                { back() && shown("home.photos") })
    }
}
