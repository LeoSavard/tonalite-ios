// SPDX-License-Identifier: Apache-2.0

// The phone turned with the camera open. iOS turns a screen by spinning a picture of it while it stretches from one shape
// to the other, which suits a page of text; the camera's two layouts are not one stretched, and its picture is redrawn
// as it goes, so the turn looked rough (the owner, 2026-12-27: "The ui does not rotate smoothly"). Here the system's
// spin is skipped: the screen is at once what it will be, and the camera's own view fades in over it.
//
// To compare with the system's turn: launch with `-camera.turn.system YES`.

#if canImport(UIKit) && !os(macOS)
import SwiftUI
import UIKit

/// Tells how the screen is held, as it appears and after each turn. In a view's background. Turned straight from one side to the
/// other the screen keeps its size and its safe edges, so SwiftUI draws nothing again by itself, and the island has changed ends.
public struct HeldWatcher: UIViewControllerRepresentable {
    let held: (UIInterfaceOrientation) -> Void

    public init(_ held: @escaping (UIInterfaceOrientation) -> Void) { self.held = held }

    public func makeUIViewController(context: Context) -> Controller { Controller() }
    public func updateUIViewController(_ c: Controller, context: Context) { c.held = held }

    public final class Controller: UIViewController {
        var held: ((UIInterfaceOrientation) -> Void)?

        private func tell() {
            guard let now = view.window?.windowScene?.effectiveGeometry.interfaceOrientation else { return }
            held?(now)
        }

        public override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            tell()
        }

        public override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            // Within the turn, so that what moves for it moves with it.
            coordinator.animate(alongsideTransition: { [weak self] _ in self?.tell() }, completion: { [weak self] _ in self?.tell() })
        }
    }
}

/// Tells when the screen is turning, and has the system's own animation of it skipped. In a view's background.
struct TurnWatcher: UIViewControllerRepresentable {
    /// True as the turn begins, false when the screen has its new shape.
    var turning: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) { c.turning = turning }

    final class Controller: UIViewController {
        var turning: ((Bool) -> Void)?

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            guard !UserDefaults.standard.bool(forKey: "camera.turn.system") else { return }
            turning?(true)
            UIView.setAnimationsEnabled(false)
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                UIView.setAnimationsEnabled(true)
                self?.turning?(false)
            }
        }
    }
}
#endif
