// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's sound as the timeline draws it under its picture (TimelineTracks.swift; the owner, 2026-12-16: "expand the
// clip's audio under it without detaching it"): its loudest sample in each fiftieth of a second, read once per clip
// at 8 kHz in mono, off the main thread, and kept while the app runs. No web counterpart yet.

import AVFoundation
import Foundation

@MainActor
@Observable
final class Waveforms {
    static let shared = Waveforms()

    /// Peaks a second.
    nonisolated static let rate = 50.0

    /// Each clip's peaks, 0…1, by its key; empty for a clip with no sound.
    private(set) var peaks: [String: [Float]] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    private init() {}

    /// The clip's peaks, read the first time they are asked for (nil until then).
    func peaks(_ key: String, url: URL) -> [Float]? {
        if let p = peaks[key] { return p }
        if reading.insert(key).inserted {
            Task {
                let p = await Task.detached(priority: .utility) { Self.read(url) }.value
                peaks[key] = p
                reading.remove(key)
            }
        }
        return nil
    }

    private nonisolated static func read(_ url: URL) -> [Float] {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var track: AVAssetTrack?
        Task {
            track = try? await asset.loadTracks(withMediaType: .audio).first
            semaphore.signal()
        }
        semaphore.wait()
        guard let track, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let sampleRate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { return [] }
        let perPeak = Int(sampleRate / rate)
        var out: [Float] = []
        var current: Int16 = 0
        var count = 0
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
                  let pointer else { continue }
            pointer.withMemoryRebound(to: Int16.self, capacity: length / 2) { samples in
                for i in 0..<(length / 2) {
                    let v = samples[i] == Int16.min ? Int16.max : abs(samples[i])
                    if v > current { current = v }
                    count += 1
                    if count == perPeak {
                        out.append(Float(current) / Float(Int16.max))
                        (current, count) = (0, 0)
                    }
                }
            }
        }
        if count > 0 { out.append(Float(current) / Float(Int16.max)) }
        return out
    }
}
