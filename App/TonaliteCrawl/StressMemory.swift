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
/// after it, by more than TONALITE_STRESS_MB_A_ROUND megabytes a round (3), fails the test. Every screen's figures go
/// into the report (stress.md), a line each.
///
///   TONALITE_CRAWL_ONLY=Memory dev/crawl                 # twelve rounds a screen
///   TONALITE_STRESS_ROUNDS=40 TONALITE_CRAWL_ONLY=Memory/testVideosAndATimeline dev/crawl
final class Memory: XCTestCase {
    /// Photos, and the photo editor on a photo from Recent.
    @MainActor
    func testPhotosAndTheEditor() throws {
        let m = try Rounds(self, "memory-photos", recent: 2)
        let (s, app) = (m.s, m.s.app)
        m.measure("Photos", { s.tap("home.photos") && m.shown("open.photos") }, { m.back() && m.shown("home.photos") })
        XCTAssertTrue(s.tap("home.photos") && m.shown("open.photos"), "Photos didn't open")
        let tools = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).firstMatch
        m.measure("the photo editor, a photo from Recent", { s.tap("recent.photo") && tools.waitForExistence(timeout: 40) },
                  { m.button("Back to Tonalité") && m.shown("open.photos") })
    }

    /// Videos, a timeline's page (its player, its composition, its clips' pictures) and Takes.
    @MainActor
    func testVideosAndATimeline() throws {
        let m = try Rounds(self, "memory-videos")
        let (s, app) = (m.s, m.s.app)
        m.measure("Videos", { s.tap("home.videos") && m.shown("videos.newTimeline") }, { m.back() && m.shown("home.photos") })
        XCTAssertTrue(s.tap("home.videos") && m.shown("videos.newTimeline"), "Videos didn't open")
        m.measure("a timeline", { s.tap("videos.timeline.0") && m.shown("video.timeline") && m.shown("video.item.0") },
                  { m.back() && m.shown("videos.newTimeline") })
        m.measure("a timeline, played for a second", {
            guard s.tap("videos.timeline.0"), m.shown("video.timeline"), m.shown("video.item.0"), s.tap("video.play") else { return false }
            s.pause(1)
            return s.tap("video.play")
        }, { m.back() && m.shown("videos.newTimeline") })
        m.measure("Takes", { s.tap("home.takes") && app.navigationBars["Takes"].waitForExistence(timeout: 10) }, { m.back() && m.shown("videos.newTimeline") })
    }

    /// A timeline's sheets, the timeline staying open.
    @MainActor
    func testATimelinesSheets() throws {
        let m = try Rounds(self, "memory-sheets")
        let (s, app) = (m.s, m.s.app)
        XCTAssertTrue(s.openTimeline(), "the timeline didn't open")
        m.measure("the timeline's settings", { s.tap("video.settings") && m.shown("timeline.done") },
                  { s.tap("timeline.done") && s.element("timeline.done").waitForNonExistence(timeout: 5) })
        m.measure("the timeline's history", { s.tap("video.history") && app.navigationBars["History"].waitForExistence(timeout: 8) },
                  { m.button("Done") && app.navigationBars["History"].waitForNonExistence(timeout: 5) })
        m.measure("the import list of the takes", { s.tap("video.addVideo") && s.tap("video.import.takes") && m.shown("video.add") },
                  { m.button("Done") && s.element("video.add").waitForNonExistence(timeout: 5) })
    }

    /// The camera and Settings.
    @MainActor
    func testTheCameraAndSettings() throws {
        let m = try Rounds(self, "memory-camera")
        let (s, app) = (m.s, m.s.app)
        m.measure("the camera", { s.tap("camera.open") && (m.shown("camera.close", 20) || app.buttons["Close the camera"].firstMatch.exists) },
                  { (s.tap("camera.close", within: 1) || m.button("Close the camera")) && m.shown("home.photos") })
        m.measure("Settings", { m.button("Settings") && app.navigationBars["Settings"].waitForExistence(timeout: 8) },
                  { m.back() && m.shown("home.photos") })
    }
}

/// One memory test's run: the app on a stand-in library, and each screen measured over the rounds.
@MainActor
private final class Rounds {
    let s: StandIn
    let test: XCTestCase
    let rounds: Int
    let limit: Double
    private let out: String?

    init(_ test: XCTestCase, _ name: String, recent: Int = 0) throws {
        let env = ProcessInfo.processInfo.environment
        rounds = max(6, Int(env["TONALITE_STRESS_ROUNDS"] ?? "") ?? 12)
        limit = Double(env["TONALITE_STRESS_MB_A_ROUND"] ?? "") ?? 3
        out = env["TONALITE_CRAWL_OUT"].flatMap { $0.isEmpty ? nil : $0 }
        var arguments: [String] = []
        if let take = env["TONALITE_STAND_IN_TAKE"], !take.isEmpty { arguments = ["-TonaliteStandInTake", take] }
        self.test = test
        test.continueAfterFailure = true
        s = try StandIn(test, name, arguments: arguments, recent: recent)
        XCTAssertTrue(s.element("home.photos").waitForExistence(timeout: 40), "Home didn't show")
        guard Footprint.megabytes(s.app) != nil else { throw XCTSkip("the app's footprint can't be read here") }
    }

    func shown(_ id: String, _ seconds: Double = 15) -> Bool { s.element(id).waitForExistence(timeout: seconds) }

    func back() -> Bool {
        guard let b = s.app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.last(where: { $0.isHittable }) else { return false }
        b.tap()
        return true
    }

    func button(_ label: String) -> Bool {
        let b = s.app.buttons[label].firstMatch
        guard b.waitForExistence(timeout: 8) else { return false }
        b.tap()
        return true
    }

    /// `open` then `close`, as many times as the rounds, the footprint read after each closing; a line in the report,
    /// and a failure where the app grows and doesn't stop.
    func measure(_ name: String, _ open: () -> Bool, _ close: () -> Bool) {
        var values: [Double] = []
        for round in 1...rounds {
            guard open() else { XCTFail("\(name) didn't open, round \(round)"); break }
            s.pause(0.6)
            guard close() else { XCTFail("\(name) didn't close, round \(round)"); break }
            s.pause(1.2)
            if let mb = Footprint.megabytes(s.app) { values.append(mb) }
        }
        guard values.count == rounds else { return report("- memory, \(name): not measured\n") }
        let later = Array(values.dropFirst(rounds / 3))
        let slope = Footprint.slope(later), grown = (later.last ?? 0) - (later.first ?? 0)
        let leaks = slope > limit && grown > limit * Double(later.count - 1) * 0.6
        let all = values.map { String(format: "%.0f", $0) }.joined(separator: " ")
        report(String(format: "- memory, %@, opened and closed %d times: %.0f MB after the first, %.0f after the last; %+.2f MB a round over the last %d%@ (%@)\n",
                      name, rounds, values[0], values[rounds - 1], slope, later.count, leaks ? ": it grows" : "", all))
        if leaks { XCTFail(String(format: "%@ opened and closed %d times: the app grows by %.1f MB a round and doesn't stop (%@ MB)", name, rounds, slope, all)) }
    }

    private func report(_ line: String) {
        print("STRESS MEMORY \(line)", terminator: "")
        guard let out else { return }
        let file = URL(fileURLWithPath: out, isDirectory: true).appendingPathComponent("stress.md")
        let before = (try? String(contentsOf: file, encoding: .utf8)) ?? "# Stress\n\n"
        try? Data((before + line).utf8).write(to: file)
    }
}
