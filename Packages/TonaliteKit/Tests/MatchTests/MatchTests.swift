// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Match the camera, with the reference develop step as the renderer: a "camera" that is our own render of a known look
// is matched closely. Plain Swift, so these run on Linux too.

import ColorScience
import Develop
import Foundation
@testable import Match
import Testing

@Suite("Match the camera")
struct MatchTests {
    /// A scene: smooth gradients of light and colour, values up to a few times SDR white, as a RAW holds.
    static let width = 96, height = 64
    static let scene: [SIMD3<Double>] = (0..<(width * height)).map { i in
        let x = Double(i % width) / Double(width), y = Double(i / width) / Double(height)
        let light = 0.01 * pow(400, x)  // about nine stops across
        let hue = 2 * Double.pi * y
        let chroma = 0.25 + 0.5 * (0.5 + 0.5 * sin(7 * x))
        let rgb = SIMD3(1 + chroma * cos(hue), 1 + chroma * cos(hue - 2.1), 1 + chroma * cos(hue + 2.1))
        return rgb * light
    }

    static func render(_ r: EditRecipe) -> MatchImage {
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        var out = [Float](repeating: 0, count: width * height * 3)
        for (i, c) in scene.enumerated() {
            let d = Develop.apply(c, p)
            out[3 * i] = Float(d.x)
            out[3 * i + 1] = Float(d.y)
            out[3 * i + 2] = Float(d.z)
        }
        return MatchImage.fromLinear(out, space: p.display.colorSpace, width: width, height: height)
    }

    @Test("Least squares solves a known system")
    func solve() throws {
        let x = try #require(MatchCamera.solve([[2, 1, 0], [1, 3, 1], [0, 1, 4]], [3, 5, 5]))
        #expect(abs(x[0] - 1) < 1e-12 && abs(x[1] - 1) < 1e-12 && abs(x[2] - 1) < 1e-12)
    }

    @Test("Pool-adjacent-violators makes the tone map rise")
    func toneMapRises() {
        let samples = (0..<400).map { i -> MatchCamera.Sample in
            let x = Double(i) / 400
            let noisy = x + (i % 2 == 0 ? 0.08 : -0.08)
            return .init(r: .zero, c: .zero, xr: x, xc: noisy, clipped: false)
        }
        let map = MatchCamera.toneMap(samples)
        #expect(zip(map, map.dropFirst()).allSatisfy { $0.1 <= $1.1 })
    }

    @Test("A render matched against itself is left as it is")
    func identity() async throws {
        let camera = Self.render(EditRecipe())
        let fit = try await MatchCamera.fit(start: EditRecipe(), camera: camera) { Self.render($0) }
        #expect(fit.before < 0.5, "before \(fit.before)")
        #expect(fit.after <= fit.before + 0.05, "after \(fit.after)")
    }

    @Test("A camera with a different look is matched closely, by the editor's own controls")
    func known() async throws {
        var look = EditRecipe()
        look.curve = [CurvePoint(0, 0), CurvePoint(0.25, 0.18), CurvePoint(0.75, 0.84), CurvePoint(1, 1)]
        look.saturation = 25
        look.perChannel = 100
        look.toWhite = 0
        look.grading.shadows = GradeWheel(hue: 220, saturation: 40, luminance: 0)
        look.grading.highlights = GradeWheel(hue: 50, saturation: 30, luminance: 0)
        let camera = Self.render(look)
        let fit = try await MatchCamera.fit(start: EditRecipe(), camera: camera) { Self.render($0) }
        #expect(fit.before > 3, "before \(fit.before)")
        #expect(fit.after < fit.before * 0.35, "before \(fit.before), after \(fit.after)")
        #expect(fit.recipe.saturation > 5 && fit.recipe.perChannel == 100, "\(fit.recipe)")
        #expect(fit.recipe.whiteBalance == nil)
    }
}
