// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Where the screens call the camera. Opening it, taking a photo, closing it and setting its exposure or focus all hold
// their thread: for the camera's lock, for frames, for seconds of exposure. Called from Swift's workers (`Task.detached`),
// of which a phone has as many as cores, they shared those with everything else the app does behind the screen, both ways:
// a few calls held up took the workers from the rest, and workers taken by anything else left the camera unable even to
// close (the owner's report, 2026-12-30: two cameras never closed, and the next opened into theirs). The camera's calls
// have threads of their own here. No web counterpart.

#if canImport(Metal)  // Apple's platforms only, as the cameras are; on Linux this compiles to nothing (docs/CI.md)
import Foundation

public enum CameraCalls {
    /// Opening, taking, closing: each may last seconds, a few at once at most. A thread for each call, by a queue of its
    /// own made for it: a queue that runs several at once draws on the sixty-odd workers Dispatch shares out to the whole
    /// app, and when those are all waiting it runs nothing (measured: sixty-four calls held up on such a queue, and not
    /// one more began in ten seconds).
    private static func long(_ body: @escaping @Sendable () -> Void) {
        DispatchQueue(label: "camera.call", qos: .userInitiated).async(execute: body)
    }

    /// What a finger sets (exposure, focus, the light), many a second under a slider: four at once at most, so that calls
    /// held up by the camera wait in a line and do not each take a thread.
    private static let sets = Line(atOnce: 4)

    /// A line of work for a few threads of its own, each a queue made for it and let go when the line is empty.
    private final class Line: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [@Sendable () -> Void] = []
        private var first = 0
        private var busy = 0
        private let atOnce: Int

        init(atOnce: Int) { self.atOnce = atOnce }

        func add(_ body: @escaping @Sendable () -> Void) {
            lock.lock()
            waiting.append(body)
            let another = busy < atOnce
            if another { busy += 1 }
            lock.unlock()
            if another { DispatchQueue(label: "camera.sets", qos: .userInitiated).async { self.work() } }
        }

        private func work() {
            while let body = next() { body() }
        }

        private func next() -> (@Sendable () -> Void)? {
            lock.lock()
            defer { lock.unlock() }
            guard first < waiting.count else {
                waiting.removeAll(keepingCapacity: true)
                first = 0
                busy -= 1
                return nil
            }
            first += 1
            return waiting[first - 1]
        }
    }

    /// Runs `body` on the camera's threads and gives back what it returns or throws.
    public static func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            long { done.resume(with: Result { try body() }) }
        }
    }

    /// The same for what throws nothing.
    public static func get<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            long { done.resume(returning: body()) }
        }
    }

    /// Runs `body` on the camera's threads, and does not wait for it (closing a camera).
    public static func start(_ body: @escaping @Sendable () -> Void) {
        long(body)
    }

    /// A setting from the screen, not waited for.
    public static func set(_ body: @escaping @Sendable () -> Void) {
        sets.add(body)
    }

    /// A setting whose answer the screen waits for.
    public static func ask<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            sets.add { done.resume(returning: body()) }
        }
    }
}
#endif
