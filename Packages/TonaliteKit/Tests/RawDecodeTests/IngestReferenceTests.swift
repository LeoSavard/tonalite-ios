// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The ingest in plain Swift against the server's own GPU ingest (docs/TESTING.md, "The RAW decode"): each vectors
// file's mosaic through `Ingest.demosaic` and `Ingest.proxy`, compared with what the server's passes made of it, pixel
// by pixel in ΔE2000. Runs on Linux too: the vectors are JSON.

import ColorScience
import Foundation
import Testing
@testable import RawDecode

@Suite struct IngestReferenceTests {
    /// White-balanced camera RGB read as linear Rec. 2020: the colour the develop starts from, near enough for a
    /// difference in ΔE (a real file's own matrix is used where the vectors come from one: RawFileTests).
    static func balanced(_ wb: [Float]) -> Matrix3 {
        Matrix3(diagonal: SIMD3(Double(wb[0]), Double(wb[1]), Double(wb[2])))
    }

    @Test func theSwiftIngestIsTheServers() throws {
        let files = IngestVectors.files().filter { ProcessInfo.processInfo.environment["TONALITE_INGEST_ONLY"].map($0.lastPathComponent.contains) ?? true }
        #expect(files.count >= 3, "the kept vectors are missing")
        for url in files {
            let v = try IngestVectors.read(url)
            let m = try v.rawMosaic(beside: url)
            // A real file's mosaic takes minutes in plain Swift at full size: those are the Metal ingest's to check.
            guard m.width * m.height <= 4_000_000 else { continue }
            let matrix = Self.balanced(v.mosaic.wb)
            print("ingest, \(v.name): \(v.madeOn)")
            let full = try Ingest.demosaic(m, wb: v.mosaic.wb, storage: v.storage)
            let wantFull = try v.picture(v.full, beside: url)
            let d = PictureDifference(full, wantFull, matrix: matrix)
            print("ingest, \(v.name), full size \(full.width) × \(full.height): \(d)")
            #expect(d.max < 0.2 && d.mean < 0.001, "\(v.name), full size: \(d)")
            #expect(d.alpha == 0, "\(v.name): the clip coverage differs")

            let proxy = try Ingest.proxy(m, wb: v.mosaic.wb, longEdge: v.longEdge, storage: v.storage).oriented(m.flip)
            let wantProxy = try v.picture(v.proxy, beside: url)
            let dp = PictureDifference(proxy, wantProxy, matrix: matrix)
            print("ingest, \(v.name), proxy \(proxy.width) × \(proxy.height): \(dp)")
            #expect(dp.max < 0.2 && dp.mean < 0.001, "\(v.name), proxy: \(dp)")
        }
    }

    /// The made mosaics do exercise the reconstruction: without it (the clip level out of reach) the picture is far
    /// from the server's.
    @Test func theVectorsHaveClippedHighlights() throws {
        let url = try #require(IngestVectors.files().first { $0.lastPathComponent == "ingest-bayer.json" })
        let v = try IngestVectors.read(url)
        let want = try v.picture(v.full, beside: url)
        #expect(want.data.enumerated().contains { $0.offset % 4 == 3 && $0.element == 1 }, "no pixel is marked clipped")
        #expect(want.data.enumerated().contains { $0.offset % 4 != 3 && $0.element > 1.05 }, "nothing was reconstructed above the sensor's white")
    }
}
