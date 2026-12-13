// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios (from Tonalité NLE's NLEKit)
//
// Where the developed frames go: 10-bit biplanar pixel buffers (video range; 4:2:0, 4:2:2 or 4:4:4) tagged HLG
// BT.2020, whose two planes the output kernel writes through their IOSurface, then the hardware encoder (HEVC or
// ProRes) into a QuickTime movie.

#if canImport(Metal)  // the GPU and the camera: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import MetalKernels
import VideoToolbox

/// What the hardware encodes the developed frames into.
public enum Codec: String, CaseIterable, Codable, Sendable {
    /// HEVC Main 10, 4:2:0: the size the research is after (docs/research/OPEN-GATE.md).
    case hevc
    /// HEVC Main 4:2:2 10, where the phone's encoder offers it: the chroma of ProRes at HEVC's sizes.
    case hevc422
    /// ProRes 422 and 4444: the phone's ProRes engine, no motion search, a fixed rate for each size, several
    /// times HEVC's. Less work for the encoder; much more for the drive.
    case proRes422Proxy, proRes422LT, proRes422, proRes422HQ, proRes4444, proRes4444XQ

    public var chroma: Chroma {
        switch self {
        case .hevc: return .c420
        case .hevc422, .proRes422Proxy, .proRes422LT, .proRes422, .proRes422HQ: return .c422
        case .proRes4444, .proRes4444XQ: return .c444
        }
    }

    public var isHEVC: Bool { self == .hevc || self == .hevc422 }

    public var videoCodec: AVVideoCodecType {
        switch self {
        case .hevc, .hevc422: return .hevc
        case .proRes422Proxy: return .proRes422Proxy
        case .proRes422LT: return .proRes422LT
        case .proRes422: return .proRes422
        case .proRes422HQ: return .proRes422HQ
        case .proRes4444: return .proRes4444
        case .proRes4444XQ: return AVVideoCodecType(rawValue: "ap4x")
        }
    }

    /// Its Video Toolbox type, for a compression session of its own (OpenGateLab's encoder test).
    public var codecType: CMVideoCodecType {
        switch self {
        case .hevc, .hevc422: return kCMVideoCodecType_HEVC
        case .proRes422Proxy: return kCMVideoCodecType_AppleProRes422Proxy
        case .proRes422LT: return kCMVideoCodecType_AppleProRes422LT
        case .proRes422: return kCMVideoCodecType_AppleProRes422
        case .proRes422HQ: return kCMVideoCodecType_AppleProRes422HQ
        case .proRes4444: return kCMVideoCodecType_AppleProRes4444
        case .proRes4444XQ: return kCMVideoCodecType_AppleProRes4444XQ
        }
    }

    /// HEVC's profile, as Video Toolbox names it.
    public var profileLevel: CFString? {
        switch self {
        case .hevc: return kVTProfileLevel_HEVC_Main10_AutoLevel
        case .hevc422: return kVTProfileLevel_HEVC_Main42210_AutoLevel
        default: return nil
        }
    }

    public var label: String {
        switch self {
        case .hevc: return "HEVC 10-bit 4:2:0"
        case .hevc422: return "HEVC 10-bit 4:2:2"
        case .proRes422Proxy: return "ProRes 422 Proxy"
        case .proRes422LT: return "ProRes 422 LT"
        case .proRes422: return "ProRes 422"
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes4444: return "ProRes 4444"
        case .proRes4444XQ: return "ProRes 4444 XQ"
        }
    }
}

/// The sound's encoding.
public enum AudioFormat: String, CaseIterable, Codable, Sendable {
    case none
    /// AAC, 256 kbit/s stereo: encoded on the CPU.
    case aac
    /// 24-bit PCM, stereo: nothing to encode, 2.3 Mbit/s.
    case lpcm
}

/// How a movie is encoded.
public struct MovieFormat: Codable, Sendable, Equatable {
    public var codec: Codec = .hevc
    /// HEVC's mean rate; ProRes sets its own.
    public var bitsPerSecond = 150_000_000
    /// HEVC: `kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality`.
    public var speedOverQuality = false
    /// HEVC: seconds between key frames.
    public var keyFrameSeconds = 1.0
    public var audio: AudioFormat = .aac
    public init() {}
}

public enum HLG {
    /// P010, the default output.
    public static let pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    public static func bufferAttributes(width: Int, height: Int, chroma: Chroma = .c420) -> [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: chroma.pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
    }

    /// A tagged buffer of its own (the movie writer's come from its pool).
    public static func makeBuffer(width: Int, height: Int, chroma: Chroma = .c420) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, chroma.pixelFormat, bufferAttributes(width: width, height: height, chroma: chroma) as CFDictionary, &pb)
        guard let pb else { throw SetupError("no \(width)×\(height) \(chroma.rawValue) buffer") }
        tag(pb)
        return pb
    }

    /// A track's transform turning its `width` × `height` picture `degrees` clockwise on screen, moved back
    /// into view, as an iPhone writes a take held upright (90: `[0 1 -1 0 height 0]`).
    public static func rotation(degrees: Int, width: Int, height: Int) -> CGAffineTransform {
        let (w, h) = (CGFloat(width), CGFloat(height))
        switch ((degrees % 360) + 360) % 360 {
        case 90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: return .identity
        }
    }

    /// Says what the buffer holds, so that encoders and Core Image read it as HLG.
    public static func tag(_ pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    }

    /// A still for looking at: HEIC with the HLG picture as it is (HDR where the viewer shows it), and an 8-bit
    /// sRGB PNG tone-mapped by Core Image to standard range; turned `rotation` degrees clockwise.
    public static func writeStill(_ pb: CVPixelBuffer, heic: URL?, png: URL?, rotation: Int = 0) throws {
        let orientation: CGImagePropertyOrientation = [90: .right, 180: .down, 270: .left][((rotation % 360) + 360) % 360] ?? .up
        let image = CIImage(cvPixelBuffer: pb).oriented(orientation)
        let context = CIContext()
        if let heic {
            try context.writeHEIF10Representation(of: image, to: heic, colorSpace: CGColorSpace(name: CGColorSpace.itur_2100_HLG)!, options: [:])
        }
        if let png {
            // HLG's peak is 4.93 times diffuse white (1000 cd/m² over 203).
            let sdr = CIFilter(name: "CIToneMapHeadroom") == nil ? image
                : image.applyingFilter("CIToneMapHeadroom", parameters: ["inputSourceHeadroom": 4.93, "inputTargetHeadroom": 1.0])
            try context.writePNGRepresentation(of: sdr, to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }
}

/// HLG BT.2020 video, HEVC or ProRes (`MovieFormat`), in a QuickTime movie, from buffers made by its own pool; with
/// the sound as it comes when `format.audio` says so. Frames recorded at one rate may play at another
/// (`playbackFps`): their times are spaced for it, and the sound, which would not match, is left out.
public final class HLGMovieWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var started = false
    private let hlg: Bool
    public let fps: Int
    /// The rate the movie plays at: `fps` unless the take was recorded faster or slower than it plays.
    public let playbackFps: Int
    /// The first frame's time, from which the frames' times are spaced for `playbackFps`.
    private var origin = CMTime.zero
    public let format: MovieFormat
    /// The video settings the writer took, and what it left out of the asked-for ones (`notes`), for the log.
    public let videoSettings: [String: Any]
    public private(set) var notes: [String] = []

    /// `realTime` as the phone records (frames arrive at their rate); off for an offline render. `rotation`, in
    /// degrees clockwise (0, 90, 180, 270), is how a player turns the picture upright: the sensor's frames are never
    /// rotated, so a take held upright says so in its track. `hlg` false for buffers that are not a picture (a take's
    /// mosaic, MosaicCodec.swift): no colour is claimed for them. `playbackFps`: frames recorded at `fps` played at
    /// this rate instead (undercranked when fewer, overcranked when more), without sound.
    public init(url: URL, width: Int, height: Int, fps: Int, format asked: MovieFormat, realTime: Bool, rotation: Int = 0,
                hlg: Bool = true, playbackFps: Int? = nil) throws {
        self.fps = fps
        self.playbackFps = playbackFps.map { max($0, 1) } ?? fps
        var format = asked
        let conformed = self.playbackFps != fps
        if conformed { format.audio = .none }
        self.format = format
        self.hlg = hlg
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var settings: [String: Any] = [
            AVVideoCodecKey: format.codec.videoCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        if hlg {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        var notes: [String] = []
        if format.codec.isHEVC {
            var compression: [String: Any] = [
                AVVideoProfileLevelKey: format.codec.profileLevel! as String,
                AVVideoAverageBitRateKey: format.bitsPerSecond,
                AVVideoExpectedSourceFrameRateKey: self.playbackFps,
                AVVideoMaxKeyFrameIntervalKey: max(1, Int((format.keyFrameSeconds * Double(self.playbackFps)).rounded())),
            ]
            // Keys the writer may not know: each kept only if it takes it (an unknown key raises an exception).
            var extra: [(String, Any)] = [(kVTCompressionPropertyKey_RealTime as String, realTime)]
            if format.speedOverQuality { extra.append((kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String, true)) }
            for (key, value) in extra {
                var trial = settings
                var c = compression
                c[key] = value
                trial[AVVideoCompressionPropertiesKey] = c
                if writer.canApply(outputSettings: trial, forMediaType: .video) { compression[key] = value } else { notes.append("the writer refuses \(key)") }
            }
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw SetupError("the writer refuses \(format.codec.label) at \(width)×\(height)")
        }
        videoSettings = settings
        if conformed {
            notes.append("recorded at \(fps) fps, played at \(self.playbackFps): the frames' times spaced for it, without sound")
        }
        self.notes = notes
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = realTime
        input.transform = HLG.rotation(degrees: rotation, width: width, height: height)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: HLG.bufferAttributes(width: width, height: height, chroma: format.codec.chroma))
        guard writer.canAdd(input) else { throw SetupError("the writer refuses \(format.codec.label) at \(width)×\(height)") }
        writer.add(input)
        if format.audio != .none {
            let audioSettings: [String: Any] = format.audio == .aac
                ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVEncoderBitRateKey: 256_000]
                : [AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVLinearPCMBitDepthKey: 24,
                   AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw SetupError("the writer refuses \(format.audio.rawValue) sound")
            }
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            a.expectsMediaDataInRealTime = realTime
            guard writer.canAdd(a) else { throw SetupError("the writer refuses \(format.audio.rawValue) sound") }
            writer.add(a)
            audioInput = a
        } else {
            audioInput = nil
        }
        guard writer.startWriting() else { throw SetupError("writer: \(String(describing: writer.error))") }
    }

    /// The writer's state, for the log: unknown, writing, completed, failed or cancelled.
    public var status: String {
        switch writer.status {
        case .unknown: return "unknown"
        case .writing: return "writing"
        case .completed: return "completed"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        @unknown default: return "\(writer.status.rawValue)"
        }
    }

    public var error: Error? { writer.error }

    /// A buffer from the writer's pool, tagged HLG (unless the writer is not `hlg`).
    public func makeBuffer() throws -> CVPixelBuffer {
        guard let pool = adaptor.pixelBufferPool else { throw SetupError("writer: no pool (\(String(describing: writer.error)))") }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { throw SetupError("writer: the pool gave no buffer") }
        if hlg { HLG.tag(pb) }
        return pb
    }

    /// Whether the encoder takes a frame now; a real-time recorder drops the frame when it doesn't.
    public var isReady: Bool { input.isReadyForMoreMediaData }

    /// Appends a frame at `time` (the movie starts at the first frame's), returning false if the encoder refused it.
    @discardableResult
    public func append(_ pb: CVPixelBuffer, at time: CMTime) -> Bool {
        begin(at: time)
        return adaptor.append(pb, withPresentationTime: playing(time))
    }

    /// A frame's time in the movie: as it was recorded, or, played at another rate, spaced for it from the first.
    public func playing(_ time: CMTime) -> CMTime {
        guard playbackFps != fps, time.isNumeric else { return time }
        let since = CMTimeConvertScale(CMTimeSubtract(time, origin), timescale: 1_000_000_000, method: .roundHalfAwayFromZero)
        return CMTimeAdd(origin, CMTimeMultiplyByRatio(since, multiplier: Int32(fps), divisor: Int32(playbackFps)))
    }

    /// Starts the movie at `time` (the first frame's), if it has not begun: before any sound is given, since the
    /// writer throws (an Objective-C exception, which ends the app) at sound before its session has started.
    public func begin(at time: CMTime) {
        guard !started else { return }
        origin = time
        writer.startSession(atSourceTime: time)
        started = true
    }

    /// Appends sound, once the movie has begun: nil when there is no sound or the movie has not begun, else
    /// whether the writer took it.
    @discardableResult
    public func appendAudio(_ sb: CMSampleBuffer) -> Bool? {
        guard started, let a = audioInput else { return nil }
        guard a.isReadyForMoreMediaData else { return false }
        return a.append(sb)
    }

    /// Appends frame `index` of an offline render, waiting for the encoder.
    public func append(_ pb: CVPixelBuffer, index: Int) throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw SetupError("writer: \(String(describing: writer.error))") }
            Thread.sleep(forTimeInterval: 0.002)
        }
        guard append(pb, at: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
            throw SetupError("writer: \(String(describing: writer.error))")
        }
    }

    /// Whether the sound takes a buffer now (false when there is no sound).
    public var isAudioReady: Bool { audioInput?.isReadyForMoreMediaData ?? false }

    /// No more frames: an offline render then appends the rest of its sound, which the writer would otherwise hold
    /// back to keep the two interleaved.
    public func finishVideo() {
        guard !videoFinished else { return }
        videoFinished = true
        input.markAsFinished()
    }
    private var videoFinished = false

    /// No more sound: the writer stops waiting for it to interleave the frames with.
    public func finishAudio() {
        guard !audioFinished else { return }
        audioFinished = true
        audioInput?.markAsFinished()
    }
    private var audioFinished = false

    /// Gives up the movie: what was written is deleted.
    public func cancel() {
        writer.cancelWriting()
    }

    /// Appends sound in an offline render, waiting for the writer, up to `timeout` seconds; false if it would not take it.
    public func appendAudioWaiting(_ sb: CMSampleBuffer, timeout: Double = 10) throws -> Bool {
        guard let a = audioInput else { return false }
        guard started else { throw SetupError("sound given before the movie began (begin(at:) first)") }
        guard !audioFinished else { throw SetupError("sound given after it was finished") }
        let limit = Date().addingTimeInterval(timeout)
        while !a.isReadyForMoreMediaData {
            if writer.status == .failed { throw SetupError("writer: \(String(describing: writer.error))") }
            if Date() > limit { return false }
            Thread.sleep(forTimeInterval: 0.002)
        }
        return a.append(sb)
    }

    /// Closes the movie. `end`: where it ends, in the frames' own times (the time of the frame that would come next),
    /// so that its last frame lasts as long as the others; else where the writer judges. Played at another rate, it
    /// is spaced as the frames are.
    public func finish(endingAt end: CMTime? = nil) throws {
        finishVideo()
        finishAudio()
        if let end, started { writer.endSession(atSourceTime: playing(end)) }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw SetupError("writer: \(String(describing: writer.error))") }
    }
}
#endif
