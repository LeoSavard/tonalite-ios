// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the RAW ingest's kernels (the server's WGSL, translated) against the same passes in plain Swift
// (RawDecode's Ingest), by the evidence cases `ingest.*` (docs/CI.md; docs/TESTING.md, "The RAW decode").

#if canImport(Metal)
import Evidence
import Foundation
import Metal
import MetalKernels
import RawDecode
import RawIngest
import Testing

extension RenderTests {
    @Test("The ingest's kernels give the plain Swift ingest's picture", arguments: [false, true])
    func ingest(shifted: Bool) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let ingest = MosaicIngest(kernels: try Kernels(device: device))
        // The schedule the app runs is the one that leaves evidence; the server's own passes must give its pixels.
        var pictures: [LinearPicture] = []
        try run(shifted ? EvidenceCatalog.ingestShifted : EvidenceCatalog.ingestBayer) { input in
            let (m, wb) = EvidenceCatalog.ingestMosaic(input, shifted: shifted)
            for schedule in [MosaicIngest.Schedule.tiles, .passes] {
                ingest.schedule = schedule
                pictures.append(try ingest.demosaic(m, wb: wb).picture())
            }
            return EvidenceCatalog.ingestTriples(pictures[0], wb: wb)
        }
        // The same pixels, to the GPU's own rounding. The kernels are compiled with fast math (as wgpu compiles them,
        // Kernels.swift), and the tiles (`rcd_conv_tile`, `rcd_fill`) and the passes (`rcd_conv` … `rcd_rb_green`) are
        // different code doing the same sums: a compiler may fuse or reorder them differently in each, a float's last
        // bit apart, which now and then puts the stored half on the other side of its rounding. On the Intel Mac's AMD
        // GPU they agree in every value; on an Apple GPU (GitHub's M2, v0.2.3's run 50958572217) 2 and 3 values of
        // 49152 were one half step apart (or 2^-23, a float's step at 1, below the halves' normal range), scattered
        // inside the tiles. What tiling could break (a tile's edges, its apron, an order of passes) would move many
        // values, along the tiles' rows and columns, by more: a value further than that fails, and so do more than
        // one in a thousand.
        let (a, b) = (pictures[0].data, pictures[1].data)
        #expect(a.count == b.count)
        var apart: [(index: Int, tiles: Float, passes: Float)] = []
        for i in a.indices where a[i] != b[i] { apart.append((i, a[i], b[i])) }
        let beyond = apart.filter { abs($0.tiles - $0.passes) > max(Self.halfStep(max(abs($0.tiles), abs($0.passes))), 0x1p-23) }
        func at(_ v: (index: Int, tiles: Float, passes: Float)) -> String {
            let p = v.index / 4
            return "(\(p % pictures[0].width), \(p / pictures[0].width)) channel \(v.index % 4): \(v.tiles) tiled, \(v.passes) in passes"
        }
        #expect(beyond.isEmpty, "the tiled demosaic and the passes differ by more than a half step: \(beyond.prefix(8).map(at))")
        #expect(apart.count * 1000 <= a.count, "the tiled demosaic and the passes differ in \(apart.count) of \(a.count) values: \(apart.prefix(8).map(at))")
    }

    /// A half float's step at `v`: 2^-24 below its normal range, and 2^(e - 10) for `v` in [2^e, 2^(e+1)). (Float16
    /// itself is not on an Intel Mac.)
    static func halfStep(_ v: Float) -> Float {
        Float(sign: .plus, exponent: max(v == 0 ? -14 : Int(v.exponent), -14) - 10, significand: 1)
    }
}
#endif
