// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The stand-in camera's sound (StandInTone.swift; take-develop's `mosaic-take --sound`): the tone's samples at the
// level asked, joined from frame to frame (every machine); on a Mac, a movie written as mosaic-take writes it, its
// sound read back: the phone's format, the take's length, its peak where it was put.

import Foundation
import Testing
import Video

@Suite("The stand-in camera's sound")
struct StandInSoundTests {
    @Test func theTonesPeakIsWhereItWasPut() {
        let tone = StandInTone(hertz: 1000, level: -12)
        let s = tone.samples(first: 0, count: 48_000)
        #expect(s.count == 96_000)
        #expect(abs(StandInTone.peak(s) - -12) < 0.01)
        // Every channel the same.
        #expect(stride(from: 0, to: s.count, by: 2).allSatisfy { s[$0] == s[$0 + 1] })
        #expect(StandInTone.peak([0, 0]) == -.infinity)
    }

    @Test func theFramesSamplesFollowOneAnother() {
        let tone = StandInTone()
        let ranges = (0..<48).map { tone.range(frame: $0, fps: 24) }
        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == 96_000)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        // Written a frame at a time, the same samples as written at once: no seam.
        let pieces = ranges.flatMap { tone.samples(first: $0.lowerBound, count: $0.count) }
        #expect(pieces == tone.samples(first: 0, count: 96_000))
        // 30000/1001-like rates leave no sample out either.
        let odd = (0..<30).map { tone.range(frame: $0, fps: 29) }
        #expect(odd.reduce(0) { $0 + $1.count } == 30 * 48_000 / 29)
    }
}

#if canImport(Metal) && os(macOS)
import AVFoundation

extension StandInSoundTests {
    /// A two-second movie as mosaic-take writes it with `--sound`, and what its sound reads back as.
    private func written(_ audio: AudioFormat, level: Double) async throws -> (format: AudioFormatID, seconds: Double, peak: Double) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stand-in-sound-\(audio.rawValue)-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        var format = MovieFormat()
        format.audio = audio
        format.bitsPerSecond = 2_000_000
        let writer = try HLGMovieWriter(url: url, width: 256, height: 192, fps: 24, format: format, realTime: false, hlg: false)
        let sound = StandInSound(StandInTone(hertz: 1000, level: level))
        for n in 0..<48 { try sound.append(try writer.makeBuffer(), index: n, to: writer) }
        try sound.finish(writer, frames: 48)

        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first, "no sound in the movie")
        let described = try #require(try await track.load(.formatDescriptions).first)
        let id = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(described)?.pointee.mFormatID)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(out)
        #expect(reader.startReading())
        var samples: [Float] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / 4)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            samples += chunk
        }
        return (id, Double(samples.count / 2) / 48_000, StandInTone.peak(samples))
    }

    @Test func aTakesSoundAsThePhoneWritesIt() async throws {
        // AAC, as the phone records by default: its peak within a decibel of the sine's.
        let aac = try await written(.aac, level: -12)
        #expect(aac.format == kAudioFormatMPEG4AAC)
        #expect(abs(aac.seconds - 2) < 0.05, "\(aac.seconds) s of sound")
        #expect(abs(aac.peak - -12) < 1, "peak \(aac.peak) dBFS")
        // 24-bit PCM: the samples as they were.
        let pcm = try await written(.lpcm, level: -20)
        #expect(pcm.format == kAudioFormatLinearPCM)
        #expect(abs(pcm.seconds - 2) < 0.01, "\(pcm.seconds) s of sound")
        #expect(abs(pcm.peak - -20) < 0.01, "peak \(pcm.peak) dBFS")
    }
}
#endif
