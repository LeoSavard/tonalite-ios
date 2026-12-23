// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A made-up world all around, for the merge's tests and the simulator's stand-in panorama (docs/PANORAMA.md): a
// colour for every direction (bands of hue around the horizon, a sky above and a ground below, and small blobs
// everywhere for a registration to hold on to), and a camera's mosaic frame of it at any rotation, optionally with a
// lens's darker corners. Plain Swift, tested on Linux.

import Foundation

public enum TestWorld {
    /// The world's linear colour (0…1) in direction `v` (any length).
    public static func colour(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        let n = max(1e-12, (v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot())
        let (x, y, z) = (v.0 / n, v.1 / n, v.2 / n)
        let yaw = atan2(y, x), pitch = asin(max(-1, min(1, z)))
        // Bands of hue every 20° around; lighter up, darker down.
        let band = Int(((yaw + .pi) / (.pi / 9)).rounded(.down)) % 18
        let hue = Double(band) / 18
        var c = hsv(hue, 0.55, 0.45 + 0.25 * sin(pitch))
        // Blobs: a lattice of soft spots, each its own brightness, about 3° apart.
        let s = 3.0 * .pi / 180
        let (i, j) = ((yaw / s).rounded(), (pitch / s).rounded())
        let dy = (yaw - i * s) * cos(pitch), dp = pitch - j * s
        let r2 = (dy * dy + dp * dp) / (s * s * 0.09)
        let k = hash(Int(i), Int(j))
        let spot = exp(-r2) * (k < 0.5 ? -0.35 : 0.5)
        c = (c.0 * (1 + spot), c.1 * (1 + spot), c.2 * (1 + spot))
        // A thin dark line every 10° of yaw, and the horizon.
        if abs(remainder(yaw, .pi / 18)) < 0.0015 || abs(pitch) < 0.001 { c = (c.0 * 0.2, c.1 * 0.2, c.2 * 0.2) }
        return (min(1, max(0, c.0)), min(1, max(0, c.1)), min(1, max(0, c.2)))
    }

    /// A camera's 'btp2' frame of the world (BGGR, 12 bits, black 256), as `ShotWriter.Frame`: `rotation` world →
    /// camera, `camera` its intrinsics, `vignette` how much darker its corners are (0 none; 0.4 is 40 % at a radius
    /// of the half diagonal), `exposure` the brightness of the world's white in the sensor's range. `spot`, a lamp-lit
    /// room: the world's light falling off from one direction, exp(−falloff · angle²), the angle in radians.
    /// `lens`: the pinhole's point for one the lens drew (both in focal lengths from the middle), for a lens that
    /// distorts. `position` and `depth`: the camera away from the world's middle, and how far from that middle the
    /// world is in each direction (it is painted on that surface), for a camera that moved between frames: near
    /// things then sit elsewhere against far ones.
    public static func frame(name: String, rotation: Rotation, camera k: Intrinsics, width: Int, height: Int,
                             exposure: Double = 0.8, vignette: Double = 0, time: Double = 0,
                             spot: (direction: (Double, Double, Double), falloff: Double)? = nil,
                             lens: (((Double, Double)) -> (Double, Double))? = nil,
                             position: (Double, Double, Double) = (0, 0, 0),
                             depth: (((Double, Double, Double)) -> Double)? = nil) -> ShotWriter.Frame {
        let black: Float = 256, white: Float = 4095
        let pattern: [UInt8] = [2, 1, 1, 0]
        let back = rotation.transposed
        let half2 = (Double(width * width + height * height) / 4)
        var sensels = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // Each sensel the mean of 3 × 3 points across it, as a sensel gathers light, so thin lines don't alias.
                let colourIndex = pattern[(y % 2) * 2 + x % 2]
                var v = 0.0
                for sy in 0..<3 {
                    for sx in 0..<3 {
                        let px = Double(x) + (Double(sx) + 0.5) / 3, py = Double(y) + (Double(sy) + 0.5) / 3
                        var point = ((px - k.cx) / k.focal, (py - k.cy) / k.focal)
                        if let lens { point = lens(point) }
                        var d = back.apply((point.0, point.1, 1))
                        if let depth { d = seen(from: position, along: d, depth: depth) }
                        let c = colour(d)
                        v += (colourIndex == 0 ? c.0 : colourIndex == 1 ? c.1 : c.2) / 9 * light(d, spot)
                    }
                }
                let dx = Double(x) - Double(width) / 2, dy = Double(y) - Double(height) / 2
                let fall = 1 - vignette * (dx * dx + dy * dy) / half2
                sensels[y * width + x] = UInt16(Double(black) + min(1, v * exposure * fall) * Double(white - black))
            }
        }
        var cam = Shot.Camera(name: name, file: "", width: width, height: height, time: time)
        cam.intrinsics = [k.focal, 0, k.cx, 0, k.focal, k.cy, 0, 0, 1]
        cam.exposureSeconds = 1.0 / 60
        cam.iso = 100
        // The camera's RGB is the world's: sRGB primaries, D65.
        let srgbToXYZ: [Float] = [0.4124, 0.3576, 0.1805, 0.2126, 0.7152, 0.0722, 0.0193, 0.1192, 0.9505]
        return ShotWriter.Frame(camera: cam, packed: Data(Btp2.pack(sensels, width: width, height: height)),
                                bytesPerRow: width * 3 / 2, pattern: pattern, black: black, white: white,
                                cameraToXYZ: srgbToXYZ, gain: 1)
    }

    /// The world's direction, from its middle, of what a camera at `c` sees along `r`: where the ray meets the
    /// surface `depth` away from the middle, found in a few rounds (the surface changes slowly).
    static func seen(from c: (Double, Double, Double), along r: (Double, Double, Double),
                     depth: ((Double, Double, Double)) -> Double) -> (Double, Double, Double) {
        let n = max(1e-12, (r.0 * r.0 + r.1 * r.1 + r.2 * r.2).squareRoot())
        let u = (r.0 / n, r.1 / n, r.2 / n)
        let cu = c.0 * u.0 + c.1 * u.1 + c.2 * u.2, cc = c.0 * c.0 + c.1 * c.1 + c.2 * c.2
        var x = u
        for _ in 0..<6 {
            let far = depth(x)
            let t = -cu + max(0, cu * cu - cc + far * far).squareRoot()
            x = (c.0 + t * u.0, c.1 + t * u.1, c.2 + t * u.2)
        }
        return x
    }

    /// How much of the world's light a direction gets: all of it, or a spot's share.
    static func light(_ d: (Double, Double, Double), _ spot: (direction: (Double, Double, Double), falloff: Double)?) -> Double {
        guard let spot else { return 1 }
        let s = spot.direction
        let dot = d.0 * s.0 + d.1 * s.1 + d.2 * s.2
        let n = (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot() * (s.0 * s.0 + s.1 * s.1 + s.2 * s.2).squareRoot()
        let angle = acos(max(-1, min(1, dot / max(n, 1e-12))))
        return exp(-spot.falloff * angle * angle)
    }

    static func hsv(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    static func hash(_ i: Int, _ j: Int) -> Double {
        var h = UInt64(bitPattern: Int64(i &* 73856093 ^ j &* 19349663))
        h ^= h >> 33; h &*= 0xff51afd7ed558ccd; h ^= h >> 33
        return Double(h % 1000) / 1000
    }
}
