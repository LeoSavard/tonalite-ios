// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The stress test of composing and exporting (docs/TESTING.md, "The engine"): timelines drawn by the fuzz's generator
// (TimelineFuzz, the one the model's fuzz uses) and the worst cases on purpose, each made into what AVFoundation plays
// (Export's StorylineComposition) and read back against the timeline: as long as the timeline, every stretch showing
// the pieces that are there, in their order, from the right second of the right file; every sound where it is, at its
// level; the mix's ramps in order. A few frames are drawn and the short ones exported. A failing run of changes is cut
// down to the few that still fail and printed with its seed. The memory check (CompositionMemory) runs alone
// (dev/regress): other tests' memory would be counted with its own.

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import CoreImage
import Cut
import Develop
@testable import Export
import Foundation
import ImageIO
import Render
import Testing
import TimelineFuzz
import UniformTypeIdentifiers

// MARK: The library

/// A movie of `frames` grey frames at 30 a second, 128 × 72, H.264, and a tone for `sound` seconds (AAC, mono,
/// 48 kHz) where given: a camera's movie in small.
private func movie(_ url: URL, frames: Int, sound seconds: Double?) async throws {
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
    var sound: AVAssetWriterInput?
    if seconds != nil {
        sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
        ], sourceFormatHint: format)
    }
    // As if live: the writer then never holds one input back to interleave it with the other.
    picture.expectsMediaDataInRealTime = true
    sound?.expectsMediaDataInRealTime = true
    writer.add(picture)
    if let sound { writer.add(sound) }
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let chunk = Int(rate) / 30
    let chunks = Int(((seconds ?? 0) * 30).rounded())
    for n in 0..<max(frames, chunks) {
        if n < frames {
            while !picture.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(2))
            }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buffer = try #require(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(0x40 + (n * 7) % 0x80), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
        }
        if let sound, n < chunks {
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
    }
    picture.markAsFinished()
    sound?.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
}

/// A picture of one colour, 64 × 36, PNG.
private func still(_ url: URL, grey: CGFloat) throws {
    let context = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: grey, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

/// The clips and pictures the stress test's timelines are made of, written once: the fuzz's library (`FuzzWorld`,
/// its keys) as files, each clip's length read from its file as the app reads it (`AVURLAsset`'s duration).
struct StressLibrary: Sendable {
    let folder: URL
    let world: FuzzWorld
    let clips: [String: URL]
    let pictures: [String: URL]
    /// The seconds of picture and of sound each file really holds (its tracks'); a sound's 0 where it has none.
    let picture: [String: Double]
    let sound: [String: Double]

    static let shared = Task<StressLibrary, Error> { try await make() }

    private static func make() async throws -> StressLibrary {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("composition-stress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A blink, a short one whose sound goes on after its picture, seconds with sound, a take without sound, one
        // whose sound stops before its picture, a long one.
        let files: [(key: String, frames: Int, sound: Double?)] = [
            ("Videos/blink.mov", 2, 2.0 / 30), ("Videos/short.mov", 15, 0.7), ("Videos/a.mov", 90, 3),
            ("Takes/run-1/take-01/developed.mov", 372, nil), ("Videos/b.mov", 70, 1.5), ("Videos/long.mov", 600, 20),
        ]
        var clips: [String: URL] = [:]
        var world: [FuzzWorld.Clip] = []
        var picture: [String: Double] = [:]
        var sound: [String: Double] = [:]
        for (n, f) in files.enumerated() {
            let url = folder.appendingPathComponent("clip-\(n).mov")
            try await movie(url, frames: f.frames, sound: f.sound)
            let asset = AVURLAsset(url: url)
            clips[f.key] = url
            world.append(FuzzWorld.Clip(f.key, try await asset.load(.duration).seconds))
            picture[f.key] = try await asset.loadTracks(withMediaType: .video).first?.load(.timeRange).end.seconds ?? 0
            sound[f.key] = try await asset.loadTracks(withMediaType: .audio).first?.load(.timeRange).end.seconds ?? 0
        }
        var pictures: [String: URL] = [:]
        for (n, key) in FuzzWorld.standard.pictures.enumerated() {
            let url = folder.appendingPathComponent("picture-\(n).png")
            try still(url, grey: n == 0 ? 0.8 : 0.3)
            pictures[key] = url
        }
        GradeCompositor.grader = try FrameGrader(gpu: GPU())
        return StressLibrary(folder: folder, world: FuzzWorld(clips: world, pictures: FuzzWorld.standard.pictures),
                             clips: clips, pictures: pictures, picture: picture, sound: sound)
    }

    /// One clip's sound a little lower, so the mix has a level to set.
    var edits: [String: ClipEdit] {
        var quiet = ClipEdit()
        quiet.volumeDB = -6
        return ["Videos/a.mov": quiet]
    }
}

// MARK: A composition against its timeline

/// What a composition got wrong, by the rule's name.
struct Miscomposed: CustomStringConvertible, Sendable {
    let rule: String
    let detail: String
    var description: String { "\(rule): \(detail)" }
}

enum Composed {
    /// A tick of the composition's clock.
    static let tick = 1.0 / 600

    /// A piece of the timeline that shows: where it is, on which row (a lane, or the storyline between -1 and 0).
    struct Shown {
        let id: String
        let row: Double
        let start: Double
        let end: Double
        let key: String
        let video: Bool
        let inS: Double
        let speed: Double
    }

    /// A piece of the timeline that is heard.
    struct Heard {
        let what: String
        let key: String
        let start: Double
        let end: Double
        let inS: Double
        let speed: Double
        let volume: Double
        let fadeIn: Double
        let fadeOut: Double
    }

    static func shown(_ p: Project) -> [Shown] {
        var out: [Shown] = []
        var at = 0.0
        for it in p.items {
            out.append(Shown(id: it.id, row: -0.5, start: at, end: at + it.duration, key: it.key, video: it.kind == .video,
                             inS: it.inS, speed: it.speed))
            at += it.duration
        }
        for o in p.overlays {
            out.append(Shown(id: o.id, row: Double(o.lane), start: o.atS, end: o.endS, key: o.key, video: o.kind == .video,
                             inS: o.inS, speed: o.speed))
        }
        return out
    }

    static func heard(_ p: Project, _ lib: StressLibrary) -> [Heard] {
        var out: [Heard] = []
        func volume(_ key: String) -> Double { Double((lib.edits[key] ?? ClipEdit()).volume) }
        var at = 0.0
        for (i, it) in p.items.enumerated() {
            if it.kind == .video, !it.soundApart {
                out.append(Heard(what: "clip \(i + 1)", key: it.key, start: at, end: at + it.duration, inS: it.inS, speed: it.speed,
                                 volume: volume(it.key), fadeIn: it.fadeIn, fadeOut: it.fadeOut))
            }
            at += it.duration
        }
        for (j, s) in p.sounds.enumerated() {
            out.append(Heard(what: "sound \(j + 1)", key: s.key, start: s.atS, end: s.endS, inS: s.inS, speed: s.speed,
                             volume: volume(s.key), fadeIn: s.fadeIn, fadeOut: s.fadeOut))
        }
        for (k, o) in p.overlays.enumerated() where o.kind == .video && !o.soundApart {
            out.append(Heard(what: "overlay \(k + 1)", key: o.key, start: o.atS, end: o.endS, inS: o.inS, speed: o.speed,
                             volume: volume(o.key), fadeIn: o.fadeIn, fadeOut: o.fadeOut))
        }
        return out
    }

    /// A track's level at `t`, as its ramps set it: the last one begun, through it or at its end.
    static func level(_ ramps: [StorylineComposition.Ramp], at t: Double) -> Double {
        guard let r = ramps.last(where: { $0.range.start.seconds <= t }) else { return 1 }
        let length = r.range.duration.seconds
        guard length > 0, t < r.range.end.seconds else { return Double(r.to) }
        return Double(r.from) + (Double(r.to) - Double(r.from)) * (t - r.range.start.seconds) / length
    }

    /// What `ramps` (a track's, as `StorylineComposition.ramps` gives them) break: in order, none over another (the
    /// mix refuses that with an exception), each with a length or holding one level.
    static func disorder(_ ramps: [StorylineComposition.Ramp]) -> String? {
        for (n, r) in ramps.enumerated() {
            guard r.range.isValid, r.range.start >= .zero, r.range.duration >= .zero else { return "ramp \(n) is no stretch of time: \(r.range)" }
            if r.range.duration == .zero, r.from != r.to { return "ramp \(n), from \(r.from) to \(r.to), has no length at \(r.range.start.seconds) s" }
            if n > 0, r.range.start < ramps[n - 1].range.end {
                return "ramp \(n) begins at \(r.range.start.value) ticks, before ramp \(n - 1) ends at \(ramps[n - 1].range.end.value)"
            }
        }
        return nil
    }

    /// `project` composed, and everything it got wrong; `frames` of it drawn, and exported where `export`.
    static func problems(_ project: Project, _ lib: StressLibrary, frames: Int = 0, export: Bool = false) async -> [Miscomposed] {
        var out: [Miscomposed] = []
        func wrong(_ rule: String, _ detail: String) { if out.count < 12 { out.append(Miscomposed(rule: rule, detail: detail)) } }
        let empty = project.items.isEmpty && project.overlays.isEmpty && project.sounds.isEmpty
        // Small frames: the test is of what is laid where, not of pixels.
        let scale = min(1, 256 / Double(max(project.width, project.height, 1)))
        let made: StorylineComposition
        do {
            made = try await StorylineComposition.make(project, clips: lib.clips, edits: lib.edits, scale: scale, pictures: lib.pictures)
        } catch StorylineComposition.Failure.empty where empty {
            return []
        } catch {
            return [Miscomposed(rule: "make", detail: "\(error)")]
        }
        let composition = made.composition
        let duration = composition.duration
        let length = project.length

        // As long as the timeline.
        if !duration.isValid || abs(duration.seconds - length) > 1.01 * tick {
            wrong("length", "the composition is \(duration.seconds) s long, the timeline \(length) s")
        }
        for track in composition.tracks {
            for s in track.segments where !s.timeMapping.target.isValid || s.timeMapping.target.duration <= .zero {
                wrong("segments", "track \(track.trackID) has a stretch of no length at \(s.timeMapping.target.start.seconds) s")
            }
            if track.timeRange.end.isValid, track.timeRange.end > duration { wrong("segments", "track \(track.trackID) ends at \(track.timeRange.end.seconds) s, after the composition") }
        }

        // The stretches: from the start to the end, one after another.
        let instructions = made.videoComposition.instructions.compactMap { $0 as? GradeInstruction }
        if instructions.count != made.videoComposition.instructions.count { wrong("stretches", "an instruction of another kind") }
        if let first = instructions.first, first.timeRange.start != .zero { wrong("stretches", "the first begins at \(first.timeRange.start.seconds) s") }
        if let last = instructions.last, last.timeRange.end != duration {
            wrong("stretches", "the last ends at \(last.timeRange.end.seconds) s, the composition at \(duration.seconds) s")
        }
        if instructions.isEmpty, length > 0 { wrong("stretches", "none") }
        for (a, b) in zip(instructions, instructions.dropFirst()) where a.timeRange.end != b.timeRange.start {
            wrong("stretches", "one ends at \(a.timeRange.end.seconds) s and the next begins at \(b.timeRange.start.seconds) s")
        }
        let ids = Set(composition.tracks.map(\.trackID))

        // Each stretch shows the pieces that are there, in their order, from the right second of the right file.
        let pieces = shown(project)
        let byID = Dictionary(pieces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Pieces that touch on a row are one run: somewhere in it, one of them shows.
        var runs: [(row: Double, start: Double, end: Double)] = []
        for piece in pieces.sorted(by: { ($0.row, $0.start) < ($1.row, $1.start) }) {
            if let last = runs.last, last.row == piece.row, piece.start <= last.end + 1e-6 {
                runs[runs.count - 1].end = max(last.end, piece.end)
            } else {
                runs.append((piece.row, piece.start, piece.end))
            }
        }
        for ins in instructions {
            let range = ins.timeRange
            guard range.isValid, range.duration > .zero else {
                wrong("stretches", "one of no length at \(range.start.seconds) s")
                continue
            }
            let t = (range.start.seconds + range.end.seconds) / 2
            let here = "\(range.start.seconds) to \(range.end.seconds) s"
            var rows: [Double] = []
            for layer in ins.layers {
                guard let id = layer.item, let piece = byID[id] else {
                    wrong("layers", "from \(here), a layer of nothing on the timeline")
                    continue
                }
                rows.append(piece.row)
                guard layer.start.isValid, layer.end.isValid, layer.end > layer.start else {
                    wrong("times", "from \(here), \(id) has no stretch of its own")
                    continue
                }
                if abs(layer.start.seconds - piece.start) > 1.01 * tick || abs(layer.end.seconds - piece.end) > 1.01 * tick {
                    wrong("times", "\(id) is from \(piece.start) to \(piece.end) s on the timeline, and from \(layer.start.seconds) to \(layer.end.seconds) s in the composition")
                }
                if layer.start > range.start || layer.end < range.end {
                    wrong("times", "the stretch from \(here) shows \(id), which is from \(layer.start.seconds) to \(layer.end.seconds) s")
                }
                if t < piece.start - 1.01 * tick || t > piece.end + 1.01 * tick {
                    wrong("layers", "from \(here), \(id) shows, which is from \(piece.start) to \(piece.end) s on the timeline")
                }
                guard let trackID = layer.track else {
                    if piece.video { wrong("picture", "from \(here), the clip \(id) has no track") }
                    continue
                }
                guard ids.contains(trackID), let track = composition.track(withTrackID: trackID) else {
                    wrong("picture", "from \(here), \(id)'s track \(trackID) is not in the composition")
                    continue
                }
                if !(ins.requiredSourceTrackIDs ?? []).contains(where: { ($0 as? NSNumber)?.int32Value == trackID }) {
                    wrong("picture", "from \(here), \(id)'s track is not asked for")
                }
                // Where the file still has picture (a clip's sound may run past it, and the clip's length with it);
                // after that, its last frame.
                let filmed = lib.picture[piece.key] ?? 0
                let pictureEnd = piece.start + (filmed - piece.inS) / piece.speed
                let at = CMTime(seconds: t, preferredTimescale: 60_000)
                guard let segment = track.segments.first(where: { !$0.isEmpty && $0.timeMapping.target.containsTime(at) }) else {
                    wrong("picture", "from \(here), nothing of \(id) is on its track")
                    continue
                }
                if segment.sourceURL?.standardizedFileURL != lib.clips[piece.key]?.standardizedFileURL {
                    wrong("picture", "from \(here), \(id) plays \(segment.sourceURL?.lastPathComponent ?? "nothing"), not \(piece.key)")
                }
                let map = segment.timeMapping
                let source = map.source.start.seconds + (t - map.target.start.seconds) * map.source.duration.seconds / map.target.duration.seconds
                let expected = piece.inS + (t - piece.start) * piece.speed
                let last = source >= filmed - 1.0 / 30 - 2.5 * tick && source <= filmed + 2.5 * tick
                let running = abs(source - expected) <= 2.5 * tick * max(1, piece.speed)
                if t > pictureEnd + 2.5 * tick {
                    if !last {
                        wrong("picture", "at \(t) s, after \(id)'s picture has ended, it plays its clip's second \(source), not its last frame before \(filmed)")
                    }
                } else if !running, t < pictureEnd - 2.5 * tick || !last {
                    wrong("picture", "at \(t) s, \(id) plays its clip's second \(source), not \(expected)")
                }
            }
            if rows != rows.sorted() || Set(rows).count != rows.count {
                wrong("order", "from \(here), the layers' rows are \(rows)")
            }
            for run in runs where t > run.start + 1.01 * tick && t < run.end - 1.01 * tick && !rows.contains(run.row) {
                wrong("layers", "from \(here), nothing of row \(run.row) shows, which is taken from \(run.start) to \(run.end) s")
            }
        }

        // Every sound where it is, from the right second of the right file, at its level.
        let sounds = heard(project, lib).filter { lib.clips[$0.key] != nil && (lib.sound[$0.key] ?? 0) > 0 }
        /// Where a piece is heard: to its end, or to where its file's sound stops.
        func stop(_ h: Heard) -> Double { min(h.end, h.start + ((lib.sound[h.key] ?? 0) - h.inS) / h.speed) }
        let audio = composition.tracks(withMediaType: .audio)
        for (id, levels) in made.levels {
            if let why = disorder(StorylineComposition.ramps(levels)) { wrong("ramps", "track \(id): \(why)") }
        }
        for h in sounds {
            let end = stop(h)
            guard end - h.start > 6 * tick else { continue }
            let t = (h.start + end) / 2
            let at = CMTime(seconds: t, preferredTimescale: 60_000)
            let expected = h.inS + (t - h.start) * h.speed
            let playing = audio.filter { track in track.segments.contains { !$0.isEmpty && $0.timeMapping.target.containsTime(at) } }
            let wanted = sounds.filter { t > $0.start + 1.01 * tick && t < stop($0) - 1.01 * tick }.count
            if playing.count < wanted || playing.count > sounds.filter({ t >= $0.start - 1.01 * tick && t <= stop($0) + 1.01 * tick }).count {
                wrong("sound", "at \(t) s, \(playing.count) tracks have sound, and \(wanted) pieces of the timeline are heard")
            }
            // The tracks that play it from there (two, where its clip lies twice at one moment).
            let tracks = playing.filter { track in
                track.segments.contains { s in
                    guard !s.isEmpty, s.timeMapping.target.containsTime(at),
                          s.sourceURL?.standardizedFileURL == lib.clips[h.key]?.standardizedFileURL else { return false }
                    let map = s.timeMapping
                    let source = map.source.start.seconds + (t - map.target.start.seconds) * map.source.duration.seconds / map.target.duration.seconds
                    return abs(source - expected) <= 2.5 * tick * max(1, h.speed)
                }
            }
            guard !tracks.isEmpty else {
                wrong("sound", "at \(t) s, \(h.what) (\(h.key) from \(h.start) to \(h.end) s) is not heard from its clip's second \(expected)")
                continue
            }
            let whole = h.end - h.start
            var moments = [h.start + (end - h.start) * 0.25, t, h.start + (end - h.start) * 0.75]
            if h.fadeIn > 8 * tick { moments.append(h.start + h.fadeIn / 2) }
            if h.fadeOut > 8 * tick, h.end - h.fadeOut / 2 < end { moments.append(h.end - h.fadeOut / 2) }
            // Within what two ticks of a fade change it.
            let slope = h.volume / max(min(h.fadeIn > 0 ? h.fadeIn : .infinity, h.fadeOut > 0 ? h.fadeOut : .infinity), tick)
            var off: [String] = []
            for track in tracks {
                let ramps = made.levels[track.trackID].map { levels in levels.contains { !$0.plain } ? StorylineComposition.ramps(levels) : [] } ?? []
                let wrongAt = moments.first { m in
                    let wantedLevel = h.volume * Project.faded(at: m - h.start, length: whole, fadeIn: h.fadeIn, fadeOut: h.fadeOut)
                    return abs(level(ramps, at: m) - wantedLevel) > 0.01 + min(1, 2.5 * tick * slope)
                }
                guard let m = wrongAt else {
                    off = []
                    break
                }
                let wantedLevel = h.volume * Project.faded(at: m - h.start, length: whole, fadeIn: h.fadeIn, fadeOut: h.fadeOut)
                off.append("at \(m) s, \(h.what) plays at \(level(ramps, at: m)), not \(wantedLevel) (fades \(h.fadeIn) and \(h.fadeOut) s of \(whole) s)")
            }
            if let first = off.first { wrong("level", first) }
        }
        guard out.isEmpty else { return out }

        // Drawn: the first frame, the last, and the middle of stretches between.
        if frames > 0, length > 0 {
            let generator = AVAssetImageGenerator(asset: composition)
            generator.videoComposition = made.videoComposition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            var times = [CMTime.zero, max(.zero, duration - CMTime(seconds: project.frame, preferredTimescale: 600))]
            let step = max(1, instructions.count / max(frames - 2, 1))
            for n in stride(from: 0, to: instructions.count, by: step).prefix(max(frames - 2, 0)) {
                let r = instructions[n].timeRange
                times.append(r.start + CMTimeMultiplyByRatio(r.duration, multiplier: 1, divisor: 2))
            }
            for time in times {
                do {
                    _ = try await generator.image(at: time)
                } catch {
                    wrong("frame", "the frame at \(time.seconds) s of \(duration.seconds): \((error as NSError).domain) \((error as NSError).code) \(error.localizedDescription)")
                }
            }
        }
        // Exported, where the frame is one an encoder takes (HEVC refuses a frame of 128 × 72 on this Mac, and the
        // settings' page offers none under 1280 on its long side).
        let frame = made.videoComposition.renderSize
        if export, length > 0, out.isEmpty, min(frame.width, frame.height) >= 144 {
            let url = lib.folder.appendingPathComponent("out-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                try await made.export(to: url, project: project)
                let exported = AVURLAsset(url: url)
                let seconds = try await exported.load(.duration).seconds
                if abs(seconds - length) > 2 * project.frame + 0.05 { wrong("export", "the movie is \(seconds) s long, the timeline \(length) s") }
                guard let track = try await exported.loadTracks(withMediaType: .video).first else {
                    wrong("export", "the movie has no picture")
                    return out
                }
                let size = try await track.load(.naturalSize)
                if size != made.videoComposition.renderSize { wrong("export", "the movie is \(size), the frame \(made.videoComposition.renderSize)") }
                let wantsSound = sounds.contains { stop($0) - $0.start > 6 * tick }
                let hasSound = try await !exported.loadTracks(withMediaType: .audio).isEmpty
                if wantsSound != hasSound { wrong("export", wantsSound ? "the movie has no sound" : "the movie has a sound track and the timeline no sound") }
            } catch {
                wrong("export", "\(error) [\((error as NSError).domain) \((error as NSError).code)]")
            }
        }
        return out
    }
}

/// `project` composes with nothing wrong; what is wrong is recorded, by name.
private func composes(_ project: Project, frames: Int = 4, export: Bool = true, _ what: String,
                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let lib = try await StressLibrary.shared.value
    let problems = await Composed.problems(project, lib, frames: frames, export: export)
    #expect(problems.isEmpty, "\(what):\n  \(problems.map(\.description).joined(separator: "\n  "))", sourceLocation: sourceLocation)
}

// MARK: The mix's ramps

@Suite struct MixRamps {
    typealias Level = StorylineComposition.Level

    /// Stretches of a track one after another, of every length down to a tick, their fades anything up to filling
    /// them and past: the ramps are in order and none is over another. Before 2026-12-18 a fade in and a fade out that
    /// filled a stretch could cross by a tick, and AVFoundation's mix refuses crossing ramps with an exception: the app
    /// stopped, each time the timeline was shown.
    @Test(arguments: 1...40 as ClosedRange<UInt64>)
    func aTracksRampsAreInOrderWhateverItsStretches(seed: UInt64) {
        var r = FuzzRandom(seed: seed)
        var levels: [Level] = []
        var at = Int64(r.pick([0, 0, r.int(0...900)]))
        for _ in 0..<r.int(1...40) {
            let length = Int64(r.pick([1, 2, 3, 5, 20, 150, 600, r.int(1...4000)]))
            let seconds = Double(length) / 600
            let fadeIn = r.pick([0, 0, seconds, seconds / 2, seconds * r.unit(), 1e-9, seconds * 3])
            let fadeOut = r.pick([0, 0, seconds, seconds / 2, seconds - fadeIn, seconds * r.unit(), 1e-9, 0.5 / 600])
            levels.append(Level(at: CMTime(value: at, timescale: 600), length: CMTime(value: length, timescale: 600),
                                volume: r.pick([1, 1, 0.5, 0]), fadeIn: max(0, fadeIn), fadeOut: max(0, fadeOut)))
            at += length + Int64(r.pick([0, 0, 0, 1, r.int(0...300)]))
        }
        let ramps = StorylineComposition.ramps(levels.shuffled(using: &r))
        let why = Composed.disorder(ramps)
        #expect(why == nil, "seed \(seed): \(why ?? "")")
        // And each stretch plays at its level, through its fades, at its middle and its two ends.
        for l in levels where l.length.value >= 6 {
            let start = l.at.seconds, length = l.length.seconds
            for m in [start + length / 2, start + 2.0 / 600, start + length - 2.0 / 600] {
                let wanted = Double(l.volume) * Project.faded(at: m - start, length: length, fadeIn: min(l.fadeIn, length), fadeOut: min(l.fadeOut, length))
                let got = Composed.level(ramps, at: m)
                // Fades that together are longer than their stretch are the timeline's to keep within it, not the mix's.
                guard l.fadeIn + l.fadeOut <= length * (1 + 1e-9) else { continue }
                let shortest = max(min(l.fadeIn > 0 ? l.fadeIn : .infinity, l.fadeOut > 0 ? l.fadeOut : .infinity), 1.0 / 600)
                #expect(abs(got - wanted) <= 0.01 + min(1, 2.5 / 600 * Double(l.volume) / shortest),
                        "seed \(seed): at \(m) s the level is \(got), not \(wanted) (a stretch from \(start) s for \(length) s, fades \(l.fadeIn) and \(l.fadeOut) s)")
            }
        }
        // AVFoundation takes them.
        let composition = AVMutableComposition()
        if let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid), why == nil {
            _ = StorylineComposition.mix(levels, on: track)
        }
    }
}

// MARK: Timelines drawn at random

@Suite(.serialized) struct CompositionStress {
    /// The seeds every run composes; `TONALITE_FUZZ_SEED` runs that one instead (to see a failure again).
    static let seeds: [UInt64] = {
        if let s = ProcessInfo.processInfo.environment["TONALITE_FUZZ_SEED"].flatMap(UInt64.init) { return [s] }
        return Array(1...24)
    }()
    static let steps = ProcessInfo.processInfo.environment["TONALITE_FUZZ_STEPS"].flatMap(Int.init) ?? 120

    /// The changes of `seed`, each applied; the timeline composed every few changes and at the end. A timeline that
    /// composes wrongly is cut down to the fewest changes that still break the same rule, and printed.
    private func run(seed: UInt64, steps: Int, start: [TimelineOp], every: Int) async throws {
        let lib = try await StressLibrary.shared.value
        var r = FuzzRandom(seed: seed)
        var p = TimelineFuzzer.empty()
        var ops: [TimelineOp] = []
        for op in start {
            op.apply(to: &p, world: lib.world)
            ops.append(op)
        }
        for step in 1...steps {
            let op = TimelineGenerator.op(&r, p, world: lib.world)
            op.apply(to: &p, world: lib.world)
            ops.append(op)
            guard step % every == 0 || step == steps else { continue }
            // The last one is drawn, and exported where it is short.
            let last = step == steps
            let problems = await Composed.problems(p, lib, frames: last ? 4 : 0, export: last && p.length <= 6)
            guard let first = problems.first else { continue }
            let frames = first.rule == "frame" ? 4 : 0, export = first.rule == "export"
            let shrunk = await TimelineFuzzer.minimise(ops, seconds: 40) { some in
                var q = TimelineFuzzer.empty()
                for op in some { op.apply(to: &q, world: lib.world) }
                return await Composed.problems(q, lib, frames: frames, export: export).contains { $0.rule == first.rule }
            }
            Issue.record("""
                composition stress, seed \(seed), after \(step) changes\(start.isEmpty ? "" : " from a crowded timeline"): \
                \(problems.map(\.description).joined(separator: "\n  "))
                the fewest changes that still break "\(first.rule)" (\(shrunk.count)):
                  \(shrunk.map(\.swift).joined(separator: ",\n  "))
                again: TONALITE_FUZZ_SEED=\(seed) TONALITE_FUZZ_STEPS=\(steps) dev/test -only-testing:RenderTests/CompositionStress
                """)
            return
        }
    }

    @Test("A timeline drawn at random composes as it reads", arguments: seeds)
    func aTimelineDrawnAtRandomComposesAsItReads(seed: UInt64) async throws {
        try await run(seed: seed, steps: Self.steps, start: [], every: 6)
    }

    @Test("A crowded timeline composes as it reads, whatever is done to it", arguments: seeds.prefix(6))
    func aCrowdedTimelineComposesAsItReads(seed: UInt64) async throws {
        let lib = try await StressLibrary.shared.value
        try await run(seed: seed &+ 1000, steps: Self.steps / 2, start: TimelineGenerator.crowded(world: lib.world), every: 10)
    }

    // MARK: The worst cases, on purpose

    private func timeline(_ fps: Int = 30) -> Project {
        var p = Project(id: "pstress", name: "Stress")
        (p.width, p.height, p.fpsNum, p.fpsDen) = (256, 144, fps, 1)
        return p
    }

    @Test func oneFrame() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        p.add(key: "Videos/a.mov", duration: lib.world.duration("Videos/a.mov")!)
        p.trim(0, inS: 1, outS: 1 + p.frame, clipDuration: 3)
        #expect(abs(p.length - 1.0 / 30) < 1e-9)
        try await composes(p, "a timeline of one frame")
        // And one frame at the fastest rate and the highest speed, which is a third of a tick of the composition.
        var fast = timeline(120)
        fast.add(key: "Videos/a.mov", duration: 3)
        fast.trim(0, inS: 1, outS: 1 + fast.frame, clipDuration: 3)
        fast.setSpeed(0, 16)
        fast.add(key: "Videos/short.mov", duration: lib.world.duration("Videos/short.mov")!)
        try await composes(fast, "a frame at 16× before a clip")
        fast.remove(at: 1)
        try await composes(fast, "a frame at 16× alone")
    }

    @Test func twoHundredClips() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        let keys = ["Videos/a.mov", "Videos/long.mov", "Videos/b.mov", "Takes/run-1/take-01/developed.mov"]
        for i in 0..<200 {
            let key = keys[i % keys.count]
            let d = lib.world.duration(key)!
            p.add(key: key, duration: d)
            // Cuts that fall on no tick of the composition: each rounded by itself, the storyline drifts.
            let from = 0.1 + Double(i % 13) * 0.0717
            p.trim(i, inS: from, outS: from + 0.0419 + Double(i % 7) * 0.0131, clipDuration: d)
        }
        // A picture laid where the last clip begins, and a sound apart under the hundredth.
        p.separateSound(100)
        p.addOverlay(.picture, key: lib.world.pictures[0], outS: 0.5, at: p.starts[199])
        #expect(p.items.count == 200)
        try await composes(p, frames: 8, "two hundred clips")
    }

    @Test func everyLaneTakenOnBothSides() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        p.add(key: "Videos/a.mov", duration: lib.world.duration("Videos/a.mov")!)
        // Clips on every lane at one moment: seventeen over the storyline, sixteen under it.
        for lane in 0...16 { p.addOverlay(.video, key: lane % 2 == 0 ? "Videos/short.mov" : "Videos/b.mov", outS: 0.5, at: 0.5 + Double(lane) * 0.01, lane: lane) }
        for lane in 1...16 { p.addOverlay(.video, key: lane % 2 == 0 ? "Videos/a.mov" : "Videos/long.mov", outS: 0.6, at: 0.4 + Double(lane) * 0.01, lane: -lane) }
        #expect(Set(p.overlays.map(\.lane)) == Set(-16...16))
        for i in p.overlays.indices {
            var t = Project.Transform()
            t.scale = 0.2
            t.x = Double(i % 6) * 0.15 - 0.4
            p.overlays[i].transform = t
        }
        try await composes(p, frames: 5, "clips on all thirty-three lanes at once")
        // The same in pictures and titles, which need no decoder.
        var q = timeline()
        q.addPicture(key: lib.world.pictures[1])
        for lane in 0...16 {
            if lane % 3 == 0 { q.addTitle(.plain, at: 0.5, lane: lane) } else { q.addOverlay(.picture, key: lib.world.pictures[lane % 2], outS: 2, at: 0.5, lane: lane) }
        }
        for lane in 1...16 { q.addOverlay(.picture, key: lib.world.pictures[lane % 2], outS: 2, at: 0.25, lane: -lane) }
        #expect(Set(q.overlays.map(\.lane)) == Set(-16...16))
        try await composes(q, frames: 5, "pictures and titles on all thirty-three lanes at once")
    }

    /// The movie ends with its last frame, whatever its sound came to (`StorylineComposition.lastFrameEnds`).
    @Test func aMovieEndsWithItsLastFrame() {
        func ends(_ seconds: Double, _ fps: Int32 = 30, over den: Int64 = 1) -> Double {
            StorylineComposition.lastFrameEnds(CMTime(seconds: seconds, preferredTimescale: 600), frame: CMTime(value: den, timescale: fps)).seconds
        }
        #expect(abs(ends(16.385) - 16.4) < 1e-9 && ends(12) == 12 && abs(ends(0.005) - 1.0 / 30) < 1e-9)
        // A tick past the last frame's end is no frame more.
        #expect(ends(12 + 0.0001) == 12)
        #expect(abs(ends(10.01, 24000, over: 1001) - 10.01) < 1e-6)
    }

    @Test func fourTimesThenAQuarter() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        p.add(key: "Videos/a.mov", duration: lib.world.duration("Videos/a.mov")!)
        p.setSpeed(0, 4)
        p.add(key: "Videos/b.mov", duration: lib.world.duration("Videos/b.mov")!)
        p.trim(1, inS: 0.3349, outS: 1.2, clipDuration: lib.world.duration("Videos/b.mov")!)
        p.setSpeed(1, 0.25)
        p.add(key: "Videos/a.mov", duration: 3)
        p.setSpeed(2, 0.25)
        p.separateSound(2)
        p.add(key: "Videos/short.mov", duration: lib.world.duration("Videos/short.mov")!)
        p.setSpeed(3, 4)
        // Over them, a clip at each speed too.
        let fast = p.addOverlay(.video, key: "Videos/long.mov", inS: 2, outS: 10, at: 0.2)
        p.setOverlaySpeed(fast, 4)
        let slow = p.addOverlay(.video, key: "Videos/a.mov", inS: 1, outS: 1.5, at: 3, lane: 1)
        p.setOverlaySpeed(slow, 0.25)
        try await composes(p, frames: 6, export: p.length <= 30, "4× then ¼×")
    }

    @Test func fadesThatCoverTheirWholePiece() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        // The clip that stopped the app: cut at no tick, slowed to a quarter, faded in and out over all of it.
        p.add(key: "Videos/a.mov", duration: lib.world.duration("Videos/a.mov")!)
        p.trim(0, inS: 0, outS: 0.9999, clipDuration: 3)
        p.setSpeed(0, 0.25)
        p.setFades(0, in: 2, out: 2)
        #expect(abs(p.items[0].fadeIn + p.items[0].fadeOut - p.items[0].duration) < 1e-9)
        // One all fade in, one all fade out, a picture all fade.
        p.add(key: "Videos/long.mov", duration: lib.world.duration("Videos/long.mov")!)
        p.trim(1, inS: 3.3333, outS: 4.1, clipDuration: 20)
        p.setFades(1, in: 30)
        p.add(key: "Videos/a.mov", duration: 3)
        p.trim(2, inS: 0.7001, outS: 1.9, clipDuration: 3)
        p.setSpeed(2, 1.5)
        p.setFades(2, out: 30)
        p.addPicture(key: lib.world.pictures[0], seconds: 0.7777)
        p.setFades(3, in: 0.5, out: 0.5)
        // A sound apart, a clip on a lane, a picture and a title the same.
        p.separateSound(1)
        p.setSoundFades(0, in: 10, out: 10)
        let clip = p.addOverlay(.video, key: "Videos/a.mov", inS: 0.1111, outS: 2.2222, at: 0.3333)
        p.setOverlaySpeed(clip, 4)
        p.setOverlayFades(clip, in: 5, out: 5)
        let picture = p.addOverlay(.picture, key: lib.world.pictures[1], outS: 1.0001, at: 1.7, lane: 1)
        p.setOverlayFades(picture, in: 2, out: 2)
        let title = p.addTitle(.plain, at: 0.9, lane: 2)
        p.setOverlayFades(title, in: 9, out: 9)
        try await composes(p, frames: 8, "fades that cover their whole piece")
    }

    @Test func anOverlayPastTheStorylinesEnd() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        p.add(key: "Videos/short.mov", duration: lib.world.duration("Videos/short.mov")!)
        p.addOverlay(.picture, key: lib.world.pictures[0], outS: 1.2, at: 1.1)
        p.addOverlay(.video, key: "Videos/a.mov", inS: 0.5, outS: 2, at: 2.6, lane: -1)
        p.addTitle(.plain, at: 3.9, lane: 1)
        // And a sound apart after everything.
        p.add(key: "Videos/a.mov", duration: 3, at: 0)
        p.trim(0, outS: 0.5, clipDuration: 3)
        p.separateSound(0)
        p.moveSound(0, to: 9.25)
        try await composes(p, frames: 6, export: p.length <= 30, "an overlay past the storyline's end")
    }

    /// A movie's sound may go on after its picture, and the clip is as long as its sound: used whole, it ended on
    /// black frames, the composition having nothing to show there. Its last frame holds.
    @Test func aClipWhoseSoundOutlastsItsPictureHoldsItsLastFrame() async throws {
        let lib = try await StressLibrary.shared.value
        let key = "Videos/short.mov"
        let (filmed, whole) = (try #require(lib.picture[key]), try #require(lib.world.duration(key)))
        #expect(whole - filmed > 0.15, "the test's clip is \(whole) s long and has \(filmed) s of picture")
        var p = timeline()
        p.add(key: key, duration: whole)
        p.add(key: "Videos/a.mov", duration: 3)
        p.addOverlay(.video, key: key, outS: whole, at: 4)
        try await composes(p, frames: 6, "a clip whose sound outlasts its picture")
        let made = try await StorylineComposition.make(p, clips: lib.clips, pictures: lib.pictures)
        let generator = AVAssetImageGenerator(asset: made.composition)
        generator.videoComposition = made.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        func brightness(_ seconds: Double) async throws -> Double {
            let image = CIImage(cgImage: try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
            let average = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)])!
            var px = [UInt8](repeating: 0, count: 4)
            CIContext().render(average.outputImage!, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBA8, colorSpace: nil)
            return Double(px[0]) + Double(px[1]) + Double(px[2])
        }
        let during = try await brightness(filmed - 0.1)
        let after = try await brightness((filmed + whole) / 2)
        let overlaid = try await brightness(4 + (filmed + whole) / 2)
        #expect(during > 30, "the test's clip is not black: \(during)")
        #expect(after > 30, "after its picture's end the clip shows \(after), where its picture showed \(during)")
        #expect(overlaid > 30, "after its picture's end the clip on a lane shows \(overlaid)")
    }

    @Test func picturesOnly() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        p.addPicture(key: lib.world.pictures[0], seconds: 0.4)
        p.addPicture(key: lib.world.pictures[1], seconds: 1.0 / 30)
        p.addPicture(key: lib.world.pictures[0], seconds: 0.7)
        p.setFades(2, in: 0.2, out: 0.2)
        p.addOverlay(.picture, key: lib.world.pictures[1], outS: 0.5, at: 0.2, lane: -1)
        p.addOverlay(.picture, key: lib.world.pictures[1], outS: 0.5, at: 0.9, lane: 0)
        try await composes(p, "pictures only")
        var lanes = timeline()
        lanes.addOverlay(.picture, key: lib.world.pictures[0], outS: 0.5, at: 0.3)
        try await composes(lanes, "one picture on a lane and no storyline")
    }

    @Test func titlesOnly() async throws {
        var p = timeline()
        p.addTitle(.plain, at: 0)
        let second = p.addTitle(Project.Title.Style.allCases.last ?? .plain, at: 0.5, lane: 1)
        p.setOverlayFades(second, in: 0.3, out: 0.3)
        p.addTitle(.plain, at: 5.01, lane: -1)
        try await composes(p, export: p.length <= 30, "titles only")
    }

    @Test func aSoundApartWhoseClipWasRemoved() async throws {
        let lib = try await StressLibrary.shared.value
        var p = timeline()
        p.add(key: "Videos/a.mov", duration: lib.world.duration("Videos/a.mov")!)
        p.add(key: "Videos/short.mov", duration: lib.world.duration("Videos/short.mov")!)
        p.separateSound(0)
        p.setSoundFades(0, in: 0.5, out: 1)
        p.remove(at: 0)
        #expect(p.sounds.count == 1 && p.items.count == 1)
        try await composes(p, "a sound apart whose clip was removed")
        // And nothing but the sound.
        p.remove(at: 0)
        #expect(p.items.isEmpty && p.sounds.count == 1)
        try await composes(p, "a sound apart and nothing else")
        // A cut clip's two sounds, one half removed.
        var q = timeline()
        q.add(key: "Videos/long.mov", duration: lib.world.duration("Videos/long.mov")!)
        q.trim(0, inS: 2, outS: 4.5, clipDuration: 20)
        q.setFades(0, in: 0.5, out: 0.5)
        q.separateSound(0)
        q.split(at: 1.21, fade: .both)
        q.remove(at: 0)
        #expect(q.sounds.count == 2)
        try await composes(q, "a cut clip's two sounds, the first half removed")
    }
}

// MARK: Memory

/// The process's memory as the system counts it against the app (what an iPhone stops an app over), in megabytes.
private func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : -1
}

/// The memory check (docs/TESTING.md): run alone, with `TONALITE_MEMORY=1` (dev/regress does), since the process's
/// memory is every test's. A Mac's numbers: they say whether memory is given back, not how much an iPhone has.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TONALITE_MEMORY"] == "1"))
struct CompositionMemory {
    /// A crowded timeline composed, a frame of it drawn, and let go, over and over: after the first rounds have
    /// filled what is kept for good (the pictures read, the grader's textures, AVFoundation's own), the process is no
    /// larger for a hundred rounds more.
    @Test func compositionsBuiltAndTornDownGiveTheirMemoryBack() async throws {
        let lib = try await StressLibrary.shared.value
        var p = TimelineFuzzer.empty()
        for op in TimelineGenerator.crowded(world: lib.world) { op.apply(to: &p, world: lib.world) }
        (p.width, p.height) = (256, 144)
        func round(_ n: Int) async throws {
            let made = try await StorylineComposition.make(p, clips: lib.clips, edits: lib.edits, pictures: lib.pictures)
            let generator = AVAssetImageGenerator(asset: made.composition)
            generator.videoComposition = made.videoComposition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            _ = try await generator.image(at: CMTime(seconds: 0.5 + Double(n % 20) * 0.31, preferredTimescale: 600))
        }
        for n in 0..<20 { try await round(n) }
        let before = footprint()
        var most = before
        let rounds = 100
        for n in 0..<rounds {
            try await round(n)
            most = max(most, footprint())
        }
        // What was let go comes back a moment later.
        try await Task.sleep(for: .seconds(2))
        let after = footprint()
        print(String(format: "composition memory: %.0f MB after 20 rounds, %.0f MB after %d more (%.0f MB at most): %+.2f MB a round",
                     before, after, rounds, most, (after - before) / Double(rounds)))
        #expect(after - before < 0.3 * Double(rounds), "the process grew from \(before) to \(after) MB over \(rounds) compositions built and let go")
    }

    /// The grader keeps a pair of textures a layer from frame to frame (`FrameGrader.textures`). Eight graded layers
    /// at once, then one for a while: the seven no longer shown give theirs back. Before 2026-12-18 they were kept as
    /// long as the app ran: a stretch of the timeline with many graded layers, once played, was paid for until the
    /// app was closed.
    @Test func aLayerNoLongerShownGivesItsTexturesBack() throws {
        let gpu = try GPU()
        let grader = try FrameGrader(gpu: gpu)
        var recipe = EditRecipe()
        recipe.exposure = 0.5
        let (w, h) = (1024, 576)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                            [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        let buffer = try #require(pb)
        let grey = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        func frame(_ layers: Int) throws {
            try grader.compose((0..<layers).map { _ in FrameGrader.Piece(image: grey, recipe: recipe, transform: nil) }, into: buffer)
        }
        func allocated() -> Double { Double(gpu.device.currentAllocatedSize) / 1e6 }
        for _ in 0..<5 { try frame(1) }
        let one = allocated()
        for _ in 0..<5 { try frame(8) }
        let eight = allocated()
        for _ in 0..<90 { try frame(1) }
        let oneAgain = allocated()
        print(String(format: "grader memory: %.0f MB of textures with one layer, %.0f MB with eight, %.0f MB with one again", one, eight, oneAgain))
        // A pair is two textures of 16-bit RGBA: seven pairs here are 66 MB.
        #expect(eight - one > 50, "eight layers took \(eight - one) MB more than one: the test no longer measures the layers' textures")
        #expect(oneAgain - one < 15, "with one layer again the grader still holds \(oneAgain - one) MB more than with one layer before")
    }

    /// A graded timeline of three layers exported: the process is no larger at the export's end than a quarter of
    /// the way in (a frame's textures made anew each frame grew the app by 170 MB a frame until it was stopped,
    /// 2026-12-15).
    @Test func anExportOfAGradedLayeredTimelineHoldsItsMemory() async throws {
        let lib = try await StressLibrary.shared.value
        var p = Project(id: "pmemory", name: "Memory")
        (p.width, p.height, p.fpsNum, p.fpsDen) = (1280, 720, 30, 1)
        p.add(key: "Videos/long.mov", duration: lib.world.duration("Videos/long.mov")!)
        p.trim(0, outS: 12, clipDuration: 20)
        p.addOverlay(.video, key: "Takes/run-1/take-01/developed.mov", outS: 12, at: 0)
        p.addOverlay(.video, key: "Videos/a.mov", outS: 3, at: 1, lane: 1)
        p.addOverlay(.video, key: "Videos/a.mov", outS: 3, at: 5, lane: 1)
        p.addOverlay(.picture, key: lib.world.pictures[0], outS: 6, at: 3, lane: 2)
        for i in p.overlays.indices {
            var t = Project.Transform()
            t.scale = 0.5
            t.x = Double(i) * 0.2 - 0.3
            p.overlays[i].transform = t
        }
        var graded = ClipEdit()
        var recipe = EditRecipe()
        recipe.exposure = 0.3
        recipe.contrast = 20
        graded.grade = recipe
        let edits = Dictionary(uniqueKeysWithValues: lib.clips.keys.map { ($0, graded) })
        let made = try await StorylineComposition.make(p, clips: lib.clips, edits: edits, pictures: lib.pictures)
        let samples = Samples()
        let url = lib.folder.appendingPathComponent("memory-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await made.export(to: url, project: p) { done in samples.add(done, footprint()) }
        let all = samples.all
        let early = all.filter { $0.0 >= 0.2 && $0.0 < 0.35 }.map(\.1).max() ?? 0
        let late = all.filter { $0.0 >= 0.85 }.map(\.1).max() ?? 0
        print(String(format: "export memory: %.0f MB a quarter of the way in, %.0f MB at the end, over %d frames", early, late, all.count))
        #expect(all.count > 200, "the export told its progress \(all.count) times")
        #expect(early > 0 && late - early < 60, "the process grew from \(early) to \(late) MB between the export's first quarter and its end")
    }

    /// The memory at each step of an export's progress.
    final class Samples: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [(Double, Double)] = []
        func add(_ done: Double, _ megabytes: Double) { lock.withLock { samples.append((done, megabytes)) } }
        var all: [(Double, Double)] { lock.withLock { samples } }
    }
}
#endif
