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
    public static func each(_ n: Int, _ body: (Int) -> Void) { each(n, atMost: most ?? limit, body) }

    /// At most this many at once while something else needs the processor: the photo camera on the screen has two cores left to it
    /// (the owner, 2027-01-02, of low light photos one after another: "After 4 or 5 shutter presses it chugs a little"). Nil, every
    /// core. From any thread, for the loops begun after it.
    public static var limit: Int? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue.map { max(1, $0) } } }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: Int?

    /// The same, `atMost` of them at once (nil: every core).
    static func each(_ n: Int, atMost most: Int?, _ body: (Int) -> Void) {
        guard n > 0 else { return }
        withoutActuallyEscaping(body) { body in
            let work = Unchecked(body: body)
            if let most, most < n {
                DispatchQueue.concurrentPerform(iterations: most) { k in
                    for i in stride(from: k, to: n, by: most) { work.body(i) }
                }
            } else {
                DispatchQueue.concurrentPerform(iterations: n) { work.body($0) }
            }
        }
    }

    /// At most this many of them at once, when the machine is shared: `TONALITE_THREADS` in the environment, read
    /// once. Without it, every core.
    static let most: Int? = ProcessInfo.processInfo.environment["TONALITE_THREADS"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }

    private struct Unchecked: @unchecked Sendable {
        let body: (Int) -> Void
    }
}
