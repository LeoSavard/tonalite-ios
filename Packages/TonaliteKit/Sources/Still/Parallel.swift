// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A loop over a picture's rows, on every core. Plain Swift, tested on Linux.

import Foundation

public enum Parallel {
    /// `body` for each of 0 ..< `n`, at once on every core, back when all are done. For work over places apart (a
    /// row of a picture each) reached through pointers, which the compiler cannot tell apart: `body` is handed across
    /// as it is, unchecked. Dispatch's `concurrentPerform` asks for a closure that is safe to send; one that captures
    /// a pointer is a warning from it on a Mac and an error on Linux (Swift 6.3.3), where a module with such a loop
    /// did not compile.
    public static func each(_ n: Int, _ body: (Int) -> Void) {
        guard n > 0 else { return }
        withoutActuallyEscaping(body) { body in
            let work = Unchecked(body: body)
            DispatchQueue.concurrentPerform(iterations: n) { work.body($0) }
        }
    }

    private struct Unchecked: @unchecked Sendable {
        let body: (Int) -> Void
    }
}
