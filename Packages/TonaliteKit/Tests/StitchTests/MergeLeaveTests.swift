// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A merge's leave to work while the app is away (Stitch's MergeLeave.swift): with the system's task it goes on; the task taken
// back is given back at once and once, and the merge stands still at its next step until the app is there, then goes on from
// there; with no task it stands still while the app is away.

import Foundation
import Testing
@testable import Stitch

/// A made-up merge of a hundred steps, on a thread of its own.
private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0
    var count: Int { lock.withLock { done } }

    func run(_ leave: MergeLeave) async throws {
        try await MergeLeave.thread(.userInitiated) { [self] in
            for _ in 0..<100 {
                leave.wait()
                lock.withLock { done += 1 }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }

    /// Whether it stands still: no step in a while, whatever else the machine does.
    func still() async -> Bool {
        // The step under way ends.
        try? await Task.sleep(for: .milliseconds(200))
        let before = count
        try? await Task.sleep(for: .milliseconds(300))
        return count == before
    }
}

private final class Back: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Bool] = []
    var given: [Bool] { lock.withLock { all } }
    func give(_ well: Bool) { lock.withLock { all.append(well) } }
}

// One after another: whether the app is away is one thing for all merges.
@Suite(.serialized) struct AMergesLeave {
    @Test func theTaskTakenBackIsGivenBackAndTheMergeGoesOnWhenTheAppIsThere() async throws {
        defer { MergeLeave.app(away: false) }
        let steps = Steps(), back = Back(), leave = MergeLeave { back.give($0) }
        let merge = Task { try await steps.run(leave) }
        MergeLeave.app(away: true)
        while steps.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(leave.lent && back.given.isEmpty, "with the system's task it works while the app is away")
        leave.withdrawn()
        #expect(back.given == [false], "given back at once, not at the merge's next step")
        #expect(await steps.still(), "it goes on without leave")
        let stood = steps.count
        #expect(stood < 100)
        MergeLeave.app(away: false)
        try await merge.value
        #expect(steps.count == 100, "it goes on from where it stood")
        leave.end(well: true)
        leave.withdrawn()
        #expect(back.given == [false], "a task is given back once")
    }

    @Test func aMergeWithNoTaskWaitsForTheApp() async throws {
        defer { MergeLeave.app(away: false) }
        let steps = Steps(), leave = MergeLeave(giveBack: nil)
        MergeLeave.app(away: true)
        let merge = Task { try await steps.run(leave) }
        #expect(await steps.still() && steps.count == 0)
        MergeLeave.app(away: false)
        try await merge.value
        #expect(steps.count == 100)
    }

    @Test func aMergeThatEndsGivesItsTaskBackWithHowItWent() async throws {
        let steps = Steps(), back = Back(), leave = MergeLeave { back.give($0) }
        try await steps.run(leave)
        leave.end(well: true)
        #expect(back.given == [true] && !leave.lent)
    }

    @Test func theTaskTakenBackWithTheAppOnTheScreenStopsNothing() async throws {
        let steps = Steps(), back = Back(), leave = MergeLeave { back.give($0) }
        let merge = Task { try await steps.run(leave) }
        leave.withdrawn()
        try await merge.value
        #expect(steps.count == 100 && back.given == [false])
    }
}
