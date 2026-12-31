// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's sound as the timeline draws it under its picture (TimelineTracks.swift; the owner, 2026-12-16: "expand the
// clip's audio under it without detaching it"): its loudest sample in each fiftieth of a second, read once per clip
// at 8 kHz, left and right, off the main thread (Export's SoundPeaks.swift), and kept while the app runs. The waveform
// draws the louder side; the timeline's level meter reads each (Cut's Meter.swift). No web counterpart yet.

import Cut
import Export
import Foundation

@MainActor
@Observable
final class Waveforms {
    static let shared = Waveforms()

    /// Peaks a second.
    nonisolated static let rate = SoundPeaks.rate

    /// Each clip's peaks, 0…1, by its key; empty for a clip with no sound.
    private(set) var peaks: [String: [Float]] = [:]
    /// And each side's, for the level meter.
    @ObservationIgnored private(set) var sidePeaks: [String: Meter.Peaks] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    private init() {}

    /// The clip's peaks, read the first time they are asked for (nil until then).
    func peaks(_ key: String, url: URL) -> [Float]? {
        if let p = peaks[key] { return p }
        if reading.insert(key).inserted {
            Task {
                let p = await Task.detached(priority: .utility) { await SoundPeaks.read(url) }.value
                sidePeaks[key] = p
                peaks[key] = zip(p.left, p.right).map { max($0, $1) }
                reading.remove(key)
            }
        }
        return nil
    }

    /// The clip's peaks at `url` read already, each side's, for the meter; nil until then (and asked for).
    func sides(_ key: String, url: URL) -> Meter.Peaks? {
        if let p = sidePeaks[key] { return p }
        _ = peaks(key, url: url)
        return nil
    }
}
