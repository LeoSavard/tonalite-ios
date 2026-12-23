// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A video project, as Tonalité NLE's web editor keeps it (tonality-nle crates/nle/src/project.rs: one JSON file each,
// PLAN.md §7), so that a project moves between the phone and the server as it is: its frame, its rate (60 by default,
// the iPhone leading) and the storyline, clips in order, each cut by its in and out points in seconds of the clip.
// The phone adds one thing the web's prototype doesn't grade yet: each clip's grade, a recipe of Tonalité's photo
// editor (Develop's EditRecipe), the colour-grading pass (the owner, 2026-12-13). The server's reader ignores a field
// it doesn't know. Plain Swift, tested on Linux.

import Develop
import Foundation

public struct Project: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var width = 3840
    public var height = 2160
    public var fpsNum = 60
    public var fpsDen = 1
    public var items: [Item] = []
    /// Milliseconds since 1970, when last saved.
    public var updated: UInt64 = 0
    /// The phone's own (the owner, 2026-12-15: "a specific colour space and encoding for both video and audio"):
    /// how the export is written, and how a clip of another shape meets the frame. Flat fields the server's reader
    /// ignores; its own export stays HLG HEVC.
    public var encoding = Encoding()
    /// Sound separated from its picture (the owner, 2026-12-16): a clip's sound placed on the timeline by itself, under
    /// the storyline, from `atS`; the storyline's item it came from plays silent (`Item.soundApart`). Sounds that
    /// overlap stack in lanes (`soundLanes`). The key is `audio`, which the server's reader ignores until it places
    /// them too.
    public var sounds: [Sound] = []
    /// Videos and pictures over the storyline (the owner, 2026-12-16: "overlaying videos, text, images"), each on a
    /// lane of its own choosing above it, free of the storyline's clips (Overlay.swift). Saved as `overlays`.
    public var overlays: [Overlay] = []

    public struct Item: Codable, Equatable, Sendable, Identifiable {
        /// What it is: a clip (`video`), or a still shown for its length (`picture`, the owner, 2026-12-17: "I cannot
        /// place an image on the same timeline as the video"). Saved as `kind`, left out for a clip.
        public var kind: Overlay.Kind = .video
        /// The clip: a key of the library it came from (the server's, or the phone's own: `Bin`); a picture's key.
        public var key: String
        public var inS: Double
        public var outS: Double
        /// The clip's grade, made in the photo editor; none is the clip as it came.
        public var grade: EditRecipe?
        /// The still of the clip the grade is edited on: its edit's key in the photo editor (`shared:` and the still's
        /// hash). The grade follows that edit's current version.
        public var gradeFrom: String?
        /// Its sound was separated (`Project.sounds`): the picture plays silent here.
        public var soundApart = false
        /// Where its clip came from, so another device can say where a clip it can't play is (a shared timeline).
        public var from: Source?
        /// How fast it plays (the owner, 2026-12-17: a clip's own speed): 2 is twice as fast, half as long on the
        /// timeline; its sound keeps its pitch. Saved as `speed`, left out at 1.
        public var speed = 1.0
        /// Seconds of the timeline over which its picture comes from black and its sound from silence, and goes to
        /// them at its end. Saved as `fade_in` and `fade_out`, left out at 0.
        public var fadeIn = 0.0
        public var fadeOut = 0.0
        /// Where its picture sits in the frame, in this use of the clip only (the owner, 2026-12-16: "moving the
        /// position of clips in the image"; each use, not the clip's own edit), saved as `transform`; none is as
        /// the timeline fits or fills it.
        public var transform: Transform?
        /// Its own level on top of its clip's (the owner, 2026-12-21: "make the level per piece"; Gain.swift), dB, and
        /// its own mute, in this use of the clip only. Saved as `gain_db` and `muted`, left out at 0 and false.
        public var gainDB = 0.0
        public var muted = false
        /// The item's own id (tonality-editor docs/VIDEO.md, "Item ids"), saved as `id`: made when the item is
        /// made (`Project.newID`), kept through every edit, never reused, so a server merges two devices' changes
        /// item by item. One read from JSON is kept as it came.
        public var id = Project.newID()
        /// The sound it was synced with and is wired to (Wire.swift): that sound's id, saved as `wire`.
        public var wire: String?

        public init(key: String, inS: Double, outS: Double, grade: EditRecipe? = nil) {
            (self.key, self.inS, self.outS, self.grade) = (key, inS, outS, grade)
        }

        /// Its length on the timeline: its cut at its speed.
        public var duration: Double { (outS - inS) / speed }

        enum CodingKeys: String, CodingKey {
            case id, key, inS = "in_s", outS = "out_s", grade, gradeFrom = "grade_from", soundApart = "sound_apart", from
            case transform, speed, fadeIn = "fade_in", fadeOut = "fade_out", kind, gainDB = "gain_db", muted, wire
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = Project.entryID(try? c.decodeIfPresent(String.self, forKey: .id))
            wire = try? c.decodeIfPresent(String.self, forKey: .wire)
            kind = (try? c.decodeIfPresent(Overlay.Kind.self, forKey: .kind)).flatMap { $0 == .title ? nil : $0 } ?? .video
            key = try c.decode(String.self, forKey: .key)
            inS = try c.decode(Double.self, forKey: .inS)
            outS = try c.decode(Double.self, forKey: .outS)
            grade = try c.decodeIfPresent(EditRecipe.self, forKey: .grade)
            gradeFrom = try c.decodeIfPresent(String.self, forKey: .gradeFrom)
            // Only a clip has a sound to separate.
            soundApart = kind == .video && ((try? c.decodeIfPresent(Bool.self, forKey: .soundApart)) ?? false)
            from = try? c.decodeIfPresent(Source.self, forKey: .from)
            transform = (try? c.decodeIfPresent(Transform.self, forKey: .transform)).flatMap { $0.isIdentity ? nil : $0 }
            speed = Project.speeds.clamp((try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1)
            fadeIn = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeIn)) ?? 0)
            fadeOut = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeOut)) ?? 0)
            level = SoundLevel.read(try? c.decodeIfPresent(Double.self, forKey: .gainDB), try? c.decodeIfPresent(Bool.self, forKey: .muted))
            if kind != .video { Project.still(&inS, &outS, &speed) }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            if kind != .video { try c.encode(kind, forKey: .kind) }
            try c.encode(key, forKey: .key)
            try c.encode(inS, forKey: .inS)
            try c.encode(outS, forKey: .outS)
            try c.encodeIfPresent(grade, forKey: .grade)
            try c.encodeIfPresent(gradeFrom, forKey: .gradeFrom)
            if soundApart { try c.encode(true, forKey: .soundApart) }
            try c.encodeIfPresent(from, forKey: .from)
            if let transform, !transform.isIdentity { try c.encode(transform, forKey: .transform) }
            if speed != 1 { try c.encode(speed, forKey: .speed) }
            if fadeIn > 0 { try c.encode(fadeIn, forKey: .fadeIn) }
            if fadeOut > 0 { try c.encode(fadeOut, forKey: .fadeOut) }
            if gainDB != 0 { try c.encode(gainDB, forKey: .gainDB) }
            if muted { try c.encode(true, forKey: .muted) }
            try c.encodeIfPresent(wire, forKey: .wire)
        }

        public static func == (a: Item, b: Item) -> Bool {
            a.id == b.id && a.kind == b.kind && a.key == b.key && a.inS == b.inS && a.outS == b.outS && a.grade == b.grade
                && a.gradeFrom == b.gradeFrom && a.soundApart == b.soundApart && a.from == b.from
                && (a.transform ?? Transform()) == (b.transform ?? Transform())
                && a.speed == b.speed && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut
                && a.gainDB == b.gainDB && a.muted == b.muted && a.wire == b.wire
        }
    }

    /// Where a clip came from (`"from"`, a field the server keeps without reading it): the device that brought it in,
    /// its name there, and for a take's film the take it is of, so a device can name what it can't play and the
    /// device that holds it knows it as its own.
    public struct Source: Codable, Equatable, Sendable {
        public var device: String
        public var name: String
        public var take: TakeRef?
        /// Where the device keeps it, for a picture (`Pictures/<key>.heic`; the server's answer, 2026-12-16).
        public var path: String?

        public struct TakeRef: Codable, Equatable, Sendable {
            /// `yyyy-mm-dd`, as the server files the take.
            public var day: String
            /// The take's folder, as the phone names it.
            public var take: String
            /// `full` or `half`.
            public var size: String

            public init(day: String, take: String, size: String) { (self.day, self.take, self.size) = (day, take, size) }
        }

        public init(device: String, name: String, take: TakeRef? = nil, path: String? = nil) {
            (self.device, self.name, self.take, self.path) = (device, name, take, path)
        }
    }

    /// A clip's sound on the timeline by itself: cut by its in and out in seconds of the clip, from `atS` seconds of
    /// the timeline.
    public struct Sound: Codable, Equatable, Sendable, Identifiable {
        public var key: String
        public var inS: Double
        public var outS: Double
        public var atS: Double
        /// Where its clip came from (`Source`).
        public var from: Source?
        /// The sound's own id, as an item's (`Item.id`), saved as `id`.
        public var id = Project.newID()
        /// As an item's: the speed of the clip it came from, and its fades.
        public var speed = 1.0
        public var fadeIn = 0.0
        public var fadeOut = 0.0
        /// The piece whose sound this is (the owner, 2026-12-18: "Fix it properly"): the `id` of the storyline item or
        /// the lane's clip it was separated from, saved as `owner`. A clip cut in two after its sound was separated
        /// has a sound for each half, each owned by its half, so bringing one half's sound back leaves the other's
        /// alone. It follows its piece between the storyline and the lanes, and stays as it was when its piece is
        /// removed (the sound plays on, owned by nothing there). None for a sound saved before 2026-12-18, which is
        /// its clip's by key and by the part of the clip it plays, as all were then (`Project.claimSounds`).
        public var owner: String?
        /// Its own level and mute, as an item's (`Item.gainDB`): a sound separated starts with its clip's, and has its
        /// own from then on.
        public var gainDB = 0.0
        public var muted = false
        /// What Sync audio found for it and keeps with it (`Project.syncSound`, SyncSound.swift), saved as `sync`.
        public var synced: Synced?

        public init(key: String, inS: Double, outS: Double, atS: Double) {
            (self.key, self.inS, self.outS, self.atS) = (key, inS, outS, atS)
        }

        public var duration: Double { (outS - inS) / speed }
        public var endS: Double { atS + duration }

        enum CodingKeys: String, CodingKey {
            case id, key, inS = "in_s", outS = "out_s", atS = "at_s", from, speed, fadeIn = "fade_in", fadeOut = "fade_out"
            case owner, gainDB = "gain_db", muted, synced = "sync"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = Project.entryID(try? c.decodeIfPresent(String.self, forKey: .id))
            key = try c.decode(String.self, forKey: .key)
            inS = try c.decode(Double.self, forKey: .inS)
            outS = try c.decode(Double.self, forKey: .outS)
            atS = try c.decode(Double.self, forKey: .atS)
            synced = try? c.decodeIfPresent(Synced.self, forKey: .synced)
            from = try? c.decodeIfPresent(Source.self, forKey: .from)
            speed = Project.speeds.clamp((try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1)
            fadeIn = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeIn)) ?? 0)
            fadeOut = max(0, (try? c.decodeIfPresent(Double.self, forKey: .fadeOut)) ?? 0)
            // An id as an entry's is (1 to 64 bytes); anything else is no owner.
            owner = (try? c.decodeIfPresent(String.self, forKey: .owner)).flatMap { (1...64).contains($0.utf8.count) ? $0 : nil }
            level = SoundLevel.read(try? c.decodeIfPresent(Double.self, forKey: .gainDB), try? c.decodeIfPresent(Bool.self, forKey: .muted))
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(key, forKey: .key)
            try c.encode(inS, forKey: .inS)
            try c.encode(outS, forKey: .outS)
            try c.encode(atS, forKey: .atS)
            try c.encodeIfPresent(from, forKey: .from)
            if speed != 1 { try c.encode(speed, forKey: .speed) }
            if fadeIn > 0 { try c.encode(fadeIn, forKey: .fadeIn) }
            if fadeOut > 0 { try c.encode(fadeOut, forKey: .fadeOut) }
            try c.encodeIfPresent(owner, forKey: .owner)
            if gainDB != 0 { try c.encode(gainDB, forKey: .gainDB) }
            if muted { try c.encode(true, forKey: .muted) }
            try c.encodeIfPresent(synced, forKey: .synced)
        }

        public static func == (a: Sound, b: Sound) -> Bool {
            a.id == b.id && a.key == b.key && a.inS == b.inS && a.outS == b.outS && a.atS == b.atS && a.from == b.from
                && a.speed == b.speed && a.fadeIn == b.fadeIn && a.fadeOut == b.fadeOut && a.owner == b.owner
                && a.gainDB == b.gainDB && a.muted == b.muted && a.synced == b.synced
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, width, height, fpsNum = "fps_num", fpsDen = "fps_den", items, updated
        case colourSpace = "colour_space", videoCodec = "video_codec", videoMbps = "video_mbps"
        case audioCodec = "audio_codec", audioSampleRate = "audio_sample_rate", audioKbps = "audio_kbps", fill
        case sdrAsOnSDR = "sdr_as_on_sdr"
        case sounds = "audio"
        case overlays
    }

    public init(id: String, name: String) {
        (self.id, self.name) = (id, name)
    }

    /// As serde reads it: a missing field takes its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 3840
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 2160
        fpsNum = try c.decodeIfPresent(Int.self, forKey: .fpsNum) ?? 60
        fpsDen = try c.decodeIfPresent(Int.self, forKey: .fpsDen) ?? 1
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        updated = try c.decodeIfPresent(UInt64.self, forKey: .updated) ?? 0
        let d = Encoding()
        encoding = Encoding(
            colour: try c.decodeIfPresent(ColourSpace.self, forKey: .colourSpace) ?? d.colour,
            video: try c.decodeIfPresent(VideoCodec.self, forKey: .videoCodec) ?? d.video,
            videoMbps: try c.decodeIfPresent(Int.self, forKey: .videoMbps) ?? d.videoMbps,
            audio: try c.decodeIfPresent(AudioCodec.self, forKey: .audioCodec) ?? d.audio,
            sampleRate: try c.decodeIfPresent(Int.self, forKey: .audioSampleRate) ?? d.sampleRate,
            audioKbps: try c.decodeIfPresent(Int.self, forKey: .audioKbps) ?? d.audioKbps,
            fill: try c.decodeIfPresent(Bool.self, forKey: .fill) ?? d.fill,
            sdrAsOnSDR: try c.decodeIfPresent(Bool.self, forKey: .sdrAsOnSDR) ?? false)
        sounds = try c.decodeIfPresent([Sound].self, forKey: .sounds) ?? []
        overlays = try c.decodeIfPresent([Overlay].self, forKey: .overlays) ?? []
        // An id its list used before is replaced, as the server does: an id names one entry.
        var seen = Set<String>()
        for i in items.indices where !seen.insert(items[i].id).inserted { items[i].id = Self.newID() }
        seen = []
        for i in sounds.indices where !seen.insert(sounds[i].id).inserted { sounds[i].id = Self.newID() }
        seen = []
        for i in overlays.indices where !seen.insert(overlays[i].id).inserted { overlays[i].id = Self.newID() }
        // Two overlays read over the same time of one lane (two devices' changes merged, or lanes past the last, which
        // are read as the last): the later one goes to a free lane, as one placed there does.
        for k in overlays.indices.dropFirst() where overlays[..<k].contains(where: { $0.lane == overlays[k].lane && $0.meets(overlays[k]) }) {
            place(k, lane: overlays[k].lane)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(fpsNum, forKey: .fpsNum)
        try c.encode(fpsDen, forKey: .fpsDen)
        try c.encode(items, forKey: .items)
        try c.encode(updated, forKey: .updated)
        try c.encode(encoding.colour, forKey: .colourSpace)
        try c.encode(encoding.video, forKey: .videoCodec)
        try c.encode(encoding.videoMbps, forKey: .videoMbps)
        try c.encode(encoding.audio, forKey: .audioCodec)
        try c.encode(encoding.sampleRate, forKey: .audioSampleRate)
        try c.encode(encoding.audioKbps, forKey: .audioKbps)
        try c.encode(encoding.fill, forKey: .fill)
        if encoding.sdrAsOnSDR { try c.encode(true, forKey: .sdrAsOnSDR) }
        if !sounds.isEmpty { try c.encode(sounds, forKey: .sounds) }
        if !overlays.isEmpty { try c.encode(overlays, forKey: .overlays) }
    }

    /// A new project, named as the web names one: trimmed, at most 80 characters, "Untitled" if empty.
    public static func create(name: String, now: Date = Date()) -> Project {
        let ms = UInt64(now.timeIntervalSince1970 * 1000)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var p = Project(id: "p\(ms)", name: trimmed.isEmpty ? "Untitled" : String(trimmed.prefix(80)))
        p.updated = ms
        return p
    }

    /// A new item's or sound's id: a UUID (version 4) in lowercase, as the web's `crypto.randomUUID()` makes it.
    public static func newID() -> String { UUID().uuidString.lowercased() }

    /// An item's or sound's id as read: kept as it came where it is a string of 1 to 64 bytes, else a new one (the
    /// server's rule, tonality-editor docs/VIDEO.md "Item ids").
    public static func entryID(_ read: String?) -> String {
        guard let read, (1...64).contains(read.utf8.count) else { return newID() }
        return read
    }

    /// The web's rule for an id: 1 to 40 of a–z, 0–9 and `-`.
    public static func isID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 40 && s.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
    }

    public var fps: Double { Double(fpsNum) / Double(max(fpsDen, 1)) }
    /// One frame of the project, seconds: the shortest a cut may be.
    public var frame: Double { Double(max(fpsDen, 1)) / Double(max(fpsNum, 1)) }

    /// The frames an item takes on the storyline: its length at the timeline's rate, to the nearest frame, one at
    /// least (the server's `Timeline::frames_of`, the web's `framesOf`). The storyline is laid in whole frames
    /// everywhere, as an export has it: laid in seconds, it drifted from the server's export by a frame every few
    /// clips where a clip's length was no whole number of frames (23.976 footage on a 24 fps timeline), and a sound
    /// separated or synced was laid where the seconds said (the review of 2026-12-23; the owner: "yes").
    public func frames(of item: Item) -> Int {
        let n = (item.duration * fps - Self.frameHair).rounded()
        return n.isFinite ? max(1, Int(min(n, 1e12))) : 1
    }

    /// How far under a half frame a length still rounds down, in frames (the server's `FRAME_HAIR`): a length that
    /// ends half way through a frame takes the frame before, so a clip cut in two keeps its frames whatever the
    /// arithmetic (the timeline fuzz found one that lost a frame, 2026-12-23).
    public static let frameHair = 1e-6

    /// An item's length on the storyline, in seconds: its whole frames (`frames(of:)`). `Item.duration` is its cut's.
    public func shown(_ item: Item) -> Double { seconds(frames(of: item)) }

    /// `frames` of the timeline, in seconds: divided by its rate, as the web does, so both say the same number.
    func seconds(_ frames: Int) -> Double { fps > 0 ? Double(frames) / fps : 0 }

    /// The storyline's length: its items one after another, each its whole frames.
    public var duration: Double { seconds(items.reduce(0) { $0 + frames(of: $1) }) }

    /// Where each item starts on the storyline, seconds: on the frame the items before it end at.
    public var starts: [Double] {
        var n = 0
        return items.map { item in
            defer { n += frames(of: item) }
            return seconds(n)
        }
    }

    /// The item at `time` on the storyline, and how far into it (from its in point); the last item's end is its own.
    public func locate(_ time: Double) -> (index: Int, offset: Double)? {
        guard !items.isEmpty else { return nil }
        var n = 0
        for (i, item) in items.enumerated() {
            let (t, own) = (seconds(n), frames(of: item))
            // How far into it, by the timeline's clock; no further than its cut is long.
            if time < seconds(n + own) || i == items.count - 1 {
                return (i, min(max(0, time - t), seconds(own), item.duration))
            }
            n += own
        }
        return nil
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case width, height, frameRate
        case eightBitHDR
        case noClip(item: Int)
        case cut(item: Int, clipDuration: Double)
        case soundCut(sound: Int, clipDuration: Double)

        public var description: String {
            switch self {
            case .width: "width"
            case .height: "height"
            case .frameRate: "frame rate"
            case .eightBitHDR: "H.264 is 8-bit: with it, choose Rec. 709"
            case .noClip(let i): "item \(i): no such clip"
            case .cut(let i, let d): String(format: "item %d: in and out must lie in the clip (%.3f s)", i, d)
            case .soundCut(let i, let d): String(format: "sound %d: in and out must lie in the clip (%.3f s), from 0 s of the timeline", i, d)
            }
        }
    }

    /// The web's checks before a save or an export (project.rs, `validate`), against the clips' durations.
    public func validate(durations: [String: Double]) throws {
        guard width % 2 == 0, (16...8192).contains(width) else { throw Problem.width }
        guard height % 2 == 0, (16...8192).contains(height) else { throw Problem.height }
        guard fpsNum > 0, fpsDen > 0, fpsNum / fpsDen <= 240 else { throw Problem.frameRate }
        guard !(encoding.video.bits == 8 && encoding.colour.isHDR) else { throw Problem.eightBitHDR }
        for (i, it) in items.enumerated() where it.kind == .video {
            guard let d = durations[it.key] else { throw Problem.noClip(item: i) }
            guard it.inS >= 0, it.outS > it.inS, it.outS <= d + 0.05 else { throw Problem.cut(item: i, clipDuration: d) }
        }
        for (i, s) in sounds.enumerated() {
            guard let d = durations[s.key] else { throw Problem.noClip(item: i) }
            guard s.inS >= 0, s.outS > s.inS, s.outS <= d + 0.05, s.atS.isFinite else { throw Problem.soundCut(sound: i, clipDuration: d) }
        }
    }

    // MARK: The storyline

    /// Adds a clip, whole, at `index` (the end if nil).
    public mutating func add(key: String, duration: Double, at index: Int? = nil) {
        let item = Item(key: key, inS: 0, outS: max(duration, frame))
        items.insert(item, at: min(max(0, index ?? items.count), items.count))
    }

    public mutating func move(from: Int, to: Int) {
        guard items.indices.contains(from) else { return }
        let item = items.remove(at: from)
        items.insert(item, at: min(max(0, to), items.count))
    }

    public mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    /// Sets an item's in and out points, kept in the clip (`clipDuration`) and at least a frame apart, its fades kept
    /// within what is left. A picture has no film to start later in: its cut stays from 0 (docs/VIDEO-EDITOR.md, "in 0
    /// and out its length"), `inS` seconds taken from its start coming off its length, and `clipDuration` is the
    /// longest it may show.
    public mutating func trim(_ index: Int, inS: Double? = nil, outS: Double? = nil, clipDuration: Double) {
        guard items.indices.contains(index) else { return }
        var it = items[index]
        if it.kind != .video {
            let length = (outS ?? it.outS) - max(0, inS ?? 0)
            (it.inS, it.outS) = (0, max(min(length, clipDuration), frame))
        } else {
            // A frame of the timeline, in the clip's seconds.
            let f = frame * it.speed
            if let inS { it.inS = min(max(0, inS), it.outS - f) }
            if let outS { it.outS = max(min(clipDuration, outS), it.inS + f) }
            it.inS = max(0, min(it.inS, clipDuration - f))
            it.outS = min(clipDuration, max(it.outS, it.inS + f))
        }
        Self.keepFades(&it.fadeIn, &it.fadeOut, within: it.duration)
        items[index] = it
    }

    // MARK: A clip of sound alone (the owner, 2026-12-23: a recorder's file, to sync with a camera's clip)

    /// The files that are a clip of sound alone, by extension: the server's (`library::SOUNDS`).
    public static let soundExtensions: Set<String> = ["wav", "bwf", "flac", "aif", "aiff", "m4a", "mp3"]

    /// Whether a file is a sound alone, by its name (the server's `library::is_sound`).
    public static func isSoundFile(_ name: String) -> Bool {
        soundExtensions.contains((name.split(separator: ".").last.map(String.init) ?? "").lowercased())
    }

    /// A clip of sound alone laid whole as a sound from `atS` (not before the timeline's start), `seconds` long (a
    /// frame at least). It takes the first row under the storyline that is free there (`soundLanes`). The sound's
    /// index. The web's `addSound`.
    @discardableResult
    public mutating func addSound(key: String, seconds: Double, at atS: Double) -> Int {
        sounds.append(Sound(key: key, inS: 0, outS: max(seconds, frame), atS: max(0, atS)))
        return sounds.count - 1
    }

    // MARK: Sound apart (the owner, 2026-12-16)

    /// Separates item `index`'s sound: it goes under the storyline where the picture is, and the picture plays silent.
    /// Nothing where it was separated already, or for a picture, which has none. The sound's index in `sounds`.
    @discardableResult
    public mutating func separateSound(_ index: Int) -> Int? {
        guard items.indices.contains(index), !items[index].soundApart, items[index].kind == .video else { return nil }
        let it = items[index]
        var sound = Sound(key: it.key, inS: it.inS, outS: it.outS, atS: starts[index])
        sound.from = it.from
        (sound.speed, sound.fadeIn, sound.fadeOut) = (it.speed, it.fadeIn, it.fadeOut)
        sound.owner = it.id
        sound.level = it.level
        sounds.append(sound)
        items[index].soundApart = true
        return sounds.count - 1
    }

    /// Brings item `index`'s sound back under its picture: its own sounds apart go (`Sound.owner`; one removed before
    /// leaves nothing to remove), and no other piece's, the other half's of a clip cut in two among them. Nothing
    /// where its sound is under its picture already.
    public mutating func rejoinSound(_ index: Int) {
        guard items.indices.contains(index), items[index].soundApart else { return }
        let it = items[index]
        claimSounds(for: it.id, key: it.key, inS: it.inS, outS: it.outS)
        // Where exactly one goes, the clip takes its level, as the sound was last heard; else it keeps its own (the
        // web's rule, S-27).
        let gone = sounds.filter { $0.owner == it.id }
        if gone.count == 1 { items[index].level = gone[0].level }
        sounds.removeAll { $0.owner == it.id }
        items[index].soundApart = false
    }

    /// The sounds saved before sounds named their piece (`Sound.owner`, 2026-12-18) that are the piece `id`'s, by the
    /// rule of then (cut from its clip `key`, over a part of what it plays, `inS` to `outS`), made its own. What such
    /// a sound plays outside the piece's cut is cut off it and left unowned where another separated piece of the
    /// clip plays that part (a clip cut in two after its sound was separated, in a timeline of then: one sound under
    /// both halves), so that the other piece keeps its sound; where none does, the rest stays with the sound, as it
    /// did then.
    mutating func claimSounds(for id: String, key: String, inS: Double, outS: Double) {
        // The parts of the clip other separated pieces play.
        let others = items.filter { $0.id != id && $0.soundApart && $0.key == key }.map { ($0.inS, $0.outS) }
            + overlays.filter { $0.id != id && $0.soundApart && $0.kind == .video && $0.key == key }.map { ($0.inS, $0.outS) }
        func wanted(_ from: Double, _ to: Double) -> Bool { others.contains { $0.0 < to - 1e-9 && $0.1 > from + 1e-9 } }
        var j = 0
        while j < sounds.count {
            var s = sounds[j]
            guard s.owner == nil, s.key == key, s.inS < outS, s.outS > inS else {
                j += 1
                continue
            }
            // A part is cut off only where both sides are a frame long or more.
            let shortest = frame * s.speed
            if inS - s.inS >= shortest, s.outS - inS >= shortest, wanted(s.inS, inS) {
                var before = s
                before.id = Self.newID()
                before.outS = inS
                (before.fadeIn, before.fadeOut) = (min(s.fadeIn, before.duration), 0)
                s.atS += (inS - s.inS) / s.speed
                s.inS = inS
                (s.fadeIn, s.fadeOut) = (0, min(s.fadeOut, s.duration))
                sounds.insert(before, at: j)
                j += 1
            }
            if s.outS - outS >= shortest, outS - s.inS >= shortest, wanted(outS, s.outS) {
                var after = s
                after.id = Self.newID()
                after.atS += (outS - s.inS) / s.speed
                after.inS = outS
                (after.fadeIn, after.fadeOut) = (0, min(s.fadeOut, after.duration))
                s.outS = outS
                (s.fadeIn, s.fadeOut) = (min(s.fadeIn, s.duration), 0)
                sounds.insert(after, at: j + 1)
            }
            s.owner = id
            sounds[j] = s
            // Past it and what was cut off after it (unowned, and not of this piece's part: passed over anyway).
            j += 1
        }
    }

    /// Trims sound `index` as its edges are dragged on the timeline: its start (`inS` with `atS`, so its end stays
    /// put) or its end, kept in the clip and not before the timeline's start, at least a frame long where the clip
    /// has a frame to give; its fades kept within what is left.
    public mutating func trimSound(_ index: Int, start: Double? = nil, end: Double? = nil, clipDuration: Double) {
        guard sounds.indices.contains(index) else { return }
        var s = sounds[index]
        let f = frame
        // Its clip's seconds go `speed` to a second of the timeline.
        if let start {
            // A frame before the end bounds it; the timeline's start and the clip's start before all (a sound shorter
            // than a frame, after its speed or the timeline's rate changed, stops there rather than a frame long).
            let lowest = max(s.atS - s.inS / s.speed, 0)
            let t = max(min(start, s.endS - f), lowest)
            // Where it has nowhere to go (a frame long already), it stays exactly where it is: `endS - f` worked out
            // again differs from `atS` in its last place, and the sound would have moved by that.
            if abs(t - s.atS) > Self.noMove {
                s.inS = max(0, s.inS + (t - s.atS) * s.speed)
                s.atS = t
            }
        }
        if let end {
            let t = min(max(end, s.atS + f), s.atS + (clipDuration - s.inS) / s.speed)
            // Where there is nothing of the clip left to take, it stays as it is.
            if t > s.atS { s.outS = min(s.inS + (t - s.atS) * s.speed, clipDuration) }
        }
        Self.keepFades(&s.fadeIn, &s.fadeOut, within: s.duration)
        sounds[index] = s
    }

    /// Less than this, in seconds, is no move of an edge: the last places of a sum worked out twice.
    static let noMove = 1e-9

    /// Moves sound `index` to start at `atS` on the timeline (not before its start, or no further before it than it
    /// lies), and with it every video on a lane wired to it, by as much (those may come to lie before the timeline's
    /// start: they are kept whole, and what lies there is shown and not exported). A sound a storyline clip is wired
    /// to stays where that clip holds it. The web's `moveSound`.
    public mutating func moveSound(_ index: Int, to atS: Double) {
        guard sounds.indices.contains(index) else { return }
        let s = sounds[index]
        guard wired(to: s.id).items.isEmpty else { return }
        shiftGroup(s.id, by: max(min(0, s.atS), atS) - s.atS)
    }

    public mutating func removeSound(_ index: Int) {
        guard sounds.indices.contains(index) else { return }
        // What was wired to it is wired to nothing.
        unwire(.sound(index))
        sounds.remove(at: index)
    }

    /// Each sound's lane under the storyline, from 0: a sound goes in the first lane whose sounds it doesn't overlap,
    /// taken in the order they start.
    public var soundLanes: [Int] {
        var ends: [Double] = []
        var lane = Array(repeating: 0, count: sounds.count)
        for i in sounds.indices.sorted(by: { (sounds[$0].atS, $0) < (sounds[$1].atS, $1) }) {
            let s = sounds[i]
            if let free = ends.firstIndex(where: { $0 <= s.atS + 1e-9 }) {
                lane[i] = free
                ends[free] = s.endS
            } else {
                lane[i] = ends.count
                ends.append(s.endS)
            }
        }
        return lane
    }

    /// The timeline's length, from its first frame to its last, whatever holds it: the storyline, or a sound or an
    /// overlay that goes on past it.
    public var length: Double { max(duration, sounds.map(\.endS).max() ?? 0, overlays.map(\.endS).max() ?? 0) }

    /// What a cut leaves at its two new edges (the owner, 2026-12-18: "Cutting a faded clip should open a dialog
    /// bubble that points to the cut and asks the user if they want to fade left, fade right, both or none"): the
    /// piece left of the cut fading out into it (`left`), the piece right of it fading in from it (`right`), both, or
    /// neither, a plain cut that changes nothing of what plays (`none`).
    public enum CutFade: String, CaseIterable, Sendable {
        case none, left, right, both

        public var label: String {
            switch self {
            case .left: "Fade left"
            case .right: "Fade right"
            case .both: "Both"
            case .none: "None"
            }
        }

        var fadesLeft: Bool { self == .left || self == .both }
        var fadesRight: Bool { self == .right || self == .both }
    }

    /// How long a cut's own fades are, for a piece fading in over `fadeIn` and out over `fadeOut`: the piece's own,
    /// its fade out's length left of the cut and its fade in's right of it; where it has only one of them, that one's
    /// for both.
    public static func cutFades(fadeIn: Double, fadeOut: Double) -> (left: Double, right: Double) {
        (fadeOut > 0 ? fadeOut : fadeIn, fadeIn > 0 ? fadeIn : fadeOut)
    }

    /// Whether a cut at `time` has a fade to offer: the clip there fades in or out, or its sound apart does.
    public func cutOffersFades(at time: Double) -> Bool {
        guard let (i, _) = locate(time) else { return false }
        let it = items[i]
        if it.fadeIn > 0 || it.fadeOut > 0 { return true }
        guard it.soundApart, it.kind == .video else { return false }
        return sounds.contains {
            ($0.owner == it.id || ($0.owner == nil && $0.key == it.key && $0.inS < it.outS && $0.outS > it.inS))
                && ($0.fadeIn > 0 || $0.fadeOut > 0)
        }
    }

    /// Cuts the item at `time` on the storyline in two, on the whole frame of the timeline nearest it (so the two
    /// halves take the frames the item took, and nothing after it moves: `frames(of:)`); false where that is within
    /// a frame of a cut. The clip's
    /// own fade in stays at the first piece's start and its fade out at the second's end, whatever `fade` is; at the
    /// cut, each piece fades as `fade` says, over the clip's own fade lengths (`cutFades`), never longer than the
    /// piece nor over its fade at its other end. A clip whose sound is apart has its sound cut with it, at the same
    /// second of the clip, each half's sound its own (`Sound.owner`) and fading at the cut as its picture does, over
    /// the sound's own fade lengths.
    @discardableResult
    public mutating func split(at time: Double, fade: CutFade = .none) -> Bool {
        guard let (i, at) = locate(time) else { return false }
        let whole = items[i]
        let k = Int((at * fps).rounded())
        guard k >= 1, k <= frames(of: whole) - 1 else { return false }
        let offset = seconds(k)
        // The first half keeps the item's id; the second is a new item.
        var second = whole
        second.id = Self.newID()
        if whole.kind == .video {
            second.inS = whole.inS + offset * whole.speed
            items[i].outS = second.inS
        } else {
            // A picture's halves each show from 0, for their share of its length.
            (second.inS, second.outS) = (0, whole.duration - offset)
            (items[i].inS, items[i].outS) = (0, offset)
        }
        let lengths = Self.cutFades(fadeIn: whole.fadeIn, fadeOut: whole.fadeOut)
        items[i].fadeIn = min(whole.fadeIn, items[i].duration)
        second.fadeOut = min(whole.fadeOut, second.duration)
        items[i].fadeOut = fade.fadesLeft ? min(lengths.left, items[i].duration - items[i].fadeIn) : 0
        second.fadeIn = fade.fadesRight ? min(lengths.right, second.duration - second.fadeOut) : 0
        items.insert(second, at: i + 1)
        if whole.soundApart, whole.kind == .video {
            cutSounds(of: whole, at: second.inS, first: whole.id, second: second.id, fade: fade)
        }
        cutWire(of: i, fade: fade)
        return true
    }

    /// The sound item `i` is wired to, cut where the item was just cut (item `i + 1` its second half), at the same
    /// moment of the timeline: the second half is wired to the new sound, which says it was lined up with it (the
    /// owner, 2026-12-23: "If a clip gets split, the sound also gets split and the new sound and clip are wired
    /// together"). The lane videos on the wire that start at the cut or after it go with the second sound. A sound
    /// that doesn't cross the cut by a frame each side stays whole, with the half on its side, the other half
    /// unwired. The web's `cutAt`.
    private mutating func cutWire(of i: Int, fade: CutFade) {
        guard let wire = items[i].wire, let j = sounds.firstIndex(where: { $0.id == wire }) else { return }
        let cut = starts[i + 1]
        var s = sounds[j]
        guard cut - s.atS >= frame, s.endS - cut >= frame else {
            // Whole, with the half on its side.
            items[s.atS >= cut - frame ? i : i + 1].wire = nil
            return
        }
        var rest = s
        rest.id = Self.newID()
        rest.inS = s.inS + (cut - s.atS) * s.speed
        rest.atS = cut
        rest.synced?.to = items[i + 1].id
        s.outS = rest.inS
        let lengths = Self.cutFades(fadeIn: s.fadeIn, fadeOut: s.fadeOut)
        s.fadeIn = min(s.fadeIn, s.duration)
        rest.fadeOut = min(rest.fadeOut, rest.duration)
        s.fadeOut = fade.fadesLeft ? min(lengths.left, s.duration - s.fadeIn) : 0
        rest.fadeIn = fade.fadesRight ? min(lengths.right, rest.duration - rest.fadeOut) : 0
        sounds[j] = s
        sounds.insert(rest, at: j + 1)
        items[i + 1].wire = rest.id
        for k in overlays.indices where overlays[k].wire == wire && overlays[k].atS >= cut - 1e-9 { overlays[k].wire = rest.id }
    }

    /// The sounds apart of the clip `whole`, cut in two at second `cut` of its clip: one that plays across the cut is
    /// cut there too, a frame or more each side, its first part the first half's and the rest, a new sound, the
    /// second half's; one that plays only before the cut, or only after it (or within a frame of that), goes whole to
    /// that half.
    private mutating func cutSounds(of whole: Item, at cut: Double, first: String, second: String, fade: CutFade) {
        claimSounds(for: whole.id, key: whole.key, inS: whole.inS, outS: whole.outS)
        var j = 0
        while j < sounds.count {
            var s = sounds[j]
            guard s.owner == whole.id else {
                j += 1
                continue
            }
            let shortest = frame * s.speed
            guard cut - s.inS >= shortest, s.outS - cut >= shortest else {
                // Whole, to the half that plays the most of it.
                sounds[j].owner = cut - s.inS >= s.outS - cut ? first : second
                j += 1
                continue
            }
            var rest = s
            rest.id = Self.newID()
            rest.owner = second
            rest.atS += (cut - s.inS) / s.speed
            rest.inS = cut
            s.outS = cut
            s.owner = first
            let lengths = Self.cutFades(fadeIn: s.fadeIn, fadeOut: s.fadeOut)
            s.fadeIn = min(s.fadeIn, s.duration)
            rest.fadeOut = min(rest.fadeOut, rest.duration)
            s.fadeOut = fade.fadesLeft ? min(lengths.left, s.duration - s.fadeIn) : 0
            rest.fadeIn = fade.fadesRight ? min(lengths.right, rest.duration - rest.fadeOut) : 0
            sounds[j] = s
            sounds.insert(rest, at: j + 1)
            j += 2
        }
    }

    /// A picture's or a title's cut as it is kept: from 0, for as long as it shows, at no speed of its own. One read
    /// with a cut from later or a speed (written before this was held) keeps the length it showed for.
    static func still(_ inS: inout Double, _ outS: inout Double, _ speed: inout Double) {
        let length = (outS - inS) / speed
        if length.isFinite, length > 0 { (inS, outS) = (0, length) }
        speed = 1
    }
}

/// The projects, a JSON file each, in a folder (the phone's Documents/Projects).
// MARK: The frame's shape

extension Project {
    /// The frame of Tonalité's camera at its open gate (the owner's takes: 4216 × 3016), for a timeline with no clip
    /// yet to take the shape from.
    public static let cameraFrame = (width: 4216, height: 3016)

    /// A shape for the frame (the owner, 2026-12-15: "the open gate ratio, landscape and portrait 16:9, 1:1, or
    /// just a custom aspect ratio"). Not stored: read from the width and height, with the camera's frame to tell
    /// the open gate.
    public enum Shape: String, CaseIterable, Sendable {
        /// The camera's frame held level, and held upright (the owner, 2026-12-16: a portrait open gate video was
        /// cropped by the landscape one).
        case openGate, openGatePortrait, landscape, portrait, square, custom

        public var label: String {
            switch self {
            case .openGate: "Open gate"
            case .openGatePortrait: "Open gate, portrait"
            case .landscape: "Landscape 16:9"
            case .portrait: "Portrait 9:16"
            case .square: "Square 1:1"
            case .custom: "Custom"
            }
        }
    }

    /// The shape `width` × `height` is, against the open gate's frame.
    public static func shape(width: Int, height: Int, openGate: (width: Int, height: Int) = cameraFrame) -> Shape {
        guard width > 0, height > 0 else { return .custom }
        let r = Double(width) / Double(height)
        func near(_ x: Double) -> Bool { abs(r - x) < 0.005 }
        if near(Double(openGate.width) / Double(openGate.height)) { return .openGate }
        if near(Double(openGate.height) / Double(openGate.width)) { return .openGatePortrait }
        if near(16.0 / 9) { return .landscape }
        if near(9.0 / 16) { return .portrait }
        if near(1) { return .square }
        return .custom
    }

    /// A frame of `shape` with its long edge `longEdge` pixels (the open gate's own ratio from `openGate`), both
    /// sides even. A custom shape keeps the frame as it is.
    public static func frame(_ shape: Shape, longEdge: Int, openGate: (width: Int, height: Int) = cameraFrame,
                             current: (width: Int, height: Int)) -> (width: Int, height: Int) {
        func even(_ x: Double) -> Int { max(16, Int((x / 2).rounded(.toNearestOrEven)) * 2) }
        let long = even(Double(longEdge))
        switch shape {
        case .openGate: return (long, even(Double(long) * Double(openGate.height) / Double(openGate.width)))
        case .openGatePortrait: return (even(Double(long) * Double(openGate.height) / Double(openGate.width)), long)
        case .landscape: return (long, even(Double(long) * 9 / 16))
        case .portrait: return (even(Double(long) * 9 / 16), long)
        case .square: return (long, long)
        case .custom: return (even(Double(current.width)), even(Double(current.height)))
        }
    }

    public var shape: Shape { Self.shape(width: width, height: height) }
    public var longEdge: Int { max(width, height) }
    /// The frame's ratio as words: "16:9", "4:3", "1.40:1".
    public var ratioLabel: String {
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let g = max(1, gcd(width, height))
        let (a, b) = (width / g, height / g)
        return a <= 32 && b <= 32 ? "\(a):\(b)" : String(format: "%.2f:1", Double(width) / Double(height))
    }

    /// The frame rates offered.
    public static let frameRates = [24, 25, 30, 48, 50, 60, 120]
}

// MARK: The export's encoding

/// The colour the storyline is composed in and the export is tagged with. The grade renders for its headroom:
/// HLG and PQ for a 1000 cd/m² screen over reference white at 203 (ITU-R BT.2408), Rec. 709 with none.
public enum ColourSpace: String, Codable, CaseIterable, Sendable {
    case hlg = "rec2100-hlg"
    case pq = "rec2100-pq"
    case sdr = "rec709"

    public var label: String {
        switch self {
        case .hlg: "Rec. 2100 HLG"
        case .pq: "Rec. 2100 PQ"
        case .sdr: "Rec. 709 (SDR)"
        }
    }

    public var short: String {
        switch self {
        case .hlg: "HLG"
        case .pq: "PQ"
        case .sdr: "SDR"
        }
    }

    public var isHDR: Bool { self != .sdr }
    /// What the screen holds above reference white, as the grade develops for it.
    public var headroom: Double { isHDR ? 1000.0 / 203.0 : 1 }
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case hevc
    case h264
    case proRes422 = "prores-422"
    case proRes422HQ = "prores-422-hq"
    case proRes4444 = "prores-4444"

    public var label: String {
        switch self {
        case .hevc: "HEVC (10-bit)"
        case .h264: "H.264 (8-bit)"
        case .proRes422: "ProRes 422"
        case .proRes422HQ: "ProRes 422 HQ"
        case .proRes4444: "ProRes 4444"
        }
    }

    public var short: String {
        switch self {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .proRes422: "ProRes 422"
        case .proRes422HQ: "ProRes 422 HQ"
        case .proRes4444: "ProRes 4444"
        }
    }

    public var bits: Int { self == .h264 ? 8 : self == .proRes4444 ? 12 : 10 }
    /// Whether the bit rate is chosen (ProRes has its own).
    public var hasBitRate: Bool { self == .hevc || self == .h264 }
}

public enum AudioCodec: String, Codable, CaseIterable, Sendable {
    case aac
    case pcm

    public var label: String {
        switch self {
        case .aac: "AAC"
        case .pcm: "Linear PCM (24-bit)"
        }
    }
}

/// How a timeline's export is written, and how its clips meet its frame.
public struct Encoding: Codable, Equatable, Sendable {
    public var colour: ColourSpace = .hlg
    public var video: VideoCodec = .hevc
    /// Megabits a second for HEVC and H.264; 0 is automatic (`automaticMbps`).
    public var videoMbps = 0
    public var audio: AudioCodec = .aac
    public var sampleRate = 48000
    /// Kilobits a second for AAC.
    public var audioKbps = 256
    /// A clip of another shape fills the frame, cropped about its middle, instead of fitting into it with black
    /// around.
    public var fill = false
    /// An A/B for the owner's eye (2026-12-17: "SDR, before external drive with an A/B"): how an SDR clip, picture
    /// or title sits in an HDR timeline. A, false: as the colour conversion gives it, its white at reference white,
    /// its middle tones darker by HLG's system gamma (1.2). B, true: its middle tones kept as on an SDR screen (its
    /// light raised to the power 1/1.2 before the conversion), as the web places SDR (libplacebo, white at
    /// 203 cd/m²). Saved as `sdr_as_on_sdr`; the phone's own until the owner chooses.
    public var sdrAsOnSDR = false

    public init(colour: ColourSpace = .hlg, video: VideoCodec = .hevc, videoMbps: Int = 0, audio: AudioCodec = .aac,
                sampleRate: Int = 48000, audioKbps: Int = 256, fill: Bool = false, sdrAsOnSDR: Bool = false) {
        self.colour = colour
        self.video = video
        self.videoMbps = videoMbps
        self.audio = audio
        self.sampleRate = sampleRate
        self.audioKbps = audioKbps
        self.fill = fill
        self.sdrAsOnSDR = sdrAsOnSDR
    }

    public static let sampleRates = [44100, 48000, 96000]
    public static let audioKbpsChoices = [128, 192, 256, 320]
    public static let videoMbpsChoices = [10, 20, 35, 50, 80, 120, 200]

    /// The bit rate when none is chosen: about a tenth of a bit a pixel a frame for HEVC (4K at 60: 50 Mb/s, as the
    /// iPhone records), half as much again for H.264.
    public static func automaticMbps(width: Int, height: Int, fps: Double, codec: VideoCodec) -> Int {
        let perPixel = codec == .h264 ? 0.15 : 0.1
        return max(2, Int((Double(width * height) * fps * perPixel / 1e6).rounded()))
    }

    public func mbps(width: Int, height: Int, fps: Double) -> Int {
        videoMbps > 0 ? videoMbps : Self.automaticMbps(width: width, height: height, fps: fps, codec: video)
    }
}

public struct ProjectStore: Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func url(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }

    /// Every project that reads, the last saved first.
    public func list() -> [Project] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { try? read($0) }
            .sorted { $0.updated > $1.updated }
    }

    public func get(_ id: String) throws -> Project {
        guard Project.isID(id) else { throw CocoaError(.fileReadInvalidFileName) }
        return try read(url(id))
    }

    /// A project's file read; one saved before items and sounds kept their ids is written again with the ids just
    /// made (its `updated` as it was), so they stay the same from one read to the next.
    private func read(_ file: URL) throws -> Project {
        let data = try Data(contentsOf: file)
        let p = try JSONDecoder().decode(Project.self, from: data)
        if Self.lacksIDs(data) { try? Self.encoder.encode(p).write(to: file, options: .atomic) }
        return p
    }

    /// Some item, sound or overlay of the project's JSON has no `id`.
    static func lacksIDs(_ data: Data) -> Bool {
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let entries = ((top["items"] as? [Any]) ?? []) + ((top["audio"] as? [Any]) ?? []) + ((top["overlays"] as? [Any]) ?? [])
        return entries.contains { (($0 as? [String: Any])?["id"] as? String) == nil }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    /// Saves, stamped now; atomically, as the web does (a temporary file renamed over the old one).
    @discardableResult
    public func save(_ project: Project, now: Date = Date()) throws -> Project {
        guard Project.isID(project.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        var p = project
        p.updated = UInt64(now.timeIntervalSince1970 * 1000)
        try Self.encoder.encode(p).write(to: url(p.id), options: .atomic)
        return p
    }

    public func delete(_ id: String) throws {
        guard Project.isID(id) else { return }
        try FileManager.default.removeItem(at: url(id))
    }
}

// MARK: Speed and fades (the owner, 2026-12-17)

extension Project {
    /// The speeds a clip may play at: a tenth to sixteen times.
    public static let speeds: ClosedRange<Double> = 0.1...16
    /// The speeds offered first.
    public static let speedChoices = [0.25, 0.5, 0.75, 1, 1.5, 2, 4]

    /// A speed in words (the owner, 2026-12-17): ¼×, ½× and ¾× as fractions, a whole number without decimals, any
    /// other as it is ("1.5×"). The menu, a clip's title and History's words alike, on the phone, the web and the
    /// server.
    public static func speedLabel(_ s: Double) -> String {
        let fractions: [Double: String] = [0.25: "¼", 0.5: "½", 0.75: "¾"]
        if let f = fractions[s] { return f + "×" }
        if s == s.rounded() { return "\(Int(s))×" }
        var text = String(format: "%.2f", s)
        while text.hasSuffix("0") { text.removeLast() }
        return text + "×"
    }
    /// The fade lengths offered, seconds.
    public static let fadeChoices = [0.0, 0.25, 0.5, 1, 2]

    /// Item `index` played at `speed`, its cut kept (its length on the timeline changes), its fades kept within it.
    /// Nothing for a picture, which has no film to play faster: its length is its own.
    public mutating func setSpeed(_ index: Int, _ speed: Double) {
        guard items.indices.contains(index), items[index].kind == .video, speed.isFinite else { return }
        items[index].speed = Self.speeds.clamp(speed)
        var e = items[index]
        Self.keepFades(&e.fadeIn, &e.fadeOut, within: e.duration)
        items[index] = e
    }

    /// Item `index`'s fades, kept within its length (each at most all of it, both together too).
    public mutating func setFades(_ index: Int, in fadeIn: Double? = nil, out fadeOut: Double? = nil) {
        guard items.indices.contains(index) else { return }
        if let fadeIn { items[index].fadeIn = max(0, fadeIn) }
        if let fadeOut { items[index].fadeOut = max(0, fadeOut) }
        var e = items[index]
        Self.keepFades(&e.fadeIn, &e.fadeOut, within: e.duration)
        items[index] = e
    }

    public mutating func setSoundFades(_ index: Int, in fadeIn: Double? = nil, out fadeOut: Double? = nil) {
        guard sounds.indices.contains(index) else { return }
        if let fadeIn { sounds[index].fadeIn = max(0, fadeIn) }
        if let fadeOut { sounds[index].fadeOut = max(0, fadeOut) }
        var e = sounds[index]
        Self.keepFades(&e.fadeIn, &e.fadeOut, within: e.duration)
        sounds[index] = e
    }

    public mutating func setOverlayFades(_ index: Int, in fadeIn: Double? = nil, out fadeOut: Double? = nil) {
        guard overlays.indices.contains(index) else { return }
        if let fadeIn { overlays[index].fadeIn = max(0, fadeIn) }
        if let fadeOut { overlays[index].fadeOut = max(0, fadeOut) }
        var e = overlays[index]
        Self.keepFades(&e.fadeIn, &e.fadeOut, within: e.duration)
        overlays[index] = e
    }

    static func keepFades(_ fadeIn: inout Double, _ fadeOut: inout Double, within length: Double) {
        fadeIn = min(fadeIn, length)
        fadeOut = min(fadeOut, length)
        // Longer than the piece by more than the last places of a sum: fades that fill their piece, kept within it
        // once, came out a hair shorter each time they were looked at again (a trim that moved nothing changed them,
        // and History named the step "Fades").
        if fadeIn + fadeOut > length * (1 + 1e-12) {
            let k = length / (fadeIn + fadeOut)
            (fadeIn, fadeOut) = (fadeIn * k, fadeOut * k)
        }
    }

    /// How much of a picture or a sound shows `t` seconds into a stretch `length` long that fades in and out
    /// over `fadeIn` and `fadeOut`: 0 to 1.
    public static func faded(at t: Double, length: Double, fadeIn: Double, fadeOut: Double) -> Double {
        var k = 1.0
        if fadeIn > 0 { k = min(k, t / fadeIn) }
        if fadeOut > 0 { k = min(k, (length - t) / fadeOut) }
        return min(max(k, 0), 1)
    }
}

extension ClosedRange where Bound == Double {
    func clamp(_ x: Double) -> Double { Swift.min(Swift.max(x, lowerBound), upperBound) }
}

// MARK: Between the storyline and the lanes (the owner, 2026-12-17: "more flexible in how it allows me to place clips")

extension Project {
    /// A picture added into the storyline at `index`, shown for `seconds`.
    public mutating func addPicture(key: String, seconds: Double = Project.pictureSeconds, at index: Int? = nil) {
        var item = Item(key: key, inS: 0, outS: max(seconds, frame))
        item.kind = .picture
        items.insert(item, at: min(max(0, index ?? items.count), items.count))
    }

    /// Storyline item `index` taken out and laid on `lane` from `atS`, its cut, speed, place in the frame and fades
    /// kept; a clip whose sound is apart stays silent there, its sound playing from its row (the owner, 2026-12-17).
    /// The overlay's index.
    @discardableResult
    public mutating func itemToLane(_ index: Int, at atS: Double, lane: Int, anywhere: Bool = false) -> Int? {
        guard items.indices.contains(index) else { return nil }
        let at = anywhere ? atS : max(0, atS)
        // What is wired to it goes where it goes (the sound and the lane videos on the same wire), unless another
        // storyline clip holds them.
        if let wire = items[index].wire, sounds.contains(where: { $0.id == wire }), wired(to: wire).items.count == 1 {
            shiftGroup(wire, by: at - starts[index])
        }
        let it = items.remove(at: index)
        var o = Overlay(kind: it.kind, key: it.key, inS: it.inS, outS: it.outS, atS: at)
        o.wire = it.wire
        (o.speed, o.soundApart, o.transform, o.from) = (it.speed, it.soundApart, it.transform, it.from)
        (o.fadeIn, o.fadeOut) = (it.fadeIn, it.fadeOut)
        o.level = it.level
        if o.kind != .video {
            Self.still(&o.inS, &o.outS, &o.speed)
            o.soundApart = false
        }
        // Its sounds apart follow it: they are the lane clip's now.
        if o.soundApart {
            claimSounds(for: it.id, key: it.key, inS: it.inS, outS: it.outS)
            for j in sounds.indices where sounds[j].owner == it.id { sounds[j].owner = o.id }
        }
        overlays.append(o)
        place(overlays.count - 1, lane: lane)
        compactLanes()
        return overlays.count - 1
    }

    /// Overlay `index`'s speed (a video's): its cut kept, its length changed, moved off a neighbour it would overlap.
    /// Nothing where, slower and longer, it would have no lane left to go to.
    public mutating func setOverlaySpeed(_ index: Int, _ speed: Double) {
        guard overlays.indices.contains(index), overlays[index].kind == .video, speed.isFinite else { return }
        var e = overlays[index]
        e.speed = Self.speeds.clamp(speed)
        Self.keepFades(&e.fadeIn, &e.fadeOut, within: e.duration)
        guard let lane = freeLane(from: e.lane, e.atS, e.endS, except: index) else { return }
        e.lane = lane
        overlays[index] = e
        compactLanes()
    }

    /// Overlay `index` (a clip or a picture) put into the storyline at `place`, its cut, speed, sound apart, place in
    /// the frame and fades kept. Nothing for a title. The item's index.
    @discardableResult
    public mutating func laneToStoryline(_ index: Int, at place: Int) -> Int? {
        guard overlays.indices.contains(index), overlays[index].kind != .title else { return nil }
        let o = overlays.remove(at: index)
        compactLanes()
        var item = Item(key: o.key, inS: o.inS, outS: o.outS)
        item.kind = o.kind
        item.transform = o.transform
        item.from = o.from
        (item.speed, item.soundApart) = (o.speed, o.soundApart)
        (item.fadeIn, item.fadeOut) = (o.fadeIn, o.fadeOut)
        item.level = o.level
        // Its sounds apart follow it: they are the storyline clip's now.
        if o.soundApart {
            claimSounds(for: o.id, key: o.key, inS: o.inS, outS: o.outS)
            for j in sounds.indices where sounds[j].owner == o.id { sounds[j].owner = item.id }
        }
        item.wire = o.wire
        let i = min(max(0, place), items.count)
        items.insert(item, at: i)
        // The first storyline clip on its wire holds the sound from now on: the rest of the wire comes to where it is.
        if let wire = o.wire, sounds.contains(where: { $0.id == wire }), wired(to: wire).items.count == 1 {
            shiftGroup(wire, by: anchor(i) - (o.atS - o.inS / o.speed))
        }
        return i
    }
}
