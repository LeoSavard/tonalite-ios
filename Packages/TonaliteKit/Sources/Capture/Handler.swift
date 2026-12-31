// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a camera calls back with, from its own queue, into the screen's model on the main thread: a closure the camera
// keeps, made of the model and of the camera itself. It must hold neither: a camera that kept a closure holding the
// camera was never freed, nor anything it had (found 2026-12-30: every photo camera opened stayed in memory for as long
// as the app ran, and one that failed to open kept the next cameras waiting for it). No web counterpart.

import Foundation

public enum Handler {
    /// A closure for `b` to keep that holds neither `a` nor `b`: called with a value from any thread, it runs `body` on the
    /// main thread while both are still there, and does nothing once either is gone.
    public static func weakly<A: AnyObject & Sendable, B: AnyObject & Sendable, V: Sendable>(
        _ a: A, _ b: B, _ body: @escaping @MainActor @Sendable (A, B, V) -> Void
    ) -> @Sendable (V) -> Void {
        { [weak a, weak b] v in
            Task { @MainActor in
                guard let a, let b else { return }
                body(a, b, v)
            }
        }
    }
}
