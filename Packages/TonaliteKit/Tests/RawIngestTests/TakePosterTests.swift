// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take's picture before it is developed (Capture's TakePoster), on this machine's GPU: a take drawn half red and half
// blue, written as the camera writes one (the mosaic as a picture, HEVC Main 10), gives a small picture with each half its
// colour, the way up the take plays.

#if canImport(Metal)
import AVFoundation
import Capture
import CoreGraphics
import Foundation
import Metal
import MetalKernels
import RawIngest
import Testing
import Video

@Suite("A take's picture")
struct TakePosterTests {
    static let sensor = (width: 512, height: 384)

    /// A take of `frames` frames, red on the sensor's left and blue on its right, played turned `rotation` degrees.
    private static func take(rotation: Int, frames: Int = 6) throws -> URL {
        guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError("no Metal device") }
        let kernels = try Kernels(device: device)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("take-poster-\(UUID().uuidString)/take-01", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (w, h) = sensor
        // White-balanced Rec. 709 (D65), as take-develop's drawn scene.
        let frame = try Btp2Frame(width: w, height: h, pattern: 3, black: FullSizeTests.black, white: FullSizeTests.white,
                                  cameraToXYZ: [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505], gain: 1)
        var layout = MosaicLayout(frame: frame, fps: 24, rotation: rotation, codec: .hevc, bitsPerSecond: 40_000_000, arrangement: .picture)
        layout.movie = MosaicLayout.movieName(recordedAt: Date())
        try layout.write(folder)
        var format = MovieFormat()
        (format.codec, format.audio, format.bitsPerSecond) = (.hevc, .none, layout.bitsPerSecond)
        let writer = try HLGMovieWriter(url: layout.movieURL(folder), width: layout.movieWidth, height: layout.movieHeight, fps: 24,
                                        format: format, realTime: false, hlg: false)
        let sensels = FullSizeTests.sensels(sensor: sensor) { x, _ in x < w / 2 ? [0.5, 0.04, 0.04] : [0.04, 0.04, 0.5] }
        let words = try FullSizeTests.words(device, sensels, frame)
        let packer = MosaicPacker(kernels: kernels, layout: layout)
        let log = MosaicFrameLog(take: folder)
        for n in 0..<frames {
            let buffer = try writer.makeBuffer()
            let planes = try Biplanar.planes(of: buffer, device: device)
            guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
            packer.encode(cmd, words: words, luma: planes.luma, chroma: planes.chroma)
            GreyMaps.synchronize(cmd, [planes.luma, planes.chroma])
            cmd.commit()
            cmd.waitUntilCompleted()
            try writer.append(buffer, index: n)
            log.write(MosaicFrame(t: Double(n) / 24, frame: frame))
        }
        log.close()
        try writer.finish()
        return folder
    }

    /// The picture's colour at a place in it, 0…1 across and down.
    private static func colour(_ image: CGImage, _ x: Double, _ y: Double) throws -> (r: Int, g: Int, b: Int) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw SetupError("no context") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let i = (Int(y * Double(image.height)) * image.width + Int(x * Double(image.width))) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// Where the red half and the blue half are once the take is turned: a quarter turn clockwise puts the sensor's left on top.
    static let turns: [(rotation: Int, red: (Double, Double), blue: (Double, Double))] = [
        (0, (0.2, 0.5), (0.8, 0.5)), (90, (0.5, 0.2), (0.5, 0.8)), (180, (0.8, 0.5), (0.2, 0.5)), (270, (0.5, 0.8), (0.5, 0.2)),
    ]

    @Test("Each half has its colour, the way up the take plays", arguments: 0..<4)
    func halves(_ k: Int) throws {
        let turn = Self.turns[k]
        let take = try Self.take(rotation: turn.rotation)
        defer { try? FileManager.default.removeItem(at: take.deletingLastPathComponent()) }
        guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError("no Metal device") }
        let picture = try TakePoster.make(take: take, kernels: try Kernels(device: device), longest: 128)
        #expect(max(picture.width, picture.height) == 128 && min(picture.width, picture.height) == 96, "\(picture.width) × \(picture.height)")
        #expect((picture.width > picture.height) == (turn.rotation % 180 == 0), "\(picture.width) × \(picture.height), turned \(turn.rotation)")
        let red = try Self.colour(picture, turn.red.0, turn.red.1), blue = try Self.colour(picture, turn.blue.0, turn.blue.1)
        #expect(red.r > 2 * red.b && red.r > 2 * red.g, "the red half is \(red)")
        #expect(blue.b > 2 * blue.r && blue.b > 2 * blue.g, "the blue half is \(blue)")

        // The film's own picture, which takes its place once the take is developed, as the library makes a clip's.
        let kernels = try Kernels(device: device)
        let develop = try MosaicDevelop(kernels: kernels, take: take)
        var format = MovieFormat()
        (format.codec, format.audio, format.bitsPerSecond) = (.hevc, .none, 40_000_000)
        var choice = DevelopChoice()
        choice.size = .half
        try develop.run(format: format, makeDeveloper: { try choice.developer(kernels: kernels, frame: $0) }) { _ in true }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: take.appendingPathComponent(MosaicDevelop.outputName)))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 128, height: 128)
        let film = try generator.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil)
        for (name, at, mine) in [("red", turn.red, red), ("blue", turn.blue, blue)] {
            let its = try Self.colour(film, at.0, at.1)
            let apart = max(abs(its.r - mine.r), abs(its.g - mine.g), abs(its.b - mine.b))
            // Core Image maps the HLG to sRGB here and AVFoundation there: 15 of 255 apart on these, measured.
            #expect(apart <= 20, "the \(name) half: the take's picture \(mine), the film's \(its)")
        }
    }

    @Test("A folder with no mosaic has none") func nothing() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError("no Metal device") }
        let kernels = try Kernels(device: device)
        #expect(throws: (any Error).self) { try TakePoster.make(take: FileManager.default.temporaryDirectory, kernels: kernels) }
    }
}
#endif
