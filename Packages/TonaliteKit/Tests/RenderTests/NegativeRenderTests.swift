// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: a film negative inverted by the develop kernel (Develop.metal) against its reference (Develop.apply).

#if canImport(Metal)
import ColorScience
import Develop
import Foundation
import Metal
import Render
import Testing

@Suite("A film negative")
struct NegativeRenderTests {
    @Test("The kernel inverts a negative as Develop.apply does")
    func negative() throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        var recipe = EditRecipe()
        recipe.negative = Negative(base: [0.7, 0.4, 0.2], gamma: 0.6)
        let parameters = DevelopParameters(recipe, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        var rgb: [Float] = []
        for i in 0..<64 {
            let d = 0.02 + 0.9 * Double(i) / 63
            rgb += [Float(0.7 * d), Float(0.4 * d * (1 + 0.1 * Double(i % 3))), Float(0.2 * d)]
        }
        let out = try RenderTests.throughTextures(gpu, rgb, width: 8) { commands, source, destination in
            kernel.encode(into: commands, source: source, destination: destination, parameters: parameters)
        }
        var worst = 0.0
        for i in 0..<64 {
            let want = Develop.apply(RGB(Double(rgb[3 * i]), Double(rgb[3 * i + 1]), Double(rgb[3 * i + 2])), parameters)
            for k in 0..<3 { worst = max(worst, abs(Double(out[3 * i + k]) - want[k])) }
        }
        #expect(worst < 2e-3, "worst \(worst)")
        // Denser film is brighter after the inversion.
        #expect(out[0] > out[3 * 63])
    }
}
#endif
