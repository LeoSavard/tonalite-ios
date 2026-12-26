// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take's picture before it is developed (the owner, 2026-12-26: "its confusing to look for movies in takes instead of
// recents"): one frame of its mosaic, a second in, developed at half size in the one pass that size takes
// (`MosaicDevelop`), then made small, in sRGB, the way up the take plays. For the video library's tiles; the film's own
// picture takes its place once there is one.

#if canImport(Metal)  // the GPU: Apple's platforms only; on Linux this compiles to nothing (docs/CI.md)
import AVFoundation
import CoreImage
import Foundation
import Metal
import MetalKernels
import RawIngest
import Video

public enum TakePoster {
    /// The picture of `take`, `longest` pixels on its longer side at most. On a thread that may wait: never the main one.
    public static func make(take: URL, kernels: Kernels, longest: Int = 480) throws -> CGImage {
        try autoreleasepool {
            let mosaic = try MosaicDevelop(kernels: kernels, take: take)
            let layout = mosaic.layout
            let asset = MosaicLayout.asset(layout.movieURL(take))
            guard let track = try awaitValue({ try await asset.loadTracks(withMediaType: .video) }).first else {
                throw SetupError("\(layout.movieName) has no video")
            }
            let length = try awaitValue({ try await asset.load(.duration) }).seconds
            // As a clip's picture is chosen: a second in, or the middle of a shorter take.
            let at = length.isFinite ? min(1, length / 2) : 0

            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: layout.movieChroma.pixelFormat,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw SetupError("the reader refuses the mosaic's video") }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: at, preferredTimescale: 600), duration: .positiveInfinity)
            guard reader.startReading() else { throw SetupError("reader: \(String(describing: reader.error))") }
            defer { reader.cancelReading() }
            guard let sample = output.copyNextSampleBuffer(), let source = CMSampleBufferGetImageBuffer(sample) else {
                throw SetupError("no frame in \(layout.movieName)")
            }

            var choice = DevelopChoice()
            choice.size = .half
            let developer = try choice.developer(kernels: kernels, frame: try mosaic.description(at: at))
            try kernels.prepare(developer.kernelNames(btp2: false, output: .c420))
            let developed = try HLG.makeBuffer(width: developer.outputWidth, height: developer.outputHeight)
            let from = try Biplanar.planes(of: source, device: kernels.device)
            let to = try Biplanar.planes(of: developed, device: kernels.device)
            guard let cmd = kernels.queue.makeCommandBuffer() else { throw SetupError("no command buffer") }
            developer.encode(cmd, .mosaic(luma: from.luma, chroma: from.chroma, params: layout.params()), luma: to.luma, chroma: to.chroma)
            GreyMaps.synchronize(cmd, [to.luma, to.chroma])
            try kernels.check()
            cmd.commit()
            cmd.waitUntilCompleted()
            guard cmd.status == .completed else { throw SetupError("GPU: \(cmd.error.map { "\($0)" } ?? "status \(cmd.status.rawValue)")") }
            return try picture(developed, rotation: layout.rotation, longest: longest)
        }
    }

    /// The HLG frame as an sRGB picture, turned `rotation` degrees clockwise.
    static func picture(_ frame: CVPixelBuffer, rotation: Int, longest: Int) throws -> CGImage {
        var image = CIImage(cvPixelBuffer: frame, options: [.toneMapHDRtoSDR: true])
        switch ((rotation % 360) + 360) % 360 {
        case 90: image = image.oriented(.right)
        case 180: image = image.oriented(.down)
        case 270: image = image.oriented(.left)
        default: break
        }
        let scale = min(1, CGFloat(longest) / max(image.extent.width, image.extent.height))
        image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
        let size = CGRect(x: image.extent.minX, y: image.extent.minY, width: image.extent.width.rounded(.down), height: image.extent.height.rounded(.down))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let made = CIContext(options: [.cacheIntermediates: false]).createCGImage(image, from: size, format: .RGBA8, colorSpace: space) else {
            throw SetupError("the take's picture could not be made")
        }
        return made
    }
}
#endif
