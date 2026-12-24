// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take's sound through a change of microphone (Video's SteadySound), and the silence that calls for one.

#if canImport(AVFoundation)
import AVFoundation
import Testing
@testable import Video

/// `frames` of a constant `level` in `format`, beginning at `at` seconds.
private func sound(_ format: AVAudioFormat, frames: Int, level: Float, at: Double) throws -> CMSampleBuffer {
    let b = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    b.frameLength = AVAudioFrameCount(frames)
    for buffer in UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList) {
        let n = Int(buffer.mDataByteSize)
        if format.commonFormat == .pcmFormatInt16 {
            let p = try #require(buffer.mData).assumingMemoryBound(to: Int16.self)
            for i in 0..<(n / 2) { p[i] = Int16(level * 32767) }
        } else {
            let p = try #require(buffer.mData).assumingMemoryBound(to: Float.self)
            for i in 0..<(n / 4) { p[i] = level }
        }
    }
    return try #require(SteadySound.buffer(b, at: CMTime(seconds: at, preferredTimescale: 1_000_000_000)))
}

private func seconds(_ sb: CMSampleBuffer) -> (from: Double, to: Double) {
    let at = CMSampleBufferGetPresentationTimeStamp(sb).seconds
    return (at, at + CMSampleBufferGetDuration(sb).seconds)
}

@Test func aTakesSoundStaysInOneFormAndInPlaceThroughAChangeOfMicrophone() throws {
    let receiver = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
    let phone = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false))
    let steady = SteadySound()
    // A second of the receiver: passed as it came.
    for k in 0..<100 {
        let sb = try sound(receiver, frames: 480, level: 0.25, at: Double(k) * 0.01)
        let out = steady.take(sb)
        #expect(out.count == 1 && out[0] === sb)
    }
    // 0.3 s of nothing, then a second of the phone's one channel at another rate.
    var written: [CMSampleBuffer] = []
    for k in 0..<100 { written += steady.take(try sound(phone, frames: 441, level: 0.5, at: 1.3 + Double(k) * 0.01)) }
    #expect(abs(steady.filled - 0.3) < 0.01 && steady.converted == 100)
    for sb in written {
        let f = AVAudioFormat(cmAudioFormatDescription: try #require(CMSampleBufferGetFormatDescription(sb)))
        #expect(f.sampleRate == 48_000 && f.channelCount == 2 && f.commonFormat == .pcmFormatInt16)
    }
    // From the last of the receiver on, no hole of more than a hundredth and no overlap to speak of.
    var end = 1.0
    for sb in written {
        let s = seconds(sb)
        #expect(abs(s.from - end) < 0.012, "at \(s.from), \(end) was due")
        end = s.to
    }
    #expect(abs(end - 2.3) < 0.02)
    // Both ears hear the phone.
    let last = try #require(written.last), n = CMSampleBufferGetNumSamples(last)
    let b = try #require(AVAudioPCMBuffer(pcmFormat: receiver, frameCapacity: AVAudioFrameCount(n)))
    b.frameLength = AVAudioFrameCount(n)
    #expect(CMSampleBufferCopyPCMDataIntoAudioBufferList(last, at: 0, frameCount: Int32(n), into: b.mutableAudioBufferList) == noErr)
    let p = try #require(b.int16ChannelData)[0]
    #expect(abs(Int(p[n]) - 16383) < 400 && abs(Int(p[n + 1]) - 16383) < 400, "left \(p[n]), right \(p[n + 1])")
}

@Test func aMovieIsWrittenThroughAChangeOfMicrophone() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("steady-\(UUID().uuidString).mov")
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let a = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
    let b = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false))
    let steady = SteadySound()
    for k in 0..<250 {
        // A second and a half of one, half a second of nothing, then the other.
        if (150..<200).contains(k) { continue }
        let sb = try k < 150 ? sound(a, frames: 480, level: 0.2, at: Double(k) * 0.01) : sound(b, frames: 441, level: 0.4, at: Double(k) * 0.01)
        for out in steady.take(sb) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            #expect(input.append(out), "\(String(describing: writer.error))")
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed, "\(String(describing: writer.error))")
    let length = try await AVURLAsset(url: url).load(.duration).seconds
    #expect(abs(length - 2.5) < 0.06, "\(length) s")
}

@Test func silenceCallsForAnotherMicrophoneOnce() {
    var w = SilenceWatch(limit: 2)
    let room = w.hear(peak: 0.001, seconds: 5)
    #expect(!room, "a quiet room is not silence")
    var calls = 0
    for _ in 0..<300 where w.hear(peak: 0, seconds: 0.01) { calls += 1 }
    #expect(calls == 1 && w.gone)
    _ = w.hear(peak: 0.01, seconds: 0.01)
    #expect(!w.gone)
}
#endif
