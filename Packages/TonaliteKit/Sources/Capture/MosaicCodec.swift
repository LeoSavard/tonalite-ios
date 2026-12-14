// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// Capture now, develop later (docs/research/OPEN-GATE.md, "The mosaic, recorded"). The phone at its hottest cannot
// develop 30 frames a second, so the recorder can keep the sensor's mosaic instead, in two stages:
//
//   capture   each 'btp2' frame's four Bayer planes packed into a 4:2:2 10-bit buffer half as tall as the sensor
//             (mosaic_pack.wgsl: luma the two greens side by side, chroma red and blue, or their differences from
//             their greens, each sensel through a square root), encoded by the hardware HEVC encoder, with the sound, into the take's `mosaic.mov`; beside it
//             `mosaic.json` (`MosaicLayout`) and each frame's gain and colour matrix (`mosaic-frames.jsonl`).
//   develop   when the user chooses, on the phone: the movie decoded, each frame unpacked (mosaic_unpack.wgsl) into
//             the sensels the RAW ingest reads, developed by `RawDeveloper` at its full precision, and written as HLG
//             with the sound into `developed.mov` (`MosaicDevelop`).
//
// The packing is lossy twice over: the square root's codes, then HEVC. The pixels are all the WGSL's.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import CoreVideo
import Foundation
import Metal
import Video
import MetalKernels
import RawIngest
#if os(iOS)
import os
#endif

/// What a take's chroma plane holds (mosaic_pack.wgsl).
public enum MosaicChroma: String, Codable, Sendable, CaseIterable {
    /// Red and blue, each through the curve: every take before version 3.
    case values
    /// Each as its difference from its four greens' codes, as JPEG XS and CineForm RAW decorrelate a mosaic: a lab
    /// setting until the phone's HEVC has measured it (docs/research/OPEN-GATE.md, "12 bits in 10: the curve").
    case differences
}

/// How a take's mosaic lies in its movie's frames.
public enum MosaicArrangement: String, Codable, Sendable, CaseIterable {
    /// Its four Bayer planes, in a 4:2:2 frame half as tall as the sensor (mosaic_pack.wgsl): every take written
    /// before the picture existed.
    case planes
    /// The mosaic as a picture: every sensel where the sensor has it, on a luma plane the sensor's size, with a
    /// neutral 4:2:0 chroma plane. A grey picture of the scene that any player shows, the sensor's 2 × 2 pattern in
    /// it where the scene has colour; the develop reads the mosaic from it as from the planes.
    case picture
}

/// How a take's mosaic is packed into its movie: `mosaic.json`, beside it.
public struct MosaicLayout: Codable, Sendable, Equatable {
    /// 4 for the mosaic as a picture (`arrangement`); 3 since the chroma plane may hold differences (`chroma`); 2
    /// since the curve has its zero (`curveZero`), a version 1 take's being 0.
    public var version = 3
    /// The sensor's frame: 4224 × 3024 for the main camera.
    public var sensorWidth: Int
    public var sensorHeight: Int
    /// `ProResRAW_BayerPattern`: 3, BGGR.
    public var pattern: Int
    /// The camera's levels, as its frames give them.
    public var black: Float
    public var white: Float
    /// What the square root is taken of: (sensel − `zero`) / (`fullScale` − `zero`), clamped to 0…1.
    public var fullScale: Float = 4095
    /// Where the square root starts, in sensels: `black` less `noiseOffset`. Absent (0) in a version 1 take.
    public var curveZero: Float?
    /// The 10-bit codes for `zero` and for `fullScale`: video range, which the encoder keeps clear of its limits.
    public var lumaRange: [Float] = [64, 940]
    /// The same for red and blue; holding differences, the codes they fill, their middle for none.
    public var chromaRange: [Float] = [64, 960]
    /// What the chroma plane holds: absent (`values`) before version 3.
    public var chroma: MosaicChroma?
    /// How the mosaic lies in the movie: the four planes when absent.
    public var arrangement: MosaicArrangement?
    /// Holding differences: how many of the luma plane's codes either way they are kept as they are; beyond, they
    /// are squeezed so that the largest there can be reaches `chromaRange`'s ends, and none is clipped.
    public var differenceKnee: Float?
    /// What the develop multiplies the sensels by: 16 puts the camera's 16 and 4095 at 256 and 65520, the clean
    /// decoder's scale, keeping the fractions the curve gives back.
    public var developScale: Float = 16
    public var fps: Int
    /// The rate the developed movie plays at, when it is not `fps`: a take recorded slower than it plays
    /// (undercranked: what moves goes faster) or faster (overcranked: slower). The mosaic keeps the frames' own times
    /// and the sound; the developed movie has no sound then.
    public var playbackFps: Int?
    /// The rate the developed movie plays at.
    public var playsAt: Int { playbackFps ?? fps }
    /// Degrees clockwise a player turns the picture upright (the developed movie's track says so).
    public var rotation: Int
    /// The movie: twice a Bayer plane wide, one plane tall.
    public var movieWidth: Int
    public var movieHeight: Int
    public var codec: String
    public var bitsPerSecond: Int
    public var packing = Self.valuesPacking
    /// The mosaic movie's name in the take: the date and time its recording began, where it began, with the extension
    /// `.mosaic` (`20261213-101530.mosaic`; the owner's choice, 2026-12-12), so it is never taken for a movie to play.
    /// It is a QuickTime movie: open it with `MosaicLayout.asset`. Absent in a take written before then, whose movie is
    /// `mosaic.mov`.
    public var movie: String?

    static let valuesPacking = "4:2:2 10-bit video range; luma: green of the even rows | green of the odd rows; chroma: (red, blue); "
        + "code = range.0 + sqrt(clamp((sensel − curveZero) / (fullScale − curveZero), 0, 1)) × (range.1 − range.0)"
    static let differencesPacking = "4:2:2 10-bit; luma: green of the even rows | green of the odd rows, "
        + "code = lumaRange.0 + sqrt(clamp((sensel − curveZero) / (fullScale − curveZero), 0, 1)) × (lumaRange.1 − lumaRange.0); "
        + "chroma: (red, blue), each mid(chromaRange) + squeeze(code(sensel) − mean of the rounded codes of its four greens), "
        + "code(sensel) unrounded, squeeze(d) = d up to ±differenceKnee, beyond it scaled so that ±(lumaRange.1 − lumaRange.0) "
        + "reaches chromaRange's ends; at the frame's edges a missing green is the one opposite it"

    /// Holding differences, the codes the chroma plane's fill: those a 10-bit codec keeps, 512 for none…
    public static let differencesRange: [Float] = [4, 1020]
    /// …and the knee beyond which they are squeezed: past what the main camera's frames reach in 999 sensels of
    /// 1000, even in saturated light at night (−169…370 codes at worst; docs/research/OPEN-GATE.md). Beyond it a
    /// step is four codes, where a strongly saturated light would otherwise be clipped.
    public static let differencesKnee: Float = 384

    /// How far below black the square root starts, in sensels: the sensor's read noise over its shot-noise gain
    /// (variance r + a × level: r / a), so that the curve is the noise's generalised Anscombe transform and every
    /// code is the same fraction of the noise from black to white. Measured on the main camera's frames, 0.95 / 0.15
    /// ≈ 6 at ISO 5204, 6 to 13 in daylight (docs/research/OPEN-GATE.md, "12 bits in 10: the curve").
    public static let noiseOffset: Float = 6

    public init(frame: Btp2Frame, fps: Int, rotation: Int, codec: Codec, bitsPerSecond: Int, chroma: MosaicChroma = .values,
                arrangement: MosaicArrangement = .planes) {
        (sensorWidth, sensorHeight, pattern, black, white) = (frame.width, frame.height, frame.pattern, frame.black, frame.white)
        (self.fps, self.rotation, self.codec, self.bitsPerSecond) = (fps, rotation, codec.rawValue, bitsPerSecond)
        (movieWidth, movieHeight) = (frame.width, frame.height / 2)
        curveZero = max(frame.black - Self.noiseOffset, 0)
        if arrangement == .picture {
            (version, self.arrangement, movieHeight, packing) = (4, .picture, frame.height, Self.picturePacking)
            return
        }
        self.chroma = chroma
        if chroma == .differences {
            (chromaRange, differenceKnee, packing) = (Self.differencesRange, Self.differencesKnee, Self.differencesPacking)
        }
    }

    static let picturePacking = "4:2:0 10-bit video range, the sensor's size; luma: every sensel where the sensor has it (BGGR); "
        + "chroma: neutral, the middle of its range; each sensel through the square root of (sensel − curveZero) over "
        + "(fullScale − curveZero), onto lumaRange"

    /// The mosaic as a picture.
    public var isPicture: Bool { arrangement == .picture }

    /// The movie's chroma: 4:2:2 for the four planes, 4:2:0 for the picture.
    public var movieChroma: Chroma { isPicture ? .c420 : .c422 }

    /// Where the square root starts: 0 for a take written before it was recorded (version 1).
    public var zero: Float { curveZero ?? 0 }

    /// What the chroma plane holds: `values` for a take written before it was recorded.
    public var chromaPacking: MosaicChroma { chroma ?? .values }

    public var planeSize: (width: Int, height: Int) { (sensorWidth / 2, sensorHeight / 2) }

    public static let fileName = "mosaic.json"
    public static let framesName = "mosaic-frames.jsonl"
    /// The mosaic movie's extension: a QuickTime movie of the sensor's mosaic, not a picture to show.
    public static let movieExtension = "mosaic"
    /// The movie's name in a take written before the `.mosaic` name (`movie` absent).
    public static let legacyMovieName = "mosaic.mov"

    /// The movie's name for a recording that began at `date`, in the phone's time zone: `yyyyMMdd-HHmmss.mosaic`.
    public static func movieName(recordedAt date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "\(f.string(from: date)).\(movieExtension)"
    }

    /// The movie's name in this take.
    public var movieName: String { movie ?? Self.legacyMovieName }

    /// The movie in the take folder `take`.
    public func movieURL(_ take: URL) -> URL { take.appendingPathComponent(movieName) }

    /// The movie of the take folder `take`, from its layout; `mosaic.mov` where there is none to read.
    public static func movieURL(_ take: URL) -> URL {
        ((try? read(take))?.movieName).map { take.appendingPathComponent($0) } ?? take.appendingPathComponent(legacyMovieName)
    }

    /// The movie as an asset. AVFoundation knows a file's type by its extension, and `.mosaic` is ours: it is told
    /// the file is a QuickTime movie, which it is.
    public static func asset(_ url: URL) -> AVURLAsset {
        MovieInfo.asset(url)
    }

    public static func read(_ take: URL) throws -> MosaicLayout {
        try JSONDecoder().decode(MosaicLayout.self, from: Data(contentsOf: take.appendingPathComponent(fileName)))
    }

    public func write(_ take: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: take.appendingPathComponent(Self.fileName))
    }

    /// `MosaicParams` (`shaders/uniforms/mosaic_params.wgsl`): for packing as they are; for unpacking, the sensel
    /// written first (`Btp2Frame.origin`) and the size written (the developed frame's).
    public func params(origin: (Int, Int) = (0, 0), outSize: (Int, Int) = (0, 0)) -> Uniform {
        var u = Uniform("MosaicParams")
        u.set("plane_size", [UInt32(planeSize.width), UInt32(planeSize.height)])
        u.set("origin", [UInt32(origin.0), UInt32(origin.1)])
        u.set("out_size", [UInt32(outSize.0), UInt32(outSize.1)])
        u.set("full_scale", fullScale)
        u.set("out_scale", developScale)
        u.set("luma_range", lumaRange)
        u.set("chroma_range", chromaRange)
        u.set("curve_zero", zero)
        u.set("differences", UInt32(chromaPacking == .differences && !isPicture ? 1 : 0))
        u.set("difference_knee", differenceKnee ?? 0)
        u.set("picture", UInt32(isPicture ? 1 : 0))
        return u
    }

    /// The format the capture stage's movie is written in. `keyFrameSeconds`: the longest the encoder may go between
    /// frames that stand alone; at a low frame rate a second is few frames, and longer makes a smaller movie of a
    /// scene that holds still.
    public static func movieFormat(bitsPerSecond: Int, audio: AudioFormat, keyFrameSeconds: Double = 1,
                                   arrangement: MosaicArrangement = .planes) -> MovieFormat {
        var f = MovieFormat()
        f.codec = arrangement == .picture ? .hevc : .hevc422
        f.bitsPerSecond = bitsPerSecond
        f.keyFrameSeconds = keyFrameSeconds
        f.audio = audio
        return f
    }
}

/// What the develop needs of each frame that its buffer does not keep: `mosaic-frames.jsonl`, one line a frame written.
public struct MosaicFrame: Codable, Sendable {
    /// The frame's time in the movie, seconds from its first frame.
    public var t: Double
    public var gain: Float
    /// `ProResRAW_ColorMatrix`, row-major.
    public var matrix: [Float]

    public init(t: Double, frame: Btp2Frame) { (self.t, gain, matrix) = (t, frame.gain, frame.cameraToXYZ) }
}

/// Writes `mosaic-frames.jsonl` as the frames are written; from one queue at a time.
public final class MosaicFrameLog {
    private let handle: FileHandle?
    private var buffer = Data()
    public private(set) var count = 0

    public init(take: URL) {
        let url = take.appendingPathComponent(MosaicLayout.framesName)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
    }

    public func write(_ f: MosaicFrame) {
        guard var line = try? JSONEncoder().encode(f) else { return }
        line.append(0x0a)
        buffer.append(line)
        count += 1
        if buffer.count > 64 * 1024 { flush() }
    }

    public func flush() {
        guard !buffer.isEmpty else { return }
        try? handle?.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    public func close() {
        flush()
        try? handle?.close()
    }

    public static func read(_ take: URL) throws -> [MosaicFrame] {
        let text = try String(contentsOf: take.appendingPathComponent(MosaicLayout.framesName), encoding: .utf8)
        let d = JSONDecoder()
        return text.split(separator: "\n").compactMap { try? d.decode(MosaicFrame.self, from: Data($0.utf8)) }
    }
}

/// The capture stage's GPU work: a 'btp2' frame → the planes of a buffer from the mosaic movie's writer.
public final class MosaicPacker {
    public let kernels: Kernels
    public let layout: MosaicLayout
    private let params: Uniform
    public static let kernelNames = ["mosaic_pack"]

    public init(kernels: Kernels, layout: MosaicLayout) {
        (self.kernels, self.layout) = (kernels, layout)
        params = layout.params()
    }

    /// `words`: the frame's rows as 32-bit words (`r32Uint`); `luma`, `chroma`: the buffer's planes (Biplanar.planes).
    public func encode(_ cmd: MTLCommandBuffer, words: MTLTexture, luma: MTLTexture, chroma: MTLTexture) {
        precondition(luma.width == layout.movieWidth && luma.height == layout.movieHeight, "the luma plane is not the mosaic's size")
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        let p = layout.planeSize
        kernels.dispatch("mosaic_pack", enc, uniforms: [params], textures: [words, luma, chroma], grid: (p.width, p.height))
        enc.endEncoding()
    }
}

/// The develop stage: a take's `mosaic.mov` → `developed.mov`, offline, on the thread that calls `run`.
public final class MosaicDevelop {
    public let take: URL
    public let layout: MosaicLayout
    public let frames: [MosaicFrame]
    private let kernels: Kernels

    public static let outputName = "developed.mov"
    public static let statsName = "develop.json"

    /// Why a develop stopped before its end. Either way the segments finished so far are kept (`Checkpoint`): the
    /// next develop of the take with the same settings goes on from the last of them.
    public enum Stop: Error, CustomStringConvertible {
        /// The caller asked it to (`progress` returned false).
        case cancelled
        /// The GPU refused the work: the app is in the background without the GPU's permission. Run it again in the
        /// foreground.
        case gpuRefused(String)
        public var description: String {
            switch self {
            case .cancelled: return "cancelled"
            case .gpuRefused(let s): return "the GPU refused the work (\(s))"
            }
        }
    }

    public struct Progress: Sendable {
        public var frame = 0
        public var frames = 0
        /// Frames a second, over the last few seconds.
        public var fps = 0.0
        public var gpuMs = 0.0
        /// Frames on the GPU at once at most, now (`depth`).
        public var depth = 0
    }

    /// A develop's checkpoint, `developed.partial/progress.json`: the movie so far, in segments of about ten seconds,
    /// each a movie of its own, written as each is finished. A develop stopped (by the user, by the system, by the app
    /// leaving the front or being closed) goes on from the end of the last segment; when the take is done, the
    /// segments are joined without being encoded again (`join`), with the mosaic's sound.
    public struct Checkpoint: Codable, Equatable, Sendable {
        /// What the segments were developed with (the movie's format, the developer's settings, the take's layout): a
        /// develop with anything else starts again from the take's first frame.
        public var key: String
        /// The mosaic's first frame's time: value and timescale.
        public var first: [Int64]
        public var segments: [Segment] = []
        /// How many times the take's develop was started.
        public var runs = 0

        public struct Segment: Codable, Equatable, Sendable {
            public var file: String
            public var frames: Int
            /// Its first frame's time, and the time of the frame after its last, in the mosaic's: value and timescale.
            public var start: [Int64]
            public var end: [Int64]
        }

        public var frames: Int { segments.reduce(0) { $0 + $1.frames } }
    }

    public static let partialName = "developed.partial"
    public static let checkpointName = "progress.json"
    /// How long a segment is, in seconds of the take: what a stopped develop does again at most.
    public var segmentSeconds = 10.0
    /// Frames on the GPU at once, at most: while they are developed the next is decoded, and the oldest, once done,
    /// is given to the encoder. Fewer while the phone is hot (`depth`).
    public var framesInFlight = 3

    /// Frames on the GPU at once now: `framesInFlight`, or one when the phone is hot (serious or critical) or when
    /// memory runs short.
    func depth() -> Int {
        var most: Int
        switch ProcessInfo.processInfo.thermalState {
        // Serious: one. On the phone, hot (2026-12-12), two at once were no faster than one (full size 24.5 frames a
        // second against 26.1; combined 35.6 against 35.8), and each frame in flight holds memory and makes heat.
        case .critical, .serious: most = 1
        default: most = max(1, framesInFlight)
        }
        // Each frame in flight holds its decoded mosaic and its developed frame (about 80 MB at full size): with
        // less than a gigabyte left before iOS ends the app, one at a time.
        if let left = Self.memoryLeft(), left < 1_000_000_000 { most = 1 }
        return most
    }

    /// The memory the app may still take before iOS ends it, on the phone; nil elsewhere.
    static func memoryLeft() -> Int? {
        #if os(iOS)
        let left = os_proc_available_memory()
        return left > 0 ? Int(left) : nil
        #else
        return nil
        #endif
    }

    /// The take's checkpoint, if a develop of it stopped before its end.
    public static func checkpoint(_ take: URL) -> Checkpoint? {
        let url = take.appendingPathComponent(partialName).appendingPathComponent(checkpointName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Checkpoint.self, from: data)
    }

    private static func save(_ c: Checkpoint, in dir: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(c).write(to: dir.appendingPathComponent(checkpointName), options: .atomic)
    }

    private static func time(_ v: [Int64]) -> CMTime { CMTime(value: v[0], timescale: CMTimeScale(v[1])) }
    private static func value(_ t: CMTime) -> [Int64] { [t.value, Int64(t.timescale)] }

    public init(kernels: Kernels, take: URL) throws {
        (self.kernels, self.take) = (kernels, take)
        layout = try MosaicLayout.read(take)
        frames = (try? MosaicFrameLog.read(take)) ?? []
    }

    /// A take that has a mosaic and no developed movie yet.
    public static func needsDeveloping(_ take: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: take.appendingPathComponent(MosaicLayout.fileName).path)
            && fm.fileExists(atPath: MosaicLayout.movieURL(take).path)
            && !fm.fileExists(atPath: take.appendingPathComponent(outputName).path)
    }

    /// The movies a take may hold, developed on the phone: afterwards, beside the mosaic, or while recording.
    public static let filmNames = [outputName, "developed-half.mov", "opengate.mov"]

    /// Every developed movie under `folder`, three folders deep at most, the newest first.
    public static func films(in folder: URL) -> [URL] {
        var out: [(URL, Date)] = []
        func scan(_ dir: URL, depth: Int) {
            guard depth <= 3, let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) else { return }
            for u in items {
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                if v?.isDirectory == true {
                    if u.lastPathComponent != partialName { scan(u, depth: depth + 1) }
                } else if filmNames.contains(u.lastPathComponent) {
                    out.append((u, v?.contentModificationDate ?? .distantPast))
                }
            }
        }
        scan(folder, depth: 0)
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Every take under `folder`, three folders deep at most, whose mosaic is not developed yet, oldest first.
    public static func undeveloped(in folder: URL) -> [URL] {
        var out: [URL] = []
        func scan(_ dir: URL, depth: Int) {
            guard depth <= 3, let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
            if needsDeveloping(dir) { out.append(dir) }
            for u in items where (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { scan(u, depth: depth + 1) }
        }
        scan(folder, depth: 0)
        return out.sorted { $0.path < $1.path }
    }

    /// The frame described as the develop reads it: unpacked sensels, at `developScale` times the camera's levels,
    /// with the gain and matrix of the frame nearest `t`.
    func description(at t: Double) throws -> Btp2Frame {
        let s = layout.developScale
        var gain: Float = 1, matrix: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        if let f = nearest(t) { (gain, matrix) = (f.gain, f.matrix) }
        return try Btp2Frame(width: layout.sensorWidth, height: layout.sensorHeight, pattern: layout.pattern,
                             black: layout.black * s, white: layout.white * s, cameraToXYZ: matrix, gain: gain)
    }

    private var cursor = 0
    /// The frame's line whose time is nearest `t`; the frames come in order, so the search moves forward.
    private func nearest(_ t: Double) -> MosaicFrame? {
        guard !frames.isEmpty else { return nil }
        cursor = min(cursor, frames.count - 1)
        while cursor > 0, frames[cursor].t > t { cursor -= 1 }
        while cursor + 1 < frames.count, abs(frames[cursor + 1].t - t) <= abs(frames[cursor].t - t) { cursor += 1 }
        return frames[cursor]
    }

    /// Develops the take into `developed.mov` in `format`, with the mosaic's sound as it was recorded, and returns what
    /// `develop.json` keeps. `makeDeveloper` makes the developer for a frame's description, at whatever size
    /// (`DevelopChoice.developer`): the one-pass sizes read the mosaic's planes themselves (`mosaic_half_hlg`,
    /// `mosaic_combined_hlg`), any other develop the sensels unpacked from them. `progress` is told now and then and
    /// stops the develop by returning false.
    ///
    /// The movie is written in segments (`Checkpoint`, in `developed.partial/`): a develop stopped for any reason keeps
    /// the segments it finished, and the next one with the same settings starts where they end.
    @discardableResult
    public func run(format asked: MovieFormat, makeDeveloper: (Btp2Frame) throws -> RawDeveloper,
                    progress: (Progress) -> Bool) throws -> [String: Any] {
        // Its own autorelease pool, drained when the take is done (and one for each frame below): the queue develops
        // take after take in one long task, whose pool is never drained, and each take left a frame's worth of the
        // GPU's memory in it (100 MB at full size), until iOS ended the app (2026-12-11).
        try autoreleasepool { try develop(format: asked, makeDeveloper: makeDeveloper, progress: progress) }
    }

    private func develop(format asked: MovieFormat, makeDeveloper: (Btp2Frame) throws -> RawDeveloper,
                         progress: (Progress) -> Bool) throws -> [String: Any] {
        let t0 = Date()
        let fm = FileManager.default
        let asset = MosaicLayout.asset(layout.movieURL(take))
        guard let videoTrack = try awaitValue({ try await asset.loadTracks(withMediaType: .video) }).first else {
            throw SetupError("\(layout.movieName) has no video")
        }
        let audioTrack = try awaitValue({ try await asset.loadTracks(withMediaType: .audio) }).first
        let duration = try awaitValue({ try await asset.load(.duration) })

        // The segments carry no sound: the mosaic's is added to the whole movie when they are joined.
        var format = asked
        format.audio = .none
        let first = try description(at: 0)
        let dev = try makeDeveloper(first)
        // The grey: each colour's correction, the take's own (estimated from its first seconds when it has none).
        var corrections: GreyCorrections?
        if dev.size == .grey || dev.size == .combined {
            let c = try GreyCorrections.of(take: take, kernels: kernels)
            dev.greyGains = c.gains
            corrections = c
        }
        let fused = dev.onePass
        try kernels.prepare((fused ? [] : ["mosaic_unpack"]) + dev.kernelNames(btp2: false, output: format.codec.chroma))

        // The checkpoint, if it was made with these settings; else the develop starts again.
        let dir = take.appendingPathComponent(Self.partialName)
        let key = try Self.key(format: format, developer: dev.settings, layout: layout)
        var checkpoint = Self.checkpoint(take)
        if checkpoint?.key != key {
            if checkpoint != nil { try? fm.removeItem(at: dir) }
            checkpoint = nil
        }
        // An older build's partial movie.
        try? fm.removeItem(at: take.appendingPathComponent("developed.partial.mov"))
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // A segment cut short is not in the checkpoint: it goes.
        let kept = Set((checkpoint?.segments ?? []).map(\.file) + [Self.checkpointName])
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !kept.contains(f) {
            try? fm.removeItem(at: dir.appendingPathComponent(f))
        }
        let resumeAt = checkpoint?.segments.last.map { Self.time($0.end) }
        let resumedAtFrame = checkpoint?.frames ?? 0
        if var c = checkpoint {
            c.runs += 1
            try Self.save(c, in: dir)
            checkpoint = c
        }

        let video = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: layout.movieChroma.pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        videoOut.alwaysCopiesSampleData = false
        guard video.canAdd(videoOut) else { throw SetupError("the reader refuses the mosaic's video") }
        video.add(videoOut)
        // From the checkpoint on: the reader decodes from the key frame before it and gives the frames from it.
        if let resumeAt { video.timeRange = CMTimeRange(start: resumeAt, duration: .positiveInfinity) }
        guard video.startReading() else { throw SetupError("reader: \(String(describing: video.error))") }

        let sensels: MTLTexture? = try fused ? nil : Self.texture(kernels.device, dev.width, dev.height)
        let unpack = layout.params(origin: first.origin, outSize: (dev.width, dev.height))
        let whole = layout.params()
        let perSegment = max(1, Int((segmentSeconds * Double(layout.fps)).rounded()))

        var p = Progress()
        p.frames = frames.isEmpty ? Int((CMTimeGetSeconds(duration) * Double(layout.fps)).rounded()) : frames.count
        p.frame = resumedAtFrame
        var gpuMs: [Double] = []
        var recent: [(Date, Int)] = []
        var firstPts = checkpoint.map { Self.time($0.first) }
        var lastPts: CMTime?
        var lastDuration = CMTime(value: 1, timescale: CMTimeScale(max(layout.fps, 1)))
        var notes: [String] = []
        // The segment being written; `frames` counts the frames given to the GPU for it.
        var segment: (writer: HLGMovieWriter, file: String, frames: Int, start: CMTime)?

        /// A frame on the GPU, with what it reads and writes, kept until its writer has it: the decoder's sample (its
        /// buffer must not go back to the decoder while the GPU reads it) and the writer's buffer.
        struct InFlight {
            let cmd: MTLCommandBuffer
            let sample: CMSampleBuffer
            let src: (luma: MTLTexture, chroma: MTLTexture)
            let out: CVPixelBuffer
            let dst: (luma: MTLTexture, chroma: MTLTexture)
            let frame: Btp2Frame
            let pts: CMTime
            let writer: HLGMovieWriter
        }
        // In the order they were decoded, which is the order the writer takes them.
        var inFlight: [InFlight] = []
        var deepest = 0, lowered = 0

        /// One frame's develop, committed. The developer's uniforms are copied as it is encoded (`Kernels.dispatch`),
        /// and its working textures, shared by every frame, are tracked by Metal: a command buffer on the queue waits
        /// for the one before wherever they share one.
        func encode(_ src: (luma: MTLTexture, chroma: MTLTexture), _ dst: (luma: MTLTexture, chroma: MTLTexture)) throws -> MTLCommandBuffer {
            guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
            if let sensels {
                guard let enc = cmd.makeComputeCommandEncoder() else { throw SetupError("no command buffer") }
                kernels.dispatch("mosaic_unpack", enc, uniforms: [unpack], textures: [src.luma, src.chroma, sensels],
                                 grid: layout.planeSize)
                enc.endEncoding()
                try dev.encode(cmd, .sensels(sensels), luma: dst.luma, chroma: dst.chroma)
            } else {
                try dev.encode(cmd, .mosaic(luma: src.luma, chroma: src.chroma, params: whole), luma: dst.luma, chroma: dst.chroma)
            }
            // A kernel that could not run encoded nothing: the frame is not committed as if it had.
            if let f = kernels.firstFailure { throw SetupError("\(f.kernel): \(f.error)") }
            cmd.commit()
            return cmd
        }
        func failure(_ cmd: MTLCommandBuffer) throws -> String {
            let e = cmd.error.map { "\($0)" } ?? "status \(cmd.status.rawValue)"
            if let code = (cmd.error as NSError?)?.code, code == MTLCommandBufferError.notPermitted.rawValue {
                throw Stop.gpuRefused(e)
            }
            return e
        }
        /// The oldest frame on the GPU, waited for and given to its writer. A frame the GPU failed is tried once more,
        /// alone; a refusal (the app in the background) stops the develop.
        func finishOldest() throws {
            let f = inFlight.removeFirst()
            var cmd = f.cmd
            cmd.waitUntilCompleted()
            if cmd.status != .completed {
                notes.append("frame \(p.frame): the GPU failed once (\(try failure(cmd)))")
                dev.frame = f.frame
                cmd = try encode(f.src, f.dst)
                cmd.waitUntilCompleted()
                if cmd.status != .completed { throw SetupError("GPU: \(try failure(cmd))") }
            }
            let ms = (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
            gpuMs.append(ms)
            f.writer.begin(at: f.pts)
            let waitLimit = Date().addingTimeInterval(60)
            while !f.writer.isReady {
                if f.writer.status == "failed" { throw SetupError("writer: \(String(describing: f.writer.error))") }
                if Date() > waitLimit { throw SetupError("the writer took no frame for 60 s") }
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard f.writer.append(f.out, at: f.pts) else { throw SetupError("writer: \(String(describing: f.writer.error))") }
            lastPts = f.pts
            p.frame += 1
            p.gpuMs = ms
            let now = Date()
            recent.append((now, p.frame))
            while let r = recent.first, now.timeIntervalSince(r.0) > 5 { recent.removeFirst() }
            if let r = recent.first, now > r.0 { p.fps = Double(p.frame - r.1) / now.timeIntervalSince(r.0) }
            if p.frame % 5 == 1 || p.frame == p.frames, !progress(p) { throw Stop.cancelled }
        }
        func closeSegment(endingAt end: CMTime) throws {
            while !inFlight.isEmpty { try finishOldest() }
            guard let s = segment, var c = checkpoint else { return }
            try s.writer.finish(endingAt: end)
            c.segments.append(.init(file: s.file, frames: s.frames, start: Self.value(s.start), end: Self.value(end)))
            try Self.save(c, in: dir)
            (checkpoint, segment) = (c, nil)
        }
        /// Stops reading and gives up the segment being written once the GPU is done with its frames; the checkpoint
        /// stays.
        func fail(_ e: Error) -> Error {
            for f in inFlight { f.cmd.waitUntilCompleted() }
            inFlight.removeAll()
            if let s = segment {
                s.writer.cancel()
                try? fm.removeItem(at: dir.appendingPathComponent(s.file))
            }
            segment = nil
            video.cancelReading()
            return e
        }

        // Each frame in an autorelease pool of its own, so that a long take holds nothing of the frames gone by.
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let sb = videoOut.copyNextSampleBuffer() else { return false }
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return true }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            // The reader may give a frame or two from before the checkpoint.
            if let resumeAt, CMTimeCompare(pts, resumeAt) < 0 { return true }
            let d = CMSampleBufferGetDuration(sb)
            if d.isValid, d.seconds > 0 { lastDuration = d }
            do {
                if firstPts == nil {
                    firstPts = pts
                    checkpoint = Checkpoint(key: key, first: Self.value(pts), runs: 1)
                    try Self.save(checkpoint!, in: dir)
                }
                let t = CMTimeGetSeconds(CMTimeSubtract(pts, firstPts!))
                if let s = segment, s.frames >= perSegment { try closeSegment(endingAt: pts) }
                if segment == nil {
                    let file = String(format: "part-%03d.mov", checkpoint!.segments.count)
                    let w = try HLGMovieWriter(url: dir.appendingPathComponent(file), width: dev.outputWidth, height: dev.outputHeight,
                                               fps: layout.fps, format: format, realTime: false, rotation: layout.rotation,
                                               playbackFps: layout.playsAt)
                    if notes.isEmpty { notes = w.notes }
                    segment = (w, file, 0, pts)
                }
                let writer = segment!.writer
                let frame = try description(at: t)
                dev.frame = frame
                let src = try Biplanar.planes(of: pb, device: kernels.device)
                let out = try writer.makeBuffer()
                let dst = try Biplanar.planes(of: out, device: kernels.device)
                inFlight.append(InFlight(cmd: try encode(src, dst), sample: sb, src: src, out: out, dst: dst, frame: frame,
                                         pts: pts, writer: writer))
                segment!.frames += 1
                deepest = max(deepest, inFlight.count)
                // While these are on the GPU the next frame is decoded.
                let most = depth()
                p.depth = most
                if most < framesInFlight { lowered += 1 }
                while inFlight.count >= most { try finishOldest() }
            } catch {
                throw fail(error)
            }
            return true
        }) {}
        if video.status == .failed { throw fail(SetupError("reader: \(String(describing: video.error))")) }
        do {
            // The last segment ends a frame after its last frame.
            while !inFlight.isEmpty { try finishOldest() }
            if let lastPts { try closeSegment(endingAt: CMTimeAdd(lastPts, lastDuration)) }
        } catch {
            throw fail(error)
        }
        guard let done = checkpoint, !done.segments.isEmpty else { throw SetupError("no frame decoded") }

        let final = take.appendingPathComponent(Self.outputName)
        let joinStart = Date()
        try Self.join(done, in: dir, sound: layout.playsAt == layout.fps ? audioTrack : nil, rate: (layout.fps, layout.playsAt), to: final)
        let joinSeconds = Date().timeIntervalSince(joinStart)
        // The movie must be there before the segments go: else the take keeps them, to be joined again.
        let finalBytes = (try? final.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard finalBytes > 0 else { throw SetupError("\(Self.outputName) is missing after the segments were joined; the segments are kept") }
        try? fm.removeItem(at: dir)

        let seconds = Date().timeIntervalSince(t0)
        let sorted = gpuMs.sorted()
        func q(_ x: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(x * Double(sorted.count)))] }
        let developed = done.frames - resumedAtFrame
        var stats: [String: Any] = [
            "frames": done.frames, "framesLogged": frames.count, "seconds": seconds,
            "framesPerSecond": Double(developed) / max(seconds, 1e-3),
            "movieSeconds": CMTimeGetSeconds(duration), "gpuMs": ["mean": gpuMs.reduce(0, +) / Double(max(gpuMs.count, 1)),
                                                                   "p50": q(0.5), "p95": q(0.95), "max": sorted.last ?? 0],
            "developer": dev.settings, "codec": format.codec.rawValue, "bitsPerSecond": format.bitsPerSecond,
            "audio": ["format": audioTrack == nil ? "none" : layout.playsAt != layout.fps
                        ? "none: recorded at \(layout.fps) fps, played at \(layout.playsAt), it stays in the mosaic"
                        : "the mosaic's, as it was recorded"], "notes": notes,
            "playbackFps": layout.playsAt,
            "layout": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(layout))) ?? [:],
            "segments": ["count": done.segments.count, "seconds": segmentSeconds, "runs": done.runs,
                         "resumedAtFrame": resumedAtFrame, "joinSeconds": joinSeconds],
            "inFlight": ["most": framesInFlight, "deepest": deepest, "framesLowered": lowered],
        ]
        stats["output"] = MovieInfo.describe(final)
        if let corrections, let c = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(corrections)) { stats["grey"] = c }
        return stats
    }

    /// What a checkpoint's segments were developed with, as text: the movie's format, the developer's settings and the
    /// take's layout.
    private static func key(format: MovieFormat, developer: [String: Any], layout: MosaicLayout) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        let all: [String: Any] = [
            "format": try JSONSerialization.jsonObject(with: e.encode(format)),
            "developer": developer,
            "layout": try JSONSerialization.jsonObject(with: e.encode(layout)),
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: all, options: .sortedKeys), as: UTF8.self)
    }

    /// The segments joined into `final`, each where its frames were in the take, with the mosaic's sound over them, as
    /// they are (nothing encoded again). `rate`: recorded and played, frames a second; when they differ, each segment
    /// was spaced for the second (`HLGMovieWriter.playbackFps`), and goes where its first frame plays.
    static func join(_ c: Checkpoint, in dir: URL, sound: AVAssetTrack?, rate: (recorded: Int, played: Int) = (1, 1),
                     to final: URL) throws {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw SetupError("join: no video track")
        }
        let first = time(c.first)
        for (i, s) in c.segments.enumerated() {
            let asset = AVURLAsset(url: dir.appendingPathComponent(s.file))
            guard let t = try awaitValue({ try await asset.loadTracks(withMediaType: .video) }).first else {
                throw SetupError("join: \(s.file) has no video")
            }
            let range = try awaitValue({ try await t.load(.timeRange) })
            if i == 0 { track.preferredTransform = try awaitValue({ try await t.load(.preferredTransform) }) }
            var at = CMTimeSubtract(time(s.start), first)
            if rate.recorded != rate.played {
                at = CMTimeMultiplyByRatio(CMTimeConvertScale(at, timescale: 1_000_000_000, method: .roundHalfAwayFromZero),
                                           multiplier: Int32(rate.recorded), divisor: Int32(rate.played))
            }
            try track.insertTimeRange(range, of: t, at: at)
        }
        if let sound, let last = c.segments.last {
            let range = try awaitValue({ try await sound.load(.timeRange) })
            let start = CMTimeMaximum(range.start, first), end = CMTimeMinimum(range.end, time(last.end))
            if CMTimeCompare(end, start) > 0,
               let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try a.insertTimeRange(CMTimeRange(start: start, end: end), of: sound, at: CMTimeSubtract(start, first))
            }
        }
        let joined = dir.appendingPathComponent("joined.mov")
        try? FileManager.default.removeItem(at: joined)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw SetupError("join: no passthrough export")
        }
        nonisolated(unsafe) let session = export
        try awaitValue({ try await session.export(to: joined, as: .mov) })
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: joined, to: final)
    }

    private static func texture(_ device: MTLDevice, _ w: Int, _ h: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Uint, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { throw SetupError("no \(w)×\(h) texture") }
        return t
    }
}

/// An async value, waited for on a thread that may block (never the main one).
func awaitValue<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: Result<T, Error>!
    Task.detached {
        do { result = .success(try await body()) } catch { result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try result.get()
}
#endif
