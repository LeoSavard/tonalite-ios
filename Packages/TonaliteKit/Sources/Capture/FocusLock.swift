// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lock, at the foot of the focus slider (FocusSlider.swift; the owner, 2026-12-28: "a lock button in place of the auto
// button on the focus slider. The auto button would move to the other end of the slider. I don't want to lock focus and
// exposure at the same time"): the focus held where the camera found it, and the exposure left alone. Tapped just after the
// picture, while the lens still looks, it waits until the lens has stopped.

import Foundation

public enum FocusLock {
    /// What the chip at the foot of the video picture says is held, each held by itself: the exposure by a long press on the
    /// picture, the focus by Lock.
    public static func held(exposure: Bool, focus: Bool) -> String? {
        switch (exposure, focus) {
        case (true, true): "AE, AF held"
        case (true, false): "AE held"
        case (false, true): "AF held"
        case (false, false): nil
        }
    }

    /// Where the lens is once it has stopped moving, or after `tries` looks of 20 ms at it, a second in all; nil without one,
    /// or called off meanwhile.
    @MainActor
    public static func settled(tries: Int = 50, pause: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(20)) },
                               _ lens: @MainActor () -> (position: Float, moving: Bool)?) async -> Float? {
        for _ in 0..<tries {
            guard let now = lens() else { return nil }
            if !now.moving { return now.position }
            await pause()
            if Task.isCancelled { return nil }
        }
        return lens()?.position
    }
}
