// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A take of Tonalité's camera steadied by its phone's motion, against the same steadied by Vision's measure and as
// it was shot: what shake is left, measured by Vision on the frames as the compositor turns them. On the Mac, with a
// take beside its motion files: STEADY_TAKE=/path/to/take/developed.mov (STEADY_FRAMES, how many frames; 600).

#if canImport(Vision) && canImport(AVFoundation)
import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import Cut
@testable import Export

@Suite struct SteadyByMotionTests {
    /// The width frames are measured at: Vision's registration finds whole pixels.
    static let side = Int(ProcessInfo.processInfo.environment["STEADY_SIDE"] ?? "") ?? 1024

    /// The shake left in a film steadied by `steady` (none: as shot): every frame turned by the compositor, read
    /// 256 wide, its move from the frame before measured; the path of those moves against itself smoothed over a
    /// third of a second; the root mean square of the difference, in pixels of the film's width.
    static func shakeLeft(_ url: URL, _ steady: Steadying?, frames: Int) async throws -> (rms: Double, difference: Double, frames: Int) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        #expect(reader.startReading())
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        var previous: CGImage?
        var previousGrey: [UInt8] = []
        var difference = 0.0
        var px: [Double] = [0], py: [Double] = [0]
        var read = 0
        while read < frames, let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            var image = CIImage(cvPixelBuffer: buffer)
            if let steady { image = GradeCompositor.steadied(image, steady, at: time) }
            // The middle 80 %, so that the edges a turn brings in at its limit don't count.
            let e = image.extent.insetBy(dx: image.extent.width * 0.1, dy: image.extent.height * 0.1)
            let scale = Double(Self.side) / e.width
            let small = image.cropped(to: e).transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).scaledBy(x: 1, y: 1))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let cg = context.createCGImage(small, from: CGRect(x: 0, y: 0, width: Double(Self.side), height: (e.height * scale).rounded(.down))) else { continue }
            // The frame's grey, 512 wide, against the one before: the mean of their differences.
            let gw = 512, gh = Int((e.height * 512 / e.width).rounded(.down))
            var grey = [UInt8](repeating: 0, count: gw * gh)
            context.render(small.transformed(by: CGAffineTransform(scaleX: 512 / Double(Self.side), y: 512 / Double(Self.side))),
                           toBitmap: &grey, rowBytes: gw, bounds: CGRect(x: 0, y: 0, width: gw, height: gh), format: .L8, colorSpace: nil)
            if !previousGrey.isEmpty {
                var sum = 0
                for i in grey.indices { sum += abs(Int(grey[i]) - Int(previousGrey[i])) }
                difference += Double(sum) / Double(grey.count)
            }
            previousGrey = grey
            if let previous {
                let m = SteadyAnalysis.moved(from: previous, to: cg)
                px.append(px.last! + m.0 * e.width); py.append(py.last! + m.1 * e.height)
            }
            previous = cg
            read += 1
        }
        reader.cancelReading()
        let sigma = 0.33 * 30
        let sx = Steadying.smooth(px, sigma: sigma), sy = Steadying.smooth(py, sigma: sigma)
        var sum = 0.0
        for i in px.indices { sum += (px[i] - sx[i]) * (px[i] - sx[i]) + (py[i] - sy[i]) * (py[i] - sy[i]) }
        return ((sum / Double(px.count)).squareRoot(), difference / Double(max(1, read - 1)), read)
    }

    @Test func aTakeSteadiedByItsMotionShakesLessThanByThePicture() async throws {
        guard let path = ProcessInfo.processInfo.environment["STEADY_TAKE"] else { return }
        let url = URL(fileURLWithPath: path)
        let frames = Int(ProcessInfo.processInfo.environment["STEADY_FRAMES"] ?? "") ?? 600
        #expect(SteadyAnalysis.hasMotion(url))
        let clock = ContinuousClock()
        var started = clock.now
        let motion = try await SteadyAnalysis.fromMotion(url)
        let motionTime = clock.now - started
        started = clock.now
        let vision = try await SteadyAnalysis.measure(url)
        let visionTime = clock.now - started
        let shot = try await Self.shakeLeft(url, nil, frames: frames)
        let byVision = try await Self.shakeLeft(url, vision, frames: frames)
        let byMotion = try await Self.shakeLeft(url, motion, frames: frames)
        print("""
            steadying \(url.lastPathComponent), \(shot.frames) frames: shake left (rms px of the film) \
            as shot \(String(format: "%.2f", shot.rms)), by Vision \(String(format: "%.2f", byVision.rms)) \
            (zoom \(vision.zoom), measured in \(visionTime)), by the motion \(String(format: "%.2f", byMotion.rms)) \
            (zoom \(motion.zoom), read in \(motionTime)); frames' mean difference (of 255) as shot \
            \(String(format: "%.3f", shot.difference)), by Vision \(String(format: "%.3f", byVision.difference)), by the \
            motion \(String(format: "%.3f", byMotion.difference))
            """)
        // A shaken take is steadier, by the motion more than by Vision; a still one (on a stand) is left as it was,
        // but for its resampling.
        if shot.rms > 1 {
            #expect(byMotion.difference < shot.difference * 0.8)
            #expect(byMotion.difference < byVision.difference)
        } else {
            #expect(byMotion.difference < shot.difference * 1.05)
        }
    }
}
#endif
