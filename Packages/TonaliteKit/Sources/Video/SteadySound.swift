// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// One sound track through a change of microphone (the owner, 2026-12-24: "a fallback method in case the signal from the
// external mic drops"): a take's sound as its writer began with it, whatever the microphone gives after. Another rate,
// channel count or sample form is brought to the first's; the moment without sound between two microphones is filled with
// silence, so that what comes after stays where it was heard. While nothing changes, each buffer passes as it came.

#if canImport(AVFoundation)
import AVFoundation

public final class SteadySound {
    private var first: AVAudioFormat?
    private var converter: AVAudioConverter?
    /// Where the next sample is due, in the first's rate.
    private var due: CMTime?
    /// The silence put in, seconds, and the buffers brought to the first's form.
    public private(set) var filled = 0.0, converted = 0

    public init() {}

    /// A new take.
    public func reset() { (first, converter, due, filled, converted) = (nil, nil, nil, 0, 0) }

    /// What to write for `sb`: itself as a rule. Nothing for one that is no sound this can read.
    public func take(_ sb: CMSampleBuffer) -> [CMSampleBuffer] {
        guard let description = CMSampleBufferGetFormatDescription(sb), CMSampleBufferGetNumSamples(sb) > 0 else { return [] }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let at = CMSampleBufferGetPresentationTimeStamp(sb)
        guard let first else {
            first = format
            due = at + CMSampleBufferGetDuration(sb)
            return [sb]
        }
        var out: [CMSampleBuffer] = []
        // Two hundredths of a second missing is a gap; less is the clocks' own play.
        if let due, (at - due).seconds > 0.02 {
            let frames = Int(((at - due).seconds * first.sampleRate).rounded())
            // A second at a time, for a long one.
            var done = 0
            while done < frames {
                let n = min(frames - done, Int(first.sampleRate))
                guard let quiet = AVAudioPCMBuffer(pcmFormat: first, frameCapacity: AVAudioFrameCount(n)) else { break }
                quiet.frameLength = AVAudioFrameCount(n)
                for b in UnsafeMutableAudioBufferListPointer(quiet.mutableAudioBufferList) { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
                if let made = Self.buffer(quiet, at: due + CMTime(seconds: Double(done) / first.sampleRate, preferredTimescale: 1_000_000_000)) { out.append(made) }
                done += n
            }
            filled += Double(frames) / first.sampleRate
        }
        guard !format.isEqual(first) else {
            converter = nil
            due = at + CMSampleBufferGetDuration(sb)
            return out + [sb]
        }
        guard let made = convert(sb, from: format, to: first) else { return out }
        converted += 1
        if made.frameLength > 0, let b = Self.buffer(made, at: at) {
            due = at + CMTime(seconds: Double(made.frameLength) / first.sampleRate, preferredTimescale: 1_000_000_000)
            out.append(b)
        }
        return out
    }

    private func convert(_ sb: CMSampleBuffer, from: AVAudioFormat, to: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList) == noErr else { return nil }
        if converter?.inputFormat != from {
            converter = AVAudioConverter(from: from, to: to)
            // A single channel is heard in every one.
            if from.channelCount == 1, to.channelCount > 1 { converter?.channelMap = [NSNumber](repeating: 0, count: Int(to.channelCount)) }
        }
        let room = AVAudioFrameCount((Double(frames) * to.sampleRate / from.sampleRate).rounded(.up)) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: room) else { return nil }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let whole = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return whole
        }
        return status == .error ? nil : output
    }

    /// `pcm` as a sample buffer that begins at `at`.
    static func buffer(_ pcm: AVAudioPCMBuffer, at: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(pcm.format.sampleRate)), presentationTimeStamp: at,
                                        decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                   formatDescription: pcm.format.formatDescription, sampleCount: CMItemCount(pcm.frameLength), sampleTimingEntryCount: 1,
                                   sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &out) == noErr, let out,
              CMSampleBufferSetDataBufferFromAudioBufferList(out, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                                                             bufferList: pcm.audioBufferList) == noErr else { return nil }
        return out
    }
}

extension SteadySound {
    /// The loudest sample of `sb`, 0 to 1; nil for a form this does not read.
    public static func peak(_ sb: CMSampleBuffer) -> Float? {
        guard let d = CMSampleBufferGetFormatDescription(sb), let a = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee,
              a.mFormatID == kAudioFormatLinearPCM, a.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              let block = CMSampleBufferGetDataBuffer(sb) else { return nil }
        var length = 0
        var base: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferIsRangeContiguous(block, atOffset: 0, length: 0),
              CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &base) == noErr, let base else { return nil }
        let raw = UnsafeRawPointer(base)
        var most: Float = 0
        switch (a.mFormatFlags & kAudioFormatFlagIsFloat != 0, a.mBitsPerChannel) {
        case (true, 32): for i in 0..<(length / 4) { most = max(most, abs(raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self))) }
        case (false, 16): for i in 0..<(length / 2) { most = max(most, abs(Float(raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768) }
        case (false, 32): for i in 0..<(length / 4) { most = max(most, abs(Float(raw.loadUnaligned(fromByteOffset: i * 4, as: Int32.self))) / 2_147_483_648) }
        case (false, 24) where a.mBytesPerFrame == 3 * a.mChannelsPerFrame:
            for i in 0..<(length / 3) {
                let v = Int32(raw.load(fromByteOffset: i * 3, as: UInt8.self)) << 8 | Int32(raw.load(fromByteOffset: i * 3 + 1, as: UInt8.self)) << 16
                    | Int32(raw.load(fromByteOffset: i * 3 + 2, as: Int8.self)) << 24
                most = max(most, abs(Float(v)) / 2_147_483_648)
            }
        default: return nil
        }
        return most
    }
}

/// Whether a microphone has gone silent: nothing but digital silence for a while. A microphone in any room gives some
/// noise (−60 to −90 dB under full scale); a receiver whose transmitter is gone gives zeros.
public struct SilenceWatch: Sendable {
    /// Under this a sample is digital silence: −96 dB, the last bit of sixteen.
    public static let floor: Float = 1.6e-5
    /// Seconds of it before the microphone counts as gone.
    public let limit: Double
    private var quiet = 0.0
    public private(set) var gone = false

    public init(limit: Double = 2) { self.limit = limit }

    /// `peak`: the loudest sample of the next `seconds`. True once, when it has just gone.
    public mutating func hear(peak: Float, seconds: Double) -> Bool {
        guard peak <= Self.floor else {
            (quiet, gone) = (0, false)
            return false
        }
        quiet += seconds
        guard !gone, quiet >= limit else { return false }
        gone = true
        return true
    }

    public mutating func reset() { (quiet, gone) = (0, false) }
}
#endif
