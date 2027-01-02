// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A merge's leave to work while the app is away (the owner, 2026-12-31: "fix the merges"). iOS lends it a task of its own, and
// takes it back when it likes: the phone hot, another app in need, Stop pressed on the system's own screen. The merge then
// only wrote so in the diary and went on, which iOS may answer by ending the app, the merge and whatever else it did with
// it. Now the task is given back at once, and the merge stands still at its next step until the app is on the screen again,
// where it goes on from there: what it has done is kept in memory, and nothing is begun again. A merge iOS lent no task
// stands still while the app is away in the same way. The app's side is ShotMerge.swift. No web counterpart.

import Foundation

public final class MergeLeave: @unchecked Sendable {
    /// The app is away from the screen; every merge waits on the one condition.
    private static let screen = NSCondition()
    nonisolated(unsafe) private static var away = false

    /// The app has left the screen, or is on it again.
    public static func app(away: Bool) {
        screen.lock()
        Self.away = away
        screen.broadcast()
        screen.unlock()
    }

    /// Gives the system's task back, with whether the merge went well; nil once it has been, or where none was lent.
    private var giveBack: (@Sendable (Bool) -> Void)?
    private let say: @Sendable (String) -> Void
    /// Under the condition: the merge stands still now.
    private var stands = false

    /// `giveBack`: the system's task, ended; nil without one.
    public init(say: @escaping @Sendable (String) -> Void = { _ in }, giveBack: (@Sendable (Bool) -> Void)?) {
        (self.say, self.giveBack) = (say, giveBack)
    }

    /// A task lent after the merge began, or again after one was taken back. False, and it is not taken, where the merge has one.
    @discardableResult public func lend(_ back: @escaping @Sendable (Bool) -> Void) -> Bool {
        Self.screen.withLock {
            guard giveBack == nil else { return false }
            giveBack = back
            Self.screen.broadcast()
            return true
        }
    }

    /// The system's task is still the merge's.
    public var lent: Bool { Self.screen.withLock { giveBack != nil } }

    /// The merge stands still, waiting for the app.
    var standing: Bool { Self.screen.withLock { stands } }

    /// The merge is over: the task given back, if it still is the merge's.
    public func end(well: Bool) { take()?(well) }

    /// The system wants its task back now.
    public func withdrawn() {
        guard let back = take() else { return }
        back(false)
        say("merge: iOS took its task back; the merge goes on when the app is on the screen")
    }

    private func take() -> (@Sendable (Bool) -> Void)? {
        Self.screen.withLock {
            defer {
                giveBack = nil
                Self.screen.broadcast()
            }
            return giveBack
        }
    }

    /// Between two steps, on the merge's own thread: returns at once while the merge has leave to work, else once the app is on
    /// the screen again.
    public func wait() {
        Self.screen.lock()
        guard Self.away, giveBack == nil else { return Self.screen.unlock() }
        let began = Date()
        stands = true
        while Self.away, giveBack == nil { Self.screen.wait() }
        stands = false
        Self.screen.unlock()
        say(String(format: "merge: goes on, after %.0f s with the app away", Date().timeIntervalSince(began)))
    }

    /// Runs a merge on a thread of its own: a minute or more of work, and of standing still here or for the camera, which none
    /// of Swift's few workers should be held for (docs/DESIGN.md).
    public static func thread<T: Sendable>(_ qos: DispatchQoS, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue(label: "merge", qos: qos).async { done.resume(with: Result { try body() }) }
        }
    }
}
