// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The stress test (the owner, 2026-12-17: "Build a crawler, a stress test and a regression test for the app. The goal
// is to break it before a user does"; docs/TESTING.md, "The app's screens"). Where the walk (Crawl.swift) does what a
// careful person does, this does what a careless one, a child or a pocket does: taps, double taps, holds, drags,
// pinches and two-finger drags at random places and on random controls; a control tapped five times in a third of a
// second; a drag from one control to another; a second finger on a button while the first drags; the phone turned or
// the app sent away in the middle of a drag; odd text in every text field. Seeded, so a run can be made again.
//
//   TONALITE_CRAWL_ONLY=Stress dev/crawl                           # a short run of every place, a seed from the clock
//   TONALITE_STRESS_SEED=42 TONALITE_CRAWL_ONLY=Stress/testTimeline dev/crawl      # that run of one place, again
//   TONALITE_STRESS_ACTIONS=1500 TONALITE_CRAWL_ONLY=Stress dev/crawl              # a soak
//
// Each place (Photos, the photo editor, Videos, a timeline, the camera, Settings) is a test of its own, with its own
// sequence from the seed. The app runs on a library made for the launch (StressLibrary.swift), from every setting's
// default, with no server: a run may delete, move and export anything. Every few actions: the app still running and
// in front, answering within a few seconds, on a screen the test knows, no alert it can't leave, what must always hold
// in a timeline, and its memory. A failure prints the seed and the last thirty actions, with a screenshot.

import XCTest

final class Stress: XCTestCase {
    @MainActor func testPhotos() throws { try Monkey(self, .photos).run() }
    @MainActor func testEditor() throws { try Monkey(self, .editor).run() }
    @MainActor func testVideos() throws { try Monkey(self, .videos).run() }
    @MainActor func testTimeline() throws { try Monkey(self, .timeline).run() }
    @MainActor func testCamera() throws { try Monkey(self, .camera).run() }
    @MainActor func testSettings() throws { try Monkey(self, .settings).run() }
}

/// A run's choices, from the environment (dev/crawl passes them on).
struct StressConfig {
    /// TONALITE_STRESS_SEED; from the clock when not given, the same for every place of a run.
    let seed: UInt64
    /// TONALITE_STRESS_ACTIONS: actions a place. 20 by default, a few minutes for the six places.
    let actions: Int
    /// TONALITE_STRESS_HANG: seconds the app may take to answer before it counts as hung.
    let hang: Double
    /// TONALITE_STRESS_MEMORY_MB: a footprint over this fails the run (the phone's own limit is about 3400).
    let memoryLimit: Double
    let out: URL?
    let standInTake: String?

    static let shared: StressConfig = {
        let env = ProcessInfo.processInfo.environment
        func number(_ key: String) -> Double? { env[key].flatMap { Double($0) } }
        return StressConfig(
            seed: env["TONALITE_STRESS_SEED"].flatMap { UInt64($0) } ?? UInt64(Date().timeIntervalSince1970),
            actions: max(1, Int(number("TONALITE_STRESS_ACTIONS") ?? 20)),
            hang: number("TONALITE_STRESS_HANG") ?? 5,
            memoryLimit: number("TONALITE_STRESS_MEMORY_MB") ?? 2500,
            out: env["TONALITE_CRAWL_OUT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) },
            standInTake: env["TONALITE_STAND_IN_TAKE"].flatMap { $0.isEmpty ? nil : $0 })
    }()
}

/// SplitMix64 (Steele, Lea and Flood, 2014; public domain): the same numbers from the same seed, everywhere.
struct StressRandom {
    private var state: UInt64

    init(seed: UInt64, stream: String) {
        // FNV-1a of the stream's name, so each place has its own sequence from one seed.
        var h: UInt64 = 0xcbf29ce484222325
        for b in stream.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        state = seed ^ h
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// 0 ..< n
    mutating func below(_ n: Int) -> Int { n <= 1 ? 0 : Int(next() % UInt64(n)) }
    /// 0 ..< 1
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
    mutating func chance(_ p: Double) -> Bool { unit() < p }
    mutating func pick<T>(_ from: [T]) -> T? { from.isEmpty ? nil : from[below(from.count)] }
    /// One of some seconds or sizes.
    mutating func one(_ of: [Double]) -> Double { of.isEmpty ? 0 : of[below(of.count)] }
}

@MainActor
/// What the app shows at one moment: every element of its accessibility tree, flat, in the tree's order (what is in
/// front comes later).
struct Look {
    struct Element {
        let type: XCUIElement.ElementType
        let id: String
        let label: String
        let value: String
        let frame: CGRect
        let enabled: Bool
        let selected: Bool
        /// Inside a web page (the glossary's): its links are not the app's controls.
        let inWeb: Bool
        /// A key of the keyboard, or the picture or the words of a button: touched as the keyboard or the button is.
        let part: Bool
    }

    var elements: [Element] = []
    var window: CGRect = .zero
    /// How long the app took to answer.
    var took: Double = 0

    init(_ snapshot: XCUIElementSnapshot, took: Double) {
        self.took = took
        window = snapshot.frame
        func walk(_ e: XCUIElementSnapshot, web: Bool, keyboard: Bool, part: Bool) {
            let web = web || e.elementType == .webView
            elements.append(Element(type: e.elementType, id: e.identifier, label: e.label, value: (e.value as? String) ?? "",
                                    frame: e.frame, enabled: e.isEnabled, selected: e.isSelected, inWeb: web, part: part || keyboard))
            let keyboard = keyboard || e.elementType == .keyboard
            let within = part || ([.button, .menuItem, .link].contains(e.elementType) && !(e.identifier.isEmpty && e.label.isEmpty))
            for child in e.children {
                walk(child, web: web, keyboard: keyboard, part: within && [.image, .staticText, .other].contains(child.elementType))
            }
        }
        walk(snapshot, web: false, keyboard: false, part: false)
        screen = named
    }

    func first(id: String) -> Element? { elements.first { $0.id == id } }
    func has(id: String) -> Bool { elements.contains { $0.id == id } }
    func has(prefix: String) -> Bool { elements.contains { $0.id.hasPrefix(prefix) } }
    func has(label: String) -> Bool { elements.contains { $0.label == label } }
    func has(type: XCUIElement.ElementType) -> Bool { elements.contains { $0.type == type } }
    /// The navigation bars' titles, the one in front last.
    var bars: [String] { elements.filter { $0.type == .navigationBar }.map(\.id) }
    func onScreen(_ e: Element) -> Bool {
        e.frame.width >= 4 && e.frame.height >= 4 && window.insetBy(dx: 2, dy: 2).intersects(e.frame)
    }

    /// The screen in front, by what only it has; nil for one the test doesn't know.
    private(set) var screen: String?

    private var named: String? {
        let bars = bars
        if has(type: .alert) || has(type: .sheet) { return "an alert" }
        // A menu drawn over the app (a + menu, a long press's): iOS shows only it.
        if has(id: "PopoverDismissRegion") || has(label: "dismiss popup") || has(label: "Dismiss context menu")
            || has(type: .menu) || has(type: .menuItem) { return "a menu" }
        if has(id: "ActivityListView") { return "the share sheet" }
        if isSystemPicker { return "a picker of iOS" }
        // iOS's own page about privacy (the keyboard's Dictate key asks "Enable Dictation?", whose About opens it):
        // drawn in the app, left by its "close".
        if bars.contains(where: { $0.hasSuffix("& Privacy") }) { return "a privacy page of iOS" }
        // Over the page it was opened from, which stays in the tree. A tap hides its controls: nothing but the picture then, and
        // a tap brings them back (taken for a blank screen on 2026-12-25).
        if has(id: "fullscreen.picture") { return "full screen" }
        if has(id: "camera.shutter") { return "the camera, photo" }
        if has(id: "camera.record") || has(label: "Close the camera") { return "the camera, video" }
        if has(id: "export.start") { return "Export" }
        if has(id: "merge.go") { return "Merge photos" }
        if has(id: "title.done") { return "a title" }
        if has(id: "timeline.done") { return "the timeline's settings" }
        if has(id: "pair.confirm") || bars.last == "Your server" { return "pairing" }
        if has(id: "serverExport.start") || bars.last == "Export on your server" { return "export on your server" }
        if bars.last == "History" { return "the timeline's history" }
        if bars.last == "Exports" { return "the timeline's exports" }
        if has(id: "video.add") || bars.last?.hasPrefix("Your clips") == true { return "your clips" }
        if has(id: "look.copyThese") { return "a look's sections" }
        if has(id: "help.stocks") || bars.last == "Film stocks" { return "film stocks' help" }
        if has(prefix: "glossary.") || bars.last == "Glossary" || has(type: .webView) { return "the glossary" }
        if has(id: "view.split") || has(id: "view.peaking") { return "View" }
        if has(id: "video.timeline") { return "a timeline" }
        if has(id: "clip.level") || has(id: "clip.grade") { return "a clip" }
        if has(id: "take.develop") || has(id: "take.play") || has(id: "take.delete") { return "a take" }
        if bars.last == "Takes" || has(id: "takes.room") { return "Takes" }
        if bars.last == "Develop" { return "Takes' develop" }
        if has(id: "videos.newTimeline") { return "Videos" }
        if has(id: "open.photos") { return "Photos" }
        if has(id: "camera.reset") || bars.last == "Camera" { return "the camera's settings" }
        if bars.last == "Settings" { return "Settings" }
        if has(prefix: "group.") || has(label: "Back to Tonalité") || has(label: "Show the tools and what was on the photo")
            || has(label: "Can’t open this photo") { return "the photo editor" }
        if has(id: "home.photos") { return "Home" }
        if has(label: "This timeline is gone.") { return "a timeline that is gone" }
        // A film played from Takes, a version's page: a page of ours with a way back.
        if has(id: "BackButton") { return "a page" }
        // A long press's menu while it is the only thing iOS lets be read: a short list of buttons, no bar.
        if bars.isEmpty, elements.count < 60, has(type: .collectionView), has(type: .button) { return "a menu" }
        return nil
    }

    /// Photos' picker or Files', which iOS draws in the app: left alone but for its Cancel.
    var isSystemPicker: Bool {
        elements.contains { $0.id.hasPrefix("DOC.") || $0.id.hasPrefix("PXG") || $0.id.hasPrefix("PhotosPicker")
            || $0.id == "Browse" || $0.id == "com.apple.photos.picker" || $0.label == "Photos Picker" }
            || (has(label: "Collections") && has(label: "Cancel"))
            || (has(label: "Recents") && has(label: "Browse"))
    }
}

@MainActor
final class Monkey {
    enum Place: String {
        case photos, editor, videos, timeline, camera, settings

        /// The screens that are the place itself: a run found elsewhere for long is brought back.
        var screens: Set<String> {
            switch self {
            case .photos: ["Photos", "Merge photos", "Home", "the glossary"]
            case .editor: ["the photo editor", "Export", "View", "a look's sections", "film stocks' help", "the glossary"]
            case .videos: ["Videos", "Takes", "a take", "Takes' develop", "a clip", "your clips", "a page", "full screen"]
            case .timeline: ["a timeline", "the timeline's settings", "the timeline's history", "the timeline's exports",
                             "a title", "your clips", "a clip", "export on your server", "full screen"]
            case .camera: ["the camera, photo", "the camera, video"]
            case .settings: ["Settings", "the camera's settings", "the glossary", "pairing"]
            }
        }
    }

    let app = XCUIApplication()
    let test: XCTestCase
    let place: Place
    let config = StressConfig.shared
    var random: StressRandom
    /// Every action so far, each written before it is made.
    private(set) var done: [String] = []
    private(set) var failed = false
    private var memory: [Double] = []
    private var slowest = 0.0
    private var slowAnswers = 0
    private var unknown: [String] = []
    private var away = 0
    private var alertFor = 0
    private var library: URL?
    private var arguments: [String] = []
    /// This action may press the place's way out.
    private var mayLeave = false
    /// The app's screen as last seen, as it is held: where iOS's own edges are.
    private var screenFrame: CGRect = .zero
    /// Times iOS's own screens took the app away (Lock Screen, Notification Centre, Control Centre, Home) and the run
    /// brought it back.
    private var takenAway = 0
    private var settingsKept: String { StandIn.settingsKept }

    init(_ test: XCTestCase, _ place: Place) {
        self.test = test
        self.place = place
        random = StressRandom(seed: StressConfig.shared.seed, stream: place.rawValue)
    }

    // MARK: The run

    func run() throws {
        test.continueAfterFailure = true
        let library = try StressLibrary.make("\(place.rawValue)-\(config.seed)", recent: place == .photos ? 3 : 0)
        self.library = library
        arguments = ["-TonaliteLibrary", library.path, "-TonaliteSettingsKept", settingsKept]
        if let take = config.standInTake { arguments += ["-TonaliteStandInTake", take] }
        if place == .editor {
            arguments += ["-TonaliteOpenFile", try StressLibrary.photo("editor-\(config.seed)", mark: UInt64(Date().timeIntervalSince1970)).path]
        }
        test.addTeardownBlock { @MainActor [self] in finish() }
        print("STRESS \(place.rawValue): seed \(config.seed), \(config.actions) actions, fingers \(Touches.available ? "synthesized" : "XCUITest's own")")
        app.launchArguments = arguments
        app.launch()
        guard enter() else { return fail("couldn't reach the place to begin with") }
        for n in 1...config.actions {
            guard let look = see() else { return }
            if n % 5 == 1, !check(look) { return }
            act(look, n)
            if failed { return }
        }
        if let look = see() { _ = check(look, last: true) }
    }

    /// The simulator as it was: upright, the app's settings back (Storage.swift's `StandInLibrary`), and the run's
    /// figures in the report.
    private func finish() {
        XCUIDevice.shared.orientation = .portrait
        summary()
        app.terminate()
        app.launchArguments = ["-TonaliteSettingsBack", settingsKept]
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 20)
        app.terminate()
        if let library, !failed { try? FileManager.default.removeItem(at: library) }
    }

    // MARK: Seeing

    /// The app's screen, read; nil (and the run failed) where the app has stopped or doesn't answer.
    private func see() -> Look? {
        for attempt in 1...3 {
            switch app.state {
            case .runningForeground:
                // In front, but iOS's own screen may be over it (a swipe down from the top edge brings Notification
                // Centre, the Lock Screen's cover; from the top right corner, Control Centre): every tap would land on
                // that, not the app. Back, as a person comes back, and on.
                if let over = systemOver(), !bringBack(from: over) { return nil }
            case .runningBackground, .runningBackgroundSuspended:
                // Sent away by a swipe from the screen's edge, or the phone locked: back, as a person comes back.
                if !bringBack(from: "the Home screen or the Lock Screen (the app was in the background)") { return nil }
            default:
                // A moment for the state to settle after a launch or a return.
                if attempt < 3, app.wait(for: .runningForeground, timeout: 3) { break }
                fail("the app stopped (state \(app.state.rawValue)): a crash, or it was killed")
                return nil
            }
            let start = Date()
            if let snapshot = try? app.snapshot() {
                let took = Date().timeIntervalSince(start)
                slowest = max(slowest, took)
                screenFrame = snapshot.frame
                if took <= config.hang { return Look(snapshot, took: took) }
                slowAnswers += 1
                if attempt == 3 {
                    fail(String(format: "the app took %.1f s to answer, three times running (the limit is %.0f s): its main thread is stuck", took, config.hang))
                    return nil
                }
            } else if attempt == 3 {
                fail(app.state == .runningForeground ? "the app doesn't answer: its main thread is stuck" : "the app stopped: a crash, or it was killed")
                return nil
            }
            pause(1)
        }
        return nil
    }

    private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// iOS's own screen over the app while the app is in front, by springboard's windows: its cover (the Lock Screen,
    /// Notification Centre) in front, or its window of the app in front gone (Control Centre). Nil for the app alone.
    /// (Release crawl, 2026-12-21: a drag from the histogram's clipping button, which sits at the top edge of a
    /// screen on its side, pulled the cover down; the app was left under it and 14 taps on Back fell on the cover.)
    private func systemOver() -> String? {
        func windows() -> [String]? {
            guard let board = try? XCUIApplication(bundleIdentifier: "com.apple.springboard").snapshot() else { return nil }
            var ids: [String] = []
            func walk(_ e: XCUIElementSnapshot) {
                if e.elementType == .window { ids.append(e.identifier) }
                // A question of iOS's (springboard's alert) is answered by allowSystemAlert, not left by Home.
                if e.elementType == .alert { ids.append("alert") }
                e.children.forEach(walk)
            }
            walk(board)
            return ids
        }
        guard let ids = windows(), !ids.contains("alert") else { return nil }
        if ids.contains("SBCoverSheetWindow") { return "iOS's Lock Screen or Notification Centre" }
        guard !ids.contains("SBSwitcherWindow:Main") else { return nil }
        // Gone for a moment while iOS turns or opens something of its own: only if it stays gone.
        pause(0.5)
        guard let again = windows(), !again.contains("alert"), !again.contains("SBSwitcherWindow:Main") else { return nil }
        return again.contains("SBCoverSheetWindow") ? "iOS's Lock Screen or Notification Centre" : "iOS's Control Centre or app switcher"
    }

    /// The app back in front from `over`, as a person brings it back: the app chosen again, else the Home gesture and
    /// then the app. In the run's log. False (and the run failed) where it can't be brought back: the run's taps
    /// would all fall on iOS's screen.
    private func bringBack(from over: String) -> Bool {
        takenAway += 1
        log("iOS took the app away (\(over)): back to the app, as a person comes back")
        for attempt in 0..<2 {
            if attempt == 1 {
                XCUIDevice.shared.press(.home)
                pause(1)
            }
            app.activate()
            _ = app.wait(for: .runningForeground, timeout: 10)
            pause(0.5)
            if app.state == .runningForeground, systemOver() == nil { return true }
        }
        fail("\(over) stayed over the app: the test couldn't bring the app back")
        return false
    }

    // MARK: Checking

    /// What must hold every few actions. False when the run has failed.
    private func check(_ first: Look, last: Bool = false) -> Bool {
        var look = first
        if let mb = Footprint.megabytes(app) {
            memory.append(mb)
            if mb > config.memoryLimit {
                fail(String(format: "the app's footprint is %.0f MB, over the limit of %.0f", mb, config.memoryLimit))
                return false
            }
        }
        allowSystemAlert()
        // An alert that stays: one it can't leave fails the run.
        if look.screen == "an alert" {
            alertFor += 1
            if alertFor >= 2 || last {
                for _ in 0..<3 where look.screen == "an alert" {
                    _ = leaveOnce(look)
                    pause(0.6)
                    guard let again = see() else { return false }
                    look = again
                }
                if look.screen == "an alert" {
                    fail("an alert that can't be left: " + look.elements.filter { $0.type == .alert || $0.type == .staticText }.prefix(3).map(\.label).joined(separator: " / "))
                    return false
                }
                alertFor = 0
            }
        } else {
            alertFor = 0
        }
        // A screen the test knows, given a moment where one is changing into another.
        var screen = look.screen
        for _ in 0..<3 where screen == nil {
            pause(1)
            guard let again = see() else { return false }
            look = again
            screen = look.screen
        }
        guard let screen else {
            let shown = look.elements.filter { !$0.label.isEmpty && look.onScreen($0) }.prefix(8).map(\.label).joined(separator: " / ")
            if look.elements.filter({ look.onScreen($0) && [.button, .staticText, .image].contains($0.type) }).isEmpty {
                fail("a blank screen: nothing to read or tap on it")
                return false
            }
            // Not known, yet something is there: noted for the list in `Look.screen`, and left.
            if !unknown.contains(shown) {
                unknown.append(shown)
                if let folder = config.out?.appendingPathComponent("stress", isDirectory: true) {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? Data(app.debugDescription.utf8).write(to: folder.appendingPathComponent("\(place.rawValue)-\(config.seed)-unknown-\(unknown.count).txt"))
                }
            }
            return comeBack()
        }
        if let broken = invariants(look, screen) {
            // Once more after a moment: a page mid-change may be between two states.
            pause(1.5)
            guard let again = see() else { return false }
            if again.screen == screen, let still = invariants(again, screen) {
                fail("\(screen): \(still)" + (still == broken ? "" : " (a moment before: \(broken))"))
                return false
            }
        }
        // Elsewhere for two checks running: back to the place.
        if place.screens.contains(screen) || screen == "an alert" || screen == "a menu" {
            away = 0
        } else {
            away += 1
            if away >= 2 || screen == "a picker of iOS" || screen == "the share sheet" { return comeBack() }
        }
        return true
    }

    /// What must always hold on `screen`; nil, or what doesn't.
    private func invariants(_ look: Look, _ screen: String) -> String? {
        switch screen {
        case "a timeline":
            guard let time = look.first(id: "video.time") else { return "no time is shown" }
            // "Playhead at 0:03.20 of 0:14.00"
            let clocks = time.label.split(separator: " ").compactMap { Self.seconds(String($0)) }
            guard clocks.count == 2 else { return "the time doesn't read as a time: “\(time.label)”" }
            let (at, length) = (clocks[0], clocks[1])
            if at < 0 || length < 0 || at > length + 0.11 { return "the playhead is outside the timeline: “\(time.label)”" }
            guard let play = look.first(id: "video.play") else { return "no Play" }
            guard let timeline = look.first(id: "video.timeline"), look.first(id: "video.viewer") != nil else {
                return "the picture or the timeline is missing"
            }
            // The page never scrolls: Play and the timeline are on the screen.
            if !look.window.insetBy(dx: -1, dy: -1).contains(play.frame) { return "Play is off the screen (\(play.frame) in \(look.window))" }
            if !look.window.insetBy(dx: -1, dy: -1).contains(timeline.frame) { return "the timeline is off the screen (\(timeline.frame) in \(look.window))" }
            if !play.enabled {
                // Off only for an empty timeline, which says how to fill it; or while it exports.
                let exporting = look.elements.contains { $0.label.hasPrefix("Exporting") }
                if length > 0 && !exporting { return "Play is off though the timeline is \(length) s long" }
                if length == 0 && !look.elements.contains(where: { $0.label.hasPrefix("Add a video with +") }) && !exporting {
                    return "Play is off and nothing says why"
                }
            }
            // The storyline's clips are numbered from 0 without a gap.
            let items = look.elements.compactMap { $0.id.hasPrefix("video.item.") ? Int($0.id.dropFirst(11)) : nil }.sorted()
            if items != Array(0..<items.count) { return "the storyline's clips aren't numbered in order: \(items)" }
            // A chosen block has both its brackets, or neither while it is moved.
            let handles = look.elements.filter { $0.id.hasPrefix("video.handle.") }.count
            if handles == 1 || handles > 2 { return "\(handles) trim brackets are shown" }
            return nil
        case "the photo editor":
            if look.has(label: "Can’t open this photo") { return "Can’t open this photo" }
            return nil
        default:
            return nil
        }
    }

    /// "1:05.50" as seconds.
    static func seconds(_ clock: String) -> Double? {
        let parts = clock.split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]), m >= 0, s >= 0, s < 60 else { return nil }
        return m * 60 + s
    }

    /// iOS's own question over the app: access to Photos answered yes, as the simulator's other tests expect; the
    /// keyboard's "Enable Dictation?" answered Not Now. Never by an About or Learn More, which opens a page of iOS
    /// over the app instead of answering.
    private func allowSystemAlert() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = board.alerts.firstMatch
        guard alert.exists else { return }
        for name in ["Allow Full Access", "Allow", "Allow While Using App", "OK", "Continue", "Not Now", "Cancel"]
        where alert.buttons[name].exists {
            note("iOS asks: \(alert.label) → \(name)")
            alert.buttons[name].tap()
            return
        }
        let answers = alert.buttons.allElementsBoundByIndex.filter {
            !$0.label.hasPrefix("About") && !$0.label.localizedCaseInsensitiveContains("learn more")
        }
        if let last = answers.last {
            note("iOS asks: \(alert.label) → \(last.label)")
            last.tap()
        }
    }

    // MARK: Getting to the place, and back to it

    private func wait(_ seconds: Double, for condition: (Look) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let snapshot = try? app.snapshot(), condition(Look(snapshot, took: 0)) { return true }
            pause(0.4)
        } while Date() < end
        return false
    }

    @discardableResult
    private func tap(id: String, in look: Look? = nil) -> Bool {
        guard let look = look ?? (try? app.snapshot()).map({ Look($0, took: 0) }),
              let e = look.elements.last(where: { $0.id == id && look.onScreen($0) }) else { return false }
        touch([.tap(center(e.frame))], "tap")
        return true
    }

    /// From Home, as launched, to the place.
    private func enter() -> Bool {
        switch place {
        case .editor:
            return wait(60) { $0.has(prefix: "group.") }
        case .photos:
            return wait(40) { $0.has(id: "home.photos") } && tap(id: "home.photos") && wait(10) { $0.has(id: "open.photos") }
        case .videos:
            return wait(40) { $0.has(id: "home.videos") } && tap(id: "home.videos") && wait(20) { $0.has(id: "videos.newTimeline") }
        case .settings:
            guard wait(40, for: { $0.has(id: "home.photos") }), let look = try? app.snapshot(),
                  let settings = Look(look, took: 0).elements.last(where: { $0.label == "Settings" && $0.type == .button }) else { return false }
            touch([.tap(center(settings.frame))], "tap")
            return wait(10) { $0.bars.last == "Settings" }
        case .camera:
            guard wait(40, for: { $0.has(id: "camera.open") }), let look = (try? app.snapshot()).map({ Look($0, took: 0) }),
                  let button = look.first(id: "camera.open") else { return false }
            // Held: the choice of photo or video, one or the other by the seed.
            touch([.tap(center(button.frame), held: 1.0)], "hold")
            let mode = random.chance(0.5) ? "camera.mode.photo" : "camera.mode.video"
            guard wait(5, for: { $0.has(id: mode) }), tap(id: mode) else { return false }
            return wait(15) { $0.has(id: "camera.shutter") || $0.has(id: "camera.record") || $0.has(label: "Close the camera") }
        case .timeline:
            guard wait(40, for: { $0.has(id: "home.videos") }), tap(id: "home.videos"),
                  wait(20, for: { $0.has(id: "videos.newTimeline") }) else { return false }
            // The stand-in timeline, or, once the run has deleted it, a new one.
            if wait(5, for: { $0.has(id: "videos.timeline.0") }) {
                tap(id: "videos.timeline.0")
            } else {
                guard tap(id: "videos.newTimeline"), wait(5, for: { $0.has(type: .alert) }) else { return false }
                app.alerts.buttons["Create"].firstMatch.tap()
            }
            return wait(20) { $0.has(id: "video.timeline") }
        }
    }

    /// Back to the place from wherever the run has got to, as a person would: each screen left by its own way out.
    /// A screen with no way out fails the run.
    private func comeBack() -> Bool {
        var from: String?
        for _ in 0..<14 {
            // A question of iOS's in front (springboard's, not in the app's tree) would take every tap below.
            allowSystemAlert()
            guard let look = see() else { return false }
            let screen = look.screen
            from = from ?? screen
            if let screen, place.screens.contains(screen) {
                away = 0
                return true
            }
            if screen == "Home" {
                if place == .editor { break }
                if enter() { away = 0; return true }
                break
            }
            _ = leaveOnce(look)
            pause(0.8)
        }
        if place == .editor, let look = see(), look.screen == "Home" {
            // The photo was closed: the app opened on it again, as it began.
            note("the photo was closed: launched on it again")
            app.terminate()
            app.launchArguments = arguments
            app.launch()
            if enter() { away = 0; return true }
            fail("the photo didn't open again")
            return false
        }
        fail("no way back from \(from ?? "a screen the test doesn't know") to \(place.rawValue): a person would be stuck there")
        return false
    }

    /// One step out of the screen in front: an alert's Cancel, a sheet's Done, the camera's close, the page before.
    @discardableResult
    private func leaveOnce(_ look: Look) -> Bool {
        func button(_ names: [String]) -> Look.Element? {
            // The one in front: the last in the tree's order.
            look.elements.last { e in look.onScreen(e) && e.enabled
                && names.contains { (e.label == $0 && [.button, .key].contains(e.type)) || e.id == $0 } }
        }
        let ways: [String]
        switch look.screen {
        case "an alert": ways = ["Cancel", "OK", "Not now", "Close", "Don’t Allow"]
        case "a menu": ways = ["PopoverDismissRegion", "dismiss popup", "Dismiss context menu"]
        case "the share sheet": ways = ["header.closeButton", "Close"]
        case "a picker of iOS": ways = ["Cancel", "Close", "Done"]
        case "a privacy page of iOS": ways = ["close", "Close", "Done"]
        case "the camera, photo", "the camera, video": ways = ["camera.close", "Close the camera"]
        case "full screen": ways = ["fullscreen.close"]
        case "the photo editor": ways = ["Show the tools and what was on the photo", "Back to Tonalité"]
        default: ways = ["timeline.done", "title.done", "Done", "Close", "Cancel", "OK"]
        }
        if let b = button(ways) {
            log("leave by “\(b.label.isEmpty ? b.id : b.label)”")
            touch([.tap(center(b.frame))], "tap")
            return true
        }
        if look.screen == "an alert", let last = look.elements.last(where: { $0.type == .button && look.onScreen($0) }) {
            log("leave the alert by “\(last.label)”")
            touch([.tap(center(last.frame))], "tap")
            return true
        }
        if let back = look.elements.last(where: { $0.id == "BackButton" && look.onScreen($0) }) {
            log("leave by the back button")
            touch([.tap(center(back.frame))], "tap")
            return true
        }
        // A menu or a sheet with no button: a tap beside it, then a swipe down, then the screen's edge.
        let w = look.window
        log("leave by a tap at the top, a swipe down and the left edge")
        touch([.tap(CGPoint(x: w.midX, y: w.minY + 70))], "tap")
        pause(0.4)
        touch([.drag(CGPoint(x: w.midX, y: w.minY + 110), CGPoint(x: w.midX, y: w.maxY - 120), over: 0.25)], "swipe")
        pause(0.4)
        touch([.drag(CGPoint(x: w.minX + 2, y: w.midY), CGPoint(x: w.maxX * 0.85, y: w.midY), over: 0.25)], "swipe")
        return false
    }

    // MARK: Acting

    /// Never pressed, whatever the place: what leaves the app, writes into the simulator's Photos, or reaches a server.
    private static let never = /(?i)add to photos|save to photos|into photos|share|airdrop|\bsend\b|\bpair\b|unpair/
    /// Elements the fingers work on: the timeline and what lies on it, the pictures, the sliders, the handles.
    private static let grips = ["video.waiting.", "video.item.", "video.overlay.", "video.sound.", "video.handle.", "slider.", "crop.",
                                "transform.", "gradient.", "pad.", "spot.", "photo", "histogram", "video.timeline", "video.viewer",
                                "version.row", "recent.photo", "videos.timeline.", "videos.clip.", "videos.take.", "videos.recent."]

    private func denied(_ e: Look.Element, in look: Look) -> Bool {
        if e.inWeb && e.type == .link { return true }
        if !mayLeave, isWayOut(e, look) { return true }
        // Export's own choice of Share is the way a photo's export is made here (the share sheet is then left); into
        // Photos is refused by the app itself on a stand-in library.
        if e.label == "Share", e.type == .button, look.has(id: "export.start") { return false }
        return (e.label + " " + e.id).firstMatch(of: Self.never) != nil
    }

    /// The place's own way out (the page before, the photo closed, the camera closed): pressed one action in twelve,
    /// so a run stays where it is meant to be.
    private func isWayOut(_ e: Look.Element, _ look: Look) -> Bool {
        guard atTheDoor(look) else { return false }
        switch place {
        case .editor: return e.label == "Back to Tonalité"
        case .camera: return e.id == "camera.close" || e.label == "Close the camera"
        default: return e.id == "BackButton"
        }
    }

    /// The screen shown is the place's first, which its way out leaves.
    private func atTheDoor(_ look: Look) -> Bool {
        switch (place, look.screen) {
        case (.editor, "the photo editor"), (.camera, "the camera, photo"), (.camera, "the camera, video"), (.photos, "Photos"),
             (.videos, "Videos"), (.timeline, "a timeline"), (.settings, "Settings"): true
        default: false
        }
    }

    private func controls(_ look: Look) -> [Look.Element] {
        let kinds: Set<XCUIElement.ElementType> = [.button, .switch, .toggle, .slider, .textField, .secureTextField, .searchField, .textView,
                                                   .cell, .menuItem, .stepper, .pickerWheel, .segmentedControl, .key, .tab]
        return look.elements.filter { e in
            look.onScreen(e) && !denied(e, in: look) && !e.part && e.type != .application && e.type != .window
                && (kinds.contains(e.type) || (!e.id.isEmpty && e.type != .navigationBar && e.type != .webView && e.type != .keyboard))
                && e.frame.width < look.window.width * 0.98
        }
    }

    private func grips(_ look: Look) -> [Look.Element] {
        look.elements.filter { e in look.onScreen(e) && !e.part && Self.grips.contains { e.id == $0 || ($0.hasSuffix(".") && e.id.hasPrefix($0)) } }
    }

    private func fields(_ look: Look) -> [Look.Element] {
        look.elements.filter { look.onScreen($0) && [.textField, .secureTextField, .searchField, .textView].contains($0.type) && !$0.inWeb }
    }

    private func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    private func name(_ e: Look.Element) -> String {
        // A button with only a picture has the picture's name for an identifier: its label says what it is.
        let n = e.id.isEmpty ? "“\(e.label.prefix(30))”" : e.label.isEmpty || e.type != .button || e.id.contains(e.label) ? e.id : "\(e.id) “\(e.label.prefix(24))”"
        guard n != "“”" else {
            let kinds: [XCUIElement.ElementType: String] = [.button: "button", .cell: "row", .textField: "text field", .secureTextField: "text field",
                                                        .textView: "text field", .searchField: "search field", .slider: "slider",
                                                        .switch: "switch", .toggle: "switch", .menuItem: "menu's choice"]
            return "a \(kinds[e.type] ?? "control (\(e.type.rawValue))") with no name at \(Int(e.frame.midX)),\(Int(e.frame.midY))"
        }
        return n
    }

    /// A point of the screen away from its top and bottom edges (where iOS's own swipes begin) and off what is never
    /// pressed.
    private func anywhere(_ look: Look) -> CGPoint {
        let w = look.window
        let no = look.elements.filter { look.onScreen($0) && denied($0, in: look) }.map(\.frame)
        for _ in 0..<20 {
            let p = CGPoint(x: random.between(w.minX + 4, w.maxX - 4), y: random.between(w.minY + 64, w.maxY - 44))
            if !no.contains(where: { $0.contains(p) }) { return p }
        }
        return CGPoint(x: w.midX, y: w.minY + 64)
    }

    /// A point inside `e`, on the screen.
    private func inside(_ e: Look.Element, _ look: Look) -> CGPoint {
        let r = e.frame.intersection(look.window.insetBy(dx: 3, dy: 3)).insetBy(dx: 2, dy: 2)
        guard r.width > 0, r.height > 0 else { return center(e.frame) }
        return CGPoint(x: random.between(r.minX, r.maxX), y: random.between(r.minY, r.maxY))
    }

    /// A place a finger might go: on a control, on something the fingers work on, or anywhere.
    private func target(_ look: Look, grip: Double = 0.4) -> (point: CGPoint, name: String) {
        let roll = random.unit()
        if roll < grip, let g = random.pick(grips(look)) {
            let p = inside(g, look)
            return (p, "\(name(g)) at \(Int(p.x)),\(Int(p.y))")
        }
        if roll < 0.85, let c = random.pick(controls(look)) { return (center(c.frame), name(c)) }
        let p = anywhere(look)
        return (p, "\(Int(p.x)),\(Int(p.y))")
    }

    private enum Kind: CaseIterable {
        case tap, tapAnywhere, doubleTap, hold, drag, dragBetween, burst, pinch, twoFingers, twist, tapWhileDragging
        case openThenTouch, turn, turnMidDrag, away, awayMidDrag, type, leave, script
    }

    private func weight(_ kind: Kind, _ look: Look) -> Double {
        let system = look.screen == "a picker of iOS" || look.screen == "the share sheet"
        // iOS's own sheets are not the app: only left.
        if system { return kind == .leave ? 1 : 0 }
        switch kind {
        case .tap: return 24
        case .tapAnywhere: return 6
        case .doubleTap: return 6
        case .hold: return 7
        case .drag: return 14
        case .dragBetween: return 8
        case .burst: return 7
        case .pinch: return 4
        case .twoFingers: return 4
        case .twist: return 2
        case .tapWhileDragging: return 6
        case .openThenTouch: return 6
        case .turn: return 2
        case .turnMidDrag: return 2
        case .away: return 1.5
        case .awayMidDrag: return 1
        case .type: return fields(look).isEmpty ? 0 : 12
        // Not out of the place itself, but now and then.
        case .leave: return atTheDoor(look) && !mayLeave ? 0 : 2
        case .script: return place == .timeline && look.screen == "a timeline" ? 5 : 0
        }
    }

    /// One action, chosen by the seed among those that make sense on what is shown.
    private func act(_ look: Look, _ n: Int) {
        mayLeave = random.chance(1.0 / 12)
        let weights = Kind.allCases.map { ($0, weight($0, look)) }
        var roll = random.unit() * weights.reduce(0) { $0 + $1.1 }
        var kind = Kind.tap
        for (k, w) in weights {
            roll -= w
            if roll < 0 { kind = k; break }
        }
        let w = look.window
        switch kind {
        case .tap:
            guard let c = random.pick(controls(look)) else { return act(.tapAnywhere, look) }
            log("tap \(name(c))")
            touch([.tap(center(c.frame))], "tap")
        case .tapAnywhere:
            act(.tapAnywhere, look)
        case .doubleTap:
            let t = target(look)
            log("double tap \(t.name)")
            touch([Touches.Finger(points: [(t.point, 0), (t.point, 0.04)]), Touches.Finger(points: [(t.point, 0.16), (t.point, 0.2)])], "double tap")
        case .hold:
            let t = target(look, grip: 0.6)
            let seconds = random.one([0.4, 0.7, 1.2, 2.0])
            log("hold \(t.name) for \(seconds) s")
            touch([.tap(t.point, held: seconds)], "hold")
        case .drag:
            let from = target(look, grip: 0.7)
            // Along one axis mostly, as a person's drags are; sometimes anywhere.
            var to = anywhere(look)
            let far = random.between(20, 260) * (random.chance(0.5) ? 1 : -1)
            switch random.below(4) {
            case 0: to = CGPoint(x: from.point.x + far, y: from.point.y + random.between(-6, 6))
            case 1: to = CGPoint(x: from.point.x + random.between(-6, 6), y: from.point.y + far)
            default: break
            }
            to = CGPoint(x: min(max(to.x, w.minX + 2), w.maxX - 2), y: min(max(to.y, w.minY + 50), w.maxY - 30))
            let hold = random.one([0, 0, 0.3, 0.5, 0.9])
            let over = random.one([0.06, 0.15, 0.4, 1.0])
            let rest = random.one([0, 0, 0.5, 1.0])
            log("drag from \(from.name) to \(Int(to.x)),\(Int(to.y)), held \(hold) s first, over \(over) s, held \(rest) s at the end")
            touch([.drag(from.point, to, hold: hold, over: over, thenHold: rest)], "drag")
        case .dragBetween:
            let all = controls(look) + grips(look)
            guard let a = random.pick(all), let b = random.pick(all) else { return act(.tapAnywhere, look) }
            let hold = random.one([0, 0.4, 0.8])
            let (pa, pb) = (inside(a, look), inside(b, look))
            log("drag from \(name(a)) to \(name(b)), held \(hold) s first")
            touch([.drag(pa, pb, hold: hold, over: random.one([0.15, 0.5]))], "drag between")
        case .burst:
            guard let c = random.pick(controls(look)) else { return act(.tapAnywhere, look) }
            let times = 3 + random.below(6)
            let gap = random.one([0.05, 0.08, 0.14])
            log("tap \(name(c)) \(times) times, \(gap) s apart")
            let p = center(c.frame)
            touch((0..<times).map { Touches.Finger.tap(p, at: Double($0) * gap, held: 0.02) }, "burst")
        case .pinch:
            let t = target(look, grip: 0.9)
            let (a, b) = (random.between(20, 60), random.between(80, 170))
            let (from, to) = random.chance(0.5) ? (a, b) : (b, a)
            let angle = random.between(0, .pi)
            func finger(_ sign: CGFloat) -> Touches.Finger {
                .drag(CGPoint(x: t.point.x + sign * cos(angle) * from, y: t.point.y + sign * sin(angle) * from),
                      CGPoint(x: t.point.x + sign * cos(angle) * to, y: t.point.y + sign * sin(angle) * to), over: random.one([0.2, 0.5]))
            }
            log("pinch \(from < to ? "open" : "shut") about \(t.name)")
            touch([finger(1), finger(-1)], "pinch")
        case .twoFingers:
            let t = target(look, grip: 0.9)
            let d = CGPoint(x: random.between(-180, 180), y: random.between(-180, 180))
            log("two fingers dragged by \(Int(d.x)),\(Int(d.y)) from \(t.name)")
            touch([.drag(CGPoint(x: t.point.x - 30, y: t.point.y), CGPoint(x: t.point.x - 30 + d.x, y: t.point.y + d.y), over: 0.4),
                   .drag(CGPoint(x: t.point.x + 30, y: t.point.y), CGPoint(x: t.point.x + 30 + d.x, y: t.point.y + d.y), over: 0.4)], "two fingers")
        case .twist:
            let t = target(look, grip: 0.9)
            let turn = random.between(-1.5, 1.5)
            func finger(_ sign: CGFloat) -> Touches.Finger {
                Touches.Finger(points: (0...10).map { n in
                    let a = turn * Double(n) / 10
                    return (CGPoint(x: t.point.x + sign * cos(a) * 70, y: t.point.y + sign * sin(a) * 70), Double(n) * 0.04)
                })
            }
            log("two fingers twisted about \(t.name)")
            touch([finger(1), finger(-1)], "twist")
        case .tapWhileDragging:
            // One finger drags; a second taps a control while the first is still down.
            let from = target(look, grip: 0.8)
            guard let c = random.pick(controls(look)) else { return act(.tapAnywhere, look) }
            let to = anywhere(look)
            let hold = random.one([0, 0.5])
            log("drag from \(from.name) to \(Int(to.x)),\(Int(to.y)), held \(hold) s first, and tap \(name(c)) meanwhile")
            touch([.drag(from.point, to, hold: hold, over: 1.2, thenHold: 0.4), .tap(center(c.frame), at: hold + 0.5)], "tap while dragging")
        case .openThenTouch:
            // A control tapped (often one that opens a sheet or a menu), and a second touch before the screen has settled.
            guard let c = random.pick(controls(look).filter { $0.type == .button }) else { return act(.tapAnywhere, look) }
            let t = target(look)
            let wait = random.one([0.1, 0.25, 0.45])
            if random.chance(0.5) {
                log("tap \(name(c)), then tap \(t.name) \(wait) s later")
                touch([.tap(center(c.frame)), .tap(t.point, at: wait)], "tap then tap")
            } else {
                log("tap \(name(c)), then swipe down from \(t.name) \(wait) s later")
                touch([.tap(center(c.frame)), .drag(t.point, CGPoint(x: t.point.x, y: min(t.point.y + 300, w.maxY - 30)), at: wait, over: 0.2)], "tap then swipe")
            }
        case .turn:
            let to = turned()
            log("turn the phone: \(Self.name(to))")
            XCUIDevice.shared.orientation = to
        case .turnMidDrag:
            let from = target(look, grip: 0.8)
            let to = anywhere(look)
            let side = turned()
            log("drag from \(from.name) to \(Int(to.x)),\(Int(to.y)), and turn the phone meanwhile: \(Self.name(side))")
            touch([.drag(from.point, to, hold: 0.3, over: 1.6, thenHold: 0.5)], "drag while turning") { XCUIDevice.shared.orientation = side }
        case .away:
            log("away to the Home screen and back")
            XCUIDevice.shared.press(.home)
            pause(random.one([0.5, 1.5, 3]))
            app.activate()
            _ = app.wait(for: .runningForeground, timeout: 10)
        case .awayMidDrag:
            let from = target(look, grip: 0.8)
            let to = anywhere(look)
            log("drag from \(from.name) to \(Int(to.x)),\(Int(to.y)), and away to the Home screen meanwhile, then back")
            // The Home screen brought forward, not the Home button pressed: XCTest refuses a second gesture meanwhile.
            touch([.drag(from.point, to, hold: 0.3, over: 1.4, thenHold: 0.4)], "drag while leaving") {
                XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
            }
            pause(1)
            app.activate()
            _ = app.wait(for: .runningForeground, timeout: 10)
        case .type:
            guard let field = random.pick(fields(look)) else { return act(.tapAnywhere, look) }
            type(into: field)
        case .leave:
            leaveOnce(look)
        case .script:
            script(look)
        }
    }

    private func act(_ kind: Kind, _ look: Look) {
        // The one the others fall back on: a tap anywhere.
        let p = anywhere(look)
        log("tap at \(Int(p.x)),\(Int(p.y))")
        touch([.tap(p)], "tap")
    }

    /// Text a field may not expect: nothing, a great deal, emoji, right to left, and numbers that aren't.
    private static let odd: [(String, String)] = [
        ("nothing", ""), ("spaces", "   "), ("very long", String(repeating: "Long name of a thing ", count: 15)),
        ("emoji", "🎬👩🏽‍🚀🇨🇦✨ fin"), ("right to left", "مرحبا بالعالم שלום"), ("a right-to-left override", "\u{202E}abc"),
        ("stacked marks", "Z\u{0351}\u{036B}\u{0343}a\u{0334}\u{0335}l\u{0321}g\u{0489}o"), ("a path", "../../etc/passwd"),
        ("a quote and a slash", "a\"b'c\\d/e:f"), ("zero", "0"), ("a negative", "-1"), ("too large", "99999999999999999999"),
        ("an exponent", "1e309"), ("not a number", "NaN"), ("a decimal comma", "1,5"), ("a fraction", "½"),
    ]

    private func type(into field: Look.Element) {
        guard let (what, text) = random.pick(Self.odd) else { return }
        let clear = random.chance(0.7), submit = random.chance(0.5)
        log("type \(what) into \(name(field))\(clear ? ", cleared first" : "")\(submit ? ", then Return" : "")")
        touch([.tap(center(field.frame))], "tap")
        pause(0.8)
        // Only with the keyboard's attention: XCTest fails a test that types into nothing.
        guard app.state == .runningForeground, app.keyboards.count > 0 || focused() else { return }
        let all = (clear ? String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) : "") + text + (submit ? "\n" : "")
        guard !all.isEmpty else { return }
        let lenient = XCTExpectedFailure.Options()
        lenient.isStrict = false
        XCTExpectFailure("typing into a field that has gone is not a failure of the app", options: lenient) { app.typeText(all) }
    }

    /// Some text field has the keyboard's attention (with the Mac's keyboard connected, no keyboard shows).
    private func focused() -> Bool {
        let fields = app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true"))
        return fields.count > 0
    }

    /// Longer moves a timeline's page is made of, which random touches would seldom finish: clips imported from the
    /// takes, a title, and a waiting piece carried onto the timeline or let go off it.
    private func script(_ look: Look) {
        switch random.below(look.has(prefix: "video.waiting.") ? 5 : 2) {
        case 0:
            guard tap(id: "video.addVideo", in: look), wait(4, for: { $0.has(id: "video.import.takes") }) else { return log("import: no menu") }
            log("import from the takes: some clips chosen, Done")
            tap(id: "video.import.takes")
            guard wait(8, for: { $0.has(id: "video.add") }), let list = (try? app.snapshot()).map({ Look($0, took: 0) }) else { return }
            let adds = list.elements.filter { $0.id == "video.add" && list.onScreen($0) }
            for _ in 0..<(1 + random.below(3)) {
                if let add = random.pick(adds) { touch([.tap(center(add.frame))], "tap") }
            }
            pause(0.3)
            if let done = (try? app.snapshot()).map({ Look($0, took: 0) })?.elements.last(where: { $0.label == "Done" && $0.type == .button }) {
                touch([.tap(center(done.frame))], "tap")
            }
        case 1:
            guard tap(id: "video.addVideo", in: look), wait(4, for: { $0.has(id: "video.title") }) else { return log("text: no menu") }
            log("the + menu's Text: a title waits")
            tap(id: "video.title")
        default:
            // A waiting piece held and carried: onto the timeline, or let go elsewhere.
            let waiting = look.elements.filter { $0.id.hasPrefix("video.waiting.") && $0.id != "video.waiting.clear" && look.onScreen($0) }
            guard let piece = random.pick(waiting), let timeline = look.first(id: "video.timeline") else { return }
            let to = random.chance(0.8) ? inside(timeline, look) : anywhere(look)
            let hold = random.one([0.2, 0.4, 0.7])
            log("carry \(piece.id) to \(Int(to.x)),\(Int(to.y)), held \(hold) s first")
            touch([.drag(CGPoint(x: piece.frame.minX + piece.frame.width * 0.3, y: piece.frame.midY), to, hold: hold, over: 0.6, thenHold: 0.2)], "carry")
        }
    }

    // MARK: Fingers, turns and notes

    /// The fingers played (StressTouches.swift), with `meanwhile` done 0.6 s after they begin, while they are still
    /// down. With XCUITest's own gestures where they can't be played: one finger only, and `meanwhile` after it.
    private func touch(_ fingers: [Touches.Finger], _ what: String, meanwhile: (() -> Void)? = nil) {
        guard app.state == .runningForeground else { return }
        let fingers = fingers.map(offSystemEdges)
        let held = orientation
        let screen = held == .portrait ? .zero : app.windows.firstMatch.frame.size
        if let playing = Touches.begin(fingers, named: what, orientation: held, screen: screen) {
            if let meanwhile {
                pause(0.6)
                meanwhile()
            }
            Touches.finish(playing)
            return
        }
        defer { meanwhile?() }
        guard let finger = fingers.first, let first = finger.points.first, let last = finger.points.last else { return }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: first.at.x, dy: first.at.y))
        if hypot(last.at.x - first.at.x, last.at.y - first.at.y) < 4 {
            last.time - first.time > 0.3 ? from.press(forDuration: last.time - first.time) : from.tap()
        } else {
            from.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: last.at.x, dy: last.at.y)))
        }
    }

    /// How far in from the screen's top and bottom edges (as it is held) iOS's own swipes begin: Notification Centre
    /// and Control Centre from the top, Home and the app switcher from the bottom.
    private static let systemEdges = (top: CGFloat(44), bottom: CGFloat(34))

    /// A finger that moves begins off iOS's edges: moved in from them, as far as it must. A finger that stays (a tap, a
    /// hold) is left where it is, and so are the run's own leaving swipes, which begin inside already. Without it, a
    /// drag from a control at the top of a screen on its side pulled iOS's cover down over the app (see `systemOver`).
    private func offSystemEdges(_ finger: Touches.Finger) -> Touches.Finger {
        let w = screenFrame
        guard let first = finger.points.first, w.height > 200,
              finger.points.contains(where: { hypot($0.at.x - first.at.x, $0.at.y - first.at.y) >= 4 }) else { return finger }
        let y = min(max(first.at.y, w.minY + Self.systemEdges.top), w.maxY - Self.systemEdges.bottom)
        guard y != first.at.y else { return finger }
        var points = finger.points
        // The finger's start, and its hold there before it moves.
        for i in points.indices {
            guard points[i].at == first.at else { break }
            points[i].at.y = y
        }
        return Touches.Finger(points: points)
    }

    /// How the app's screen is held (a private property of XCUIApplication; upright where it can't be read).
    private var orientation: UIInterfaceOrientation {
        guard app.responds(to: NSSelectorFromString("interfaceOrientation")),
              let raw = (app.value(forKey: "interfaceOrientation") as? NSNumber)?.intValue,
              let o = UIInterfaceOrientation(rawValue: raw), o != .unknown else { return .portrait }
        return o
    }

    private func turned() -> UIDeviceOrientation {
        let now = XCUIDevice.shared.orientation
        let others: [UIDeviceOrientation] = [.portrait, .landscapeLeft, .landscapeRight, .portrait].filter { $0 != now }
        return random.pick(others) ?? .portrait
    }

    private static func name(_ o: UIDeviceOrientation) -> String {
        switch o {
        case .landscapeLeft: "on its left side"
        case .landscapeRight: "on its right side"
        case .portraitUpsideDown: "upside down"
        default: "upright"
        }
    }

    private func log(_ action: String) {
        done.append(action)
        print("STRESS \(place.rawValue) #\(done.count): \(action)")
    }

    private func note(_ text: String) {
        print("STRESS \(place.rawValue) note: \(text)")
    }

    // MARK: The report

    /// The run failed: the seed, the last thirty actions, a screenshot, and how to make the run again.
    private func fail(_ why: String) {
        guard !failed else { return }
        failed = true
        let recent = done.enumerated().suffix(30).map { "  \($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        var text = "## \(place.rawValue): \(why)\n\n"
        text += "Seed \(config.seed), after \(done.count) actions of a run of \(config.actions). Again, the same run:\n\n"
        text += "    TONALITE_STRESS_SEED=\(config.seed) TONALITE_STRESS_ACTIONS=\(config.actions) TONALITE_CRAWL_ONLY=Stress/test\(place.rawValue.capitalized) dev/crawl\n\n"
        text += "The last actions:\n\n\(recent)\n\n"
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "Stress, \(place.rawValue), seed \(config.seed): \(why)"
        attachment.lifetime = .keepAlways
        test.add(attachment)
        if let out = config.out {
            let folder = out.appendingPathComponent("stress", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stem = "\(place.rawValue)-\(config.seed)"
            try? shot.pngRepresentation.write(to: folder.appendingPathComponent(stem + ".png"))
            text += "The screen then: stress/\(stem).png"
            if app.state == .runningForeground {
                try? Data(app.debugDescription.utf8).write(to: folder.appendingPathComponent(stem + "-screen.txt"))
                text += "; what was on it: stress/\(stem)-screen.txt"
            }
            text += "\n\n"
        }
        append(text)
        print("STRESS FAILURE\n\(text)")
        XCTFail("Stress, \(place.rawValue), seed \(config.seed), action \(done.count): \(why)")
    }

    /// The run's figures, one line a place, in the report.
    private func summary() {
        var line = "- **\(place.rawValue)**, seed \(config.seed): \(done.count) actions, \(failed ? "failed" : "passed")"
        if let first = memory.first, let last = memory.last, let most = memory.max() {
            line += String(format: "; footprint %.0f MB at first, %.0f at most, %.0f at the end", first, most, last)
        }
        line += String(format: "; slowest answer %.1f s", slowest)
        if slowAnswers > 0 { line += " (\(slowAnswers) over the limit)" }
        if takenAway > 0 { line += "; taken away by iOS and brought back \(takenAway) time\(takenAway == 1 ? "" : "s")" }
        if !unknown.isEmpty { line += "; screens the test doesn't know: " + unknown.map { "[\($0)]" }.joined(separator: " ") }
        append(line + "\n")
        print("STRESS SUMMARY \(line)")
    }

    private func append(_ text: String) {
        guard let out = config.out else { return }
        let file = out.appendingPathComponent("stress.md")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(("# Stress\n\n" + text).utf8).write(to: file)
        }
    }
}
