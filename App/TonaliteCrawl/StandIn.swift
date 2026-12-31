// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The app launched on a stand-in library (StressLibrary.swift) for one test: every setting at its default, no server,
// and a library the test may change as it likes. The test's teardown puts the app's settings back and removes the
// library. The stress test (Stress.swift) launches the same way; the tests that walk the screens the walk doesn't reach
// (ScreensCrawl.swift) and the regression tests (Regress.swift) use this.

import AVFoundation
import XCTest

@MainActor
struct StandIn {
    let app = XCUIApplication()
    let library: URL

    /// Where a debug build keeps the settings it had before a stand-in launch reset them (Storage.swift).
    static var settingsKept: String { NSTemporaryDirectory() + "tonalite-stress-settings.plist" }

    /// The app launched on a new library named `name`, with `arguments` after the stand-in's own; `recent` photos in
    /// Photos' Recent, and a `panorama` after them; `takes` to develop in Videos, each `longer` times
    /// as long as the one it is a copy of (whose two seconds are developed before a test can look).
    init(_ test: XCTestCase, _ name: String, arguments: [String] = [], recent: Int = 0, timeline: Bool = true, crowded: Bool = false,
         panorama: Bool = false, takes: [(from: URL, path: String)] = [], longer: Int = 1) throws {
        let library = try StressLibrary.make(name, timeline: timeline, recent: recent, crowded: crowded, panorama: panorama)
        // Takes as though recorded: each a copy of `from` at its path (its run, then its own folder), the last recorded last.
        for take in takes {
            let folder = library.appendingPathComponent("Takes/" + take.path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: take.from, to: folder)
            if longer > 1 { try Self.lengthen(folder, times: longer) }
            let now = Date()
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                try FileManager.default.setAttributes([.creationDate: now, .modificationDate: now], ofItemAtPath: file.path)
            }
        }
        self.library = library
        let app = app
        test.addTeardownBlock { @MainActor in
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
            Self.settingsBack(app)
            try? FileManager.default.removeItem(at: library)
        }
        app.launchArguments = ["-TonaliteLibrary", library.path, "-TonaliteSettingsKept", Self.settingsKept] + arguments
        app.launch()
    }

    /// The take in `folder` played `times` over: its mosaic's movie, nothing encoded again, and its frames' lines.
    private static func lengthen(_ folder: URL, times: Int) throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard let movie = files.first(where: { $0.pathExtension == "mosaic" }) else { throw CocoaError(.fileNoSuchFile) }
        // AVFoundation knows a movie by its name.
        let once = folder.appendingPathComponent("once.mov"), whole = folder.appendingPathComponent("whole.mov")
        try FileManager.default.moveItem(at: movie, to: once)
        let composition = AVMutableComposition(), done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        nonisolated(unsafe) var length = 0.0
        nonisolated(unsafe) let into = composition
        Task.detached {
            defer { done.signal() }
            do {
                let asset = AVURLAsset(url: once)
                let duration = try await asset.load(.duration)
                length = duration.seconds
                for n in 0..<times {
                    try await into.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: asset, at: CMTimeMultiply(duration, multiplier: Int32(n)))
                }
                guard let export = AVAssetExportSession(asset: into, presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileWriteUnknown) }
                try await export.export(to: whole, as: .mov)
            } catch { failure = error }
        }
        done.wait()
        if let failure { throw failure }
        try FileManager.default.removeItem(at: once)
        try FileManager.default.moveItem(at: whole, to: movie)
        let log = folder.appendingPathComponent("mosaic-frames.jsonl")
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let all = try (0..<times).flatMap { n in
            try lines.map { line -> String in
                var line = line
                line["t"] = (line["t"] as? Double ?? 0) + Double(n) * length
                return String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self)
            }
        }
        try (all.joined(separator: "\n") + "\n").write(to: log, atomically: true, encoding: .utf8)
    }

    /// The app launched once more to put its settings back, then stopped.
    static func settingsBack(_ app: XCUIApplication) {
        app.launchArguments = ["-TonaliteSettingsBack", settingsKept]
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 20)
        app.terminate()
    }

    /// The app paired with the stand-in server at `base`, by the link the editor's QR code holds. A library of its own begins with
    /// no server (Storage.swift's `StandInLibrary`): this pairing lasts the run, and the settings put back at its end hold none
    /// of it.
    func pair(with base: URL) async throws {
        var request = URLRequest(url: base.appending(path: "api/devices/pairings"))
        request.httpMethod = "POST"
        let (data, _) = try await URLSession.shared.data(for: request)
        let code = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String)
        var link = URLComponents(string: "tonalite://pair")!
        link.queryItems = [URLQueryItem(name: "server", value: base.absoluteString), URLQueryItem(name: "code", value: code)]
        guard element("home.photos").waitForExistence(timeout: 40) else { throw NotPaired(why: "Home didn't come") }
        app.open(link.url!)
        let confirm = app.buttons["pair.confirm"]
        guard confirm.waitForExistence(timeout: 15) else { throw NotPaired(why: "the link doesn't offer to pair") }
        confirm.tap()
        guard confirm.waitForNonExistence(timeout: 15) else { throw NotPaired(why: "pairing with the stand-in server didn't end") }
    }

    struct NotPaired: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    /// Unpaired in Settings, where Home can be reached from where the test ended: the token this run's pairing kept goes with it.
    func unpair() {
        let back = app.buttons["Back to Tonalité"].firstMatch
        if back.exists { back.tap() }
        let settings = app.buttons["Settings"].firstMatch
        guard settings.waitForExistence(timeout: 10), settings.isHittable else { return }
        settings.tap()
        let unpair = app.buttons["server.unpair"]
        if unpair.waitForExistence(timeout: 10) { unpair.tap() }
    }

    /// Any element by its identifier.
    func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// `id` tapped once it is there; false where it never came.
    @discardableResult
    func tap(_ id: String, within seconds: Double = 8) -> Bool {
        let e = element(id)
        guard e.waitForExistence(timeout: seconds) else { return false }
        e.tap()
        return true
    }

    func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// From Home to the Videos page.
    func openVideos() -> Bool {
        tap("home.videos", within: 40) && element("videos.newTimeline").waitForExistence(timeout: 20)
    }

    /// From Home to the stand-in timeline's page.
    func openTimeline() -> Bool {
        openVideos() && tap("videos.timeline.0", within: 10) && element("video.timeline").waitForExistence(timeout: 20)
    }

    /// The timeline's clips, overlays or sounds on the page: how many of `video.item.`, `video.overlay.` or `video.sound.`.
    func count(_ prefix: String) -> Int {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).count
    }

    /// "Playhead at 0:03.20 of 0:14.00" read: where the playhead is and how long the timeline is, in seconds.
    func clock() -> (at: Double, length: Double)? {
        let clocks = element("video.time").label.split(separator: " ").compactMap { Monkey.seconds(String($0)) }
        return clocks.count == 2 ? (clocks[0], clocks[1]) : nil
    }

    /// A screenshot kept with the test's results.
    func keep(_ test: XCTestCase, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        test.add(a)
    }

    /// `element` scrolled to in a form or a page; false where it isn't there.
    func reach(_ element: XCUIElement) -> Bool {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        return element.exists && element.isHittable
    }

    /// The choice of the picker `id` whose label begins with `choice`; with nil, the last choice offered.
    func choose(_ id: String, _ choice: String?) {
        let picker = app.buttons[id].firstMatch
        guard reach(picker) else { return XCTFail("no \(id)") }
        let before = Set(app.buttons.allElementsBoundByIndex.map(\.label))
        picker.tap()
        pause(0.6)
        let offered: XCUIElement?
        if let choice {
            offered = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", choice)).allElementsBoundByIndex.last { $0.isHittable }
        } else {
            // The menu's own buttons: those that weren't there before.
            offered = app.buttons.allElementsBoundByIndex.last { !before.contains($0.label) && $0.isHittable }
        }
        guard let offered else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14)).tap()
            return XCTFail("\(id) doesn't offer \(choice.map { "“\($0)”" } ?? "anything")")
        }
        offered.tap()
        pause(0.6)
    }

    /// An open menu let go without a choice, by a tap beside it; `item` is one of its choices, gone when it has closed.
    func dismissMenu(_ item: XCUIElement) {
        for spot in [CGVector(dx: 0.5, dy: 0.14), CGVector(dx: 0.08, dy: 0.3), CGVector(dx: 0.5, dy: 0.22)] where item.exists {
            app.coordinate(withNormalizedOffset: spot).tap()
            _ = item.waitForNonExistence(timeout: 2)
        }
        pause(0.4)
    }

    /// iOS's own picker (Photos', Files'), left by its Cancel.
    func cancelPicker() -> Bool {
        let cancel = app.buttons["Cancel"].firstMatch
        guard cancel.waitForExistence(timeout: 20) else { return false }
        // A tap while the picker is still coming up is lost (seen once, the Mac busy with another build): tapped
        // again then, as a person would.
        for _ in 0..<3 {
            pause(1)
            if cancel.exists, cancel.isHittable { cancel.tap() }
            if cancel.waitForNonExistence(timeout: 6) { return true }
        }
        return false
    }

    /// The open timeline made small and SDR in its settings (1280 on its long edge, Rec. 709, H.264): what a
    /// simulator can export in a moment.
    func smallAndSDR() -> Bool {
        guard tap("video.settings"), element("timeline.done").waitForExistence(timeout: 5) else { return false }
        if app.buttons["timeline.longEdge"].firstMatch.exists { choose("timeline.longEdge", "1280") }
        choose("timeline.colour", "Rec. 709")
        choose("timeline.videoCodec", "H.264")
        return tap("timeline.done") && element("timeline.done").waitForNonExistence(timeout: 5)
    }

    /// After Export was pressed: waits until the export is over (five minutes at most). What an alert said, where one
    /// came (it is closed); nil where the export ended with none.
    func exportEnds() -> String? {
        let export = app.buttons["video.export"].firstMatch
        let end = Date().addingTimeInterval(300)
        // It begins: Export gives its place to the progress, once the film is composed. Forty pieces on a Mac whose processor is
        // taken took longer than the 15 s given here (2026-12-29), and the export was looked for before it was made.
        _ = export.waitForNonExistence(timeout: 90)
        while Date() < end {
            if app.alerts.count > 0 {
                let said = app.alerts.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / ")
                app.alerts.buttons.firstMatch.tap()
                pause(0.5)
                return said.isEmpty ? "an alert" : said
            }
            if export.exists { return nil }
            pause(1)
        }
        return "the export didn't end in five minutes"
    }

    /// The text field with the keyboard's attention emptied, then `text` typed into it.
    func retype(_ text: String) {
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60) + text)
    }
}
