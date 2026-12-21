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
        #expect(pictures[0] == pictures[1], "the tiled demosaic and the passes differ")
    }
}
#endif
