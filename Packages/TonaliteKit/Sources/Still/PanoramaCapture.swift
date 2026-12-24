// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What the camera's frames become as a panorama is taken (docs/PANORAMA.md, "Taking one"): a frame of the survey into
// what the survey keeps of it, and a direction's frames into the package: merged into one mosaic (BurstMerge), written,
// each with where the phone's motion says the camera looked while it was exposed. The app's part is the camera and
// the screen; this is the rest, plain Swift, tested on Linux.

import Foundation

public enum PanoramaCapture {
    /// What one of the sensor's frames says of the scene where the camera `looking` sees it, for the survey.
    public static func sample(_ f: ShotWriter.Frame, looking: Rotation) -> PanoramaSurvey.Sample? {
        guard let seconds = f.camera.exposureSeconds, let iso = f.camera.iso, seconds > 0, iso > 0 else { return nil }
        let (w, h) = (f.camera.width, f.camera.height)
        let sensels = f.packed.withUnsafeBytes { Btp2.unpack($0, width: w, height: h, bytesPerRow: f.bytesPerRow) }
        let levels = sensels.withUnsafeBufferPointer {
            PanoramaSurvey.levels($0, width: w, height: h, black: f.black, white: f.white)
        }
        let yp = looking.yawPitch
        var s = PanoramaSurvey.Sample(time: f.camera.time, yaw: yp.yaw, pitch: yp.pitch, exposureSeconds: seconds, iso: iso,
                                      highlight: levels.highlight, clipped: levels.clipped, shadow: levels.shadow)
        s.lensPosition = f.camera.lensPosition
        return s
    }

    /// One of the sensor's frames as it came, small, for the screen: no merge, no noise taken out.
    public struct Glance: Sendable, Equatable {
        public var width: Int
        public var height: Int
        /// sRGB, three bytes a pixel, as the sensor reads the frame (not turned upright).
        public var rgb: Data
        /// How bright a scene that fills the sensor in a second at ISO 1 is shown: the same for every frame of a
        /// panorama, however each was exposed. The frame's own values are shown this many times over its light brighter.
        public var level: Double
    }

    /// `f` for the screen, its long side at most `edge`. `level`: how bright the scene is shown (`Glance.level`), the
    /// first frame's for every other of its panorama, so that they compare, one given more light than another too; nil, for
    /// the first of them, what brings this frame's mean to a middle grey (a frame held for its highlights, or taken in
    /// the dark, is nearly black as it is).
    public static func glance(_ f: ShotWriter.Frame, level: Double? = nil, edge: Int = 512) -> Glance {
        var dng = ShotWriter.dng(f, orientation: 1, date: Date(timeIntervalSince1970: 0), model: "")
        let light = f.recorded ?? 1
        let level = level ?? min(64, max(1, 0.15 / max(mean(dng), 1e-6))) * light
        dng.baselineExposure = Float(log2(level / light))
        let small = dng.thumbnail(edge: edge)
        return Glance(width: small.width, height: small.height, rgb: small.rgb, level: level)
    }

    /// The mean of a frame's sensels above black over its range (0 to 1), one block of the mosaic in 256.
    private static func mean(_ d: MosaicDNG) -> Double {
        var sum = 0.0, count = 0.0
        for y in stride(from: 0, to: d.height - 1, by: 32) {
            for x in stride(from: 0, to: d.width - 1, by: 32) {
                for k in 0..<4 { sum += Double(d.sensels[(y + k / 2) * d.width + x + k % 2]) }
                count += 4
            }
        }
        return (sum / max(count, 1) - Double(d.black)) / Double(max(d.white - d.black, 1))
    }

    /// One direction's frames, in the order taken, into `folder`: one frame as it is; several merged into one mosaic of
    /// sixteen times the sensor's levels, and each of them written too when `keep` (for a server to merge again).
    ///
    /// - `index`: the direction's place in the panorama, from 1; `target`: the guide's point it was taken for.
    /// - `looking`: where the camera looked when the shutter went, for a frame the motion has nothing for.
    /// - `track`: the phone's motion around the frames' times: each frame's rotation is the motion's at the middle of
    ///   its exposure, and its blur what the gyroscope measured over it.
    public static func write(_ frames: [ShotWriter.Frame], index: Int, lens: String, orientation: UInt16, looking: Rotation,
                             track: MotionTrack?, target: Int? = nil, fieldOfView: Double, keep: Bool = false, folder: URL,
                             date: Date, model: String = "iPhone") throws -> Panorama.Frame {
        guard !frames.isEmpty else { throw MosaicDNG.Failure.shape("a direction needs a frame") }
        let dngs = frames.map { ShotWriter.dng($0, orientation: orientation, date: date, model: model) }
        var dng = dngs[0]
        var reference = 0
        var merged: Panorama.Merged?
        if dngs.count > 1 {
            let out = try BurstMerge.merge(dngs)
            (dng, reference) = (out.dng, out.result.reference)
            merged = Panorama.Merged(frames: dngs.count, reference: reference, effective: out.result.effective,
                                     noise: [out.result.noise.a, out.result.noise.b])
        }
        let name = Panorama.fileName(index, lens: lens)
        try dng.write(to: folder.appendingPathComponent(name))
        func rotation(_ c: Shot.Camera) -> Rotation? { track?.rotation(at: c.time + (c.exposureSeconds ?? 0) / 2) }
        func speed(_ c: Shot.Camera) -> Double? { track?.speed(from: c.time, to: c.time + (c.exposureSeconds ?? 0)) }
        let f = frames[reference].camera
        var frame = Panorama.Frame(file: name, width: f.width, height: f.height, time: f.time, rotation: rotation(f) ?? looking)
        frame.exposureSeconds = f.exposureSeconds
        frame.iso = f.iso
        frame.focalLength35 = f.focalLength35
        frame.intrinsics = f.intrinsics
        frame.fieldOfView = fieldOfView
        frame.lensPosition = f.lensPosition
        frame.target = target
        if let s = speed(f), let seconds = f.exposureSeconds {
            let focal = (Intrinsics(matrix: f.intrinsics) ?? Intrinsics(fieldOfView: fieldOfView, width: f.width, height: f.height)).focal
            frame.angularSpeed = s
            frame.blurPixels = s * seconds * focal
        }
        if frames.count > 1 {
            var burst: [Panorama.BurstFrame] = []
            for (k, b) in frames.enumerated() {
                var one = Panorama.BurstFrame(file: nil, time: b.camera.time)
                one.exposureSeconds = b.camera.exposureSeconds
                one.iso = b.camera.iso
                one.rotation = rotation(b.camera)
                one.angularSpeed = speed(b.camera)
                if keep {
                    let kept = Panorama.fileName(index, lens: lens, burst: k + 1)
                    try dngs[k].write(to: folder.appendingPathComponent(kept))
                    one.file = kept
                }
                burst.append(one)
            }
            frame.burst = burst
            frame.merged = merged
        }
        return frame
    }
}
