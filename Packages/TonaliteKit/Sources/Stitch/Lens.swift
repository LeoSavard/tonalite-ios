// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a frame's picture is besides a pinhole's turned about its lens (docs/PANORAMA.md, "The lens", "Where the camera
// stood"): the lens's distortion, where the camera stood when it moved between frames, and what is left after both.
// The sensor's frames come as the lens drew them: the phone
// straightens only the pictures it develops itself, and the frame's intrinsics say the focal length and the middle
// alone. So the merge finds the distortion from the frames, as it finds their rotations (Adjust.swift). Plain Swift,
// tested on Linux.

import Foundation
import Still

/// A lens's radial distortion: a point the pinhole would draw at (x, y) (in focal lengths from the middle, r its
/// distance) is drawn at (x, y) · (1 + k1 r² + k2 r⁴). Brown's model, its first two radial terms (D. C. Brown,
/// "Decentering distortion of lenses", Photogrammetric Engineering 1966), as Brown and Lowe's panoramas and Kopf et
/// al.'s gigapixel ones fit one for all the frames of a lens.
public struct Distortion: Sendable, Equatable {
    public var k1: Double
    public var k2: Double
    /// The largest r² the drawn distance still grows with: beyond it a point far outside the lens's view would fold
    /// back into the picture, and is not drawn at all.
    public let reach2: Double

    public static let none = Distortion(k1: 0, k2: 0)

    public init(k1: Double, k2: Double) {
        (self.k1, self.k2) = (k1, k2)
        // Where the derivative of r (1 + k1 r² + k2 r⁴), 1 + 3 k1 u + 5 k2 u², first reaches nothing (u = r²).
        var reach = 16.0
        if abs(k2) < 1e-12 {
            if k1 < 0 { reach = min(reach, -1 / (3 * k1)) }
        } else {
            let disc = 9 * k1 * k1 - 20 * k2
            if disc >= 0 {
                for u in [(-3 * k1 - disc.squareRoot()) / (10 * k2), (-3 * k1 + disc.squareRoot()) / (10 * k2)] where u > 0 {
                    reach = min(reach, u)
                }
            }
        }
        reach2 = reach * 0.98
    }

    public var isNone: Bool { k1 == 0 && k2 == 0 }

    /// Where the lens draws the pinhole's (x, y); nil beyond what it can draw.
    @inline(__always)
    public func distort(_ x: Double, _ y: Double) -> (Double, Double)? {
        let r2 = x * x + y * y
        guard r2 < reach2 else { return nil }
        let s = 1 + k1 * r2 + k2 * r2 * r2
        return (x * s, y * s)
    }

    /// The pinhole's point for one the lens drew at (x, y): its distance by Newton's method.
    @inline(__always)
    public func undistort(_ x: Double, _ y: Double) -> (Double, Double) {
        let rd = (x * x + y * y).squareRoot()
        guard rd > 1e-12 else { return (x, y) }
        var r = rd
        let most = reach2.squareRoot()
        for _ in 0..<8 {
            let r2 = r * r
            let slope = 1 + 3 * k1 * r2 + 5 * k2 * r2 * r2
            guard slope > 1e-6 else { break }
            let next = r - (r * (1 + k1 * r2 + k2 * r2 * r2) - rd) / slope
            let moved = abs(next - r)
            r = min(max(next, 0), most)
            if moved < 1e-13 { break }
        }
        return (x * r / rd, y * r / rd)
    }
}

/// What the frames look at, as far as the camera's own move between them goes (docs/PANORAMA.md, "Where the camera
/// stood"). A phone turned at arm's length does not turn about its lens: it moves a hand's width between frames, and
/// what is two metres away then sits degrees from where a turn alone would put it. The frames cannot say how far
/// each thing is, but they say well how far the camera moved against one smooth surface through the things: its
/// nearness (one over its distance) in a direction is a constant plus the direction's share along a line. Nothing
/// along the line, a sphere around the camera (a room); nothing constant, a flat wall; anything between. Distances
/// are in the surface's own unit: the pictures give the camera's move as a share of how far the things are, never
/// either in metres. The same idea as the plane of a "plane plus parallax" mosaic (Irani and Anandan, "A unified
/// approach to moving object detection in 2D and 3D scenes", PAMI 1998; Szeliski, "Image alignment and stitching:
/// a tutorial", 2006, on a camera that moves over a flat scene), widened so that a whole turn has a surface too.
public struct Surface: Sendable, Equatable {
    /// The constant: a sphere's share.
    public var round: Double
    /// The line: a flat wall's share, and which way the wall faces.
    public var x: Double
    public var y: Double
    public var z: Double

    public static let sphere = Surface(round: 1, x: 0, y: 0, z: 0)

    public init(round: Double, x: Double, y: Double, z: Double) {
        (self.round, self.x, self.y, self.z) = (round, x, y, z)
    }

    /// One over the distance along `d`, times `d`'s length.
    @inline(__always)
    public func nearness(_ d: (Double, Double, Double)) -> Double {
        round * (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot() + x * d.0 + y * d.1 + z * d.2
    }

    /// The point of the surface a camera standing at `c` sees along `r`; nil where it sees none of it.
    /// X = c + t r with round |X| + line · X = 1: squared, a quadratic in t, whose root that is 1 / nearness(r) for
    /// a camera at the middle is −2C / (B + √(B² − 4AC)) (the form that stays whole when A is nothing).
    @inline(__always)
    public func point(from c: (Double, Double, Double), along r: (Double, Double, Double)) -> (Double, Double, Double)? {
        let a = 1 - (x * c.0 + y * c.1 + z * c.2), b = x * r.0 + y * r.1 + z * r.2
        let rr = r.0 * r.0 + r.1 * r.1 + r.2 * r.2, cr = c.0 * r.0 + c.1 * r.1 + c.2 * r.2, cc = c.0 * c.0 + c.1 * c.1 + c.2 * c.2
        let w = round * round
        let qa = w * rr - b * b, qb = 2 * (w * cr + a * b), qc = w * cc - a * a
        let disc = qb * qb - 4 * qa * qc
        guard disc >= 0 else { return nil }
        let below = qb + disc.squareRoot()
        guard below > 1e-12 else { return nil }
        let t = -2 * qc / below
        guard t > 0, t.isFinite else { return nil }
        return (c.0 + t * r.0, c.1 + t * r.1, c.2 + t * r.2)
    }

    /// The same surface with `round`² + the line's length² = 1, and what the cameras' places are multiplied by to
    /// keep every picture as it was (a surface twice as near with cameras moved half as far draws the same).
    func normalised() -> (surface: Surface, places: Double) {
        let s = (round * round + x * x + y * y + z * z).squareRoot()
        guard s > 1e-12, s.isFinite else { return (.sphere, 1) }
        return (Surface(round: round / s, x: x / s, y: y / s, z: z / s), s)
    }
}

/// Where the camera stood for a frame, against where it stood for the panorama's middle, in the surface's unit; and
/// the surface (the same for every frame of a panorama).
public struct Stand: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var surface: Surface

    public init(_ centre: (Double, Double, Double), surface: Surface) {
        (x, y, z) = centre
        self.surface = surface
    }

    public var centre: (Double, Double, Double) { (x, y, z) }
    /// How far the camera stood from the middle, as a share of how far the surface is.
    public var length: Double { (x * x + y * y + z * z).squareRoot() }
}

/// What is left between frames after their rotations and the lens: the camera moved a little between them (a phone
/// turns about a hand, not about its lens), so near things sit elsewhere against far ones. Each frame's picture is
/// moved smoothly, by a few pixels, to where the frames it overlaps have the same things: a displacement at each point
/// of a square grid over the frame, bilinear between them. The adjustment fits one of `Warp.nodes` points a side to
/// its matches (`Adjust`); where the seams then run, the frames are brought together on a finer one (`Meet`). The
/// same idea as Zaragoza et al.'s moving homographies ("As-projective-as-possible image stitching", CVPR 2013) and
/// Zhang and Liu's content-preserving warp ("Parallax-tolerant image stitching", CVPR 2014), kept to a small smooth
/// displacement: what it cannot bring together, the seams go around.
public struct Warp: Sendable, Equatable {
    /// The points a side of the grid the adjustment fits.
    public static let nodes = 8
    /// The displacement at each grid point, pixels of the frame, row-major: the picture's content at (x, y) is shown
    /// where a pinhole's would be at (x, y) minus it.
    public var dx: [Float]
    public var dy: [Float]
    /// The frame's size, pixels.
    public var width: Double
    public var height: Double
    /// The grid's points a side.
    public let side: Int

    /// The points a side of a square grid of `count` points, two at least; nil if `count` is no such grid's.
    public static func side(of count: Int) -> Int? {
        guard count >= 4 else { return nil }
        let n = Int(Double(count).squareRoot().rounded())
        return n * n == count ? n : nil
    }

    public init(width: Double, height: Double, dx: [Float], dy: [Float]) {
        guard let side = Warp.side(of: dx.count), dy.count == dx.count else { preconditionFailure("a displacement a point of a square grid") }
        (self.width, self.height, self.dx, self.dy, self.side) = (width, height, dx, dy, side)
    }

    /// The four points around (x, y) of a grid of `n` points a side, and their bilinear weights.
    @inline(__always)
    static func around(_ x: Double, _ y: Double, width: Double, height: Double, side n: Int = Warp.nodes) -> (Int, Int, Double, Double) {
        let u = min(max((x + 0.5) / width, 0), 1) * Double(n - 1), v = min(max((y + 0.5) / height, 0), 1) * Double(n - 1)
        let u0 = min(Int(u), n - 2), v0 = min(Int(v), n - 2)
        return (u0, v0, u - Double(u0), v - Double(v0))
    }

    /// The displacement at (x, y).
    @inline(__always)
    public func at(_ x: Double, _ y: Double) -> (Double, Double) {
        dx.withUnsafeBufferPointer { dx in
            dy.withUnsafeBufferPointer { dy in
                Warp.at(x, y, dx: dx.baseAddress!, dy: dy.baseAddress!, width: width, height: height, side: side)
            }
        }
    }

    /// The same for a grid held by whoever asks (`Frame.Eye`): its displacements at `dx` and `dy`.
    @inline(__always)
    static func at(_ x: Double, _ y: Double, dx: UnsafePointer<Float>, dy: UnsafePointer<Float>, width: Double, height: Double,
                   side n: Int) -> (Double, Double) {
        let (u0, v0, fu, fv) = Warp.around(x, y, width: width, height: height, side: n)
        let i = v0 * n + u0, j = i + n
        let w00 = (1 - fu) * (1 - fv), w10 = fu * (1 - fv), w01 = (1 - fu) * fv, w11 = fu * fv
        return (Double(dx[i]) * w00 + Double(dx[i + 1]) * w10 + Double(dx[j]) * w01 + Double(dx[j + 1]) * w11,
                Double(dy[i]) * w00 + Double(dy[i + 1]) * w10 + Double(dy[j]) * w01 + Double(dy[j + 1]) * w11)
    }

    /// The largest displacement, pixels.
    public var largest: Double {
        zip(dx, dy).map { Double($0 * $0 + $1 * $1).squareRoot() }.max() ?? 0
    }

    /// The same for the frame `factor` times smaller.
    func reduced(by factor: Double) -> Warp {
        Warp(width: width / factor, height: height / factor, dx: dx.map { $0 / Float(factor) }, dy: dy.map { $0 / Float(factor) })
    }
}
