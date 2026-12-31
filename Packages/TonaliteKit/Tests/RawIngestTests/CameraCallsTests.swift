// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The camera's calls on threads of their own (Capture's CameraCalls.swift): calls that are held up, as many as one likes,
// leave Swift's workers to the rest of the app, and Swift's workers all taken leave the camera able to close. On
// 2026-12-30 neither held: two cameras were never closed, and nothing behind the screen was done.

#if canImport(Metal)
import Capture
import Foundation
import Testing

/// Counts, from any thread; a thread of its own can wait for a number.
private final class Count: @unchecked Sendable {
    private let state = NSCondition()
    private var n = 0, now = 0, most = 0

    func one() {
        state.lock()
        n += 1
        state.broadcast()
        state.unlock()
    }

    /// Around what must not run more than so many at once.
    func inside(_ body: () -> Void) {
        state.lock()
        now += 1
        most = max(most, now)
        state.unlock()
        body()
        state.lock()
        now -= 1
        state.unlock()
    }

    var atOnce: Int { state.lock(); defer { state.unlock() }; return most }

    func wait(for wanted: Int, seconds: Double) -> Int {
        let until = Date().addingTimeInterval(seconds)
        state.lock()
        defer { state.unlock() }
        while n < wanted, state.wait(until: until) {}
        return n
    }

    /// The same from a test, on a thread that is none of Swift's workers.
    func reached(_ wanted: Int, seconds: Double) async -> Int {
        await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
            Thread { c.resume(returning: self.wait(for: wanted, seconds: seconds)) }.start()
        }
    }
}

private struct Refused: Error, Equatable {}

/// Held until let go, as a call the camera holds up is: a thread waits, whoever's it is.
private final class Hold: @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    func wait() { gate.wait() }
    func letGo(_ n: Int) { for _ in 0..<n { gate.signal() } }
}

@Test func aCallGivesBackWhatItReturnsOrThrows() async throws {
    #expect(try await CameraCalls.run { 6 * 7 } == 42)
    #expect(await CameraCalls.get { "ready" } == "ready")
    #expect(await CameraCalls.ask { 3 } == 3)
    await #expect(throws: Refused.self) { try await CameraCalls.run { () throws -> Int in throw Refused() } }
    // Not on the main thread, where the screens call from.
    #expect(await CameraCalls.get { !Thread.isMainThread })
}

/// A camera's calls held up, four times as many as the machine has cores: Swift's workers of every priority still answer.
@Test func callsHeldUpLeaveSwiftsWorkersFree() async {
    let calls = 4 * ProcessInfo.processInfo.activeProcessorCount
    let hold = Hold(), begun = Count(), ended = Count()
    for i in 0..<calls {
        let body: @Sendable () -> Void = {
            begun.one()
            hold.wait()
            ended.one()
        }
        if i % 2 == 0 { CameraCalls.start(body) } else { Task { await CameraCalls.get(body) } }
    }
    #expect(await begun.reached(calls, seconds: 30) == calls, "not every call began")
    for priority in [TaskPriority.background, .utility, .medium, .userInitiated] {
        let answered = Count()
        Task.detached(priority: priority) { answered.one() }
        #expect(await answered.reached(1, seconds: 10) == 1, "Swift's workers of priority \(priority.rawValue) gave no answer in ten seconds")
    }
    hold.letGo(calls)
    #expect(await ended.reached(calls, seconds: 30) == calls)
}

/// Swift's workers all taken by something else: a camera is still closed, and a setting still set.
@Test func swiftsWorkersAllTakenLeaveTheCameraItsCalls() async {
    let workers = 4 * ProcessInfo.processInfo.activeProcessorCount
    let hold = Hold(), ended = Count()
    for _ in 0..<workers {
        Task.detached(priority: .userInitiated) {
            hold.wait()
            ended.one()
        }
    }
    // A moment for them to be taken. This test goes on from a thread that is none of theirs.
    let done = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
        Thread {
            Thread.sleep(forTimeInterval: 0.5)
            let closed = Count()
            CameraCalls.start { closed.one() }
            CameraCalls.set { closed.one() }
            let done = closed.wait(for: 2, seconds: 10)
            hold.letGo(workers)
            c.resume(returning: done)
        }.start()
    }
    #expect(done == 2, "\(done) of the camera's two calls ran while Swift's workers were taken")
    #expect(await ended.reached(workers, seconds: 30) == workers)
}

/// Dispatch's shared workers all taken too (some sixty, which the app's queues that run several at once draw on): the
/// same. On 2026-12-30 the phone's gyroscope, read on those workers, gave nothing either.
@Test func dispatchsWorkersAllTakenLeaveTheCameraItsCalls() async {
    let workers = 80
    let shared = DispatchQueue(label: "test.shared", qos: .userInitiated, attributes: .concurrent)
    let hold = Hold(), ended = Count()
    for _ in 0..<workers {
        shared.async {
            hold.wait()
            ended.one()
        }
    }
    let done = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
        Thread {
            Thread.sleep(forTimeInterval: 0.5)
            let closed = Count()
            CameraCalls.start { closed.one() }
            CameraCalls.set { closed.one() }
            let done = closed.wait(for: 2, seconds: 10)
            hold.letGo(workers)
            c.resume(returning: done)
        }.start()
    }
    #expect(done == 2, "\(done) of the camera's two calls ran while Dispatch's workers were taken")
    #expect(await ended.reached(workers, seconds: 30) == workers)
}

/// What a finger sets waits in a line: four at once at most, however many are held up, and every one is done.
@Test func settingsWaitInALine() async {
    let sets = 40, count = Count()
    for _ in 0..<sets {
        CameraCalls.set {
            count.inside { Thread.sleep(forTimeInterval: 0.02) }
            count.one()
        }
    }
    #expect(await count.reached(sets, seconds: 30) == sets)
    #expect(count.atOnce <= 4)
}
#endif
