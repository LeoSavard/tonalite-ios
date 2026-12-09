// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité NLE, by LeoSavard on GitHub.
//
// Where the developed frames go: P010 pixel buffers (10-bit 4:2:0, video range) tagged HLG BT.2020, whose two
// planes the output kernel writes through their IOSurface, then HEVC Main 10 in a QuickTime movie.

import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Metal
import VideoToolbox

public enum HLG {
    public static let pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    public static func bufferAttributes(width: Int, height: Int) -> [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
    }

    /// A tagged P010 buffer of its own (the movie writer's come from its pool).
    public static func makeBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, pixelFormat, bufferAttributes(width: width, height: height) as CFDictionary, &pb)
        guard let pb else { throw OpenGateError.setup("no \(width)×\(height) P010 buffer") }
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

    /// The buffer's luma and chroma planes as textures the output kernel writes (`r16Uint`, `rg16Uint`).
    public static func planes(of pb: CVPixelBuffer, device: MTLDevice) throws -> (luma: MTLTexture, chroma: MTLTexture) {
        guard let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else {
            throw OpenGateError.setup("the pixel buffer has no IOSurface")
        }
        func plane(_ p: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: CVPixelBufferGetWidthOfPlane(pb, p),
                                                             height: CVPixelBufferGetHeightOfPlane(pb, p), mipmapped: false)
            d.usage = [.shaderWrite, .shaderRead]
            d.storageMode = surfaceStorage
            guard let t = device.makeTexture(descriptor: d, iosurface: surface, plane: p) else {
                throw OpenGateError.setup("cannot bind plane \(p) of the pixel buffer")
            }
            return t
        }
        return (try plane(0, .r16Uint), try plane(1, .rg16Uint))
    }

    #if os(macOS)
    static let surfaceStorage = MTLStorageMode.managed
    #else
    static let surfaceStorage = MTLStorageMode.shared
    #endif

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

/// HEVC Main 10, HLG BT.2020, in a QuickTime movie, from P010 buffers made by its own pool; with the sound as
/// it comes (AAC) when `audio` is set.
public final class HLGMovieWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var started = false
    public let fps: Int

    /// `realTime` as the phone records (frames arrive at their rate); off for an offline render. `rotation`, in
    /// degrees clockwise (0, 90, 180, 270), is how a player turns the picture upright: the sensor's frames are never
    /// rotated, so a take held upright says so in its track.
    public init(url: URL, width: Int, height: Int, fps: Int, bitsPerSecond: Int, realTime: Bool, audio: Bool = false,
                rotation: Int = 0) throws {
        self.fps = fps
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoAverageBitRateKey: bitsPerSecond,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
                kVTCompressionPropertyKey_RealTime as String: realTime,
            ],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = realTime
        input.transform = HLG.rotation(degrees: rotation, width: width, height: height)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: HLG.bufferAttributes(width: width, height: height))
        guard writer.canAdd(input) else { throw OpenGateError.setup("the writer refuses HEVC Main 10 at \(width)×\(height)") }
        writer.add(input)
        if audio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVEncoderBitRateKey: 256_000,
            ])
            a.expectsMediaDataInRealTime = true
            guard writer.canAdd(a) else { throw OpenGateError.setup("the writer refuses AAC") }
            writer.add(a)
            audioInput = a
        } else {
            audioInput = nil
        }
        guard writer.startWriting() else { throw OpenGateError.setup("writer: \(String(describing: writer.error))") }
    }

    public var error: Error? { writer.error }

    /// A buffer from the writer's pool, tagged HLG.
    public func makeBuffer() throws -> CVPixelBuffer {
        guard let pool = adaptor.pixelBufferPool else { throw OpenGateError.setup("writer: no pool (\(String(describing: writer.error)))") }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { throw OpenGateError.setup("writer: the pool gave no buffer") }
        HLG.tag(pb)
        return pb
    }

    /// Whether the encoder takes a frame now; a real-time recorder drops the frame when it doesn't.
    public var isReady: Bool { input.isReadyForMoreMediaData }

    /// Appends a frame at `time` (the movie starts at the first frame's), returning false if the encoder refused it.
    @discardableResult
    public func append(_ pb: CVPixelBuffer, at time: CMTime) -> Bool {
        if !started {
            writer.startSession(atSourceTime: time)
            started = true
        }
        return adaptor.append(pb, withPresentationTime: time)
    }

    /// Appends sound, once the movie has begun.
    public func appendAudio(_ sb: CMSampleBuffer) {
        guard started, let a = audioInput, a.isReadyForMoreMediaData else { return }
        a.append(sb)
    }

    /// Appends frame `index` of an offline render, waiting for the encoder.
    public func append(_ pb: CVPixelBuffer, index: Int) throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw OpenGateError.setup("writer: \(String(describing: writer.error))") }
            Thread.sleep(forTimeInterval: 0.002)
        }
        guard append(pb, at: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
            throw OpenGateError.setup("writer: \(String(describing: writer.error))")
        }
    }

    public func finish() throws {
        input.markAsFinished()
        audioInput?.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw OpenGateError.setup("writer: \(String(describing: writer.error))") }
    }
}
