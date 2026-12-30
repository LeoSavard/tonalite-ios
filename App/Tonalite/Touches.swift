// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Touch handling SwiftUI's own gestures can't express, wrapped for it:
// - a sideways drag that leaves a vertical swipe to the sheet it scrolls in (the web's slider rows are `touch-action:
//   pan-y`, web/src/lib/ui/Slider.svelte): SwiftUI's DragGesture inside a ScrollView keeps the touch either way, so a
//   swipe over the controls never scrolled them (the owner's report, 2026-12-08);
// - every touch anywhere, seen but never taken: fine mode ends when the person moves on to something else, as the
//   web's slider listens for any pointer down outside it.

import Capture
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

extension View {
    /// Goes back at a swipe from the screen's left edge while `on` (Capture's BackSwipe.swift). Here so that the app's other
    /// files need not import Capture, whose style has names of its own.
    func goesBack(bySwipe on: Bool, perform back: @escaping () -> Void) -> some View { backSwipe(on, perform: back) }

    /// Told whether the phone's top, with the island, is at the screen's left (held sideways), as the screen is turned.
    func watchesHeld(_ held: @escaping (UIInterfaceOrientation) -> Void) -> some View { background(HeldWatcher(held)) }
}

/// The edges the photo editor keeps held sideways (Capture's CameraEdges.swift).
func sidewaysEdges(_ edges: EdgeInsets, held: UIInterfaceOrientation) -> EdgeInsets { CameraEdges.sideways(edges, held: held) }

/// One finger moving sideways, or, `upright`, up and down. A touch that starts moving the other way fails it at once, and the
/// scroll view it sits in (which waits for it) scrolls.
struct AxisPan: UIGestureRecognizerRepresentable {
    var upright = false
    /// The finger's position, and where it came down, in the view's own space.
    var changed: (_ location: CGPoint, _ start: CGPoint) -> Void
    var ended: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(upright: upright) }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            let location = context.converter.location(in: .local)
            let travelled = recognizer.translation(in: recognizer.view)
            context.coordinator.start = CGPoint(x: location.x - travelled.x, y: location.y - travelled.y)
            changed(location, context.coordinator.start)
        case .changed:
            changed(context.converter.location(in: .local), context.coordinator.start)
        case .ended, .cancelled, .failed:
            ended()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start = CGPoint.zero
        let upright: Bool

        init(upright: Bool) { self.upright = upright }

        /// Along its axis, or not at all.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let t = pan.translation(in: pan.view)
            return upright ? abs(t.y) > abs(t.x) : abs(t.x) > abs(t.y)
        }

        /// The sheet's scrolling waits until this has failed: a vertical swipe scrolls, a sideways one moves the
        /// slider, and neither does both.
        func gestureRecognizer(
            _ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }
    }
}

/// The slider in fine mode, if one is, and where it is on the screen: any touch outside it ends fine mode.
@MainActor @Observable
final class FineMode {
    static let shared = FineMode()

    private(set) var owner: UUID?
    /// The owner's frame, in the window's points.
    @ObservationIgnored var frame = CGRect.null

    func take(_ id: UUID, frame: CGRect) {
        owner = id
        self.frame = frame
    }

    func release(_ id: UUID) {
        if owner == id { owner = nil }
    }

    fileprivate func touched(at point: CGPoint) {
        if owner != nil, !frame.contains(point) { owner = nil }
    }
}

/// Puts a watcher on the window that sees every touch begin, and lets it through untouched.
struct TouchWatcher: UIViewRepresentable {
    func makeUIView(context: Context) -> WatchingView { WatchingView() }
    func updateUIView(_ view: WatchingView, context: Context) {}

    final class WatchingView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, !(window.gestureRecognizers ?? []).contains(where: { $0 is SeeingTouches }) else { return }
            window.addGestureRecognizer(SeeingTouches())
            window.addGestureRecognizer(UsageFingers())  // UsageLog.swift: does nothing until it is turned on
        }
    }

    /// Fails as soon as a touch begins, having said where: it never takes a touch from anything.
    final class SeeingTouches: UIGestureRecognizer, UIGestureRecognizerDelegate {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let view { FineMode.shared.touched(at: touch.location(in: view)) }
            state = .failed
        }

        func gestureRecognizer(
            _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}
