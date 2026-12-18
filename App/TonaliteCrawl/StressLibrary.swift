// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The stress test's own library (Stress.swift; docs/TESTING.md, "The app's screens"): a folder of the Mac's, made anew
// for each launch, that a debug build keeps its videos' library in (`-TonaliteLibrary`, Storage.swift). In it: three
// small movies with sound, a picture, and a timeline that uses them every way the page offers (three clips in the
// storyline, one at twice its speed; a clip and a title on lanes over it, a picture on a lane under it); for Photos,
// some photos its Recent begins with. So a run starts
// from the same library whatever the simulator holds, and may delete, move and export anything: nothing of the
// simulator's own library is touched.

import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

enum StressLibrary {
    /// The stand-in timeline's name, and its card on the Videos page.
    static let timeline = "Stress"

    /// A new library under the tests' temporary folder, named `name`; one of that name before is removed. With
    /// `timeline`, the stand-in timeline is in it; with `crowded`, a timeline of forty short pieces in its place; with
    /// `panorama`, Photos' Recent has a photo four times as wide as it is high after the others (`stress-wide.png`).
    static func make(_ name: String, timeline: Bool = true, recent: Int = 0, crowded: Bool = false, panorama: Bool = false) throws -> URL {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tonalite-stress", isDirectory: true)
        let library = root.appendingPathComponent(name, isDirectory: true)
        try? fm.removeItem(at: library)
        let videos = library.appendingPathComponent("Videos", isDirectory: true)
        let pictures = library.appendingPathComponent("Pictures", isDirectory: true)
        let projects = library.appendingPathComponent("Projects", isDirectory: true)
        for folder in [videos, pictures, projects] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        // The movies are made once a run of the tests, then copied.
        let made = root.appendingPathComponent("made", isDirectory: true)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        for (file, seconds, hue, tone) in [("stress-a.mov", 4, 0.0, 440.0), ("stress-b.mov", 6, 0.33, 660.0), ("stress-c.mov", 2, 0.66, 330.0)] {
            let kept = made.appendingPathComponent(file)
            if !fm.fileExists(atPath: kept.path) { try movie(kept, seconds: seconds, hue: hue, tone: tone) }
            try fm.copyItem(at: kept, to: videos.appendingPathComponent(file))
        }
        try picture(pictures.appendingPathComponent("stress-p.png"), width: 640, height: 480, mark: 0)
        if crowded {
            try Data(crowdedProject.utf8).write(to: projects.appendingPathComponent("stress-crowded.json"))
        } else if timeline {
            try Data(project.utf8).write(to: projects.appendingPathComponent("stress-standin.json"))
        }
        // Photos' Recent on a stand-in library begins with these (RecentStore.swift): new photos each time (the clock
        // marks them), so each begins without an edit.
        if recent > 0 || panorama {
            let folder = library.appendingPathComponent("Recent photos", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let now = UInt64(Date().timeIntervalSince1970 * 1000)
            for n in 0..<recent {
                try picture(folder.appendingPathComponent("stress-\(n + 1).png"), width: 800 + 200 * n, height: 600, mark: now &+ UInt64(n))
            }
            if panorama { try picture(folder.appendingPathComponent("stress-wide.png"), width: 2400, height: 600, mark: now &+ 99) }
        }
        return library
    }

    /// A photo for the photo editor, different at each call (`mark`), so its edit starts empty: the editor keeps a
    /// photo's edit by what the file holds.
    static func photo(_ name: String, mark: UInt64) throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("tonalite-stress/photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name + ".png")
        try? FileManager.default.removeItem(at: url)
        try picture(url, width: 1600, height: 1200, mark: mark)
        return url
    }

    /// The stand-in timeline, in the web's JSON (Cut's Project reads a missing field as its default): 1920 × 1080 at
    /// 30, HLG as a new timeline is, so its SDR clips show the SDR A/B in its settings.
    private static let project = """
    {"id": "stress-standin", "name": "\(timeline)", "width": 1920, "height": 1080, "fps_num": 30, "fps_den": 1, "updated": 1,
     "items": [
       {"id": "stress-item-1", "key": "Videos/stress-a.mov", "in_s": 0, "out_s": 4},
       {"id": "stress-item-2", "key": "Videos/stress-b.mov", "in_s": 1, "out_s": 5, "speed": 2},
       {"id": "stress-item-3", "key": "Videos/stress-c.mov", "in_s": 0, "out_s": 2}],
     "overlays": [
       {"id": "stress-over-1", "kind": "video", "key": "Videos/stress-c.mov", "in_s": 0, "out_s": 2, "at_s": 1, "lane": 0},
       {"id": "stress-over-2", "kind": "title", "key": "title", "in_s": 0, "out_s": 3, "at_s": 4, "lane": 1,
        "title": {"text": "Stress", "style": "plain"}},
       {"id": "stress-over-3", "kind": "picture", "key": "Pictures/stress-p.png", "in_s": 0, "out_s": 4, "at_s": 2, "lane": -1}]}
    """

    /// A timeline of forty half-second pieces of the three movies, in place of the stand-in one (`crowded`): its
    /// composition takes the app a moment to make, as a long timeline's does on a phone.
    private static var crowdedProject: String {
        let items = (0..<40).map { n -> String in
            let from = Double(n % 3) * 0.5
            return "{\"id\": \"crowd-\(n)\", \"key\": \"Videos/stress-\(["a", "b", "c"][n % 3]).mov\", \"in_s\": \(from), \"out_s\": \(from + 0.5)}"
        }
        return "{\"id\": \"stress-crowded\", \"name\": \"Crowded\", \"width\": 1280, \"height\": 720, \"fps_num\": 30, \"fps_den\": 1, \"updated\": 1, "
            + "\"items\": [\(items.joined(separator: ", "))]}"
    }

    // MARK: Making the files

    /// A movie of `seconds` at 30 frames a second, 320 × 180 in H.264: a bar that crosses the frame over a ground of
    /// `hue`, with a tone in AAC. As the engine's tests make theirs (RenderTests/SoundApartTests).
    private static func movie(_ url: URL, seconds: Int, hue: Double, tone: Double) throws {
        let (width, height) = (320, 180)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        let rate = 48_000.0
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
        ], sourceFormatHint: format)
        picture.expectsMediaDataInRealTime = true
        sound.expectsMediaDataInRealTime = true
        writer.add(picture)
        writer.add(sound)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let ground = UIColor(hue: hue, saturation: 0.5, brightness: 0.45, alpha: 1).cgColor.components ?? [0.4, 0.4, 0.4, 1]
        func ready(_ input: AVAssetWriterInput) throws {
            let deadline = Date().addingTimeInterval(20)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                usleep(2000)
            }
        }
        let chunk = Int(rate) / 30
        let frames = 30 * seconds
        for n in 0..<frames {
            try ready(picture)
            var made: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                let bar = n * (width - 24) / max(frames - 1, 1)
                let pixels = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        let on = x >= bar && x < bar + 24
                        let p = pixels + y * stride + x * 4
                        p[0] = on ? 235 : UInt8(ground[2] * 255)
                        p[1] = on ? 235 : UInt8(ground[1] * 255)
                        p[2] = on ? 235 : UInt8(ground[0] * 255)
                        p[3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))

            try ready(sound)
            let start = n * chunk
            var samples = (0..<chunk).map { Int16(sin(Double(start + $0) * 2 * .pi * tone / rate) * 8000) }
            var block: CMBlockBuffer?
            let bytes = chunk * 2
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                               customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
            guard let block, let format else { throw CocoaError(.fileWriteUnknown) }
            samples.withUnsafeMutableBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: chunk,
                presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &sample)
            if let sample { sound.append(sample) }
        }
        picture.markAsFinished()
        sound.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        guard done.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    /// A picture of gradients and a few shapes; `mark` changes what it holds, a little.
    private static func picture(_ url: URL, width: Int, height: Int, mark: UInt64) throws {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let gradient = CGGradient(colorsSpace: nil, colors: [
                CGColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1), CGColor(red: 0.9, green: 0.6, blue: 0.3, alpha: 1),
                CGColor(red: 0.95, green: 0.95, blue: 0.9, alpha: 1)] as CFArray, locations: [0, 0.6, 1]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let (w, h) = (CGFloat(width), CGFloat(height))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
        context.setFillColor(CGColor(red: 0.15, green: 0.5, blue: 0.2, alpha: 1))
        context.fillEllipse(in: CGRect(x: w * 0.15, y: h * 0.2, width: w * 0.3, height: h * 0.4))
        context.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.15, alpha: 1))
        context.fill(CGRect(x: w * 0.6, y: h * 0.55, width: w * 0.25, height: h * 0.3))
        // The mark: sixteen small squares, each grey or white by one of its bits.
        for bit in 0..<16 {
            let on = (mark >> UInt64(bit)) & 1 == 1
            context.setFillColor(CGColor(gray: on ? 1 : 0.35, alpha: 1))
            context.fill(CGRect(x: 8 + CGFloat(bit) * 14, y: 8, width: 12, height: 12))
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
