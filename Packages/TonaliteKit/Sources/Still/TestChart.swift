// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A made-up shot, for where there is no camera (the simulator's stand-in, dev/crawl, tests): each camera's frame a
// chart of colour patches over a grey ramp, mosaicked as the phone's sensor is (BGGR, 12-bit, black 256), its camera
// RGB linear sRGB; the depth a slope from near at the bottom to far at the top. The ultra wide's chart is the main
// one seen from further away, the telephoto's from closer, so that the three frames hold the same scene.

import Foundation

public enum TestChart {
    /// Linear sRGB → XYZ (D65), row-major: the chart's camera matrix.
    public static let cameraToXYZ: [Float] = [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505]

    /// The scene, linear sRGB, at `u`, `v` (0 to 1 across and down the main camera's frame; outside it too).
    static func scene(_ u: Double, _ v: Double) -> (Double, Double, Double) {
        let patches: [(Double, Double, Double)] = [
            (0.40, 0.20, 0.14), (0.75, 0.55, 0.45), (0.18, 0.30, 0.55), (0.20, 0.30, 0.10), (0.35, 0.35, 0.65), (0.20, 0.70, 0.62),
            (0.85, 0.35, 0.05), (0.10, 0.15, 0.55), (0.75, 0.15, 0.20), (0.15, 0.05, 0.25), (0.50, 0.75, 0.05), (0.90, 0.60, 0.02),
        ]
        // Around the chart: a dim room, lighter towards the top.
        guard (0.1...0.9).contains(u), (0.1...0.9).contains(v) else {
            let g = 0.04 + 0.06 * max(0, min(1, 1 - v))
            return (g, g * 0.95, g * 0.85)
        }
        let x = (u - 0.1) / 0.8, y = (v - 0.1) / 0.8
        if y > 0.75 {
            // A grey ramp, black to white.
            let g = pow(x, 2.2)
            return (g, g, g)
        }
        let col = min(5, Int(x * 6)), row = min(1, Int(y / 0.75 * 2))
        // A thin dark border round each patch.
        let fx = x * 6 - Double(col), fy = y / 0.75 * 2 - Double(row)
        if fx < 0.04 || fx > 0.96 || fy < 0.04 || fy > 0.96 { return (0.02, 0.02, 0.02) }
        return patches[row * 6 + col]
    }

    /// One camera's frame: `zoom` 1 is the main camera's view, 0.5 the ultra wide's (twice as wide), 3 the telephoto's.
    public static func frame(camera: String, width: Int, height: Int, zoom: Double, time: Double) -> ShotWriter.Frame {
        let black: Float = 256, white: Float = 4095, gain: Float = 1
        let pattern: [UInt8] = [2, 1, 1, 0]
        var sensels = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let u = 0.5 + (Double(x) / Double(width) - 0.5) / zoom
                let v = 0.5 + (Double(y) / Double(height) - 0.5) / zoom
                let (r, g, b) = scene(u, v)
                let value: Double
                switch pattern[(y % 2) * 2 + x % 2] {
                case 0: value = r
                case 1: value = g
                default: value = b
                }
                sensels[y * width + x] = UInt16(min(Double(white), Double(black) + value * Double(white - black)).rounded())
            }
        }
        let packed = Btp2.pack(sensels, width: width, height: height)
        var cam = Shot.Camera(name: camera, file: "", width: width, height: height, time: time)
        cam.exposureSeconds = 1.0 / 60
        cam.iso = 100
        let f = Double(width) * zoom * 0.8
        cam.intrinsics = [f, 0, Double(width) / 2, 0, f, Double(height) / 2, 0, 0, 1]
        return ShotWriter.Frame(camera: cam, packed: Data(packed), bytesPerRow: width * 3 / 2, pattern: pattern,
                                black: black, white: white, cameraToXYZ: cameraToXYZ, gain: gain)
    }

    /// The chart's depth: 1 m at the bottom of the frame to 3 m at its top, the chart itself flat at 2 m.
    public static func depth(width: Int = 64, height: Int = 48, time: Double) -> ShotWriter.Depth {
        var metres = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x) / Double(width), v = Double(y) / Double(height)
                let onChart = (0.1...0.9).contains(u) && (0.1...0.9).contains(v)
                metres[y * width + x] = onChart ? 2 : Float(3 - 2 * v)
            }
        }
        var d = ShotWriter.Depth(map: DepthMap(width: width, height: height, metres: metres), time: time)
        let f = Double(width) * 0.8
        d.intrinsics = [f, 0, Double(width) / 2, 0, f, Double(height) / 2, 0, 0, 1]
        d.referenceWidth = width
        d.referenceHeight = height
        return d
    }

    /// A whole shot: the main camera's frame, the depth, and with `threeCameras` the ultra wide's and telephoto's.
    @discardableResult
    public static func shot(into folder: URL, date: Date, threeCameras: Bool, depth: Bool, width: Int = 1024,
                            height: Int = 768, timeZone: TimeZone = .current) throws -> Shot {
        var frames = [frame(camera: "main", width: width, height: height, zoom: 1, time: 0)]
        if threeCameras {
            frames.append(frame(camera: "ultraWide", width: width, height: height, zoom: 0.5, time: 0))
            frames.append(frame(camera: "telephoto", width: width, height: height, zoom: 3, time: 0))
        }
        return try ShotWriter.write(frames, depth: depth ? Self.depth(time: 0) : nil, into: folder, date: date, orientation: 1,
                                    together: .synchronised, notes: ["a made-up shot: no camera here"], model: "Simulator",
                                    timeZone: timeZone)
    }
}
