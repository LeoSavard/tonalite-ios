// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A project's storyline as AVFoundation plays and exports it: the clips cut by their in and out points, one after
// another, each frame through the grading pass (VideoGrade.swift) with its clip's recipe and fitted into the
// project's frame at the project's rate, as the web's export conforms each clip (tonality-nle crates/nle/src/project.rs,
// `segment_args`: the rate by timestamps, the frame fitted, HLG out). The sound follows its picture; a clip without
// sound is silence. Each clip's own edit (Cut's `ClipEdit`, made in the clip editor) applies wherever it is used: its
// grade, its sound's level, its steadying; each piece's own level is added to its clip's (Cut's Gain.swift, S-27).

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import Cut
import VideoToolbox

public struct StorylineComposition {
    public let composition: AVMutableComposition
    public let videoComposition: AVVideoComposition
    /// Each clip's sound at its level; nil where every clip is as recorded.
    public let audioMix: AVMutableAudioMix?
    /// Each sound track's stretches and their levels, as the mix was made from them (for the tests).
    var levels: [CMPersistentTrackID: [Level]] = [:]

    public enum Failure: Error, CustomStringConvertible {
        case noClip(String)
        case noPicture(String)
        case empty
        case write(String)

        public var description: String {
            switch self {
            case .noClip(let k): "the clip \(k) is not on this phone"
            case .noPicture(let k): "the clip \(k) has no picture"
            case .empty: "the storyline is empty"
            case .write(let why): why
            }
        }
    }

    /// The storyline of `project`, its clips found by key in `clips` and edited as `edits` says; `scale` shrinks the
    /// frame (for the screen). `turns`: quarter turns clockwise for a clip whose file doesn't say them itself (your
    /// server's proxy of a clip, stored on its side, and the turn its edit there gives it), on top of the file's own.
    /// `gaps`: a clip not in `clips` (a shared timeline's, not on this device) is black and silent for its length, for a
    /// preview; otherwise (an export) it is a failure naming it. `live`: the viewer's transforms being dragged, read in
    /// place of the items' own.
    public static func make(_ project: Project, clips: [String: URL], edits: [String: ClipEdit] = [:],
                            turns: [String: Int] = [:], scale: Double = 1, gaps: Bool = false,
                            live: LiveTransforms? = nil, pictures: [String: URL] = [:]) async throws -> StorylineComposition {
        guard !project.items.isEmpty || !project.overlays.isEmpty || !project.sounds.isEmpty else { throw Failure.empty }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.empty }
        // The storyline's stretches, each its clip's layer (none where a clip this device hasn't got plays black).
        var story: [(range: CMTimeRange, layer: Layer?)] = []
        var cursor = CMTime.zero
        var sounded = false
        var levels: [Level] = []
        // One asset a file for the whole composition: a composition refuses a track of a second asset of a file it
        // already takes from (-12780), which a clip's sound apart would be.
        var assets: [URL: AVURLAsset] = [:]
        func asset(_ url: URL) -> AVURLAsset {
            if let a = assets[url] { return a }
            let a = AVURLAsset(url: url)
            assets[url] = a
            return a
        }
        // Each piece from the tick nearest where the timeline has it to the tick nearest its end, so the storyline's
        // clips stay where the timeline says however many there are (each one's in and out cut down to the tick
        // before, and the clips laid end to end, the stress test's two hundred clips ended an eighth of a second
        // early: black to the timeline's end, and overlays and sounds off the cuts they were laid on; 2026-12-18).
        var startS = 0.0
        for item in project.items {
            let endS = startS + item.duration
            defer { startS = endS }
            let length = Self.ticks(endS) - cursor
            // Shorter than a tick, and none of its own (a frame at 120 a second, sixteen times faster): nothing to lay.
            guard length > .zero else { continue }
            let range = CMTimeRange(start: cursor, duration: length)
            defer { cursor = range.end }
            // A picture in the storyline: a stretch of no film, its layer the still.
            if item.kind != .video {
                let layer = pictures[item.key].map {
                    Layer(picture: $0, start: cursor, item: item.id, placement: item.transform, live: live,
                          fadeIn: item.fadeIn, fadeOut: item.fadeOut, end: range.end)
                }
                guard layer != nil || gaps else { throw Failure.noClip(item.key) }
                story.append((range, layer))
                continue
            }
            let edit = edits[item.key] ?? ClipEdit()
            guard let url = clips[item.key] else {
                guard gaps else { throw Failure.noClip(item.key) }
                story.append((range, nil))
                continue
            }
            let asset = asset(url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture(item.key) }
            // At its speed: the cut stretched or squeezed into its length on the timeline (the owner, 2026-12-17).
            try await Self.lay(source, from: item.inS, speed: item.speed, on: video, at: cursor, length: length)
            // A sound separated plays from the lanes below (`Project.sounds`); its picture here is silent.
            if !item.soundApart, let sound = try await asset.loadTracks(withMediaType: .audio).first,
               try await Self.lay(sound, from: item.inS, speed: item.speed, on: audio, at: cursor, length: length) {
                sounded = true
                levels.append(Level(at: cursor, length: length, volume: edit.volume(with: item.level), fadeIn: item.fadeIn, fadeOut: item.fadeOut,
                                    piece: item.id))
            }
            var turn = try await source.load(.preferredTransform)
            if let quarters = turns[item.key], quarters % 4 != 0 {
                turn = Self.turned(turn, of: try await source.load(.naturalSize), clockwise: quarters)
            }
            let sdr = try await Self.isSDR(source)
            // The piece's own grade; its clip's where it has none (Cut's Grade.swift).
            story.append((range,
                          Layer(track: video.trackID, recipe: Grade.drawn(piece: item.grade, clip: edit.grade), transform: turn, steady: edit.steady, framing: edit.framing,
                                start: cursor, clipStart: item.inS, item: item.id, placement: item.transform, live: live,
                                speed: item.speed, fadeIn: item.fadeIn, fadeOut: item.fadeOut, end: range.end, sdr: sdr)))
        }
        // No clip with sound: no sound track, rather than one of silence alone (which an export refuses).
        if !sounded { composition.removeTrack(audio) }
        var inputs: [AVMutableAudioMixInputParameters] = []
        var trackLevelsByID: [CMPersistentTrackID: [Level]] = [:]
        if sounded {
            trackLevelsByID[audio.trackID] = levels
            if let parameters = Self.mix(levels, on: audio) { inputs.append(parameters) }
        }
        // The sounds apart, a track a lane, each at its clip's level, whole (the timeline runs to the last of them).
        let lanes = project.soundLanes
        // The timeline runs from its first frame to its last, whatever holds it (the owner, 2026-12-17: a picture after
        // the storyline's end was cut away, and the timeline was the storyline's length): past the storyline, black.
        // A composition is as long as its tracks' media, an empty stretch at the end not counted: a black filler,
        // stretched over what is past the storyline on a track of its own that no layer draws, holds it open.
        // A tick at least: a timeline of a clip shorter than one (a frame at 120 a second, sixteen times faster) is
        // still something to play.
        let end = max(cursor, Self.ticks(project.length), Self.tick)
        if end > .zero, let filler = try await asset(Filler.file()).loadTracks(withMediaType: .video).first,
           let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let one = Self.ticks(1)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: one), of: filler, at: .zero)
            track.scaleTimeRange(CMTimeRange(start: .zero, duration: one), toDuration: end)
        }
        for lane in Set(lanes).sorted() {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            var placed = false
            var trackLevels: [Level] = []
            // In the order they start, each after the one before.
            let order = project.sounds.indices.filter { lanes[$0] == lane }.sorted { project.sounds[$0].atS < project.sounds[$1].atS }
            for i in order {
                let sound = project.sounds[i]
                guard let url = clips[sound.key],
                      let source = try await asset(url).loadTracks(withMediaType: .audio).first else { continue }
                // From the tick nearest its start to the tick nearest its end, as the storyline's clips are.
                let at = Self.ticks(sound.atS)
                let length = min(Self.ticks(sound.endS), end) - at
                guard length > .zero else { continue }
                guard try await Self.lay(source, from: sound.inS, speed: sound.speed, on: track, at: at, length: length) else { continue }
                trackLevels.append(Level(at: at, length: length, volume: (edits[sound.key] ?? ClipEdit()).volume(with: sound.level),
                                         fadeIn: sound.fadeIn, fadeOut: sound.fadeOut, piece: sound.id))
                placed = true
            }
            guard placed else {
                composition.removeTrack(track)
                continue
            }
            sounded = true
            trackLevelsByID[track.trackID] = trackLevels
            if let parameters = Self.mix(trackLevels, on: track) { inputs.append(parameters) }
        }
        // The overlays, a video track and a sound track a lane, each whole, past the storyline's end too.
        var over: [(range: CMTimeRange, lane: Int, layer: Layer)] = []
        var laneVideo: [Int: AVMutableCompositionTrack] = [:]
        var laneSound: [Int: (track: AVMutableCompositionTrack, levels: [Level])] = [:]
        for o in project.overlays.sorted(by: { ($0.lane, $0.atS) < ($1.lane, $1.atS) }) {
            let at = Self.ticks(o.atS)
            let length = min(Self.ticks(o.endS), end) - at
            guard length > .zero else { continue }
            let range = CMTimeRange(start: at, duration: length)
            switch o.kind {
            case .title:
                over.append((range, o.lane, Layer(title: o.title ?? Project.Title.preset(.plain).title, start: at, item: o.id,
                                                  placement: o.transform, live: live, opacity: o.opacity,
                                                  fadeIn: o.fadeIn, fadeOut: o.fadeOut, end: at + length)))
            case .picture:
                guard let url = pictures[o.key] else {
                    if gaps { continue } else { throw Failure.noClip(o.key) }
                }
                over.append((range, o.lane, Layer(picture: url, start: at, item: o.id, placement: o.transform, live: live,
                                                  opacity: o.opacity, fadeIn: o.fadeIn, fadeOut: o.fadeOut, end: at + length)))
            case .video:
                guard let url = clips[o.key] else {
                    if gaps { continue } else { throw Failure.noClip(o.key) }
                }
                let asset = asset(url)
                guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture(o.key) }
                if laneVideo[o.lane] == nil {
                    laneVideo[o.lane] = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                guard let track = laneVideo[o.lane] else { continue }
                // At its speed: the clip's seconds that fill its length, stretched or squeezed into it.
                try await Self.lay(source, from: o.inS, speed: o.speed, on: track, at: at, length: length)
                let edit = edits[o.key] ?? ClipEdit()
                var turn = try await source.load(.preferredTransform)
                if let quarters = turns[o.key], quarters % 4 != 0 {
                    turn = Self.turned(turn, of: try await source.load(.naturalSize), clockwise: quarters)
                }
                over.append((range, o.lane, Layer(track: track.trackID, recipe: Grade.drawn(piece: o.grade, clip: edit.grade), transform: turn, steady: edit.steady, framing: edit.framing,
                                                  start: at, clipStart: o.inS, item: o.id, placement: o.transform, live: live,
                                                  opacity: o.opacity, speed: o.speed, fadeIn: o.fadeIn, fadeOut: o.fadeOut,
                                                  end: at + length, sdr: try await Self.isSDR(source))))
                // Its sound, at its clip's level, unless it plays apart (from the sounds' rows).
                if !o.soundApart, let sound = try await asset.loadTracks(withMediaType: .audio).first {
                    if laneSound[o.lane] == nil,
                       let t = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                        laneSound[o.lane] = (t, [])
                    }
                    if var lane = laneSound[o.lane],
                       try await Self.lay(sound, from: o.inS, speed: o.speed, on: lane.track, at: at, length: length) {
                        lane.levels.append(Level(at: at, length: length, volume: edit.volume(with: o.level), fadeIn: o.fadeIn, fadeOut: o.fadeOut,
                                                 piece: o.id))
                        laneSound[o.lane] = lane
                        sounded = true
                    }
                }
            }
        }
        for (_, lane) in laneSound {
            trackLevelsByID[lane.track.trackID] = lane.levels
            if let parameters = Self.mix(lane.levels, on: lane.track) { inputs.append(parameters) }
        }
        // A stretch between each start and end of a clip or overlay: the storyline's layer under the overlays', lane
        // by lane.
        var cuts = Set<CMTime>([.zero, end])
        for s in story { cuts.insert(s.range.start); cuts.insert(s.range.end) }
        for o in over { cuts.insert(o.range.start); cuts.insert(o.range.end) }
        let times = cuts.filter { $0 <= end }.sorted()
        var instructions: [GradeInstruction] = []
        for (from, to) in zip(times, times.dropFirst()) where to > from {
            // The lanes under the storyline beneath it, the farthest first; the storyline; the lanes over it.
            let here = over.filter { $0.range.start <= from && from < $0.range.end }.sorted { $0.lane < $1.lane }
            var layers = here.filter { $0.lane < 0 }.map(\.layer)
            if let s = story.first(where: { $0.range.start <= from && from < $0.range.end }), let layer = s.layer { layers.append(layer) }
            layers += here.filter { $0.lane >= 0 }.map(\.layer)
            instructions.append(GradeInstruction(timeRange: CMTimeRange(start: from, end: to), layers: layers,
                                                 colour: project.encoding.colour, fill: project.encoding.fill,
                                                 sdrAsOnSDR: project.encoding.sdrAsOnSDR))
        }
        var mix: AVMutableAudioMix?
        if !inputs.isEmpty {
            mix = AVMutableAudioMix()
            mix?.inputParameters = inputs
        }
        var vc = AVVideoComposition.Configuration()
        vc.customVideoCompositorClass = GradeCompositor.self
        vc.instructions = instructions
        vc.frameDuration = CMTime(value: CMTimeValue(project.fpsDen), timescale: CMTimeScale(project.fpsNum))
        let w = max(16, Int((Double(project.width) * scale / 2).rounded()) * 2)
        let h = max(16, Int((Double(project.height) * scale / 2).rounded()) * 2)
        vc.renderSize = CGSize(width: w, height: h)
        // The project's colour (HLG unless the timeline's settings say otherwise), which the export's file is tagged
        // with. A source in another colour reaches the compositor already converted by AVFoundation: an SDR clip's
        // mid-grey comes out darker in an HLG storyline (about its level to the power 1.2), its white where it was.
        // How SDR sits in an HLG storyline is the owner's call (docs/VIDEO-EDITOR.md); the phone's own clips are HLG
        // and pass unconverted.
        let colour = Self.colourProperties(project.encoding.colour)
        vc.colorPrimaries = colour[AVVideoColorPrimariesKey]
        vc.colorTransferFunction = colour[AVVideoTransferFunctionKey]
        vc.colorYCbCrMatrix = colour[AVVideoYCbCrMatrixKey]
        return StorylineComposition(composition: composition, videoComposition: AVVideoComposition(configuration: vc),
                                    audioMix: mix, levels: trackLevelsByID)
    }

    /// A track tagged SDR (BT.709, sRGB, or no transfer at all), not HLG or PQ.
    static func isSDR(_ track: AVAssetTrack) async throws -> Bool {
        guard let description = try await track.load(.formatDescriptions).first,
              let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        else { return true }
        return transfer != (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            && transfer != (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    /// A stretch of a sound track: from `at` for `length`, at `volume`, coming in and going out over its fades.
    struct Level {
        let at: CMTime
        let length: CMTime
        var volume: Float
        var fadeIn = 0.0
        var fadeOut = 0.0
        /// The storyline item, sound apart or lane clip it is the sound of (its `id`): what the Level slider, dragged,
        /// sets the gain of (`audioMix(heard:)`).
        var piece: String?
        var plain: Bool { volume == 1 && fadeIn == 0 && fadeOut == 0 }
    }

    /// The composition's clock: 600 ticks a second.
    static let timescale: CMTimeScale = 600
    static let tick = CMTime(value: 1, timescale: timescale)

    /// The tick nearest `seconds` (`CMTime(seconds:preferredTimescale:)` cuts down to the tick before).
    static func ticks(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((max(seconds, 0) * Double(timescale)).rounded()), timescale: timescale)
    }

    /// `time` times `factor`, in ticks.
    private static func scaled(_ time: CMTime, by factor: Double) -> CMTime { ticks(time.seconds * factor) }

    /// A clip's picture or sound (`source`) from its second `inS`, at `speed`, laid on `track` from `at` for `length`
    /// (both in ticks; the track is silent or empty up to `at`). No further than the file has it: a movie's sound may
    /// stop before its picture or go on after it, and the clip is as long as the longer. Where the sound stops first,
    /// the rest of the stretch is silent; where the picture does, its last frame holds to the stretch's end (it was
    /// black: a whole clip whose sound outlasted its picture ended on black frames). Whether anything was laid.
    @discardableResult
    static func lay(_ source: AVAssetTrack, from inS: Double, speed: Double, on track: AVMutableCompositionTrack,
                    at: CMTime, length: CMTime) async throws -> Bool {
        var (at, length, from) = (at, length, ticks(inS))
        let trackEnd = track.timeRange.end.isValid ? track.timeRange.end : .zero
        if at < trackEnd {
            // Something is there already (two pieces a tick over one another): from where it ends. Laid at `at`, this
            // one would go inside the other and push its end later.
            let over = trackEnd - at
            guard over < length else { return false }
            (at, length, from) = (trackEnd, length - over, from + scaled(over, by: speed))
        } else if at > trackEnd {
            track.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: at))
        }
        // The clip's seconds that fill the stretch at its speed; a tick past the file's end from rounding is taken
        // from a tick earlier.
        let wanted = max(scaled(length, by: speed), tick)
        // What the file has, in whole ticks inside it (a sound's own clock is its samples').
        let all = try await source.load(.timeRange)
        let have = CMTimeRange(start: CMTimeConvertScale(all.start, timescale: timescale, method: .roundTowardPositiveInfinity),
                               end: CMTimeConvertScale(all.end, timescale: timescale, method: .roundTowardNegativeInfinity))
        let past = from + wanted - have.end
        if past > .zero, past <= CMTimeMultiply(tick, multiplier: 2) { from = from - past }
        from = max(from, have.start)
        let cut = max(min(wanted, have.end - from), .zero)
        // What the file has fills its share of the stretch, at the speed.
        var part = CMTime.zero
        if cut > .zero {
            part = cut == wanted ? length : min(max(scaled(cut, by: 1 / speed), tick), length)
            try track.insertTimeRange(CMTimeRange(start: from, duration: cut), of: source, at: at)
            if cut != part { track.scaleTimeRange(CMTimeRange(start: at, duration: cut), toDuration: part) }
        }
        guard part < length else { return true }
        let rest = CMTimeRange(start: at + part, duration: length - part)
        // A picture's last frame, stretched over the rest.
        var frame = CMTime.invalid
        if source.mediaType == .video, from + cut >= have.end, have.duration > .zero {
            frame = CMTimeConvertScale(try await source.load(.minFrameDuration), timescale: timescale, method: .roundTowardPositiveInfinity)
        }
        if frame.isValid, frame > .zero {
            frame = min(frame, have.duration)
            try track.insertTimeRange(CMTimeRange(start: have.end - frame, duration: frame), of: source, at: rest.start)
            if frame != rest.duration { track.scaleTimeRange(CMTimeRange(start: rest.start, duration: frame), toDuration: rest.duration) }
        } else {
            track.insertEmptyTimeRange(rest)
        }
        return cut > .zero
    }

    /// A change of a track's level: held at `to` from the start of `range` (a range of no length, `from` the same),
    /// or going from `from` to `to` over it.
    struct Ramp: Equatable {
        let range: CMTimeRange
        let from: Float
        let to: Float
    }

    /// A track's levels as the mix sets them, in order: each stretch's volume from its start, ramped up from silence
    /// over its fade in and down to it over its fade out (the owner, 2026-12-17). In whole ticks, the fade out in what
    /// the fade in leaves of the stretch, and no stretch before the one before it ends: the mix refuses a ramp over
    /// another with an exception (a clip at a quarter of its speed whose fades filled it stopped the app each time
    /// its timeline was shown, the two crossing by a tick; 2026-12-18). A fade shorter than a tick is none.
    static func ramps(_ levels: [Level]) -> [Ramp] {
        var out: [Ramp] = []
        var free = CMTime.zero
        for l in levels.sorted(by: { $0.at < $1.at }) {
            let start = max(l.at, free), end = l.at + l.length
            guard end > start else { continue }
            let length = end - start
            let fadeIn = min(ticks(l.fadeIn), length)
            let fadeOut = min(ticks(l.fadeOut), length - fadeIn)
            if fadeIn > .zero {
                out.append(Ramp(range: CMTimeRange(start: start, duration: fadeIn), from: 0, to: l.volume))
            } else {
                out.append(Ramp(range: CMTimeRange(start: start, duration: .zero), from: l.volume, to: l.volume))
            }
            if fadeOut > .zero {
                out.append(Ramp(range: CMTimeRange(start: end - fadeOut, duration: fadeOut), from: l.volume, to: 0))
            }
            free = end
        }
        return out
    }

    /// The mix's parameters for a track's levels; none where every stretch plays as it is.
    static func mix(_ levels: [Level], on track: AVMutableCompositionTrack) -> AVMutableAudioMixInputParameters? {
        mix(levels, track: track.trackID)
    }

    /// The same for the track `id`.
    static func mix(_ levels: [Level], track id: CMPersistentTrackID) -> AVMutableAudioMixInputParameters? {
        guard levels.contains(where: { !$0.plain }) else { return nil }
        let parameters = AVMutableAudioMixInputParameters()
        parameters.trackID = id
        for r in ramps(levels) {
            if r.from == r.to, r.range.duration == .zero {
                parameters.setVolume(r.to, at: r.range.start)
            } else {
                parameters.setVolumeRamp(fromStartVolume: r.from, toEndVolume: r.to, timeRange: r.range)
            }
        }
        return parameters
    }

    /// Each track's levels with the pieces `heard` names (by `id`) at the gain given in place of their own; the rest,
    /// their fades and every stretch's place as they were made.
    static func levels(_ levels: [CMPersistentTrackID: [Level]], heard: [String: Float]) -> [CMPersistentTrackID: [Level]] {
        levels.mapValues { track in
            track.map { l in
                guard let piece = l.piece, let gain = heard[piece] else { return l }
                var out = l
                out.volume = gain
                return out
            }
        }
    }

    /// The mix with the pieces `heard` names (by `id`) at the gains given, as `make` would have made it for those
    /// levels: the Level slider heard while it is dragged (the owner, 2026-12-22: "should be heard whilst sliding"),
    /// set on the playing item in place of its mix, so the composition, the playhead and the playing stay as they
    /// are. A handful of volume ramps a track, nothing of the picture's. Nil where every track plays as it is.
    public func audioMix(heard: [String: Float]) -> AVMutableAudioMix? {
        let inputs = Self.levels(levels, heard: heard).sorted { $0.key < $1.key }.compactMap { Self.mix($0.value, track: $0.key) }
        guard !inputs.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = inputs
        return mix
    }

    /// `transform` (a track's, of a picture of `size`) followed by `quarters` quarter turns clockwise of what it
    /// shows, the picture kept at the origin (y down, as a track's transform is).
    public static func turned(_ transform: CGAffineTransform, of size: CGSize, clockwise quarters: Int) -> CGAffineTransform {
        var out = transform
        var shown = CGRect(origin: .zero, size: size).applying(transform).size
        for _ in 0..<(((quarters % 4) + 4) % 4) {
            out = out.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: shown.height, ty: 0))
            shown = CGSize(width: shown.height, height: shown.width)
        }
        return out
    }

    /// AVFoundation's colour properties for a colour space.
    public static func colourProperties(_ colour: ColourSpace) -> [String: String] {
        switch colour {
        case .hlg: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        case .pq: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                   AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        case .sdr: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        }
    }

    /// A player's item for the storyline: its picture graded and its sound at its levels.
    @MainActor
    public func playerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        // A clip sped up or slowed keeps its sound's pitch.
        item.audioTimePitchAlgorithm = .spectral
        item.videoComposition = videoComposition
        item.audioMix = audioMix
        return item
    }

    /// The storyline into a movie at `url` as `project`'s settings say (the owner, 2026-12-15: "a specific colour
    /// space and encoding for both video and audio"): the picture through the composition into HEVC, H.264 or
    /// ProRes, tagged with the project's colour, the sound mixed at its levels into AAC or linear PCM at the
    /// project's sample rate. Read and written sample by sample (an export session has one preset for both).
    public func export(to url: URL, project: Project, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let encoding = project.encoding
        let reader = try AVAssetReader(asset: composition)
        let videoTracks = try await composition.loadTracks(withMediaType: .video)
        let audioTracks = try await composition.loadTracks(withMediaType: .audio)
        let tenBit = encoding.video.bits > 8
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String:
                tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOut.videoComposition = videoComposition
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw Failure.write("the timeline's picture cannot be read for an export") }
        reader.add(videoOut)
        var audioOut: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: encoding.sampleRate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            out.audioMix = audioMix
            // A clip sped up or slowed keeps its sound's pitch.
            out.audioTimePitchAlgorithm = .spectral
            out.alwaysCopiesSampleData = false
            if reader.canAdd(out) {
                reader.add(out)
                audioOut = out
            }
        }
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let size = videoComposition.renderSize
        let fps = Double(videoComposition.frameDuration.timescale) / Double(max(1, videoComposition.frameDuration.value))
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: Self.videoSettings(
            encoding, width: Int(size.width), height: Int(size.height), fps: fps))
        videoIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn) else {
            throw Failure.write("this device cannot write \(encoding.video.label) at \(Int(size.width)) × \(Int(size.height))")
        }
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings(encoding))
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioIn = input
            }
        }
        guard reader.startReading() else { throw reader.error ?? Failure.write("the export could not start reading the timeline") }
        guard writer.startWriting() else { throw writer.error ?? Failure.write("the export could not start writing its movie") }
        writer.startSession(atSourceTime: .zero)
        let whole = try await composition.load(.duration), duration = whole.seconds
        let pump = Pump(reader: reader, writer: writer)
        // Cancelled (the web's 9ed0231: an export can be cancelled): the reading and the writing stop, and the
        // half-made film is thrown away.
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    pump.finish = { error in
                        if let error { done.resume(throwing: error) } else { done.resume() }
                    }
                    pump.run(videoIn, videoOut) { seconds in
                        if duration > 0 { progress(min(seconds / duration, 1)) }
                    }
                    if let audioIn, let audioOut { pump.run(audioIn, audioOut) { _ in } }
                    if Task.isCancelled { pump.cancel() }
                }
            } onCancel: {
                pump.cancel()
            }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        if reader.status == .failed { throw reader.error ?? Failure.write("the export stopped reading the timeline") }
        writer.endSession(atSourceTime: Self.lastFrameEnds(whole, frame: videoComposition.frameDuration))
        await writer.finishWriting()
        if writer.status == .failed { throw writer.error ?? Failure.write("the export stopped writing its movie") }
        progress(1)
    }

    /// Where the last frame of a storyline `length` long ends: the movie's end. The sound of a clip slowed down or sped up, whose
    /// pitch is kept, comes out some samples longer or shorter from one reading to the next (up to 0.16 s past the picture in
    /// the full suite of 2026-12-30), and what is past the last frame would play over it, held.
    static func lastFrameEnds(_ length: CMTime, frame: CMTime) -> CMTime {
        guard length.isNumeric, frame.isNumeric, frame > .zero else { return length }
        // A length a hair past a frame's end, as the clock's ticks round it, is that frame's.
        let frames = (length.seconds / frame.seconds - 0.01).rounded(.up)
        return CMTimeMultiply(frame, multiplier: Int32(max(frames, 1)))
    }

    /// Moves each output's samples to its input as the writer asks for them; `finish` is called once, when every
    /// pump has ended (the first error wins).
    ///
    /// Unchecked Sendable: `running`, `failed` and `finish` are behind `lock`; the reader, the writer and every lane's
    /// input and output (none of them Sendable) are touched only on `queue`, one serial queue for all the lanes, once
    /// `run` has handed them over. The export reads the reader and the writer again only after `finish`, which the
    /// last lane calls from that queue as its final act (the continuation orders the two).
    private final class Pump: @unchecked Sendable {
        var finish: ((Error?) -> Void)?
        private var running = 0
        private var failed: Error?
        private let lock = NSLock()
        private let queue = DispatchQueue(label: "storyline.export")
        private let reader: AVAssetReader
        private let writer: AVAssetWriter
        private var cancelled = false

        init(reader: AVAssetReader, writer: AVAssetWriter) {
            self.reader = reader
            self.writer = writer
        }

        /// An output and the input it feeds: used on the pump's queue alone once handed to `run`.
        private struct Lane: @unchecked Sendable {
            let input: AVAssetWriterInput
            let output: AVAssetReaderOutput
        }

        func run(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, progress: @escaping @Sendable (Double) -> Void) {
            lock.lock()
            running += 1
            lock.unlock()
            let lane = Lane(input: input, output: output)
            input.requestMediaDataWhenReady(on: queue) { [self] in
                let (input, output) = (lane.input, lane.output)
                while !isCancelled, input.isReadyForMoreMediaData {
                    if let sample = output.copyNextSampleBuffer() {
                        if !input.append(sample) {
                            // The writer's own error says why (an encoder that failed, a disk that is full).
                            let why = writer.error.map { error -> String in
                                let ns = error as NSError
                                let under = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { " (\($0.domain) \($0.code))" } ?? ""
                                return ": \(ns.localizedDescription) [\(ns.domain) \(ns.code)]\(under)"
                            } ?? ""
                            end(Failure.write("the writer refused a sample\(why)"))
                            return
                        }
                        progress(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                    } else {
                        input.markAsFinished()
                        end(reader.status == .failed ? reader.error : nil)
                        return
                    }
                }
            }
        }

        private var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        /// The export cancelled: it ends at once with a `CancellationError`; the reader and the writer are stopped on
        /// the queue, after the sample being moved, and no lane touches them again.
        func cancel() {
            lock.lock()
            let first = !cancelled
            cancelled = true
            // Asked again once the export has begun (cancelled before it was waited on): its end is called then.
            let callback = finish
            finish = nil
            lock.unlock()
            if first {
                queue.async { [self] in
                    reader.cancelReading()
                    writer.cancelWriting()
                }
            }
            callback?(CancellationError())
        }

        private func end(_ error: Error?) {
            lock.lock()
            if failed == nil { failed = error }
            running -= 1
            let last = running == 0
            let callback = last ? finish : nil
            finish = last ? nil : finish
            let result = failed
            lock.unlock()
            callback?(result)
        }
    }

    /// The writer's settings for the picture.
    public static func videoSettings(_ encoding: Encoding, width: Int, height: Int, fps: Double) -> [String: Any] {
        let codec: AVVideoCodecType = switch encoding.video {
        case .hevc: .hevc
        case .h264: .h264
        case .proRes422: .proRes422
        case .proRes422HQ: .proRes422HQ
        case .proRes4444: .proRes4444
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: colourProperties(encoding.colour),
        ]
        if encoding.video.hasBitRate {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: encoding.mbps(width: width, height: height, fps: fps) * 1_000_000,
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalKey: Int((fps * 2).rounded()),
                AVVideoAllowFrameReorderingKey: true,
            ]
            compression[AVVideoProfileLevelKey] = encoding.video == .hevc
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String : AVVideoProfileLevelH264HighAutoLevel
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        return settings
    }

    /// The writer's settings for the sound: stereo, at the project's sample rate.
    public static func audioSettings(_ encoding: Encoding) -> [String: Any] {
        switch encoding.audio {
        case .aac:
            [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: encoding.sampleRate, AVNumberOfChannelsKey: 2,
             AVEncoderBitRateKey: encoding.audioKbps * 1000]
        case .pcm:
            [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: encoding.sampleRate, AVNumberOfChannelsKey: 2,
             AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
             AVLinearPCMIsNonInterleaved: false]
        }
    }

    /// The storyline into a movie at `url` with the export session's HEVC preset: 10-bit, tagged as the
    /// composition is, the sound AAC. What the phone did before the timeline had settings; kept for a check.
    public func export(to url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw Failure.empty
        }
        session.videoComposition = videoComposition
        session.audioMix = audioMix
        try? FileManager.default.removeItem(at: url)
        nonisolated(unsafe) let watched = session  // only its states are read
        let watch = Task {
            for await state in watched.states(updateInterval: 0.5) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watch.cancel() }
        try await session.export(to: url, as: .mov)
        progress(1)
    }
}

/// A second of black, 16 × 16, written once to the temporary folder: what holds a composition open past its storyline.
enum Filler {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var written: URL?

    static func file() async throws -> URL {
        if let url = lock.withLock({ written }), FileManager.default.fileExists(atPath: url.path) { return url }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonalite-filler-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 16, AVVideoHeightKey: 16,
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 16, kCVPixelBufferHeightKey as String: 16,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for n in 0..<31 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { break }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { break }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0, CVPixelBufferGetDataSize(buffer)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        lock.withLock { written = url }
        return url
    }
}
extension AVVideoComposition {
    /// The same composition as a new object: a player item given it draws its frame again (the video editor's redraw
    /// after a grade changes). Every property of the composition is carried over.
    public func remade() -> AVVideoComposition {
        var c = AVVideoComposition.Configuration()
        c.animationTool = animationTool
        c.colorPrimaries = colorPrimaries
        c.colorTransferFunction = colorTransferFunction
        c.colorYCbCrMatrix = colorYCbCrMatrix
        c.customVideoCompositorClass = customVideoCompositorClass
        c.frameDuration = frameDuration
        c.instructions = instructions
        c.outputBufferDescription = outputBufferDescription
        c.spatialVideoConfigurations = spatialVideoConfigurations
        c.perFrameHDRDisplayMetadataPolicy = perFrameHDRDisplayMetadataPolicy
        c.renderScale = renderScale
        c.renderSize = renderSize
        c.sourceSampleDataTrackIDs = sourceSampleDataTrackIDs
        c.sourceTrackIDForFrameTiming = sourceTrackIDForFrameTiming
        return AVVideoComposition(configuration: c)
    }
}

#endif
