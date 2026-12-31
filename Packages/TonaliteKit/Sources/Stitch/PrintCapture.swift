// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A paper print taken with the app's own camera (docs/PRINT.md, "Taking one"): what its folder holds, the camera's
// frames made into the pictures the guide reads (PrintGuide.swift), and the folder's close-ups merged (PrintMerge).
// The frames are the sensor's, as a panorama's are (Still's PanoramaCapture writes them): not straightened, so the
// merge finds the lens's distortion with the cameras. The app's part is the camera and the screen; this is the rest,
// plain Swift, tested on Linux.

import Foundation
import Still

public enum PrintCapture {
    /// What a print's folder says of itself, in `print.json` beside its frames.
    public struct Package: Codable, Sendable {
        public static let fileName = "print.json"
        public var version = 1
        /// When the first photo was taken (ISO 8601).
        public var taken: String
        /// The lens every photo was taken with (`CaptureCamera`'s name).
        public var lens: String
        public var device: String?
        /// The first photo, of the whole print: what the guide placed the others on. Not merged.
        public var overview: Panorama.Frame?
        /// The close-ups, in the order taken. A panorama's frames, each with no rotation: the phone moved.
        public var frames: [Panorama.Frame] = []
        /// The exposure and the white every close-up was held at (the first one's); each has its own focus.
        public var held: Panorama.Held?
        /// Each close-up's own glare is taken off in the merge; nil, as where it is not said: yes.
        public var glare: Bool?
        public var notes: [String] = []

        public init(taken: String, lens: String) { (self.taken, self.lens) = (taken, lens) }

        public func write(_ folder: URL) throws {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
        }

        public static func read(_ folder: URL) throws -> Package {
            try JSONDecoder().decode(Package.self, from: Data(contentsOf: folder.appendingPathComponent(fileName)))
        }
    }

    /// One of the sensor's frames as the guide reads it: small (its long side at most `edge`), as the sensor read it
    /// (not turned upright), its light brought to a middle grey. `fieldOfView`: the lens's across its long side, in
    /// degrees, for a frame that says nothing of its lens.
    public static func picture(_ f: ShotWriter.Frame, name: String = "frame", fieldOfView: Double, edge: Int = 420) -> Frame {
        let small = PanoramaCapture.glance(f, edge: edge)
        var rgb = [UInt16](repeating: 0, count: small.width * small.height * 3)
        small.rgb.withUnsafeBytes { bytes in
            for i in 0..<min(rgb.count, bytes.count) { rgb[i] = linear[Int(bytes[i])] }
        }
        let by = Double(small.width) / Double(max(f.camera.width, 1))
        let own = Intrinsics(matrix: f.camera.intrinsics).map { Intrinsics(focal: $0.focal * by, cx: $0.cx * by, cy: $0.cy * by) }
        let camera = own ?? Intrinsics(fieldOfView: fieldOfView, width: small.width, height: small.height)
        return Frame(name: name, lens: f.camera.name, picture: Picture(width: small.width, height: small.height, rgb: rgb),
                     rotation: .identity, camera: camera)
    }

    /// sRGB's bytes as the pictures' own values (IEC 61966-2-1's curve).
    private static let linear: [UInt16] = (0..<256).map { b in
        let v = Double(b) / 255
        return Picture.code(Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)))
    }

    /// The close-ups of `folder` merged into the print, a linear DNG at `url`, upright as the phone was held for the
    /// photo the others are placed around. `glare`: each photo's own veil taken off. Developed as a panorama's frames
    /// are; over `budget` pixels in all, each kept in a file mapped into memory. `lens`: its distortion found with the
    /// cameras (the frames are the sensor's, not straightened).
    public static func merge(_ folder: URL, to url: URL, glare: Bool = true, lens: Bool = true, budget: Int = 120_000_000, ingest: Picture.Ingester? = nil,
                             progress: @escaping (String, Double) -> Void = { _, _ in }) throws -> Merge.Outcome {
        let package = try Package.read(folder)
        guard package.frames.count >= 2 else { throw MosaicDNG.Failure.shape("a print needs two close-ups") }
        let mapped = package.frames.reduce(0) { $0 + $1.width * $1.height } > budget
        var frames: [Frame] = []
        for (k, f) in package.frames.enumerated() {
            progress("Developing", Double(k) / Double(package.frames.count))
            let dng = try MosaicDNG.read(folder.appendingPathComponent(f.file))
            let picture = Picture.develop(dng, mapped: mapped, ingest: ingest).oriented(dng.orientation)
            // Turned upright, the lens's middle is taken for the picture's.
            let focal = (f.camera ?? Intrinsics(fieldOfView: 100, width: dng.width, height: dng.height)).focal
            let camera = Intrinsics(focal: focal, cx: Double(picture.width) / 2, cy: Double(picture.height) / 2)
            var frame = Frame(name: f.file, lens: package.lens, picture: picture, rotation: .identity, camera: camera)
            frame.opens = Merge.stated(dng)
            frames.append(frame)
        }
        var options = PrintMerge.Options()
        options.glare = glare
        options.lens = lens
        let notes = ["print of \(frames.count) close-ups, \(package.lens)" + (package.held == nil ? "" : ", exposure and white held")] + package.notes
        return try PrintMerge.merge(frames, to: url, date: ISO8601DateFormatter().date(from: package.taken) ?? Date(), options: options,
                                    notes: notes, make: "Apple", model: package.device ?? "iPhone", progress: progress)
    }

    // MARK: The stand-in

    /// The field of view of the stand-in camera's photo of the whole print, and of its close-ups, degrees.
    public static let standInFields = (whole: 80.0, near: 36.0)

    /// The stand-in camera's frame, where there is no camera (the simulator, the tests): the test world's picture
    /// about one direction is the print. `place`: where on the photo of the whole print the close-up's middle is
    /// (nil, that photo itself). A close-up is the same world seen narrower and turned there, which one plane seen
    /// from one point gives too.
    public static func standIn(at place: PrintGuide.Place?, width: Int = 1280, height: Int = 960, time: Double = 0) -> ShotWriter.Frame {
        guard let place else {
            // Twice the close-ups' pixels each way: the guide reads it at half its mosaic's size.
            let whole = Intrinsics(fieldOfView: standInFields.whole, width: 2 * width, height: 2 * height)
            return TestWorld.frame(name: "ultraWide", rotation: .identity, camera: whole, width: 2 * width, height: 2 * height, exposure: 0.5,
                                   time: time)
        }
        let whole = Intrinsics(fieldOfView: standInFields.whole, width: width, height: height)
        let (u, v) = ((place.x - 0.5) * Double(width) / whole.focal, (place.y - 0.5) * Double(height) / whole.focal)
        // About the camera's own axes: the place brought across to the middle, then up or down to it.
        let across = -atan2(u, 1), far = (1 + u * u).squareRoot(), down = atan2(v, far)
        let turnAcross = Rotation([cos(across), 0, sin(across), 0, 1, 0, -sin(across), 0, cos(across)])
        let turnDown = Rotation([1, 0, 0, 0, cos(down), -sin(down), 0, sin(down), cos(down)])
        let near = Intrinsics(fieldOfView: standInFields.near, width: width, height: height)
        return TestWorld.frame(name: "ultraWide", rotation: turnDown * turnAcross, camera: near, width: width, height: height, exposure: 0.5,
                               time: time)
    }
}
