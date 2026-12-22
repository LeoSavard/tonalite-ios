// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// What a frame's picture is besides a pinhole's (docs/PANORAMA.md, "The lens"): the lens's distortion, and what is
// left after it where the camera moved between frames. The sensor's frames come as the lens drew them: the phone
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

/// What is left between frames after their rotations and the lens: the camera moved a little between them (a phone
/// turns about a hand, not about its lens), so near things sit elsewhere against far ones. Each frame's picture is
/// moved smoothly, by a few pixels, to where the frames it overlaps have the same things: a displacement at each point
/// of a grid of `Warp.nodes` × `Warp.nodes` over the frame, bilinear between them. The same idea as Zaragoza et al.'s
/// moving homographies ("As-projective-as-possible image stitching", CVPR 2013) and Zhang and Liu's content-preserving
/// warp ("Parallax-tolerant image stitching", CVPR 2014), kept to a small smooth displacement: what it cannot bring
/// together, the seams go around.
public struct Warp: Sendable, Equatable {
    public static let nodes = 8
    /// The displacement at each grid point, pixels of the frame, row-major: the picture's content at (x, y) is shown
    /// where a pinhole's would be at (x, y) minus it.
    public var dx: [Float]
    public var dy: [Float]
    /// The frame's size, pixels.
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double, dx: [Float], dy: [Float]) {
        precondition(dx.count == Warp.nodes * Warp.nodes && dy.count == dx.count, "a displacement a grid point")
        (self.width, self.height, self.dx, self.dy) = (width, height, dx, dy)
    }

    /// The four grid points around (x, y) and their bilinear weights.
    @inline(__always)
    static func around(_ x: Double, _ y: Double, width: Double, height: Double) -> (Int, Int, Double, Double) {
        let n = nodes
        let u = min(max((x + 0.5) / width, 0), 1) * Double(n - 1), v = min(max((y + 0.5) / height, 0), 1) * Double(n - 1)
        let u0 = min(Int(u), n - 2), v0 = min(Int(v), n - 2)
        return (u0, v0, u - Double(u0), v - Double(v0))
    }

    /// The displacement at (x, y).
    @inline(__always)
    public func at(_ x: Double, _ y: Double) -> (Double, Double) {
        let (u0, v0, fu, fv) = Warp.around(x, y, width: width, height: height)
        let i = v0 * Warp.nodes + u0, j = i + Warp.nodes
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
