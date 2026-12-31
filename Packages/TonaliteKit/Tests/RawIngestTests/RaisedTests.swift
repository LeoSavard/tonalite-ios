// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What Apple's camera framework raises (Capture's Raised.swift): an Objective-C exception raised inside one call is an
// error with the framework's own reason, or words in the diary and no more, and the test, like the app, goes on. Left
// alone it ended the app as the front camera was opened (the owner's report, 2026-12-30).

#if canImport(ObjectiveC)
import Capture
import Foundation
import Testing

private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func say(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

@Test func whatTheFrameworkRaisesIsAnError() throws {
    let said = Said()
    var thrown: Error?
    do {
        try Raised.caught("the camera did not take its format", said.say) {
            NSException(name: .invalidArgumentException, reason: "*** -[AVCaptureSession commitConfiguration] no", userInfo: nil).raise()
        }
    } catch {
        thrown = error
    }
    let words = try #require(thrown as NSError?).localizedDescription
    #expect(words == "the camera did not take its format: NSInvalidArgumentException: *** -[AVCaptureSession commitConfiguration] no")
    #expect(said.all == ["RAISED, " + words])
}

@Test func aCallThatRaisesNothingSaysNothing() throws {
    let said = Said()
    var ran = 0
    try Raised.caught("the camera's session did not start", said.say) { ran += 1 }
    #expect(Raised.tried("the camera was not let go of", said.say) { ran += 1 })
    #expect(ran == 2)
    #expect(said.all.isEmpty)
}

@Test func whereNothingIsToBeDoneItIsSaidAndNoMore() {
    let said = Said()
    let went = Raised.tried("the camera was not let go of", said.say) {
        NSException(name: .internalInconsistencyException, reason: nil, userInfo: nil).raise()
    }
    #expect(!went)
    #expect(said.all == ["RAISED, the camera was not let go of: NSInternalInconsistencyException: no reason given"])
}

/// From any thread, as the cameras call it: each on its own queue, many at once.
@Test func raisedOnManyThreadsAtOnce() {
    let said = Said()
    DispatchQueue.concurrentPerform(iterations: 64) { i in
        Raised.tried("call \(i)", said.say) {
            NSException(name: .rangeException, reason: "\(i)", userInfo: nil).raise()
        }
    }
    #expect(Set(said.all) == Set((0..<64).map { "RAISED, call \($0): NSRangeException: \($0)" }))
}
#endif
