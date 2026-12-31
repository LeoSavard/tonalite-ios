// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's peaks (Export's SoundPeaks.swift): what they are, and that reading many clips at once, as a timeline opened
// does, leaves Swift's workers free. Read on those workers, as many readings as the machine has cores never ended (15 of
// them on 16 cores did, 16 did not), and nothing asked of the workers afterwards was done (2026-12-30).

#if canImport(AVFoundation)
import Cut
import Export
import Foundation
import Testing

/// A second of sound as a WAV file: 16 bits, two sides, 8 kHz; the left side at half of full, the right at a quarter.
private func tone(_ url: URL) throws {
    let rate = 8000, frames = rate
    var pcm = Data(capacity: frames * 4)
    for i in 0..<frames {
        let s = sin(Double(i) * 2 * .pi * 500 / Double(rate))
        for level in [0.5, 0.25] {
            withUnsafeBytes(of: Int16(s * level * Double(Int16.max)).littleEndian) { pcm.append(contentsOf: $0) }
        }
    }
    func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    var file = Data("RIFF".utf8) + le(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
    file += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(2)) + le(UInt32(rate)) + le(UInt32(rate * 4)) + le(UInt16(4)) + le(UInt16(16))
    file += Data("data".utf8) + le(UInt32(pcm.count)) + pcm
    try file.write(to: url)
}

/// Counts what ended, and lets a thread of its own wait for a number of them.
private final class Ended: @unchecked Sendable {
    private let state = NSCondition()
    private var count = 0

    func one() {
        state.lock()
        count += 1
        state.broadcast()
        state.unlock()
    }

    /// How many had ended once `wanted` had, or after `seconds`.
    func wait(for wanted: Int, seconds: Double) -> Int {
        let until = Date().addingTimeInterval(seconds)
        state.lock()
        defer { state.unlock() }
        while count < wanted, state.wait(until: until) {}
        return count
    }
}

@Test func aClipsPeaksAreItsLoudestSamplesOnEachSide() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("peaks-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    try tone(url)
    let p = await SoundPeaks.read(url)
    #expect(p.left.count == Int(SoundPeaks.rate))
    #expect(p.right.count == p.left.count)
    #expect(p.left.allSatisfy { abs($0 - 0.5) < 0.03 })
    #expect(p.right.allSatisfy { abs($0 - 0.25) < 0.03 })
    // A file that is no sound: nothing, and no wait.
    let none = await SoundPeaks.read(url.appendingPathExtension("missing"))
    #expect(none.left.isEmpty && none.right.isEmpty)
}

/// A timeline of many clips asks for every clip's peaks at once, each from a worker of Swift's (the app's Waveforms.swift).
@Test func manyClipsReadAtOnceLeaveSwiftsWorkersFree() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("peaks-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    try tone(url)
    let clips = 4 * ProcessInfo.processInfo.activeProcessorCount
    let ended = Ended()
    for _ in 0..<clips {
        Task.detached(priority: .utility) {
            let p = await SoundPeaks.read(url)
            if p.left.count == Int(SoundPeaks.rate) { ended.one() }
        }
    }
    // Waited for on a thread that is none of Swift's workers: were those all taken, this would still say so.
    let done = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
        Thread { c.resume(returning: ended.wait(for: clips, seconds: 60)) }.start()
    }
    #expect(done == clips, "\(done) of \(clips) readings ended in a minute")
    // And the workers of that priority still answer.
    let after = Ended()
    Task.detached(priority: .utility) { after.one() }
    let answered = await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
        Thread { c.resume(returning: after.wait(for: 1, seconds: 10)) }.start()
    }
    #expect(answered == 1, "Swift's workers for what waits gave no answer in ten seconds")
}
#endif
