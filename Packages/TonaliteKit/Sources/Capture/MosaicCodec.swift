// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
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

import AVFoundation
import CoreVideo
import Foundation
import Metal
import NLEVideo
import TonalityMetal
import TonalityRaw

/// What a take's chroma plane holds (mosaic_pack.wgsl).
public enum MosaicChroma: String, Codable, Sendable, CaseIterable {
    /// Red and blue, each through the curve: every take before version 3.
    case values
    /// Each as its difference from its four greens' codes, as JPEG XS and CineForm RAW decorrelate a mosaic: a lab
    /// setting until the phone's HEVC has measured it (docs/research/OPEN-GATE.md, "12 bits in 10: the curve").
    case differences
}

/// How a take's mosaic is packed into its movie: `mosaic.json`, beside it.
public struct MosaicLayout: Codable, Sendable, Equatable {
    /// 3 since the chroma plane may hold differences (`chroma`); 2 since the curve has its zero (`curveZero`), a
    /// version 1 take's being 0.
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
    /// Holding differences: how many of the luma plane's codes either way they are kept as they are; beyond, they
    /// are squeezed so that the largest there can be reaches `chromaRange`'s ends, and none is clipped.
    public var differenceKnee: Float?
    /// What the develop multiplies the sensels by: 16 puts the camera's 16 and 4095 at 256 and 65520, the clean
    /// decoder's scale, keeping the fractions the curve gives back.
    public var developScale: Float = 16
    public var fps: Int
    /// Degrees clockwise a player turns the picture upright (the developed movie's track says so).
    public var rotation: Int
    /// The movie: twice a Bayer plane wide, one plane tall.
    public var movieWidth: Int
    public var movieHeight: Int
    public var codec: String
    public var bitsPerSecond: Int
    public var packing = Self.valuesPacking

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

    public init(frame: Btp2Frame, fps: Int, rotation: Int, codec: Codec, bitsPerSecond: Int, chroma: MosaicChroma = .values) {
        (sensorWidth, sensorHeight, pattern, black, white) = (frame.width, frame.height, frame.pattern, frame.black, frame.white)
        (self.fps, self.rotation, self.codec, self.bitsPerSecond) = (fps, rotation, codec.rawValue, bitsPerSecond)
        (movieWidth, movieHeight) = (frame.width, frame.height / 2)
        curveZero = max(frame.black - Self.noiseOffset, 0)
        self.chroma = chroma
        if chroma == .differences {
            (chromaRange, differenceKnee, packing) = (Self.differencesRange, Self.differencesKnee, Self.differencesPacking)
        }
    }

    /// Where the square root starts: 0 for a take written before it was recorded (version 1).
    public var zero: Float { curveZero ?? 0 }

    /// What the chroma plane holds: `values` for a take written before it was recorded.
    public var chromaPacking: MosaicChroma { chroma ?? .values }

    public var planeSize: (width: Int, height: Int) { (sensorWidth / 2, sensorHeight / 2) }

    public static let fileName = "mosaic.json"
    public static let movieName = "mosaic.mov"
    public static let framesName = "mosaic-frames.jsonl"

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
        u.set("differences", UInt32(chromaPacking == .differences ? 1 : 0))
        u.set("difference_knee", differenceKnee ?? 0)
        return u
    }

    /// The format the capture stage's movie is written in. `keyFrameSeconds`: the longest the encoder may go between
    /// frames that stand alone; at a low frame rate a second is few frames, and longer makes a smaller movie of a
    /// scene that holds still.
    public static func movieFormat(bitsPerSecond: Int, audio: AudioFormat, keyFrameSeconds: Double = 1) -> MovieFormat {
        var f = MovieFormat()
        f.codec = .hevc422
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

    /// Why a develop stopped before its end.
    public enum Stop: Error, CustomStringConvertible {
        /// The caller asked it to (`progress` returned false).
        case cancelled
        /// The GPU refused the work: the app is in the background without the GPU's permission. Run it again in the
        /// foreground; the take starts again from its first frame.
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
    }

    public init(kernels: Kernels, take: URL) throws {
        (self.kernels, self.take) = (kernels, take)
        layout = try MosaicLayout.read(take)
        frames = (try? MosaicFrameLog.read(take)) ?? []
    }

    /// A take that has a mosaic and no developed movie yet.
    public static func needsDeveloping(_ take: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: take.appendingPathComponent(MosaicLayout.fileName).path)
            && fm.fileExists(atPath: take.appendingPathComponent(MosaicLayout.movieName).path)
            && !fm.fileExists(atPath: take.appendingPathComponent(outputName).path)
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

    /// Develops the take into `developed.mov` (written as `developed.partial.mov`, renamed when complete) in `format`
    /// (its sound is the mosaic's, as 24-bit PCM), and writes `develop.json`. `makeDeveloper` makes the developer for a
    /// frame's description, at full size or half (`DevelopChoice.developer`): the half size in one pass reads the
    /// mosaic's planes itself (`mosaic_half_hlg`), any other develop the sensels unpacked from them. `progress` is
    /// told now and then and stops the develop by returning false.
    @discardableResult
    public func run(format asked: MovieFormat, makeDeveloper: (Btp2Frame) throws -> RawDeveloper,
                    progress: (Progress) -> Bool) throws -> [String: Any] {
        let t0 = Date()
        let asset = AVURLAsset(url: take.appendingPathComponent(MosaicLayout.movieName))
        guard let videoTrack = try awaitValue({ try await asset.loadTracks(withMediaType: .video) }).first else {
            throw SetupError("\(MosaicLayout.movieName) has no video")
        }
        let audioTrack = try awaitValue({ try await asset.loadTracks(withMediaType: .audio) }).first
        let duration = try awaitValue({ try await asset.load(.duration) })

        let video = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: Chroma.c422.pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        videoOut.alwaysCopiesSampleData = false
        guard video.canAdd(videoOut) else { throw SetupError("the reader refuses the mosaic's video") }
        video.add(videoOut)
        // The sound has a reader of its own, so that each is read at its own pace.
        var sound: (AVAssetReader, AVAssetReaderTrackOutput)?
        if let audioTrack {
            let r = try AVAssetReader(asset: asset)
            let o = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            if r.canAdd(o) {
                r.add(o)
                sound = (r, o)
            }
        }
        guard video.startReading() else { throw SetupError("reader: \(String(describing: video.error))") }
        if let (r, _) = sound, !r.startReading() { sound = nil }

        var format = asked
        format.audio = sound == nil ? .none : .lpcm
        let first = try description(at: 0)
        let dev = try makeDeveloper(first)
        let fused = dev.fusedHalf
        try kernels.prepare((fused ? [] : ["mosaic_unpack"]) + dev.kernelNames(btp2: false, output: format.codec.chroma))
        let partial = take.appendingPathComponent("developed.partial.mov")
        let writer = try HLGMovieWriter(url: partial, width: dev.outputWidth, height: dev.outputHeight, fps: layout.fps,
                                        format: format, realTime: false, rotation: layout.rotation)
        let sensels: MTLTexture? = try fused ? nil : Self.texture(kernels.device, dev.width, dev.height)
        let unpack = layout.params(origin: first.origin, outSize: (dev.width, dev.height))
        let whole = layout.params()

        var p = Progress()
        p.frames = frames.isEmpty ? Int((CMTimeGetSeconds(duration) * Double(layout.fps)).rounded()) : frames.count
        var gpuMs: [Double] = []
        var recent: [(Date, Int)] = []
        var firstPts: CMTime?
        var audioDone = sound == nil
        var audioAppended = 0
        var notes: [String] = writer.notes
        func fail(_ e: Error) -> Error {
            writer.cancel()
            video.cancelReading()
            sound?.0.cancelReading()
            try? FileManager.default.removeItem(at: partial)
            return e
        }

        /// The sound, as much as the writer takes now. The writer keeps the sound and the frames interleaved itself: it
        /// refuses sound once the sound is some seconds ahead (six on the Mac), and holds frames back while the sound
        /// is behind. Sound held to a lead of our own (a quarter of a second) left it waiting, a second into the take,
        /// for sound it was never given.
        func feedAudio() throws {
            guard let (_, out) = sound, !audioDone else { return }
            while writer.isAudioReady {
                guard let sb = out.copyNextSampleBuffer() else {
                    audioDone = true
                    writer.finishAudio()
                    return
                }
                if try writer.appendAudioWaiting(sb, timeout: 0) { audioAppended += 1 } else { notes.append("a sound buffer was refused") }
            }
        }

        while let sb = videoOut.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            if firstPts == nil { firstPts = pts }
            let t = CMTimeGetSeconds(CMTimeSubtract(pts, firstPts!))
            var ms = 0.0
            do {
                dev.frame = try description(at: t)
                let src = try Biplanar.planes(of: pb, device: kernels.device)
                let out = try writer.makeBuffer()
                let dst = try Biplanar.planes(of: out, device: kernels.device)
                // A frame the GPU fails is tried once more; a refusal (the app in the background) stops the develop.
                for attempt in 0..<2 {
                    guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
                    if let sensels {
                        guard let enc = cmd.makeComputeCommandEncoder() else { throw SetupError("no command buffer") }
                        kernels.dispatch("mosaic_unpack", enc, uniforms: [unpack], textures: [src.luma, src.chroma, sensels],
                                         grid: layout.planeSize)
                        enc.endEncoding()
                        dev.encode(cmd, .sensels(sensels), luma: dst.luma, chroma: dst.chroma)
                    } else {
                        dev.encode(cmd, .mosaic(luma: src.luma, chroma: src.chroma, params: whole), luma: dst.luma, chroma: dst.chroma)
                    }
                    cmd.commit()
                    cmd.waitUntilCompleted()
                    if cmd.status == .completed {
                        ms = (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
                        break
                    }
                    let e = cmd.error.map { "\($0)" } ?? "status \(cmd.status.rawValue)"
                    if let code = (cmd.error as NSError?)?.code, code == MTLCommandBufferError.notPermitted.rawValue {
                        throw Stop.gpuRefused(e)
                    }
                    if attempt == 1 { throw SetupError("GPU: \(e)") }
                    notes.append("frame \(p.frame): the GPU failed once (\(e))")
                }
                gpuMs.append(ms)
                // The sound is given before each frame and while the writer waits for it (feedAudio).
                // The movie begins at the first frame, before any sound is given (the writer throws otherwise).
                writer.begin(at: pts)
                try feedAudio()
                let waitLimit = Date().addingTimeInterval(60)
                while !writer.isReady {
                    if writer.status == "failed" { throw SetupError("writer: \(String(describing: writer.error))") }
                    if Date() > waitLimit { throw SetupError("the writer took no frame for 60 s") }
                    try feedAudio()
                    Thread.sleep(forTimeInterval: 0.002)
                }
                guard writer.append(out, at: pts) else { throw SetupError("writer: \(String(describing: writer.error))") }
            } catch {
                throw fail(error)
            }
            p.frame += 1
            p.gpuMs = ms
            let now = Date()
            recent.append((now, p.frame))
            while let f = recent.first, now.timeIntervalSince(f.0) > 5 { recent.removeFirst() }
            if let f = recent.first, now > f.0 { p.fps = Double(p.frame - f.1) / now.timeIntervalSince(f.0) }
            if p.frame % 5 == 1 || p.frame == p.frames, !progress(p) { throw fail(Stop.cancelled) }
        }
        if video.status == .failed { throw fail(SetupError("reader: \(String(describing: video.error))")) }
        if p.frame == 0 { throw fail(SetupError("no frame decoded")) }
        writer.finishVideo()
        // The rest of the sound, now that no frame waits for it.
        do {
            if let (_, out) = sound, !audioDone {
                while let sb = out.copyNextSampleBuffer() {
                    if try writer.appendAudioWaiting(sb) { audioAppended += 1 } else { notes.append("a sound buffer was refused") }
                }
            }
            try writer.finish()
        } catch {
            throw fail(error)
        }
        let final = take.appendingPathComponent(Self.outputName)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: partial, to: final)

        let seconds = Date().timeIntervalSince(t0)
        let sorted = gpuMs.sorted()
        func q(_ x: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(x * Double(sorted.count)))] }
        var stats: [String: Any] = [
            "frames": p.frame, "framesLogged": frames.count, "seconds": seconds, "framesPerSecond": Double(p.frame) / max(seconds, 1e-3),
            "movieSeconds": CMTimeGetSeconds(duration), "gpuMs": ["mean": gpuMs.reduce(0, +) / Double(max(gpuMs.count, 1)),
                                                                   "p50": q(0.5), "p95": q(0.95), "max": sorted.last ?? 0],
            "developer": dev.settings, "codec": format.codec.rawValue, "bitsPerSecond": format.bitsPerSecond,
            "audio": ["format": format.audio.rawValue, "buffers": audioAppended], "notes": notes,
            "layout": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(layout))) ?? [:],
        ]
        stats["output"] = MovieInfo.describe(final)
        return stats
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
