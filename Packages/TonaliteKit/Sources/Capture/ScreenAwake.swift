// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The screen kept on while the app does something a person watches or waits for (the owner, 2026-12-19): a camera
// mode open, a film or timeline playing, a merge, a develop or an export under way. Each asks by its own reason; the
// screen may lock again once none is left, so one ending doesn't let the screen lock under another.

#if canImport(UIKit)
import UIKit

@MainActor
public enum ScreenAwake {
    private static var reasons: Set<String> = []

    /// `reason` keeps the screen on (`true`) or no longer (`false`).
    public static func set(_ reason: String, _ on: Bool) {
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        let keep = !reasons.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != keep { UIApplication.shared.isIdleTimerDisabled = keep }
    }

    /// The reasons keeping it on now.
    public static var now: Set<String> { reasons }
}
#endif
