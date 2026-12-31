// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Small pictures read as a page scrolls (the app's library, ShotLibrary.swift). Each tile asked one of Swift's workers for its
// own, all at once, and one scrolled past was read all the same: with many shots those workers, a phone's six, were taken
// for pictures nobody looked at any more, ahead of the camera's thumbnail and whatever else waited (found 2026-12-30 by
// reading; the owner, 2026-12-31: "address the two small things left"). Here a few are read at a time, on threads of the
// line's own; the last asked goes first, being what is on the screen now; and one whose tile has gone before its turn
// is not read. Plain Swift, tested on Linux. No web counterpart: a browser does as much for its images.

import Foundation

public final class PictureLine: @unchecked Sendable {
    /// One asked for: waiting, then read or dropped, never both.
    private final class Asked: @unchecked Sendable {
        /// Runs it and gives the answer; nil once it has had its turn, or was dropped.
        var read: (() -> Void)?
        var drop: (() -> Void)?
        /// Nobody waits for it: said before it had joined the line, if it was.
        var gone = false
    }

    private let lock = NSLock()
    private var waiting: [Asked] = []
    private var busy = 0
    private let atOnce: Int
    private let label: String

    public init(_ label: String = "pictures", atOnce: Int = 2) { (self.label, self.atOnce) = (label, atOnce) }

    /// How many wait for their turn.
    public var count: Int { lock.withLock { waiting.count } }

    /// What `body` makes, read on a thread of the line's when its turn comes; nil where the task that asked was cancelled first.
    public func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T? {
        let asked = Asked()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<T?, Never>) in
                lock.lock()
                guard !asked.gone else {
                    lock.unlock()
                    return done.resume(returning: nil)
                }
                asked.read = { done.resume(returning: body()) }
                asked.drop = { done.resume(returning: nil) }
                waiting.append(asked)
                let another = busy < atOnce
                if another { busy += 1 }
                lock.unlock()
                if another { DispatchQueue(label: label, qos: .utility).async { [self] in while let next = next() { next() } } }
            }
        } onCancel: {
            let drop = lock.withLock { () -> (() -> Void)? in
                asked.gone = true
                defer { (asked.read, asked.drop) = (nil, nil) }
                waiting.removeAll { $0 === asked }
                return asked.drop
            }
            drop?()
        }
    }

    /// The last asked, taken out of the line; nil where none waits, and this thread is let go.
    private func next() -> (() -> Void)? {
        lock.withLock {
            guard let last = waiting.popLast() else {
                busy -= 1
                return nil
            }
            defer { (last.read, last.drop) = (nil, nil) }
            return last.read
        }
    }
}
