// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama's folder (docs/PANORAMA.md, "The package"): a mosaic DNG for each direction, as photo mode writes them,
// the sensor's frames it was merged from when they are kept, the phone's motion over the whole capture (`motion.csv`,
// MotionTrack.swift), and `panorama.json`, which says where each frame looked (its rotation from the phone's motion),
// with which lens, how it was exposed and focused, what the survey planned and what the guide asked for. The merge
// (Stitch) reads it, here or on the person's server: the folder is everything either needs. Plain Swift, tested on
// Linux.
//
// Version 2 (2026-12-22) added the survey, the held exposure and focus, the guide, the bursts and the motion's file.
// A version 1 file reads as before: everything added is optional.

import Foundation

public struct Panorama: Codable, Equatable, Sendable {
    public static let fileName = "panorama.json"
    public static let version = 2

    /// One of the sensor's frames a direction was merged from.
    public struct BurstFrame: Codable, Equatable, Sendable {
        /// Its DNG, in the panorama's folder; nil when the frames were not kept after the merge.
        public var file: String?
        /// The frame's time on the host clock, seconds (`motion.csv`'s t).
        public var time: Double
        public var exposureSeconds: Double?
        public var iso: Double?
        /// World → camera, from the phone's motion at the frame's time.
        public var rotation: Rotation?
        /// The fastest the phone turned over the frame's exposure, radians a second.
        public var angularSpeed: Double?

        public init(file: String?, time: Double) { (self.file, self.time) = (file, time) }
    }

    /// What merging a direction's frames did (Still's BurstMerge).
    public struct Merged: Codable, Equatable, Sendable {
        /// The frames merged, and which of them the others were brought to.
        public var frames: Int
        public var reference: Int
        /// The frames' worth of light the merge holds on average: `frames` where nothing moved.
        public var effective: Double
        /// The sensor's noise as the frames showed it: variance = a · x + b, x the sensor's levels above black.
        public var noise: [Double]?

        public init(frames: Int, reference: Int, effective: Double, noise: [Double]? = nil) {
            (self.frames, self.reference, self.effective, self.noise) = (frames, reference, effective, noise)
        }
    }

    public struct Frame: Codable, Equatable, Sendable {
        /// Its DNG, in the panorama's folder: the sensor's frame, or the merge of the direction's frames (`merged`),
        /// whose sensels are 16 times the sensor's levels.
        public var file: String
        public var width: Int
        public var height: Int
        /// The frame's time on the system's clock, seconds.
        public var time: Double
        public var exposureSeconds: Double?
        public var iso: Double?
        public var focalLength35: Double?
        /// The camera's intrinsic matrix for this frame, row-major 3 × 3, in pixels of the frame.
        public var intrinsics: [Double]?
        /// The long side's field of view, degrees: the intrinsics where the frame has none.
        public var fieldOfView: Double?
        /// World → camera (Rotation.swift), from the phone's motion when the frame was taken.
        public var rotation: Rotation
        /// The same as yaw (about the world's vertical) and pitch (up from level), degrees, for reading.
        public var yaw: Double
        public var pitch: Double
        /// Where the lens was (0 nearest to 1 farthest).
        public var lensPosition: Double?
        /// The fastest the phone turned over the frame's exposure, radians a second, and the blur that is, in pixels.
        public var angularSpeed: Double?
        public var blurPixels: Double?
        /// The guide's point this frame was taken for: its place in `guide.targets`.
        public var target: Int?
        /// The sensor's frames of this direction, in the order taken, and what merging them did.
        public var burst: [BurstFrame]?
        public var merged: Merged?

        public init(file: String, width: Int, height: Int, time: Double, rotation: Rotation) {
            (self.file, self.width, self.height, self.time, self.rotation) = (file, width, height, time, rotation)
            let yp = rotation.yawPitch
            (yaw, pitch) = (yp.yaw * 180 / .pi, yp.pitch * 180 / .pi)
        }

        /// The intrinsics: the frame's own, else from its field of view.
        public var camera: Intrinsics? {
            Intrinsics(matrix: intrinsics) ?? fieldOfView.map { Intrinsics(fieldOfView: $0, width: width, height: height) }
        }
    }

    /// The exposure, focus and white every frame was held at.
    public struct Held: Codable, Equatable, Sendable {
        public var exposureSeconds: Double?
        public var iso: Double?
        public var lensPosition: Double?
        /// The white balance's gains (red, green, blue), as the camera held them.
        public var whiteBalanceGains: [Double]?
        /// `survey` when a survey chose them, `first` when the first frame's were kept.
        public var from: String

        public init(from: String) { self.from = from }
    }

    /// The phone's motion over the capture.
    public struct Motion: Codable, Equatable, Sendable {
        /// `motion.csv`, in the panorama's folder.
        public var file: String
        /// The clock its times and the frames' are on.
        public var clock: String
        /// Core Motion's reference frame: the world the rotations are in (z up, x and y level wherever they were).
        public var reference: String
        public var samples: Int?
        /// Samples a second, as they came.
        public var rate: Double?

        public init(file: String = MotionTrack.fileName, clock: String = "host", reference: String = "xArbitraryZVertical") {
            (self.file, self.clock, self.reference) = (file, clock, reference)
        }
    }

    /// The guide the frames were taken by (PanoramaGuide): the sphere's points and what spaced them. Degrees.
    public struct Guide: Codable, Equatable, Sendable {
        public var across: Double
        public var up: Double
        public var overlap: Double
        /// The part of the sphere asked for: `halfAcross` either side of `yaw`, `low` to `high` in pitch; nil, all.
        public var yaw: Double?
        public var halfAcross: Double?
        public var low: Double?
        public var high: Double?
        /// Each point's yaw and pitch.
        public var targets: [[Double]]

        public init(_ g: PanoramaGuide) {
            let deg = 180 / Double.pi
            (across, up, overlap) = (g.across * deg, g.up * deg, g.overlap)
            if let e = g.extent { (yaw, halfAcross, low, high) = (e.yaw * deg, e.halfAcross * deg, e.low * deg, e.high * deg) }
            targets = g.targets().map { [$0.yaw * deg, $0.pitch * deg] }
        }
    }

    public var version = Panorama.version
    /// When the first frame was taken, ISO 8601.
    public var taken: String
    /// `ultraWide`, `main` or `telephoto`.
    public var lens: String
    /// True when the exposure and white were held from the first frame.
    public var exposureHeld: Bool
    public var frames: [Frame] = []
    public var notes: [String] = []
    /// The phone's model, as it names itself.
    public var device: String?
    public var held: Held?
    public var motion: Motion?
    public var guide: Guide?
    /// What the survey before the first frame asked for (PanoramaSurvey), when there was one.
    public var survey: PanoramaSurvey.Plan?

    public init(taken: String, lens: String, exposureHeld: Bool) {
        (self.taken, self.lens, self.exposureHeld) = (taken, lens, exposureHeld)
    }

    public func write(_ folder: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(_ folder: URL) throws -> Panorama {
        try JSONDecoder().decode(Panorama.self, from: Data(contentsOf: folder.appendingPathComponent(fileName)))
    }

    /// A frame's file name: its place in the panorama and the lens.
    public static func fileName(_ index: Int, lens: String) -> String {
        String(format: "%03d-%@.dng", index, lens)
    }

    /// The name of one of the sensor's frames a direction was merged from: the direction's, and its place in the burst.
    public static func fileName(_ index: Int, lens: String, burst: Int) -> String {
        String(format: "%03d-%@-b%02d.dng", index, lens, burst)
    }

    /// Every file of the package, `panorama.json` first: what a server is sent.
    public var files: [String] {
        var out = [Self.fileName]
        if let motion { out.append(motion.file) }
        for f in frames {
            out.append(f.file)
            out += (f.burst ?? []).compactMap(\.file)
        }
        return out
    }

    /// The files a merge of the package needs: those, but for the bursts' kept frames, which each direction's own file
    /// was merged from already (the owner, 2026-12-24: "Once the noise reduction has been calculated, the frames can
    /// be discarded").
    public var needed: [String] {
        [Self.fileName] + (motion.map { [$0.file] } ?? []) + frames.map(\.file)
    }

    /// What a merge of the package decided, written in its folder once it is merged (Stitch's `Merge.Decided`;
    /// docs/PANORAMA.md, "The same merge on the server"): with it a server draws the picture the phone made.
    public static let decidedName = "merge.json"

    /// What a merge again another way decided, beside its own picture (`Shot.mergedName(in:as:)`): `merge-flat.json`. It
    /// stays in the folder: the package's own is the first merge's.
    public static func decidedName(as way: String?) -> String { way.map { "merge-\($0).json" } ?? decidedName }

    /// Every file of the package as it is in `folder`: `files`, and what its merge decided once it was merged.
    public func files(in folder: URL) -> [String] {
        let decided = FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.decidedName).path)
        return files + (decided ? [Self.decidedName] : [])
    }

    /// What a server that takes a finished panorama is sent of one not merged here: the files a merge needs, and what
    /// a merge decided where there was one.
    public func frames(in folder: URL) -> [String] {
        let kept = Set(needed + [Self.decidedName])
        return files(in: folder).filter(kept.contains)
    }

    /// What such a server is sent of one merged here (the owner, 2026-12-24: "I would send the finished panorama and
    /// its seam map instead of the original files"): the picture, what its merge decided, the seams included, and the
    /// record, which says how each frame was taken and the noise its burst's merge measured. Nil until it is merged.
    public static func finished(in folder: URL) -> [String]? {
        func there(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
        let picture = Shot.mergedName(in: folder)
        guard there(picture), there(fileName) else { return nil }
        return [picture] + (there(decidedName) ? [decidedName] : []) + [fileName]
    }
}
