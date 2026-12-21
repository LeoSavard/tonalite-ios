// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The panels' menus and groups as the tests reach them (the owner, 2026-12-21): Masks → Add's groups (Tools,
// Gradients, People, Features), each opened with a tap and closed with a second; B&W and film's Film type menu.

import XCTest

extension XCUIApplication {
    /// The group of Masks → Add that holds `kind` (`brush`, `linear`, `subject`, …), as MasksPanel's AddMenu.
    static func maskGroup(_ kind: String) -> String {
        switch kind {
        case "brush", "color": "tools"
        case "linear", "radial": "gradients"
        case "depth", "sky": "features"
        default: "people"
        }
    }

    /// The Add chip of `kind`, its group opened if it isn't (nil when the group isn't offered: no such masks made).
    @MainActor
    func addMaskChip(_ kind: String) -> XCUIElement? {
        let chip = buttons["mask.add.\(kind)"]
        if chip.exists { return chip }
        let group = buttons["mask.group.\(Self.maskGroup(kind))"]
        guard group.exists else { return nil }
        if !group.isSelected { group.tap() }
        return chip.waitForExistence(timeout: 3) ? chip : nil
    }

    /// Whether Masks → Add offers `kind` (its group shown, and the kind in it).
    @MainActor
    func offersMask(_ kind: String) -> Bool { addMaskChip(kind) != nil }

    /// The Film type menu's chosen option, as its label says it ("No film", "Colour film", "Black & white",
    /// "Film negative").
    @MainActor
    var filmType: String { buttons["look.menu"].value as? String ?? "" }

    /// Film type → `label`, chosen from the menu; false when the menu or the option isn't there.
    @MainActor
    @discardableResult
    func chooseFilmType(_ label: String) -> Bool {
        let menu = buttons["look.menu"]
        guard menu.waitForExistence(timeout: 5) else { return false }
        for _ in 0..<3 where !menu.isHittable { swipeDown() }
        menu.tap()
        // The menu's items, over everything else: by name, not the panel's chips of the same name.
        var item = collectionViews.buttons[label]
        if !item.waitForExistence(timeout: 3) {
            item = buttons.matching(NSPredicate(
                format: "label == %@ AND NOT (identifier BEGINSWITH 'negative.') AND identifier != 'look.menu'", label)).firstMatch
        }
        guard item.waitForExistence(timeout: 2) else { return false }
        item.tap()
        return true
    }
}
