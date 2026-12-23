// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
//
// The stand-in camera's sound (take-develop's `mosaic-take --sound`; docs/TESTING.md): a phone's take has the
// microphone's sound in its mosaic, so the take dev/crawl makes for the simulator has a sound too, a sine of a known
// pitch and level on every channel for the whole take, which the timeline's level meter must read (LevelCrawl) and the
// clip's page draws as its waveform. The samples are plain Swift (they test on Linux); `StandInSound` gives them to the
// movie's writer, on Apple's platforms.

import Foundation

public struct StandInTone: Sendable, Equatable {
    /// The sine's pitch.
    public var hertz: Double
    /// Its peak, dB under full scale.
    public var level: Double
    /// As the phone records (`HLGMovieWriter`'s sound): 48 kHz, stereo.
    public var sampleRate: Int
    public var channels: Int

    public init(hertz: Double = 1000, level: Double = -12, sampleRate: Int = 48_000, channels: Int = 2) {
        self.hertz = hertz
        self.level = level
        self.sampleRate = sampleRate
        self.channels = channels
    }

    /// The sine's peak, as a sample (1 is full scale).
    public var amplitude: Double { pow(10, level / 20) }

    /// Samples `first ..< first + count` of the tone (counted from the take's start), interleaved: every channel the
    /// same, `count × channels` values.
    public func samples(first: Int, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: max(count, 0) * channels)
        guard count > 0 else { return out }
        let step = 2 * Double.pi * hertz / Double(sampleRate)
        for i in 0..<count {
            // The phase from the sample's own index, so that pieces written one after another join without a seam.
            let v = Float(amplitude * sin(step * Double(first + i)))
            for c in 0..<channels { out[i * channels + c] = v }
        }
        return out
    }

    /// The samples under video frame `n` of a take at `fps`: back to back from frame to frame, none left out.
    public func range(frame n: Int, fps: Int) -> Range<Int> {
        (n * sampleRate / fps)..<((n + 1) * sampleRate / fps)
    }

    /// The largest sample's level, dB under full scale (−∞ for silence).
    public static func peak(_ samples: [Float]) -> Double {
        let m = samples.reduce(Float(0)) { max($0, abs($1)) }
        return m > 0 ? 20 * log10(Double(m)) : -.infinity
    }
}

#if canImport(Metal)  // the movie's writer: Apple's platforms only (docs/CI.md)
import AVFoundation
import CoreMedia
import MetalKernels

/// The stand-in's sound fed to an offline render begun at zero (`HLGMovieWriter.append(_:index:)`), beside its frames.
/// The writer interleaves its two tracks and holds one back until the other has caught up (the encoder holds frames
/// back too), so sound is given whenever the writer waits for it before taking a frame, up to a second ahead, and
/// the rest of it under the frames given after the last one.
public final class StandInSound {
    public let tone: StandInTone
    /// The frame whose sound comes next.
    public private(set) var next = 0

    public init(_ tone: StandInTone) { self.tone = tone }

    /// Frame `n` and the sound under it (and under those before it, if not given yet).
    public func append(_ pb: CVPixelBuffer, index n: Int, to writer: HLGMovieWriter) throws {
        if n > 0 {
            while !writer.isReady {
                if writer.status == "failed" { throw SetupError("writer: \(String(describing: writer.error))") }
                if writer.isAudioReady, next < n + writer.fps { try give(writer) } else { Thread.sleep(forTimeInterval: 0.002) }
            }
        }
        try writer.append(pb, index: n)
        while next <= n, writer.isAudioReady { try give(writer) }
    }

    /// The movie finished, `frames` long: the sound under the frames not given it yet, and the movie ended where its
    /// last frame ends, the sound given ahead of it cut there.
    public func finish(_ writer: HLGMovieWriter, frames: Int) throws {
        writer.finishVideo()
        while next < frames { try give(writer) }
        try writer.finish(endingAt: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(writer.fps)))
    }

    /// The sound under frame `next`, waited for (`appendAudioWaiting`).
    private func give(_ writer: HLGMovieWriter) throws {
        let r = tone.range(frame: next, fps: writer.fps)
        next += 1
        guard !r.isEmpty else { return }
        let samples = tone.samples(first: r.lowerBound, count: r.count)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(tone.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * tone.channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * tone.channels),
            mChannelsPerFrame: UInt32(tone.channels), mBitsPerChannel: 32, mReserved: 0)
        var described: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                             magicCookie: nil, extensions: nil, formatDescriptionOut: &described) == noErr,
              let described else { throw SetupError("tone: no audio format") }
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { throw SetupError("tone: no block buffer") }
        let copied = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard copied == noErr else { throw SetupError("tone: samples not copied") }
        var sb: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: described, sampleCount: r.count,
            presentationTimeStamp: CMTime(value: CMTimeValue(r.lowerBound), timescale: CMTimeScale(tone.sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sb) == noErr, let sb else { throw SetupError("tone: no sample buffer") }
        guard try writer.appendAudioWaiting(sb) else {
            throw SetupError("tone: the writer took no sound under frame \(next - 1) (\(String(describing: writer.error)))")
        }
    }
}
#endif
