// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The swipe from the screen's left edge that goes back, on the screens iOS does not give it to: the cameras, a develop
// watched, the photo in the editor. The owner's own use, recorded 27 and 28 December 2026: seven such swipes, one answered
// (Settings, which iOS answers); three on a develop, two on the video camera, one on the photo did nothing
// (docs/UX-REVIEW.md, "Watched in use"). It goes back when the finger lifts, as the screen's own button does.

import Foundation

/// Whether a finger's path is that swipe. The seven began 6 to 26 points in and went 92 to 368 points at 650 to 2400
/// points a second; a slider moved from its end, which begins there too, goes at 50 to 130.
public enum BackSwipe {
    /// How far in from the edge it may begin.
    public static let edge = 28.0
    static let least = 60.0
    /// In points a second, from down to up.
    static let slowest = 300.0

    public static func begins(at x: Double) -> Bool { x <= edge }

    public static func isBack(from x: Double, right: Double, down: Double, seconds: Double) -> Bool {
        begins(at: x) && right >= least && right > abs(down) * 1.5 && right >= slowest * seconds
    }
}

#if os(iOS)
import SwiftUI
import UIKit

public extension View {
    /// Goes back at a swipe from the left edge while `on`; what else the finger is on sees it too.
    func backSwipe(_ on: Bool = true, perform back: @escaping () -> Void) -> some View {
        gesture(BackSwipeGesture(on: on, back: back))
    }
}

struct BackSwipeGesture: UIGestureRecognizerRepresentable {
    let on: Bool
    let back: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = on
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { pan.isEnabled = on }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .ended else { return }
        let c = context.coordinator, moved = pan.translation(in: nil)
        if BackSwipe.isBack(from: c.x, right: moved.x, down: moved.y, seconds: ProcessInfo.processInfo.systemUptime - c.began) { back() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Where the finger came down, from the window's left, and when.
        var x = 0.0, began = 0.0

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            (x, began) = (touch.location(in: nil).x, touch.timestamp)
            return BackSwipe.begins(at: x)
        }

        /// To the right, or not at all.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let t = pan.translation(in: nil)
            return t.x > abs(t.y)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
