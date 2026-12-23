// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Rotations between the world and a camera, for panoramas and merges (docs/PANORAMA.md, "Directions"). Plain Swift,
// tested on Linux.
//
// The world: z up (against gravity), x and y level (the phone's motion's reference, `xArbitraryCorrectedZVertical`).
// A camera: x to the right along the sensor's rows, y down its columns, z out of the lens: the frame as the sensor
// reads it, before any turn for display. A camera's rotation takes a world direction to the camera's: v_c = R v_w,
// and a direction is at pixel K R v_w, K the camera's intrinsics (focal length and centre, in pixels).

import Foundation

public struct Rotation: Equatable, Sendable, Codable {
    /// Row-major.
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9, "a 3 × 3 matrix")
        self.m = m
    }

    public static let identity = Rotation([1, 0, 0, 0, 1, 0, 0, 0, 1])

    /// The phone's axes to the back camera's sensor (x right and y up holding it upright, z towards whoever holds
    /// it): the sensor's rows run down the phone, its columns from right to left, and it looks away.
    public static let phoneToBackCamera = Rotation([0, -1, 0, -1, 0, 0, 0, 0, -1])

    public static func * (a: Rotation, b: Rotation) -> Rotation {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { out[r * 3 + c] = (0..<3).reduce(0) { $0 + a.m[r * 3 + $1] * b.m[$1 * 3 + c] } } }
        return Rotation(out)
    }

    @inlinable
    public func apply(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (m[0] * v.0 + m[1] * v.1 + m[2] * v.2, m[3] * v.0 + m[4] * v.1 + m[5] * v.2, m[6] * v.0 + m[7] * v.1 + m[8] * v.2)
    }

    /// The other way: `transposed.apply`, without a rotation made for it (a merge asks for every pixel).
    @inlinable
    public func back(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (m[0] * v.0 + m[3] * v.1 + m[6] * v.2, m[1] * v.0 + m[4] * v.1 + m[7] * v.2, m[2] * v.0 + m[5] * v.1 + m[8] * v.2)
    }

    public var transposed: Rotation { Rotation([m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]) }

    /// About the world's z (yaw, positive turning left seen from above), then about the camera's level x (pitch,
    /// positive up), then about its axis (roll): a camera looking along +x of the world, level, upright with its
    /// rows level, turned so.
    public static func camera(yaw: Double, pitch: Double, roll: Double = 0) -> Rotation {
        // Looking along world +x, rows level: camera x = world -y, camera y = world -z, camera z = world +x.
        let base = Rotation([0, -1, 0, 0, 0, -1, 1, 0, 0])
        let (cy, sy, cp, sp, cr, sr) = (Steady.cos(yaw), Steady.sin(yaw), Steady.cos(pitch), Steady.sin(pitch), Steady.cos(roll), Steady.sin(roll))
        let yawW = Rotation([cy, -sy, 0, sy, cy, 0, 0, 0, 1])          // world → world, about z
        let pitchC = Rotation([1, 0, 0, 0, cp, sp, 0, -sp, cp])          // camera → camera, about its x (up is −y)
        let rollC = Rotation([cr, sr, 0, -sr, cr, 0, 0, 0, 1])           // camera → camera, about its z
        return rollC * pitchC * base * yawW.transposed
    }

    /// Where the camera looks, in the world.
    public var forward: (Double, Double, Double) { (m[6], m[7], m[8]) }

    /// The camera's yaw (about the world's z, from +x towards +y) and pitch (up from level), radians.
    public var yawPitch: (yaw: Double, pitch: Double) {
        let f = forward
        return (Steady.atan2(f.1, f.0), Steady.asin(max(-1, min(1, f.2))))
    }

    /// The nearest rotation to a matrix near one (a measured one, scaled or a little skewed): its orthonormal part,
    /// by the polar iteration R ← (R + R⁻ᵀ) / 2.
    public static func nearest(_ m: [Double]) -> Rotation? {
        var r = m
        let det0 = det(r)
        guard abs(det0) > 1e-12 else { return nil }
        let s = cbrt(det0)
        r = r.map { $0 / s }
        for _ in 0..<20 {
            guard let inv = inverse(r) else { return nil }
            let invT = [inv[0], inv[3], inv[6], inv[1], inv[4], inv[7], inv[2], inv[5], inv[8]]
            let next = zip(r, invT).map { ($0 + $1) / 2 }
            let change = zip(next, r).map { abs($0 - $1) }.max() ?? 0
            r = next
            if change < 1e-12 { break }
        }
        return det(r) > 0 ? Rotation(r) : nil
    }

    /// The angle of the rotation, radians: from its sine and its cosine both. The cosine alone (the trace) cannot tell
    /// a small turn from none: one step of rounding in a trace of 3 reads as 2e-8 radians.
    public var angle: Double {
        let v = (m[7] - m[5], m[2] - m[6], m[3] - m[1])           // the axis times 2 sin(angle)
        return Steady.atan2((v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot() / 2, (m[0] + m[4] + m[8] - 1) / 2)
    }

    /// A turn about an axis (the vector's direction) by an angle (its length, radians), exactly (Rodrigues).
    public static func turn(_ a: (Double, Double, Double)) -> Rotation {
        let t = (a.0 * a.0 + a.1 * a.1 + a.2 * a.2).squareRoot()
        guard t > 1e-15 else { return .identity }
        let (x, y, z) = (a.0 / t, a.1 / t, a.2 / t)
        let c = Steady.cos(t), s = Steady.sin(t), C = 1 - c
        return Rotation([c + x * x * C, x * y * C - z * s, x * z * C + y * s,
                         y * x * C + z * s, c + y * y * C, y * z * C - x * s,
                         z * x * C - y * s, z * y * C + x * s, c + z * z * C])
    }

    /// The turn this rotation is, as `turn` takes it: its axis times its angle (under π).
    public var vector: (Double, Double, Double) {
        let v = (m[7] - m[5], m[2] - m[6], m[3] - m[1])           // the axis times 2 sin(angle)
        let s = (v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot() / 2
        let t = angle
        if t < 1e-7 { return (v.0 / 2, v.1 / 2, v.2 / 2) }
        if s > 1e-6 { return (v.0 * t / (2 * s), v.1 * t / (2 * s), v.2 * t / (2 * s)) }
        // Half a turn: the axis from the diagonal, its signs from the largest of them.
        let d = (max(0, (m[0] + 1) / 2).squareRoot(), max(0, (m[4] + 1) / 2).squareRoot(), max(0, (m[8] + 1) / 2).squareRoot())
        var axis = d
        if d.0 >= d.1, d.0 >= d.2 {
            axis = (d.0, (m[1] + m[3]) / (4 * d.0), (m[2] + m[6]) / (4 * d.0))
        } else if d.1 >= d.2 {
            axis = ((m[1] + m[3]) / (4 * d.1), d.1, (m[5] + m[7]) / (4 * d.1))
        } else {
            axis = ((m[2] + m[6]) / (4 * d.2), (m[5] + m[7]) / (4 * d.2), d.2)
        }
        return (axis.0 * t, axis.1 * t, axis.2 * t)
    }

    /// Part of the way to `other` along the shortest turn: 0 this rotation, 1 the other.
    public func towards(_ other: Rotation, _ share: Double) -> Rotation {
        let v = (other * transposed).vector
        return Rotation.turn((v.0 * share, v.1 * share, v.2 * share)) * self
    }

    /// The rotation a unit quaternion (w, x, y, z) is, as a matrix that turns a vector by it.
    public init(quaternion q: (w: Double, x: Double, y: Double, z: Double)) {
        let n = max(1e-12, (q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z).squareRoot())
        let (w, x, y, z) = (q.w / n, q.x / n, q.y / n, q.z / n)
        self.init([1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y),
                   2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x),
                   2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)])
    }

    static func det(_ m: [Double]) -> Double {
        m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    static func inverse(_ m: [Double]) -> [Double]? {
        let d = det(m)
        guard abs(d) > 1e-15 else { return nil }
        let (a, b, c, e, f, g, h, i, j) = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
        return [f * j - g * i, c * i - b * j, b * g - c * f,
                g * h - e * j, a * j - c * h, c * e - a * g,
                e * i - f * h, b * h - a * i, a * f - b * e].map { $0 / d }
    }
}

/// A pinhole camera's intrinsics: focal length and centre, in pixels of its frame.
public struct Intrinsics: Equatable, Sendable, Codable {
    public var focal: Double
    public var cx: Double
    public var cy: Double

    public init(focal: Double, cx: Double, cy: Double) { (self.focal, self.cx, self.cy) = (focal, cx, cy) }

    /// From a frame's own intrinsic matrix (row-major 3 × 3), the two focal lengths averaged.
    public init?(matrix k: [Double]?) {
        guard let k, k.count == 9, k[0] > 0, k[4] > 0 else { return nil }
        self.init(focal: (k[0] + k[4]) / 2, cx: k[2], cy: k[5])
    }

    /// From the long side's field of view (degrees) of a `width` × `height` frame, centred.
    public init(fieldOfView degrees: Double, width: Int, height: Int) {
        let f = Double(max(width, height)) / 2 / Steady.tan(degrees * .pi / 360)
        self.init(focal: f, cx: Double(width) / 2, cy: Double(height) / 2)
    }

    public func scaled(_ s: Double) -> Intrinsics { Intrinsics(focal: focal * s, cx: cx * s, cy: cy * s) }
}
