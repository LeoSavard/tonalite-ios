// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's sound as the timeline draws it under its picture (TimelineTracks.swift; the owner, 2026-12-16: "expand the
// clip's audio under it without detaching it"): its loudest sample in each fiftieth of a second, read once per clip
// at 8 kHz, left and right, off the main thread, and kept while the app runs. The waveform draws the louder side; the
// timeline's level meter reads each (Cut's Meter.swift). No web counterpart yet.

import AVFoundation
import Cut
import Foundation

@MainActor
@Observable
final class Waveforms {
    static let shared = Waveforms()

    /// Peaks a second.
    nonisolated static let rate = 50.0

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
                let p = await Task.detached(priority: .utility) { Self.read(url) }.value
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

    private nonisolated static func read(_ url: URL) -> Meter.Peaks {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var track: AVAssetTrack?
        Task {
            track = try? await asset.loadTracks(withMediaType: .audio).first
            semaphore.signal()
        }
        semaphore.wait()
        let none = Meter.Peaks(left: [], right: [])
        guard let track, let reader = try? AVAssetReader(asset: asset) else { return none }
        let sampleRate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { return none }
        // Frames of two samples, left then right.
        let perPeak = Int(sampleRate / rate)
        var (left, right): ([Float], [Float]) = ([], [])
        var current: (Int16, Int16) = (0, 0)
        var count = 0
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
                  let pointer else { continue }
            pointer.withMemoryRebound(to: Int16.self, capacity: length / 2) { samples in
                func size(_ s: Int16) -> Int16 { s == Int16.min ? Int16.max : abs(s) }
                for i in 0..<(length / 4) {
                    current = (max(current.0, size(samples[2 * i])), max(current.1, size(samples[2 * i + 1])))
                    count += 1
                    if count == perPeak {
                        left.append(Float(current.0) / Float(Int16.max))
                        right.append(Float(current.1) / Float(Int16.max))
                        (current, count) = ((0, 0), 0)
                    }
                }
            }
        }
        if count > 0 {
            left.append(Float(current.0) / Float(Int16.max))
            right.append(Float(current.1) / Float(Int16.max))
        }
        return Meter.Peaks(left: left, right: right)
    }
}
