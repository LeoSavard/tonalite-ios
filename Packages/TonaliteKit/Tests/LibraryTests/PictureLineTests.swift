// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The line small pictures are read in (Library's PictureLine.swift): a few at a time, the last asked first, and none for a tile
// that has gone before its turn. The tests wait for what must come, not for a clock.

import Foundation
import Testing
@testable import Library

/// What was read, in its order, and a gate the readings stand at.
private final class Read: @unchecked Sendable {
    private let condition = NSCondition()
    private var all: [Int] = []
    private var now = 0, most = 0, open = false

    func picture(_ n: Int) -> Int {
        condition.lock()
        defer { condition.unlock() }
        all.append(n)
        now += 1
        most = max(most, now)
        while !open { condition.wait() }
        now -= 1
        return n * 10
    }
    func letGo() { condition.withLock { open = true; condition.broadcast() } }
    var order: [Int] { condition.withLock { all } }
    var together: Int { condition.withLock { most } }
}

private func until(_ what: () -> Bool) async throws {
    while !what() { try await Task.sleep(for: .milliseconds(2)) }
}

@Test(.timeLimit(.minutes(10))) func theLastAskedIsReadFirstAFewAtATime() async throws {
    let line = PictureLine(atOnce: 2), read = Read()
    var tiles: [Task<Int?, Never>] = []
    // One after the other into the line; the first two take its threads.
    for n in 0..<6 {
        tiles.append(Task { await line.run { read.picture(n) } })
        try await until { n < 2 ? read.order.count == n + 1 : line.count == n - 1 }
    }
    #expect(Set(read.order) == [0, 1])
    read.letGo()
    for (n, tile) in tiles.enumerated() { #expect(await tile.value == n * 10) }
    #expect(read.together == 2, "more at once than the line has threads")
    #expect(read.order.count == 6 && Set(read.order.suffix(4)) == [2, 3, 4, 5])
    #expect(Set(read.order[2...3]) == [4, 5], "not the last asked first: \(read.order)")
    #expect(line.count == 0)
}

@Test(.timeLimit(.minutes(10))) func aTileScrolledPastIsNotRead() async throws {
    let line = PictureLine(atOnce: 1), read = Read()
    let first = Task { await line.run { read.picture(0) } }
    try await until { read.order.count == 1 }
    let past = (1...20).map { n in Task { await line.run { read.picture(n) } } }
    try await until { line.count == 20 }
    past.forEach { $0.cancel() }
    for tile in past { #expect(await tile.value == nil) }
    #expect(line.count == 0, "they still wait")
    // The one shown now, asked after them.
    let shown = Task { await line.run { read.picture(99) } }
    read.letGo()
    #expect(await shown.value == 990)
    #expect(await first.value == 0)
    #expect(read.order == [0, 99], "one scrolled past was read: \(read.order)")
}

@Test(.timeLimit(.minutes(10))) func oneCancelledBeforeItAskedIsNotRead() async throws {
    let line = PictureLine(), read = Read()
    read.letGo()
    let tile = Task { () -> Int? in
        while !Task.isCancelled { await Task.yield() }
        return await line.run { read.picture(1) }
    }
    tile.cancel()
    #expect(await tile.value == nil && read.order.isEmpty)
    // The line goes on.
    #expect(await line.run { read.picture(2) } == 20)
}
