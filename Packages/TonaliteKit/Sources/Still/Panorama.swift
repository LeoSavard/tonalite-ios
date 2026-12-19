// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A panorama's folder (docs/PANORAMA.md): a mosaic DNG for each frame, as photo mode writes them, and
// `panorama.json`, which says where each frame looked (its rotation from the phone's motion), with which lens, and how
// it was exposed. The merge (Stitch) reads it. Plain Swift, tested on Linux.

import Foundation

public struct Panorama: Codable, Equatable, Sendable {
    public static let fileName = "panorama.json"
    public static let version = 1

    public struct Frame: Codable, Equatable, Sendable {
        /// Its DNG, in the panorama's folder.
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

    public var version = Panorama.version
    /// When the first frame was taken, ISO 8601.
    public var taken: String
    /// `ultraWide`, `main` or `telephoto`.
    public var lens: String
    /// True when the exposure and white were held from the first frame.
    public var exposureHeld: Bool
    public var frames: [Frame] = []
    public var notes: [String] = []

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
}
