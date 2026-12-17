// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Going back from a page only by the screen's edge (the owner, 2026-12-16: "the back gesture should only capture the
// input if it's started within 40 px of the screen's left edge … so it has to be intentional"): iOS 26's swipe
// anywhere on the page to go back took the timeline's drags. Its edge swipe stays. A platform matter, with no web
// counterpart; wrapped UIKit, as SwiftUI has no say over the navigation controller's gestures.

import SwiftUI
import UIKit

struct EdgeSwipeOnly: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = false
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = true
        }
    }
}
