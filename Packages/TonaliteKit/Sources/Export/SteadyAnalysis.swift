// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip's shaking, measured for its steadying (Cut's `Steadying`): every frame read small (1024 pixels wide, the
// decoder scaling it: scaling the full frame afterwards took four times as long on a 4216 × 3016 take), and how far
// its picture moved from the frame before found by Vision's translational registration. Turns and tilts are not
// measured: the steadying shifts frames, it doesn't turn them. A take from Tonalité's camera has its phone's motion
// beside it (`motion.csv`, `frames.csv`; the sensor's size in `stats.json`, or `mosaic.json` where the take's stop
// was cut short): read here for Cut's steadying by the motion, which turns frames about all three axes.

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
        let natural = try await track.load(.naturalSize)
        var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        if natural.width > Double(width) {
            // Frames come out of the decoder already small (the height to the same scale, whole).
            settings[kCVPixelBufferWidthKey as String] = width
            settings[kCVPixelBufferHeightKey as String] = Int((natural.height * Double(width) / natural.width).rounded(.down))
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw Failure.unreadable }
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        var times: [Double] = []
        var motion: [(Double, Double)] = []
        var previous: CGImage?
        // Each frame's objects let go before the next: the frame's buffer, Core Image's and Vision's are autoreleased,
        // and on the phone they lived until this returned (2026-12-15: 3 MB a frame at 1024 wide; 51 MB a frame when
        // the frames were read full size, which killed the app on a 434-frame take, two seconds in, no report kept).
        while let sample = output.copyNextSampleBuffer() {
            autoreleasepool {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                let image = CIImage(cvPixelBuffer: buffer)
                let scale = Double(width) / image.extent.width
                guard let small = context.createCGImage(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
                                                        from: CGRect(x: 0, y: 0, width: Double(width),
                                                                     height: (image.extent.height * scale).rounded(.down))) else { return }
                if let previous {
                    motion.append(moved(from: previous, to: small))
                } else {
                    motion.append((0, 0))
                }
                times.append(time)
                previous = small
                if duration > 0 { progress(min(1, time / duration)) }
            }
        }
        if reader.status == .failed { throw reader.error ?? Failure.unreadable }
        return Steadying.from(times: times, motion: motion)
    }

    /// The motion files beside a take's film: `motion.csv` and `frames.csv` (Capture's Motion.swift). The take's
    /// `stats.json` is not required: a take whose stop was cut short (the owner's of 2026-12-13, the watchdog) has
    /// none, and its sensor's size is in `mosaic.json`.
    public static func hasMotion(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        return ["motion.csv", "frames.csv"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    /// The steadying of a take's film by the phone's motion (Cut's `TakeMotion`), from the files beside it. The
    /// sensor's size: `stats.json`'s `captureSize`, else `mosaic.json`'s `sensorWidth` and `sensorHeight`, else the
    /// film's own.
    public static func fromMotion(_ url: URL, seconds: Double = 0.6) async throws -> Steadying {
        let folder = url.deletingLastPathComponent()
        let motion = try String(contentsOf: folder.appendingPathComponent("motion.csv"), encoding: .utf8)
        let frames = try String(contentsOf: folder.appendingPathComponent("frames.csv"), encoding: .utf8)
        func json(_ name: String) -> [String: Any]? {
            (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let captured = (json("stats.json")?["captureSize"] as? [NSNumber])?.map(\.intValue)
            ?? json("mosaic.json").flatMap { m in
                (m["sensorWidth"] as? NSNumber).flatMap { w in (m["sensorHeight"] as? NSNumber).map { [w.intValue, $0.intValue] } }
            }
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        let size = try await track.load(.naturalSize)
        let sensor = captured.flatMap { $0.count == 2 ? ($0[0], $0[1]) : nil } ?? (Int(size.width), Int(size.height))
        let take = try TakeMotion(motion: motion, frames: frames, sensor: sensor)
        return Steadying.from(motion: take, movieTimes: take.movieTimes, width: Int(size.width), height: Int(size.height),
                              seconds: seconds)
    }

    /// The take has its people beside its film (Capture's People.swift).
    public static func hasPeople(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        return ["people.csv", "frames.csv"].allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// The framing of a take's film on its people (Cut's `Framing`), from the files beside it; nil where the take
    /// never had anybody. The sensor's size as `fromMotion` reads it.
    public static func framing(_ url: URL, closeness: Double = Framing.closenessDefault) async throws -> Framing? {
        let folder = url.deletingLastPathComponent()
        let people = try TakePeople(people: String(contentsOf: folder.appendingPathComponent("people.csv"), encoding: .utf8),
                                    frames: String(contentsOf: folder.appendingPathComponent("frames.csv"), encoding: .utf8))
        func json(_ name: String) -> [String: Any]? {
            (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let captured = (json("stats.json")?["captureSize"] as? [NSNumber])?.map(\.intValue)
            ?? json("mosaic.json").flatMap { m in
                (m["sensorWidth"] as? NSNumber).flatMap { w in (m["sensorHeight"] as? NSNumber).map { [w.intValue, $0.intValue] } }
            }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        let size = try await track.load(.naturalSize)
        let length = try await asset.load(.duration).seconds
        let film = (Int(size.width), Int(size.height))
        return Framing.from(people: people, length: length, film: film, sensor: captured.flatMap { $0.count == 2 ? ($0[0], $0[1]) : nil } ?? film,
                            closeness: closeness)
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
