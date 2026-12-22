// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sound apart in the storyline's composition (StorylineComposition.make, Cut's Project.sounds; the owner, 2026-12-16):
// a clip whose sound was separated plays silent in the storyline, and its sound plays from a track of its own, from
// where it was placed, at the clip's level; sounds that overlap go in tracks of their own. Each piece's own level (S-27)
// is added to its clip's.

#if canImport(AVFoundation)
import AVFoundation
import Cut
@testable import Export
import Foundation
import Testing

/// A movie of `seconds`: a grey picture at 30 frames a second, and a tone in mono, 48 kHz, AAC.
private func movieWithSound(_ url: URL, seconds: Int = 3) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 72,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 128, kCVPixelBufferHeightKey as String: 72,
    ])
    let rate = 48_000.0
    var asbd = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    // AAC, as a camera's or a phone's movie has it.
    let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
    ], sourceFormatHint: format)
    // As if live: the writer then never holds one input back to interleave it with the other.
    picture.expectsMediaDataInRealTime = true
    sound.expectsMediaDataInRealTime = true
    writer.add(picture)
    writer.add(sound)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    // Picture and sound in step (a frame and its 1600 samples): the writer interleaves them, and waits for one
    // while the other runs ahead.
    let chunk = Int(rate) / 30
    for n in 0..<(30 * seconds) {
        while !picture.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            try await Task.sleep(for: .milliseconds(2))
        }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        let buffer = try #require(pb)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 0x80, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))

        while !sound.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            try await Task.sleep(for: .milliseconds(2))
        }
        let start = n * chunk
        var samples = (0..<chunk).map { Int16(sin(Double(start + $0) * 2 * .pi * 440 / rate) * 8000) }
        var block: CMBlockBuffer?
        let bytes = chunk * 2
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        samples.withUnsafeMutableBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: chunk,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &sample)
        sound.append(try #require(sample))
    }
    picture.markAsFinished()
    sound.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed, "the test movie: \(String(describing: writer.error))")
}

/// Where each audio track of `composition` has sound, as [start, end) on the timeline, in seconds.
private func soundedRanges(_ composition: AVComposition) -> [[ClosedRange<Double>]] {
    composition.tracks(withMediaType: .audio).map { track in
        track.segments.filter { !$0.isEmpty }.map { s in
            let r = s.timeMapping.target
            return (r.start.seconds * 100).rounded() / 100 ... (r.end.seconds * 100).rounded() / 100
        }
    }
}

@Test func aSoundApartPlaysFromItsOwnTrackWhereItWasPlaced() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sound-apart-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("a.mov")
    try await movieWithSound(url)
    var p = Project(id: "p1", name: "Sound apart")
    p.add(key: "a", duration: 3)
    p.add(key: "a", duration: 3)

    // As recorded: one track, sounded under both clips.
    let plain = try await StorylineComposition.make(p, clips: ["a": url])
    #expect(soundedRanges(plain.composition) == [[0...3, 3...6]])

    // The second clip's sound separated and placed a second later, a frame cut from its end: silent under its
    // picture, and in a track of its own from 4 s.
    p.separateSound(1)
    p.moveSound(0, to: 4)
    p.trimSound(0, end: 5.5, clipDuration: 3)
    var edits = ["a": ClipEdit()]
    edits["a"]?.volumeDB = -6
    let apart = try await StorylineComposition.make(p, clips: ["a": url], edits: edits)
    #expect(soundedRanges(apart.composition) == [[0...3], [4...5.5]])
    // At the clip's level, in both tracks.
    #expect(apart.audioMix?.inputParameters.count == 2)

    // A second sound overlapping the first: a track of its own. It goes on a second past the storyline's end, and
    // plays whole: the timeline runs to its last piece's end (`Project.length`; the owner, 2026-12-17).
    p.sounds.append(Project.Sound(key: "a", inS: 0, outS: 2, atS: 5))
    let stacked = try await StorylineComposition.make(p, clips: ["a": url])
    #expect(soundedRanges(stacked.composition) == [[0...3], [4...5.5], [5...7]])
    #expect(abs(stacked.composition.duration.seconds - 7) < 0.01)
}

/// Each piece heard at its clip's level with its own added (the server's S-27): two halves of one clip set apart, a
/// sound apart muted, a lane clip louder.
@Test func eachPieceIsHeardAtItsClipsLevelWithItsOwn() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("piece-level-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("a.mov")
    try await movieWithSound(url)
    var p = Project(id: "p2", name: "Levels")
    p.add(key: "a", duration: 3)
    p.add(key: "a", duration: 3)
    p.add(key: "a", duration: 3)
    p.items[1].gainDB = -14
    p.items[2].muted = true
    p.separateSound(2)
    p.addOverlay(.video, key: "a", inS: 0, outS: 1, at: 0, lane: 0)
    p.overlays[0].gainDB = 6
    var edits = ["a": ClipEdit()]
    edits["a"]?.volumeDB = -6
    let s = try await StorylineComposition.make(p, clips: ["a": url], edits: edits)
    func db(_ v: Float) -> Double { v == 0 ? -.infinity : (20 * log10(Double(v)) * 10).rounded() / 10 }
    let heard = Set(s.levels.values.map { $0.map { db($0.volume) } })
    // The storyline's two clips with sound; the third's sound apart, muted with it; the lane clip.
    #expect(heard == [[-6, -20], [-.infinity], [0]] as Set<[Double]>)
}
/// An export cancelled stops, throws `CancellationError` and leaves no half-made film (the web's 9ed0231).
@Test func aCancelledExportLeavesNoFilm() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("a.mov")
    try await movieWithSound(url)
    var p = Project(id: "p3", name: "Cancel")
    for _ in 0..<4 { p.add(key: "a", duration: 3) }
    // Used by one export at a time.
    nonisolated(unsafe) let s = try await StorylineComposition.make(p, clips: ["a": url])
    let out = dir.appendingPathComponent("out.mov")
    let project = p
    // Cancelled before it begins, and while it runs.
    for delay in [0.0, 0.2] {
        let task = Task { try await s.export(to: out, project: project) }
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        task.cancel()
        do {
            try await task.value
            // Done before the cancel came: a whole film.
            #expect(FileManager.default.fileExists(atPath: out.path))
            try? FileManager.default.removeItem(at: out)
        } catch is CancellationError {
            #expect(!FileManager.default.fileExists(atPath: out.path), "a cancelled export left its film")
        }
    }
}
#endif
