// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The tool strip's groups as the tests reach them: the strip scrolls when its groups don't fit (eight on a phone
// held upright, `ToolStrip` in ContentView.swift), so a group may first have to be brought into view.

import XCTest

extension XCUIApplication {
    /// `group` brought into the strip: the strip dragged toward it, from a group in view, until it can be tapped.
    /// False when it could not be (no group in view, or six drags moved nothing).
    @MainActor
    func reachGroup(_ group: XCUIElement) -> Bool {
        let window = windows.firstMatch.frame
        func inView(_ e: XCUIElement) -> Bool {
            e.exists && window.insetBy(dx: 1, dy: 1).contains(CGPoint(x: e.frame.midX, y: e.frame.midY))
        }
        for _ in 0..<6 where !inView(group) {
            let groups = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).allElementsBoundByIndex
            guard let held = groups.first(where: inView) else { return false }
            // The strip is a column on its side (its groups share a left edge), a row upright.
            let vertical = abs(held.frame.minX - group.frame.minX) < 1
            let ahead = vertical ? group.frame.midY > window.midY : group.frame.midX > window.midX
            let step = (vertical ? window.height : window.width) * 0.4 * (ahead ? -1 : 1)
            let start = held.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(vertical ? CGVector(dx: 0, dy: step) : CGVector(dx: step, dy: 0)))
        }
        return inView(group) && group.isHittable
    }
}

/// The strip's first and last groups, as ToolGroup lists them (the test target can't see the app's types).
enum ToolGroups {
    static let first = "crop"
    static let last = "history"
}
