// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A shot's frames into its folder: each camera's sensor frame as a DNG of its whole mosaic, the LiDAR's depth inside
// the main camera's, and `shot.json`. The camera (Capture's StillCamera) hands the frames as they came; the simulator's
// stand-in camera hands made-up ones. Plain Swift, tested on Linux.

import Foundation

public enum ShotWriter {
    /// One camera's frame, as the camera gave it.
    public struct Frame: Sendable {
        public var camera: Shot.Camera
        /// The frame's 'btp2' rows.
        public var packed: Data
        public var bytesPerRow: Int
        /// The colour of the 2 × 2 block's sensels in reading order: 0 red, 1 green, 2 blue.
        public var pattern: [UInt8]
        public var black: Float
        public var white: Float
        public var cameraToXYZ: [Float]
        /// What the camera multiplies the sensor's values by for a normal exposure.
        public var gain: Float

        public init(camera: Shot.Camera, packed: Data, bytesPerRow: Int, pattern: [UInt8], black: Float, white: Float,
                    cameraToXYZ: [Float], gain: Float) {
            (self.camera, self.packed, self.bytesPerRow, self.pattern) = (camera, packed, bytesPerRow, pattern)
            (self.black, self.white, self.cameraToXYZ, self.gain) = (black, white, cameraToXYZ, gain)
        }

        /// The light its exposure gave it, seconds × ISO; nil where the camera did not say.
        public var light: Double? {
            guard let seconds = camera.exposureSeconds, let iso = camera.iso, seconds > 0, iso > 0 else { return nil }
            return seconds * iso
        }

        /// The light its sensor recorded, as `light` counts it: that over the gain the camera left to be applied. Two frames
        /// of one `light` may have recorded as much as a stop and a half apart.
        public var recorded: Double? { light.map { gain > 0 ? $0 / Double(gain) : $0 } }
    }

    /// The depth for the main camera's frame, with what places it.
    public struct Depth: Sendable {
        public var map: DepthMap
        public var time: Double
        public var intrinsics: [Double]?
        public var referenceWidth: Int?
        public var referenceHeight: Int?
        public var confidence: [Double]?
        /// The main camera's turn from the frame's moment to the map's, by the phone's motion (row-major 3 × 3).
        public var turned: [Double]?

        public init(map: DepthMap, time: Double) { (self.map, self.time) = (map, time) }

        /// The map as `camera`'s frame sees it, as DNG asks (DepthRegister.swift).
        func onto(_ camera: Shot.Camera) -> DepthMap {
            map.registered(toFrame: camera.width, camera.height, frameIntrinsics: camera.intrinsics, intrinsics: intrinsics,
                           reference: referenceWidth.flatMap { w in referenceHeight.map { (width: w, height: $0) } },
                           fromMain: camera.fromMain, turned: turned)
        }

        /// The reading as `Shot.Depth.reading` has it.
        var bytes: Data {
            var d = Data(capacity: 2 * map.metres.count)
            for m in map.metres {
                let h = DepthMap.measured(m) ? FloatTiles.half(m) : 0
                d.append(UInt8(h & 0xFF))
                d.append(UInt8(h >> 8))
            }
            return d
        }

        /// What `shot.json` says of it, inside the DNG `file`.
        func said(in file: String, reading: String) -> Shot.Depth {
            var d = Shot.Depth(file: file, width: map.width, height: map.height, time: time)
            (d.intrinsics, d.referenceWidth, d.referenceHeight, d.confidence) = (intrinsics, referenceWidth, referenceHeight, confidence)
            d.turned = turned
            d.reading = reading
            return d
        }
    }

    /// Makes a single photo's map better by the photo itself: the frame, the map of its view (holes and all) and what
    /// placed it; with a line for the shot's notes. Nil: the map as it is. (MultiFrame's `PhotoDepth.refined`, which the
    /// app hands to the camera; this library knows nothing of it.)
    public typealias Refine = @Sendable (MosaicDNG, DepthMap, Shot.Camera, Depth) -> (map: DepthMap, note: String)?

    /// The colour pattern of a 'btp2' frame's buffer from its `ProResRAW_BayerPattern`, as DNG's CFAPattern (0 red,
    /// 1 green, 2 blue, from the first sensel along the row). 3, the main camera's, is BGGR. 0, the ultra wide's and
    /// the telephoto's on an iPhone 17 Pro, is RGGB: with the main camera's white held, a wall's red and blue over
    /// green agree with the main camera's read so, and are swapped read as BGGR (docs/PHOTO-MODE.md). 1 (GRBG) and
    /// 2 (GBRG) are CoreVideo's numbers for them (`kCVVersatileBayer_BayerPattern_…`); no camera of ours has given one yet.
    public static func pattern(bayer: Int) -> [UInt8]? {
        switch bayer {
        case 0: [0, 1, 1, 2]
        case 1: [1, 0, 2, 1]
        case 2: [1, 2, 0, 1]
        case 3: [2, 1, 1, 0]
        default: nil
        }
    }

    /// Writes the shot into `folder` (made if missing): a DNG for each frame, named by `date` and the camera, the
    /// depth in the main camera's, made better by `refine`, the scanner's own reading beside it, and `shot.json`.
    /// `orientation` is TIFF's, as the phone was held.
    @discardableResult
    public static func write(_ frames: [Frame], depth: Depth?, into folder: URL, date: Date, orientation: UInt16,
                             together: Shot.Together, notes: [String] = [], model: String = "iPhone",
                             timeZone: TimeZone = .current, refine: Refine? = nil) throws -> Shot {
        guard let mainName = (frames.first { $0.camera.name == "main" } ?? frames.first)?.camera.name else {
            throw MosaicDNG.Failure.shape("a shot needs a frame")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var cameras: [Shot.Camera] = [], notes = notes
        for f in frames {
            let w = f.camera.width, h = f.camera.height
            guard f.packed.count >= f.bytesPerRow * h, f.bytesPerRow >= w * 3 / 2 else {
                throw MosaicDNG.Failure.shape("the \(f.camera.name) camera's frame is \(f.packed.count) bytes, not \(h) rows of \(f.bytesPerRow)")
            }
            var dng = dng(f, orientation: orientation, date: date, model: model, timeZone: timeZone)
            var camera = f.camera
            camera.file = Shot.fileName(f.camera.name, takenAt: date, timeZone: timeZone)
            if f.camera.name == mainName, let depth {
                let map = depth.onto(f.camera)
                if let better = refine?(dng, map, f.camera, depth) {
                    dng.depth = better.map
                    notes.append(better.note)
                } else {
                    dng.depth = map
                }
            }
            try dng.write(to: folder.appendingPathComponent(camera.file))
            cameras.append(camera)
        }
        var shot = Shot(taken: ISO8601DateFormatter().string(from: date), together: frames.count == 1 ? .single : together,
                        cameras: cameras)
        if let depth, let main = cameras.first(where: { $0.name == mainName }) {
            let reading = Shot.readingName(takenAt: date, timeZone: timeZone)
            try depth.bytes.write(to: folder.appendingPathComponent(reading))
            shot.depth = depth.said(in: main.file, reading: reading)
        }
        shot.notes = notes
        try shot.write(folder)
        return shot
    }

    /// A bracket's or a burst's frames into `folder`, one at a time: a frame's DNG is written when it is added, so
    /// the camera may let each frame go once it is written (eight of the main camera's are 150 MB as they came).
    /// `finish` writes `shot.json`. With `depthToCome` the first frame waits for `finish`, to be written with the depth
    /// taken after the last one inside it, as a single photo's is.
    public struct Series {
        public let kind: Shot.Series
        public let folder: URL
        let date: Date
        let orientation: UInt16
        let model: String
        let timeZone: TimeZone
        let depthToCome: Bool
        public private(set) var frames: [Shot.Camera] = []
        /// The first frame, not yet written.
        private var held: Frame?

        public init(_ kind: Shot.Series, into folder: URL, date: Date, orientation: UInt16, model: String = "iPhone",
                    timeZone: TimeZone = .current, depthToCome: Bool = false) throws {
            self.depthToCome = depthToCome
            (self.kind, self.folder, self.date, self.orientation, self.model, self.timeZone) = (kind, folder, date, orientation, model, timeZone)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        /// Writes the next frame's DNG. `step` is the stops from the shot's own exposure it was asked for (a
        /// bracket's).
        public mutating func add(_ f: Frame, step: Double? = nil) throws {
            let w = f.camera.width, h = f.camera.height
            guard f.packed.count >= f.bytesPerRow * h, f.bytesPerRow >= w * 3 / 2 else {
                throw MosaicDNG.Failure.shape("frame \(frames.count + 1) is \(f.packed.count) bytes, not \(h) rows of \(f.bytesPerRow)")
            }
            var camera = f.camera
            camera.file = Shot.fileName(f.camera.name, frame: frames.count + 1, takenAt: date, timeZone: timeZone)
            camera.step = step
            if depthToCome, frames.isEmpty { held = f } else { try write(f, camera.file) }
            frames.append(camera)
        }

        private func write(_ f: Frame, _ file: String, depth: DepthMap? = nil) throws {
            var dng = ShotWriter.dng(f, orientation: orientation, date: date, model: model, timeZone: timeZone)
            dng.depth = depth
            try dng.write(to: folder.appendingPathComponent(file))
        }

        /// Writes the first frame, if it waited, with `depth` where one came (as the scanner had it: the merge makes it better,
        /// from every frame), then `shot.json`: the frames in the order
        /// added, and `reference` of them as the shot's own frame, what it is until it is merged.
        public func finish(reference: Int = 0, depth: Depth? = nil, notes: [String] = []) throws -> Shot {
            guard frames.indices.contains(reference) else { throw MosaicDNG.Failure.shape("a \(kind.rawValue) needs a frame") }
            guard depth == nil || held != nil else { throw MosaicDNG.Failure.shape("a depth this \(kind.rawValue) was not told would come") }
            if let held { try write(held, frames[0].file, depth: depth?.onto(frames[0])) }
            var shot = Shot(taken: ISO8601DateFormatter().string(from: date), together: .single, cameras: [frames[reference]])
            shot.series = kind
            shot.frames = frames
            if let depth {
                let reading = Shot.readingName(takenAt: date, timeZone: timeZone)
                try depth.bytes.write(to: folder.appendingPathComponent(reading))
                shot.depth = depth.said(in: frames[0].file, reading: reading)
            }
            shot.notes = notes
            try shot.write(folder)
            return shot
        }
    }

    /// One frame as a mosaic DNG (the caller has checked its size against its bytes).
    public static func dng(_ f: Frame, orientation: UInt16, date: Date, model: String = "iPhone",
                           timeZone: TimeZone = .current) -> MosaicDNG {
        let w = f.camera.width, h = f.camera.height
        let sensels = f.packed.withUnsafeBytes { Btp2.unpack($0, width: w, height: h, bytesPerRow: f.bytesPerRow) }
        var dng = MosaicDNG(width: w, height: h, sensels: sensels, pattern: f.pattern, black: f.black, white: f.white,
                            cameraToXYZ: f.cameraToXYZ)
        dng.baselineExposure = f.gain > 0 ? log2(f.gain) : 0
        dng.orientation = orientation
        dng.model = model
        dng.dateTime = Shot.exifDate(date, timeZone: timeZone)
        dng.exif.exposureSeconds = f.camera.exposureSeconds
        dng.exif.iso = f.camera.iso
        dng.exif.focalLength = f.camera.focalLength
        dng.exif.focalLength35 = f.camera.focalLength35
        return dng
    }

    /// Writes a long exposure into `folder`: `stack` as the main camera's DNG, with `like`'s levels, matrix, gain and
    /// description (one of its frames), and `shot.json`.
    @discardableResult
    public static func write(stack: Stack, like f: Frame, into folder: URL, date: Date, orientation: UInt16,
                             notes: [String] = [], model: String = "iPhone", timeZone: TimeZone = .current) throws -> Shot {
        guard stack.count > 0 else { throw MosaicDNG.Failure.shape("a long exposure needs a frame") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var dng = stack.dng(pattern: f.pattern, black: f.black, white: f.white, cameraToXYZ: f.cameraToXYZ, gain: f.gain)
        dng.orientation = orientation
        dng.model = model
        dng.dateTime = Shot.exifDate(date, timeZone: timeZone)
        dng.exif.exposureSeconds = stack.seconds
        dng.exif.iso = f.camera.iso
        dng.exif.focalLength = f.camera.focalLength
        dng.exif.focalLength35 = f.camera.focalLength35
        var camera = f.camera
        camera.file = Shot.fileName(f.camera.name, takenAt: date, timeZone: timeZone)
        camera.frameSeconds = f.camera.exposureSeconds
        camera.exposureSeconds = stack.seconds
        camera.frames = stack.count
        try dng.write(to: folder.appendingPathComponent(camera.file))
        var shot = Shot(taken: ISO8601DateFormatter().string(from: date), together: .single, cameras: [camera])
        shot.notes = notes
        try shot.write(folder)
        return shot
    }
}
