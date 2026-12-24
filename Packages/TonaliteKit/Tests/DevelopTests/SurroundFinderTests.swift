// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// How a panorama lies around the camera, found from its straight lines (SurroundFinder.swift), in pictures drawn of a
// made-up room.

@testable import Develop
import Foundation
import Testing

@Suite("A panorama that does not say how it lies")
struct SurroundFinderTests {
    /// A room 6 × 4.4 × 2.7 m seen from 1.4 m up and off its middle: panels on every wall, boards on the floor.
    static func room(_ d: SIMD3<Double>) -> Float {
        let eye = SIMD3(0.4, 0.0, -0.3), lo = SIMD3(-3.0, -1.3, -2.2), hi = SIMD3(3.0, 1.4, 2.2)
        var t = Double.infinity, face = 0
        for i in 0..<3 where abs(d[i]) > 1e-9 {
            let k = ((d[i] > 0 ? hi[i] : lo[i]) - eye[i]) / d[i]
            if k < t { (t, face) = (k, i * 2 + (d[i] > 0 ? 1 : 0)) }
        }
        let p = eye + d * t
        let (a, b) = face / 2 == 0 ? (p.z, p.y) : face / 2 == 1 ? (p.x, p.z) : (p.x, p.y)
        let cell = Int((a / 0.9).rounded(.down)) * 7 + Int((b / 0.75).rounded(.down)) * 13 + face * 5
        let (u, v) = (a / 0.9 - (a / 0.9).rounded(.down), b / 0.75 - (b / 0.75).rounded(.down))
        let inside = u > 0.12 && u < 0.88 && v > 0.15 && v < 0.85
        return Float([0.12, 0.3, 0.18, 0.5, 0.08, 0.23][((cell % 6) + 6) % 6]) * (inside ? 1.9 : 1)
    }

    static func picture(_ s: Surround, width w: Int, unseen: Bool = true) -> (lum: [Float], height: Int) {
        let h = Int((Double(w) * s.height / s.width).rounded())
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            // The ragged top and bottom a merge leaves.
            for x in 0..<w where !unseen || (y > h / 30 + (x / 90 % 3) * 9 && y < h - h / 25 - (x / 70 % 2) * 12) {
                var v: Float = 0
                for (a, b) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                    v += room(s.direction(SIMD2((Double(x) + a) / Double(w), (Double(y) + b) / Double(h))))
                }
                out[y * w + x] = v / 4
            }
        }
        return (out, h)
    }

    @Test("Spheres, cylinders and flat pictures are told apart, and their width and level found, with no word of the lens")
    func found() throws {
        for (p, degrees, level, aspect) in [(Surround.Projection.sphere, 240.0, 0.47, 1.6), (.sphere, 300, 0.52, 2.2), (.cylinder, 220, 0.52, 2.0)] {
            let truth = try #require(Surround(projection: p, degrees: degrees, level: level, aspect: aspect))
            let (lum, h) = Self.picture(truth, width: 900)
            let found = try #require(SurroundFinder.find(lum, width: 900, height: h))
            #expect(found.around.projection == p && found.isSure)
            #expect(abs(found.around.degreesAcross / degrees - 1) < 0.03 && abs(found.around.level - level) < 0.015)
        }
        // A flat one's lines are straight whatever its width: it is known for flat, and its width only from its lens.
        let truth = try #require(Surround(projection: .flat, degrees: 118, level: 0.5, aspect: 1.9))
        let (lum, h) = Self.picture(truth, width: 900)
        let alone = try #require(SurroundFinder.find(lum, width: 900, height: h))
        #expect(alone.around.projection == .flat && !alone.isSure)
        let told = try #require(SurroundFinder.find(lum, width: 900, height: h, focal: 900 / truth.width))
        #expect(told.around.projection == .flat && told.isSure && abs(told.around.degreesAcross - 118) < 1)
    }

    @Test("One that goes all the way round is known by its sides, which meet; one short of it is not taken for it")
    func round() throws {
        let whole = try #require(Surround(projection: .sphere, degrees: 360, level: 0.51, aspect: 2.4))
        let (lum, h) = Self.picture(whole, width: 1200)
        #expect(SurroundFinder.joins(lum, 1200, h))
        let found = try #require(SurroundFinder.find(lum, width: 1200, height: h))
        #expect(found.around.isRound && found.around.projection == .sphere && abs(found.around.level - 0.51) < 0.015)
        let short = try #require(Surround(projection: .sphere, degrees: 290, level: 0.5, aspect: 2.3))
        let (open, k) = Self.picture(short, width: 1200)
        #expect(!SurroundFinder.joins(open, 1200, k))
    }

    @Test("With nothing in it to go by, the lens says how wide it is, and it is not sure")
    func dark() throws {
        let (w, h) = (1200, 640)
        let lum = [Float](repeating: 0.01, count: w * h)
        let found = try #require(SurroundFinder.find(lum, width: w, height: h, focal: 230))
        #expect(!found.isSure && abs(found.around.degreesAcross - Double(w) / 230 * 180 / .pi) < 1 && abs(found.around.level - 0.5) < 0.001)
        #expect(SurroundFinder.find([], width: 0, height: 0) == nil)
    }

    @Test("Set by hand: its width, its level and its shape, kept to what there is; a frame follows")
    func byHand() throws {
        let s = try #require(Surround(projection: .sphere, degrees: 200, level: 0.45, aspect: 1.5))
        #expect(abs(s.degreesAcross - 200) < 1e-9 && abs(s.level - 0.45) < 1e-12 && abs(s.width / s.height - 1.5) < 1e-12)
        #expect(Surround(projection: .sphere, degrees: 360, level: 0.5, aspect: 1.5) == nil)
        #expect(abs(s.changed(degrees: 360).degreesAcross - 180 * 1.02 * 1.5) < 1e-9)
        let c = s.changed(projection: .cylinder, level: 0.5)
        #expect(c.projection == .cylinder && abs(c.degreesAcross - 200) < 1e-9 && c.level == 0.5)
        #expect(s.changed(projection: .flat).degreesAcross < 150.1)
        let pane = Pane(around: s, yaw: 0, across: 90, top: 25, bottom: -25)
        #expect(pane.before(c)?.across == 90 && pane.before(s.changed(degrees: 60))!.across < 60.1)
    }
}
