// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The video editor's grading pass, end to end on the Mac's GPU: a grey HLG movie cut into two clips, the second graded
// a stop brighter by the photo editor's develop, exported as HLG; the second clip's frames come out a stop brighter,
// the first's as they were.

#if canImport(Metal) && canImport(AVFoundation)
import AVFoundation
import CoreImage
import Cut
import Develop
import Export
import Foundation
import Render
import Testing

/// A grey HLG movie, as the phone's develop writes them: `seconds` at 30 frames a second, HEVC Main 10, the grey
/// `level` in linear Rec. 2020 (1 the reference white).
private func greyMovie(_ url: URL, level: Float = 0.145, width: Int = 256, height: Int = 144, seconds: Int = 2,
                       sdr: Bool = false) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: sdr ? [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ] : [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
        ],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    let context = CIContext(options: [.workingColorSpace: linear])
    let grey = CIImage(color: CIColor(red: CGFloat(level), green: CGFloat(level), blue: CGFloat(level), colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    for n in 0..<(30 * seconds) {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        let buffer = try #require(pb)
        if sdr {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            context.render(grey, to: buffer, bounds: grey.extent, colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)
        } else {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            context.render(grey, to: buffer, bounds: grey.extent, colorSpace: CGColorSpace(name: CGColorSpace.itur_2100_HLG)!)
        }
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
    }
    input.markAsFinished()
    await writer.finishWriting()
}

/// A decoded frame, handed from the thread that read it.
private struct FrameBox: @unchecked Sendable { let frame: CVPixelBuffer? }

/// The mean of the frame at `seconds`, decoded as it is (no tone mapping, no conversion) and read by Core Image in linear Rec. 2020.
private func mean(_ asset: AVAsset, at seconds: Double) async throws -> Double {
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    // As decoded, in YUV: a conversion to RGB here would apply HLG's system gamma (display light), which Core Image
    // does not undo.
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
    ])
    reader.add(output)
    reader.startReading()
    // Read on a thread of its own: `copyNextSampleBuffer` waits, and a wait on one of Swift's own threads holds up
    // every test once each of them waits there. GitHub's Mac has three: on v0.2.1 three exports read at once, and
    // the whole run stood still (the workflow's sample of 2026-12-19).
    nonisolated(unsafe) let (reading, from) = (reader, output)
    let found: FrameBox = await withCheckedContinuation { done in
        Thread.detachNewThread {
            var frame: CVPixelBuffer?
            while let sample = from.copyNextSampleBuffer() {
                frame = CMSampleBufferGetImageBuffer(sample)
                if CMSampleBufferGetPresentationTimeStamp(sample).seconds >= seconds { break }
            }
            reading.cancelReading()
            done.resume(returning: FrameBox(frame: frame))
        }
    }
    let ci = CIImage(cvPixelBuffer: try #require(found.frame))
    let average = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)])!
    var px = [Float](repeating: 0, count: 4)
    CIContext().render(average.outputImage!, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020))
    return Double(px[0] + px[1] + px[2]) / 3
}

@Test func aGradedClipComesOutBrighterAndTheOtherAsItWas() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("storyline-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov")
    try await greyMovie(movie)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Grey")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    project.add(key: "grey", duration: 2)
    project.trim(0, outS: 1, clipDuration: 2)
    project.add(key: "grey", duration: 2)
    project.trim(1, inS: 1, clipDuration: 2)
    var brighter = EditRecipe()
    brighter.exposure = 1
    project.items[1].grade = brighter
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let duration = try await exported.load(.duration).seconds
    #expect(abs(duration - 2) < 0.1)
    let source = try await mean(AVURLAsset(url: movie), at: 0.5)
    let first = try await mean(exported, at: 0.5)
    let second = try await mean(exported, at: 1.5)
    #expect(abs(first - source) / source < 0.03, "ungraded: \(first) against \(source)")
    #expect(abs(second / first - 2) < 0.15, "a stop brighter: \(second) against \(first)")
    let tags = try await exported.loadTracks(withMediaType: .video).first?.load(.formatDescriptions).first
        .flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] }
    #expect(tags?[kCVImageBufferTransferFunctionKey as String] as? String == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
}

/// A piece of a timeline is drawn with its own grade, not its clip's in the library (the owner, 2026-12-26: "A clip that's
/// graded in the library is separate from a clip within a timeline"): the clip a stop darker there; here one piece as it
/// came, one a stop brighter, one with no grade of its own, which is its clip's; and the same on a lane over them.
@Test func aPiecesOwnGradeComesBeforeItsClips() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("own-grade-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov")
    try await greyMovie(movie)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Own")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    for _ in 0..<4 {
        project.add(key: "grey", duration: 2)
        project.trim(project.items.count - 1, outS: 1, clipDuration: 2)
    }
    var brighter = EditRecipe(), library = ClipEdit()
    brighter.exposure = 1
    library.grade = EditRecipe()
    library.grade?.exposure = -1
    project.setGrade(EditRecipe(), of: project.items[0].id)
    project.setGrade(brighter, of: project.items[1].id)
    // Over the fourth second, a lane's: a stop brighter over its clip's stop darker.
    project.addOverlay(.video, key: "grey", outS: 1, at: 3)
    project.setGrade(brighter, of: project.overlays[0].id)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie], edits: ["grey": library])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let source = try await mean(AVURLAsset(url: movie), at: 0.5)
    for (at, times) in [(0.5, 1.0), (1.5, 2.0), (2.5, 0.5), (3.5, 2.0)] {
        let light = try await mean(exported, at: at)
        #expect(abs(light / source - times) < 0.08 * times, "at \(at) s: \(light) against \(source) × \(times)")
    }
}

/// Overlays (Cut/Overlay.swift) laid over the storyline (the owner, 2026-12-16): a white picture over the whole frame,
/// then a brighter clip at a quarter of the frame on a lane above, each only while it lasts.
@Test func overlaysLieOverTheStorylineWhileTheyLast() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("overlays-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov"), bright = dir.appendingPathComponent("bright.mov")
    try await greyMovie(movie)
    try await greyMovie(bright, level: 0.6)
    let png = dir.appendingPathComponent("white.png")
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    try CIContext().writePNGRepresentation(of: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36)),
                                           to: png, format: .RGBA8, colorSpace: srgb)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Over")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    project.add(key: "grey", duration: 2)
    project.addOverlay(.picture, key: "white", outS: 0.5, at: 0.5)
    let v = project.addOverlay(.video, key: "bright", inS: 0, outS: 0.6, at: 1.2)
    project.overlays[v].transform = .init(scale: 0.5)
    // On a lane of its own above, though nothing is under it there.
    project.moveOverlay(v, to: 1.2, lane: 0)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie, "bright": bright], pictures: ["white": png])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let grey = try await mean(exported, at: 0.25)
    let white = try await mean(exported, at: 0.75)
    let quarter = try await mean(exported, at: 1.5)
    let after = try await mean(exported, at: 1.9)
    let brightLevel = try await mean(AVURLAsset(url: bright), at: 0.5)
    #expect(white > grey * 2, "the white picture: \(white) over \(grey)")
    let expected = grey * 0.75 + brightLevel * 0.25
    #expect(abs(quarter - expected) / expected < 0.08, "a quarter of the frame brighter: \(quarter), \(expected) expected")
    #expect(abs(after - grey) / grey < 0.03, "after the overlays: \(after) against \(grey)")
}

/// A title (Cut/Title.swift) drawn over the storyline while it lasts: big white words make the frame brighter.
@Test func aTitleIsDrawnOverTheStorylineWhileItLasts() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("title-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov")
    try await greyMovie(movie)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Title")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    project.add(key: "grey", duration: 2)
    let k = project.addTitle(.centred, at: 1)
    project.overlays[k].title?.text = "████"
    project.overlays[k].title?.size = 0.4
    let size = TitleRenderer.size(project.overlays[k].title!, frame: CGSize(width: 256, height: 144))
    #expect(size.height > 144 * 0.4 && size.width < 256)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let before = try await mean(exported, at: 0.5)
    let during = try await mean(exported, at: 1.5)
    #expect(during > before * 1.5, "the title: \(during) over \(before)")
}

/// A clip at twice its speed lasts half as long; a fade in starts from black (the owner, 2026-12-17).
@Test func aClipAtTwiceItsSpeedIsHalfAsLongAndAFadeStartsFromBlack() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov")
    try await greyMovie(movie, seconds: 4)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Speed")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    project.add(key: "grey", duration: 4)
    project.setSpeed(0, 2)
    project.setFades(0, in: 1)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let duration = try await exported.load(.duration).seconds
    #expect(abs(duration - 2) < 0.1, "at 2×, 4 s last \(duration) s")
    let start = try await mean(exported, at: 0.05)
    let middle = try await mean(exported, at: 1.5)
    #expect(start < middle * 0.2, "the fade in: \(start) against \(middle)")
}

/// The owner's A/B for SDR in an HDR timeline (2026-12-17): B keeps an SDR clip's middle tones as on an SDR screen,
/// brighter in HLG than A's conversion, by about the power 1/1.2 of its light; an HLG clip is the same either way.
@Test func sdrClipsMiddleTonesAreKeptBrighterInBThanInA() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sdr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let sdr = dir.appendingPathComponent("sdr.mov"), hlg = dir.appendingPathComponent("hlg.mov")
    try await greyMovie(sdr, level: 0.18, sdr: true)
    try await greyMovie(hlg)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    func exported(_ key: String, _ b: Bool) async throws -> Double {
        var project = Project.create(name: "AB")
        (project.width, project.height, project.fpsNum) = (256, 144, 30)
        project.encoding.sdrAsOnSDR = b
        project.add(key: key, duration: 2)
        let s = try await StorylineComposition.make(project, clips: ["sdr": sdr, "hlg": hlg])
        let out = dir.appendingPathComponent("\(key)-\(b).mov")
        try await s.export(to: out)
        return try await mean(AVURLAsset(url: out), at: 1)
    }
    let a = try await exported("sdr", false), b = try await exported("sdr", true)
    #expect(b > a * 1.1, "B's middle tones: \(b) against A's \(a)")
    let ha = try await exported("hlg", false), hb = try await exported("hlg", true)
    #expect(abs(ha - hb) / ha < 0.01, "an HLG clip changed: \(ha) against \(hb)")
}

/// The timeline runs to its last frame (the owner, 2026-12-17: a picture after the storyline's end never showed): a
/// picture after a 2 s storyline makes the export longer and shows there, black between.
@Test func aPictureAfterTheStorylinesEndIsPartOfTheTimeline() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("past-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov")
    try await greyMovie(movie)
    let png = dir.appendingPathComponent("white.png")
    try CIContext().writePNGRepresentation(of: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36)),
                                           to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Past")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    project.add(key: "grey", duration: 2)
    project.addOverlay(.picture, key: "white", outS: 1, at: 2.5)
    #expect(project.length == 3.5)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie], pictures: ["white": png])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let duration = try await exported.load(.duration).seconds
    #expect(abs(duration - 3.5) < 0.1, "the export lasts \(duration) s")
    let between = try await mean(exported, at: 2.2)
    let picture = try await mean(exported, at: 3.0)
    #expect(between < 0.01, "after the storyline, before the picture: \(between)")
    #expect(picture > 0.5, "the picture: \(picture)")
}

/// A clip on a lane under the storyline shows around a storyline clip made smaller; a picture in the storyline shows
/// for its stretch (the owner, 2026-12-17).
@Test func aLaneUnderTheStorylineAndAPictureInIt() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("under-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let grey = dir.appendingPathComponent("grey.mov"), bright = dir.appendingPathComponent("bright.mov")
    try await greyMovie(grey)
    try await greyMovie(bright, level: 0.6)
    let png = dir.appendingPathComponent("white.png")
    try CIContext().writePNGRepresentation(of: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36)),
                                           to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Under")
    (project.width, project.height, project.fpsNum) = (256, 144, 30)
    project.add(key: "grey", duration: 2)
    project.items[0].transform = .init(scale: 0.5)
    project.addPicture(key: "white", seconds: 1)
    project.addOverlay(.video, key: "bright", outS: 2, at: 0, lane: -1)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": grey, "bright": bright], pictures: ["white": png])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out)
    let exported = AVURLAsset(url: out)
    let g = try await mean(AVURLAsset(url: grey), at: 1), b = try await mean(AVURLAsset(url: bright), at: 1)
    let under = try await mean(exported, at: 1)
    let expected = g * 0.25 + b * 0.75
    #expect(abs(under - expected) / expected < 0.08, "the lane under, around the smaller clip: \(under), \(expected) expected")
    let picture = try await mean(exported, at: 2.5)
    #expect(picture > 0.5, "the picture in the storyline: \(picture)")
}

/// The tags of a movie's picture: transfer function and codec.
private func picture(_ url: URL) async throws -> (transfer: String?, codec: FourCharCode, width: Int, height: Int, duration: Double) {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let description = try #require(try await track.load(.formatDescriptions).first)
    let tags = CMFormatDescriptionGetExtensions(description) as? [String: Any]
    let size = try await track.load(.naturalSize)
    return (tags?[kCVImageBufferTransferFunctionKey as String] as? String, CMFormatDescriptionGetMediaSubType(description),
            Int(size.width), Int(size.height), try await asset.load(.duration).seconds)
}

@Test("The timeline's settings choose the frame, the colour and the codecs of the export", arguments: [
    Encoding(colour: .sdr, video: .h264, videoMbps: 4),
    Encoding(colour: .pq, video: .hevc),
    Encoding(colour: .hlg, video: .proRes422, audio: .pcm, sampleRate: 96000, fill: true),
])
func anExportFollowsTheTimelinesSettings(encoding: Encoding) async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("storyline-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let movie = dir.appendingPathComponent("grey.mov")
    try await greyMovie(movie, seconds: 1)
    GradeCompositor.grader = try FrameGrader(gpu: GPU())
    var project = Project.create(name: "Shaped")
    // A square frame from a 16:9 clip: fitted with black above and below, or filled. (256 wide: an Intel Mac's
    // HEVC encoder refuses a frame under about 160 wide, a parameter error from VideoToolbox.)
    (project.width, project.height, project.fpsNum) = (256, 256, 30)
    project.encoding = encoding
    project.add(key: "grey", duration: 1)
    let storyline = try await StorylineComposition.make(project, clips: ["grey": movie])
    let out = dir.appendingPathComponent("out.mov")
    try await storyline.export(to: out, project: project)
    let p = try await picture(out)
    #expect(abs(p.duration - 1) < 0.1)
    #expect(p.width == 256 && p.height == 256)
    let expectedTransfer: CFString = switch encoding.colour {
    case .hlg: kCVImageBufferTransferFunction_ITU_R_2100_HLG
    case .pq: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
    case .sdr: kCVImageBufferTransferFunction_ITU_R_709_2
    }
    #expect(p.transfer == expectedTransfer as String)
    let expectedCodec: FourCharCode = switch encoding.video {
    case .hevc: kCMVideoCodecType_HEVC
    case .h264: kCMVideoCodecType_H264
    case .proRes422: kCMVideoCodecType_AppleProRes422
    case .proRes422HQ: kCMVideoCodecType_AppleProRes422HQ
    case .proRes4444: kCMVideoCodecType_AppleProRes4444
    }
    #expect(p.codec == expectedCodec)
    // Fitted, the frame is near half black (the clip fills 144 of its 256 rows); filled,
    // the grey covers it all.
    let level = try await mean(AVURLAsset(url: out), at: 0.5)
    let whole = try await mean(AVURLAsset(url: movie), at: 0.5)
    // (Read back in linear light; an SDR export's grey sits lower, converted by AVFoundation.)
    if encoding.fill {
        #expect(level > whole * 0.5, "filled: \(level) against \(whole)")
    } else {
        #expect(level < whole * 0.75 && level > whole * 0.25, "fitted: \(level) against \(whole)")
    }
}
#endif
