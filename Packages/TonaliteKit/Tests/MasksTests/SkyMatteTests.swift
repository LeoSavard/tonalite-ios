// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import ColorScience
import Develop
@testable import Masks
import Foundation
import Testing

@Suite("The sky's edge")
struct SkyMatteTests {
    @Test("The grid and window follow the frame: 16 pixels at 3456 across, as chosen", arguments: [
        (3456, 2592, 2, 8), (6912, 5184, 4, 8), (8064, 6048, 4, 9), (2622, 1206, 2, 6), (2048, 1536, 1, 9),
        (64, 64, 1, 1),
    ])
    func geometry(width: Int, height: Int, scale: Int, radius: Int) {
        #expect(SkyMatte.scale(width: width, height: height) == scale)
        #expect(SkyMatte.radius(width: width, height: height) == radius)
        #expect(SkyMatte.scale(width: height, height: width) == scale, "the long edge, whichever way round")
    }

    @Test("The guide is the photo one stop up, clipped and sRGB-encoded")
    func guide() {
        let g = SkyMatte.guide(RGB(0.25, 0.6, -0.1))
        #expect(abs(g.x - SRGB.encode(0.5)) < 1e-12)
        #expect(abs(g.y - 1) < 1e-12 && g.z == 0)
    }

    /// A frame `width` × `height` whose left part, up to `edge`, is a sky blue and the rest a dark green (linear
    /// light), with Apple's matte for it at a third of its size: 1 over the sky, 0 below, a ramp `ramp` pixels
    /// either side of the edge, as a matte that coarse has.
    static func scene(width: Int, height: Int, edge: Int, ramp: Double)
        -> (rgb: [Float], matte: [Float], matteWidth: Int, matteHeight: Int)
    {
        let sky: [Float] = [0.25, 0.4, 0.6], ground: [Float] = [0.03, 0.05, 0.02]
        var rgb = [Float]()
        for _ in 0..<height { for x in 0..<width { rgb += x < edge ? sky : ground } }
        let mw = width / 3, mh = max(1, height / 3)
        var matte = [Float]()
        for _ in 0..<mh {
            for mx in 0..<mw {
                let centre = (Double(mx) + 0.5) * 3
                matte.append(Float(min(max(0.5 - (centre - Double(edge)) / (2 * ramp), 0), 1)))
            }
        }
        return (rgb, matte, mw, mh)
    }

    @Test("Where the photo is one colour, the matte keeps its value")
    func flat() {
        let (w, h) = (60, 30)
        let rgb = [Float]((0..<(w * h)).flatMap { _ in [Float(0.2), 0.3, 0.5] })
        let q = SkyMatte.refine(rgb: rgb, width: w, height: h, matte: [Float](repeating: 0.7, count: 200),
                                matteWidth: 20, matteHeight: 10)
        #expect(q.allSatisfy { abs($0 - Double(Float(0.7))) < 1e-9 })
    }

    @Test("At an edge against the sky, the matte steps where the photo does, not along its own ramp", arguments: [
        2048, // the grid at full resolution
        4096, // the grid at half: the models are read between its texels
    ])
    func edge(width: Int) {
        let height = 6, edge = width / 2, y = 3
        let s = Self.scene(width: width, height: height, edge: edge, ramp: 9)
        let q = SkyMatte.refine(rgb: s.rgb, width: width, height: height, matte: s.matte, matteWidth: s.matteWidth,
                                matteHeight: s.matteHeight)
        let coarse = s.matte.map(Double.init)
        func before(_ x: Int) -> Double {
            SkyMatte.coarse(coarse, matteWidth: s.matteWidth, matteHeight: s.matteHeight, x: x, y: y, width: width,
                            height: height)
        }
        func after(_ x: Int) -> Double { q[y * width + x] }
        // Apple's matte crosses the edge in a ramp; the refined one steps at it, so the halo along the edge goes.
        // Either side it keeps the mean of Apple's values among the pixels of that colour within a window's reach:
        // with a ramp as wide as the window, as here (the worst case), about 0.8 to 0.9 over the sky and 0.1 to 0.3
        // below it, out to about a radius from the edge; a ramp narrower than the window leaves less.
        let step = after(edge - 1) - after(edge), ramp = before(edge - 1) - before(edge)
        #expect(step > 5 * ramp, "\(after(edge - 1)) to \(after(edge)), against \(ramp) a pixel")
        for d in 1...3 {
            #expect(1 - after(edge - d) < 1 - before(edge - d), "\(d) pixels into the sky")
            #expect(after(edge + d - 1) < before(edge + d - 1), "\(d) pixels into the ground")
        }
        for x in (edge - 20)..<(edge + 20) {
            #expect(abs(after(x) - (x < edge ? 1 : 0)) < 0.35, "\(x - edge) from the edge: \(after(x))")
        }
    }

    @Test("The matte stays within 0 and 1, whatever the photo")
    func bounded() {
        var rng = SystemRandomNumberGenerator()
        let (w, h) = (45, 31)
        let rgb = (0..<(w * h * 3)).map { _ in Float.random(in: -0.1...6, using: &rng) }
        let matte = (0..<(15 * 10)).map { _ in Float.random(in: 0...1, using: &rng) }
        let q = SkyMatte.refine(rgb: rgb, width: w, height: h, matte: matte, matteWidth: 15, matteHeight: 10)
        #expect(q.count == w * h)
        #expect(q.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
    }
}
