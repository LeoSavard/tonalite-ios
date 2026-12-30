// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo from the camera's photo mode, as a folder (docs/PHOTO-MODE.md): `shot.json`, which says what was taken and
// how, and a DNG for each camera that took part, the main camera's with the LiDAR's depth inside it. With three
// cameras at once, the telephoto's frame is the detailed centre and the ultra wide's the context around it; their
// times, their lenses' intrinsics and where each camera sits against the main one are kept, so that a later step can
// place one frame in another. A bracket or a burst (`series`) is several frames of the main camera, one after
// another, each a DNG of its own, with each one's exposure and time (docs/PHOTO-MODE.md, "Brackets and bursts").

import Foundation

public struct Shot: Codable, Equatable, Sendable {
    public static let fileName = "shot.json"
    public static let version = 1

    /// How the frames were taken at once, or not.
    public enum Together: String, Codable, Sendable {
        /// One camera.
        case single
        /// Several cameras in one multi-camera session, their sensor frames matched in time by the system.
        case synchronised
        /// Several cameras, each frame the nearest in time to the main camera's.
        case nearest
    }

    /// Several frames of the main camera, one after another, to be merged into one picture.
    public enum Series: String, Codable, Sendable {
        /// The same view at several exposures: an HDR merge holds every frame's light.
        case bracket
        /// Frames of one exposure: merged, their noise is one frame's over the square root of their number.
        case burst
        /// Frames of one exposure in little light, each as long as the hand allows (`LowLightPlan`), merged by the
        /// merge for little light (docs/MERGES.md, "Low light"). `low-light` in `shot.json` and in the folder's name.
        case lowLight = "low-light"
    }

    public struct Camera: Codable, Equatable, Sendable {
        /// `main`, `ultraWide`, `telephoto`.
        public var name: String
        /// Its DNG, in the shot's folder.
        public var file: String
        public var width: Int
        public var height: Int
        /// The frame's time on the system's clock, seconds.
        public var time: Double
        public var exposureSeconds: Double?
        public var iso: Double?
        public var lensPosition: Double?
        /// The lens's focal length, millimetres, and in 35 mm terms.
        public var focalLength: Double?
        public var focalLength35: Double?
        /// The camera's intrinsic matrix for this frame, row-major 3 × 3, in pixels of the frame.
        public var intrinsics: [Double]?
        /// Where this camera is against the main one: row-major 3 × 4, rotation then translation in millimetres.
        public var fromMain: [Double]?
        /// A long exposure: the frames added into it, each of `frameSeconds`; `exposureSeconds` is their sum.
        public var frames: Int?
        public var frameSeconds: Double?
        /// A bracket's frame: the stops from the shot's own exposure it was asked for (0, −2, +2). What it got is
        /// its `exposureSeconds` and `iso`.
        public var step: Double?

        public init(name: String, file: String, width: Int, height: Int, time: Double) {
            (self.name, self.file, self.width, self.height, self.time) = (name, file, width, height, time)
        }
    }

    public struct Depth: Codable, Equatable, Sendable {
        /// The DNG it is inside, as its depth map.
        public var file: String
        public var width: Int
        public var height: Int
        public var time: Double
        /// The depth camera's intrinsics, row-major 3 × 3, in pixels of `referenceWidth` × `referenceHeight`.
        public var intrinsics: [Double]?
        public var referenceWidth: Int?
        public var referenceHeight: Int?
        /// How sure the scanner was: the shares of the map at high, medium and low confidence.
        public var confidence: [Double]?
        /// How the phone turned from the frame's moment to the map's (row-major 3 × 3, the main camera's axes); the map in
        /// the DNG is turned back by it.
        public var turned: [Double]?
        /// The scanner's own reading, a file beside the DNG: `width` × `height` metres as it saw them, not turned nor
        /// moved to the lens, row by row from the top left, IEEE half floats, little-endian; 0 where nothing came back,
        /// which the DNG's map, estimated there, does not tell. (In a shot since 2026-12-25.)
        public var reading: String?

        public init(file: String, width: Int, height: Int, time: Double) {
            (self.file, self.width, self.height, self.time) = (file, width, height, time)
        }
    }

    public var version = Shot.version
    /// When it was taken, ISO 8601.
    public var taken: String
    public var together: Together
    public var cameras: [Camera]
    public var depth: Depth?
    /// A bracket or a burst: which, and its frames in the order taken, each with its DNG, its time and its
    /// exposure. `cameras` then has the one frame the shot is until it is merged: a bracket's at the shot's own
    /// exposure, a burst's first.
    public var series: Series?
    public var frames: [Camera]?
    /// The phone and what it said about the shot (thermal state, what it couldn't do and why).
    public var notes: [String] = []

    public init(taken: String, together: Together, cameras: [Camera], depth: Depth? = nil) {
        (self.taken, self.together, self.cameras, self.depth) = (taken, together, cameras, depth)
    }

    /// The camera whose frame is the photo's own: the main camera's.
    public var main: Camera? { cameras.first { $0.name == "main" } ?? cameras.first }

    public func write(_ folder: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(_ folder: URL) throws -> Shot {
        try JSONDecoder().decode(Shot.self, from: Data(contentsOf: folder.appendingPathComponent(fileName)))
    }

    /// A camera's DNG, named by when the shot was taken and which camera: `20261213-101530-main.dng`.
    public static func fileName(_ camera: String, takenAt date: Date, timeZone: TimeZone = .current) -> String {
        stamp(date, timeZone: timeZone) + "-\(camera).dng"
    }

    /// A bracket's or a burst's frame, counted from 1: `20261213-101530-main-3.dng`.
    public static func fileName(_ camera: String, frame: Int, takenAt date: Date, timeZone: TimeZone = .current) -> String {
        stamp(date, timeZone: timeZone) + "-\(camera)-\(frame).dng"
    }

    /// The scanner's own reading (`Depth.reading`): `20261213-101530-lidar.f16`.
    public static func readingName(takenAt date: Date, timeZone: TimeZone = .current) -> String {
        stamp(date, timeZone: timeZone) + "-lidar.f16"
    }

    /// A merge of a shot's frames, in the shot's folder: `merged_` and the folder's name, which says what it is and
    /// when (`merged_panorama-20261218-093015.dng`). Every merge was `merged.dng` before, and two of them shared or
    /// exported could not be told apart (the owner, 2026-12-18).
    /// `way`: one of the same frames merged again another way, kept beside the first
    /// (`merged_panorama-20261218-093015-flat.dng`).
    public static func mergedName(in folder: URL, as way: String? = nil) -> String {
        "merged_" + folder.lastPathComponent + (way.map { "-" + $0 } ?? "") + ".dng"
    }

    /// A merge of photos taken before, named for the first and the last of them: `merged_IMG_0412-0419.dng` for
    /// IMG_0412 to IMG_0419 (the owner's wording), the last by its number alone where the two differ only by their
    /// numbers, else whole (`merged_DSC01234-IMG_0419.dng`); one name where they are the same.
    public static func mergedName(of names: [String]) -> String {
        func stem(_ name: String) -> String {
            let s = (name as NSString).deletingPathExtension
            return String(s.map { $0 == "/" || $0 == ":" ? "_" : $0 })
        }
        guard let first = names.first.map(stem), let last = names.last.map(stem), !first.isEmpty else { return "merged.dng" }
        guard last != first, !last.isEmpty else { return "merged_\(first).dng" }
        let number = String(last.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
        let before = last.dropLast(number.count)
        let same = !number.isEmpty && first.hasPrefix(before)
            && first.dropFirst(before.count).allSatisfy { $0.isASCII && $0.isNumber } && first.count > before.count
        return "merged_\(first)-\(same ? number : last).dng"
    }

    /// `yyyyMMdd-HHmmss`, as a take's movie is named.
    public static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let p = c.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02d-%02d%02d%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0, p.hour ?? 0, p.minute ?? 0, p.second ?? 0)
    }

    /// EXIF's date and time.
    public static func exifDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let s = stamp(date, timeZone: timeZone)
        let d = Array(s)
        return "\(String(d[0..<4])):\(String(d[4..<6])):\(String(d[6..<8])) \(String(d[9..<11])):\(String(d[11..<13])):\(String(d[13..<15]))"
    }
}
