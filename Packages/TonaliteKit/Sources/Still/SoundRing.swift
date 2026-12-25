// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The sound on its way from the microphone to the headphones (SoundMonitor.swift): two channels written as they are
// captured, read as the headphones ask, a little held back so that they don't run dry, and what piles up beyond that
// let go, so that the delay stays short. Plain Swift, tested on Linux.

import Foundation

public final class SoundRing: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float]
    private let capacity: Int
    // In frames, ever growing.
    private var written = 0
    private var readTo = 0
    private var playing = false
    /// The most frames asked for or given at once: what must be held back.
    private var step = 0
    /// Frames let go to keep the delay short, and times the headphones ran dry.
    public private(set) var dropped = 0, dry = 0

    /// Room for `capacity` frames.
    public init(capacity: Int = 48_000) {
        self.capacity = capacity
        samples = [Float](repeating: 0, count: capacity * 2)
    }

    /// `frames` of `channels` interleaved floats: one channel goes to both ears, of more the first two are heard.
    public func write(_ data: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, frames <= capacity / 2, channels > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        step = max(step, frames)
        for i in 0..<frames {
            let at = (written + i) % capacity * 2
            samples[at] = data[i * channels]
            samples[at + 1] = data[i * channels + (channels > 1 ? 1 : 0)]
        }
        written += frames
        if written - readTo > capacity { readTo = written - capacity }
    }

    /// Fills `left` and `right`; silence until enough has come, or when it runs dry.
    public func read(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        step = max(step, frames)
        let held = written - readTo
        if !playing, held >= step + frames { playing = true }
        guard playing, held >= frames else {
            if playing { dry += 1; playing = false }
            for i in 0..<frames { (left[i], right[i]) = (0, 0) }
            return
        }
        // More than three steps behind: back to one.
        if held > 3 * step + frames {
            let to = written - step - frames
            dropped += to - readTo
            readTo = to
        }
        for i in 0..<frames {
            let at = (readTo + i) % capacity * 2
            (left[i], right[i]) = (samples[at], samples[at + 1])
        }
        readTo += frames
    }

    public func clear() {
        lock.lock()
        (written, readTo, playing, step, dropped, dry) = (0, 0, false, 0, 0, 0)
        lock.unlock()
    }
}
