// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo from the camera's photo mode, as a folder (docs/PHOTO-MODE.md): `shot.json`, which says what was taken and
// how, and a DNG for each camera that took part, the main camera's with the LiDAR's depth inside it. With three
// cameras at once, the telephoto's frame is the detailed centre and the ultra wide's the context around it; their
// times, their lenses' intrinsics and where each camera sits against the main one are kept, so that a later step can
// place one frame in another.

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
