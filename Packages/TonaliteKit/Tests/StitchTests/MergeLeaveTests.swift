// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A merge's leave to work while the app is away (Stitch's MergeLeave.swift): with the system's task it goes on; the task taken
// back is given back at once and once, and the merge stands still at its next step until the app is there, then goes on from
// there; with no task it stands still while the app is away.

import Foundation
import Testing
@testable import Stitch

/// A made-up merge, step after step until it is told to end, on a thread of its own. Nothing here goes by the clock: a busy
/// machine may take a minute over any line of these tests.
private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    private var over = false
    var count: Int { lock.withLock { done } }
    func end() { lock.withLock { over = true } }

    func run(_ leave: MergeLeave) async throws {
        try await MergeLeave.thread(.userInitiated) { [self] in
            while !lock.withLock({ over }) {
                leave.wait()
                lock.withLock { done += 1 }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }
}

/// Waits for what must come.
private func until(_ what: () -> Bool) async throws {
    while !what() { try await Task.sleep(for: .milliseconds(2)) }
}

private final class Back: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Bool] = []
    var given: [Bool] { lock.withLock { all } }
    func give(_ well: Bool) { lock.withLock { all.append(well) } }
}

// One after another: whether the app is away is one thing for all merges.
@Suite(.serialized) struct AMergesLeave {
    @Test(.timeLimit(.minutes(10))) func theTaskTakenBackIsGivenBackAndTheMergeGoesOnWhenTheAppIsThere() async throws {
        defer { MergeLeave.app(away: false) }
        let steps = Steps(), back = Back(), leave = MergeLeave { back.give($0) }
        let merge = Task { try await steps.run(leave) }
        MergeLeave.app(away: true)
        let from = steps.count
        try await until { steps.count > from + 5 }
        #expect(leave.lent && back.given.isEmpty, "with the system's task it works while the app is away")
        leave.withdrawn()
        #expect(back.given == [false], "given back at once, not at the merge's next step")
        try await until { leave.standing }
        let stood = steps.count
        try await Task.sleep(for: .milliseconds(50))
        #expect(steps.count == stood && leave.standing, "it goes on without leave")
        MergeLeave.app(away: false)
        try await until { steps.count > stood }
        steps.end()
        try await merge.value
        leave.end(well: true)
        leave.withdrawn()
        #expect(back.given == [false], "a task is given back once")
    }

    @Test(.timeLimit(.minutes(10))) func aMergeWithNoTaskWaitsForTheApp() async throws {
        defer { MergeLeave.app(away: false) }
        let steps = Steps(), leave = MergeLeave(giveBack: nil)
        MergeLeave.app(away: true)
        let merge = Task { try await steps.run(leave) }
        try await until { leave.standing }
        #expect(steps.count == 0)
        MergeLeave.app(away: false)
        try await until { steps.count > 0 }
        steps.end()
        try await merge.value
    }

    @Test func aMergeThatEndsGivesItsTaskBackWithHowItWent() {
        let back = Back(), leave = MergeLeave { back.give($0) }
        leave.end(well: true)
        #expect(back.given == [true] && !leave.lent)
    }

    @Test(.timeLimit(.minutes(10))) func theTaskTakenBackWithTheAppOnTheScreenStopsNothing() async throws {
        let steps = Steps(), back = Back(), leave = MergeLeave { back.give($0) }
        let merge = Task { try await steps.run(leave) }
        leave.withdrawn()
        let from = steps.count
        try await until { steps.count > from + 5 }
        steps.end()
        try await merge.value
        #expect(back.given == [false])
    }

    /// A queue's merges share one task, lent when iOS gives it: begun with none, and again after one was taken back.
    @Test(.timeLimit(.minutes(10))) func aTaskLentLaterLetsTheMergeWorkWhileTheAppIsAway() async throws {
        defer { MergeLeave.app(away: false) }
        let steps = Steps(), back = Back(), leave = MergeLeave(giveBack: nil)
        let merge = Task { try await steps.run(leave) }
        try await until { steps.count > 0 }
        MergeLeave.app(away: true)
        try await until { leave.standing }
        #expect(leave.lend { back.give($0) } && leave.lent)
        #expect(!leave.lend { _ in Issue.record("a second task was taken") }, "one at a time")
        let from = steps.count
        try await until { steps.count > from + 5 }
        leave.withdrawn()
        try await until { leave.standing }
        #expect(back.given == [false])
        #expect(leave.lend { back.give($0) })
        let again = steps.count
        try await until { steps.count > again + 5 }
        steps.end()
        try await merge.value
        leave.end(well: true)
        #expect(back.given == [false, true])
    }
}
