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
