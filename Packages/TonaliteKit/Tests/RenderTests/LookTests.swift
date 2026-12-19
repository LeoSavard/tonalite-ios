// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the look the develop pass ends with (Develop.metal's `applyLook`) against its reference (`LookLut.apply`;
// tonality-editor, shaders/client/look.wgsl).

#if canImport(Metal)
import ColorScience
import Develop
import Foundation
import Metal
import Render
import Testing

@Suite("The look (3D LUTs)")
struct LookTests {
    /// A table that is nothing like an identity, nor smooth: a warm-shadows, cool-highlights grade with a twist, so a
    /// wrong corner or weight shows.
    static func graded(_ n: Int) -> CubeLut {
        let m = Double(n - 1)
        var table: [SIMD3<Float>] = []
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = RGB(Double(r), Double(g), Double(b)) / m
            let y = 0.3 * c.x + 0.6 * c.y + 0.1 * c.z
            let o = RGB(c.x * 0.9 + 0.1 * (1 - y), c.y * c.y * 0.5 + c.y * 0.45, c.z * 0.7 + 0.25 * y + 0.05 * c.x)
            table.append(SIMD3<Float>(o))
        } } }
        return CubeLut(size: n, table: table)
    }

    @Test("The develop's look matches LookLut.apply", arguments: [
        LookLut(id: "a", name: "srgb", amount: 100, space: .srgb),
        LookLut(id: "b", name: "rec709", amount: 65, space: .rec709),
        LookLut(id: "c", name: "p3", amount: 30, space: .displayP3),
    ])
    func look(_ look: LookLut) throws {
        let gpu = try GPU()
        let kernel = try DevelopKernel(gpu: gpu)
        let cube = Self.graded(9)
        let table = try LookTable(cube, id: "graded", gpu: gpu)
        var rgb: [Float] = []
        var seed: UInt64 = 0x1F00_C0BE
        for _ in 0..<64 * 3 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            rgb.append(Float(seed >> 40) / Float(1 << 24) * 1.2)
        }
        let parameters = DevelopParameters(EditRecipe(), asShot: WhitePoint.d65, headroom: 2, isRAW: false)
        let plain = try RenderTests.throughTextures(gpu, rgb, width: 8) { commands, source, destination in
            kernel.encode(into: commands, source: source, destination: destination, parameters: parameters)
        }
        let looked = try RenderTests.throughTextures(gpu, rgb, width: 8) { commands, source, destination in
            kernel.encode(
                into: commands, source: source, destination: destination, parameters: parameters, look: (look, table))
        }
        var worst = 0.0
        for i in 0..<64 {
            let c = RGB(Double(plain[3 * i]), Double(plain[3 * i + 1]), Double(plain[3 * i + 2]))
            let want = look.apply(c, cube)
            for k in 0..<3 { worst = max(worst, abs(Double(looked[3 * i + k]) - want[k])) }
        }
        #expect(worst < 2e-4, "worst \(worst)")
        // The look did something.
        #expect(zip(plain, looked).contains { abs($0 - $1) > 0.01 })
    }
}
#endif
