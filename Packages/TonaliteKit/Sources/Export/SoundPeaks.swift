// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's sound as the timeline draws it and its level meter reads it (the app's Waveforms.swift): its loudest sample
// in each fiftieth of a second, left and right, read at 8 kHz. No web counterpart yet.
//
// Read on a queue of its own, one clip at a time, never on one of Swift's workers: AVFoundation's reader holds its thread
// until the next samples are there, and what brings them needs one of Swift's workers itself. Read from those (as it was:
// `Task.detached`, a clip each), a timeline of as many clips as the phone has cores took every worker at once, each held
// for what only a free one could bring, for good: nothing Swift's workers of that priority or a lower one were asked afterwards was done until
// the app was closed (a tile's picture, the camera's thumbnail, a merge behind the camera). Found 2026-12-30;
// `SoundPeaksTests` reads four times as many clips as there are cores.

#if canImport(AVFoundation)
import AVFoundation
import Cut
import Foundation

public enum SoundPeaks {
    /// Peaks a second.
    public static let rate = 50.0

    /// The peaks of the sound of the movie or sound file at `url`, 0…1; empty for a file with no sound.
    public static func read(_ url: URL) async -> Meter.Peaks {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return Meter.Peaks(left: [], right: []) }
        let from = Source(asset: asset, track: track)
        return await withCheckedContinuation { done in
            queue.async { done.resume(returning: read(from)) }
        }
    }

    /// Where the samples are read: not one of Swift's workers (above).
    private static let queue = DispatchQueue(label: "sound.peaks", qos: .utility)

    /// A file and its sound, handed to the queue: read there and nowhere else.
    private struct Source: @unchecked Sendable {
        let asset: AVURLAsset
        let track: AVAssetTrack
    }

    private static func read(_ from: Source) -> Meter.Peaks {
        let (asset, track) = (from.asset, from.track)
        let none = Meter.Peaks(left: [], right: [])
        guard let reader = try? AVAssetReader(asset: asset) else { return none }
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
#endif
