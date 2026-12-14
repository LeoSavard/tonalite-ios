// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's shaking, measured for its steadying (Cut's `Steadying`): every frame read small (1024 pixels wide), and
// how far its picture moved from the frame before found by Vision's translational registration. Turns and tilts are
// not measured: the steadying shifts frames, it doesn't turn them. A take from Tonalité's camera has its phone's
// motion beside it (`motion.csv`, `frames.csv`, `stats.json`): read here for Cut's steadying by the motion, which
// turns frames about all three axes.

#if canImport(Vision) && canImport(AVFoundation)
import AVFoundation
import CoreImage
import Cut
import Vision

public enum SteadyAnalysis {
    public enum Failure: Error, CustomStringConvertible {
        case noPicture, unreadable

        public var description: String {
            switch self {
            case .noPicture: "the clip has no picture"
            case .unreadable: "the clip's frames could not be read"
            }
        }
    }

    /// The width frames are measured at: Vision's registration finds whole pixels, so a pixel here is a quarter of a
    /// pixel of a 4K film's width. (At 256 wide, a still-handed take measured no shake at all.)
    static let width = 1024

    /// The steadying of the movie at `url`; `progress` from 0 to 1 by the clip's time.
    public static func measure(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Steadying {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        let duration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw Failure.unreadable }
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        var times: [Double] = []
        var motion: [(Double, Double)] = []
        var previous: CGImage?
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let image = CIImage(cvPixelBuffer: buffer)
            let scale = Double(width) / image.extent.width
            guard let small = context.createCGImage(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
                                                    from: CGRect(x: 0, y: 0, width: Double(width),
                                                                 height: (image.extent.height * scale).rounded(.down))) else { continue }
            if let previous {
                motion.append(moved(from: previous, to: small))
            } else {
                motion.append((0, 0))
            }
            times.append(time)
            previous = small
            if duration > 0 { progress(min(1, time / duration)) }
        }
        if reader.status == .failed { throw reader.error ?? Failure.unreadable }
        return Steadying.from(times: times, motion: motion)
    }

    /// The motion files beside a take's film: `motion.csv`, `frames.csv` and `stats.json` (Capture's Motion.swift).
    public static func hasMotion(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        return ["motion.csv", "frames.csv", "stats.json"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    /// The steadying of a take's film by the phone's motion (Cut's `TakeMotion`), from the files beside it.
    public static func fromMotion(_ url: URL, seconds: Double = 0.6) async throws -> Steadying {
        let folder = url.deletingLastPathComponent()
        let motion = try String(contentsOf: folder.appendingPathComponent("motion.csv"), encoding: .utf8)
        let frames = try String(contentsOf: folder.appendingPathComponent("frames.csv"), encoding: .utf8)
        let stats = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("stats.json"))) as? [String: Any]
        let captured = (stats?["captureSize"] as? [NSNumber])?.map(\.intValue)
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        let size = try await track.load(.naturalSize)
        let sensor = captured.flatMap { $0.count == 2 ? ($0[0], $0[1]) : nil } ?? (Int(size.width), Int(size.height))
        let take = try TakeMotion(motion: motion, frames: frames, sensor: sensor)
        return Steadying.from(motion: take, movieTimes: take.movieTimes, width: Int(size.width), height: Int(size.height),
                              seconds: seconds)
    }

    /// How far the picture moved from `a` to `b`, shares of the frame, x right and y down; none where Vision finds
    /// nothing.
    public static func moved(from a: CGImage, to b: CGImage) -> (Double, Double) {
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: b)
        do {
            try VNImageRequestHandler(cgImage: a).perform([request])
        } catch {
            return (0, 0)
        }
        guard let t = request.results?.first?.alignmentTransform else { return (0, 0) }
        // The transform brings `b` onto `a` (in pixels, y up): the picture moved the other way.
        return (-Double(t.tx) / Double(b.width), Double(t.ty) / Double(b.height))
    }
}
#endif
