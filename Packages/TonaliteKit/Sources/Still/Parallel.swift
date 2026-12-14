// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A loop whose iterations run at once, for the merges' and DNGs' per-row and per-tile work. Plain Swift, tested on
// Linux.
//
// `DispatchQueue.concurrentPerform` takes a `@Sendable` closure on Linux (swift-corelibs-libdispatch) but not on Apple
// platforms, so under Swift 6 the same loop builds on the Mac and fails on the Beelink: each iteration writes its own
// rows of a buffer pointer, which is not Sendable. The iterations here only ever touch their own part of the output,
// as before; this keeps that promise in one place instead of at every loop.

import Foundation

/// Runs `body(i)` for every `i` in `0..<iterations`, at once on the available cores, and returns when all are done.
/// Each iteration must write only what no other iteration reads or writes.
public func parallelFor(_ iterations: Int, _ body: (Int) -> Void) {
    withoutActuallyEscaping(body) { escapable in
        nonisolated(unsafe) let each = escapable
        DispatchQueue.concurrentPerform(iterations: iterations) { each($0) }
    }
}
