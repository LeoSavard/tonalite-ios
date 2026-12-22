// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Putting clips on a timeline as the owner laid it out (2026-12-16; WaitingArea.swift): imported from the takes into
// the waiting area, then each held and dragged onto the timeline, into the storyline or over it.

import XCTest

enum TimelineImport {
    /// The clips at `indices` of the takes' list, imported; true when they wait above the timeline.
    @MainActor
    @discardableResult
    static func fromTakes(_ app: XCUIApplication, _ indices: [Int]) -> Bool {
        app.buttons["video.addVideo"].firstMatch.tap()
        let takes = app.buttons["video.import.takes"].firstMatch
        guard takes.waitForExistence(timeout: 5) else { return false }
        takes.tap()
        let plus = app.buttons.matching(identifier: "video.add")
        guard plus.firstMatch.waitForExistence(timeout: 15) else { return false }
        for i in indices { plus.element(boundBy: i).tap() }
        app.buttons["Done"].firstMatch.tap()
        return app.descendants(matching: .any)["video.waiting.0"].waitForExistence(timeout: 10)
    }

    /// The first waiting piece held and dragged to `spot` of the timeline (normalized), then a moment to settle.
    @MainActor
    static func drag(_ app: XCUIApplication, to spot: CGVector) {
        let piece = app.descendants(matching: .any)["video.waiting.0"].firstMatch
        guard piece.waitForExistence(timeout: 10) else { return }
        let timeline = app.descendants(matching: .any)["video.timeline"].firstMatch
        piece.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: timeline.coordinate(withNormalizedOffset: spot))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    /// The clips at `indices` imported and put at the storyline's end, in order.
    @MainActor
    @discardableResult
    static func intoStoryline(_ app: XCUIApplication, _ indices: [Int]) -> Bool {
        guard fromTakes(app, indices) else { return false }
        for _ in indices { drag(app, to: CGVector(dx: 0.97, dy: 0.55)) }
        return app.buttons["video.item.\(indices.count - 1)"].waitForExistence(timeout: 10)
    }

    /// The first of the takes' clips at least `least` seconds long (by the length each row shows), imported and put in
    /// the storyline; its length, or nil when the list has none. The list is scrolled down as far as it takes: in the
    /// release's crawl of 2026-12-21 the camera test's stand-in takes, 2 s each and the newest, filled the first forty
    /// rows. For a test that needs room in a clip, whatever the library holds first.
    @MainActor
    static func intoStoryline(_ app: XCUIApplication, atLeast least: Double) -> Double? {
        app.buttons["video.addVideo"].firstMatch.tap()
        let takes = app.buttons["video.import.takes"].firstMatch
        guard takes.waitForExistence(timeout: 5) else { return nil }
        takes.tap()
        let plus = app.buttons.matching(identifier: "video.add")
        guard plus.firstMatch.waitForExistence(timeout: 15) else { return nil }
        let lengths = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]+:[0-9]{2}\\.[0-9]{2}$"))
        func length(_ label: String) -> Double {
            let mmss = label.split(separator: ":")
            return mmss.count == 2 ? (Double(mmss[0]) ?? 0) * 60 + (Double(mmss[1]) ?? 0) : 0
        }
        var chosen: Double?
        var last = ""
        for _ in 0..<30 {
            // The first long enough in view, and the "+" on its row (the one level with it).
            if let row = lengths.allElementsBoundByIndex.first(where: { $0.isHittable && length($0.label) >= least }) {
                let y = row.frame.midY
                let add = plus.allElementsBoundByIndex.filter(\.isHittable).min { abs($0.frame.midY - y) < abs($1.frame.midY - y) }
                if let add, abs(add.frame.midY - y) < 40 {
                    chosen = length(row.label)
                    add.tap()
                }
                break
            }
            // Down the list, until its end stops moving it.
            let seen = lengths.allElementsBoundByIndex.map { "\($0.label)@\($0.frame.midY)" }.joined(separator: " ")
            if seen == last { break }
            last = seen
            app.swipeUp()
        }
        app.buttons["Done"].firstMatch.tap()
        guard let chosen, app.descendants(matching: .any)["video.waiting.0"].waitForExistence(timeout: 10) else { return nil }
        drag(app, to: CGVector(dx: 0.97, dy: 0.55))
        return app.buttons["video.item.0"].waitForExistence(timeout: 10) ? chosen : nil
    }

    /// The clip at `index` imported and laid over the storyline on a new lane at the top, from the left of what shows.
    @MainActor
    @discardableResult
    static func over(_ app: XCUIApplication, _ index: Int) -> Bool {
        guard fromTakes(app, [index]) else { return false }
        drag(app, to: CGVector(dx: 0.55, dy: 0.04))
        return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video.overlay.'")).firstMatch.waitForExistence(timeout: 10)
    }
}
