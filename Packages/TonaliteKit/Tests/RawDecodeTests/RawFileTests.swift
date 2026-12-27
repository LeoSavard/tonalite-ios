// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A real RAW file through the phone's whole decode in plain Swift, against the server's ingest of the same mosaic
// (docs/TESTING.md, "The RAW decode"; `dev/raw-check` runs it): the file is unpacked again here and must give the
// mosaic the vectors were made from, then the ingest's picture is compared with the server's pixel by pixel, in
// ΔE2000 through the file's own colour (camera to Rec. 2020 at the as-shot white, the baseline exposure in). The
// files are the owner's photos, so nothing of them is kept in the repository: the test runs when
// TONALITE_RAW_FILE names one and TONALITE_RAW_VECTORS the harness's answer for it.

import ColorScience
import Foundation
import Testing
@testable import RawDecode

@Suite struct RawFileTests {
    @Test func aRealFileDecodesAsTheServerDoes() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["TONALITE_RAW_FILE"], let vectors = environment["TONALITE_RAW_VECTORS"] else { return }
        let url = URL(fileURLWithPath: vectors)
        let v = try IngestVectors.read(url)
        let raw = try DNGFile.unpack(Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe))
        let m = try v.rawMosaic(beside: url)
        #expect(raw.mosaic == m, "the file unpacks to another mosaic than the vectors'")
        #expect(raw.wb == v.mosaic.wb)

        let matrix = raw.camera.proxyMatrix(developed: false)
        let started = Date()
        let full = try Ingest.demosaic(raw.mosaic, wb: raw.wb, storage: v.storage)
        print(String(format: "%@: the ingest in plain Swift, %d × %d, %.1f s; %@", v.name, full.width, full.height, Date().timeIntervalSince(started), v.madeOn))
        let d = PictureDifference(full, try v.picture(v.full, beside: url), matrix: matrix)
        print("raw file, \(v.name), full size \(full.width) × \(full.height): \(d)")
        for line in d.far { print("  more than ΔE 0.5 apart: \(line)") }
        // At full size a handful of pixels may sit on a tie of the demosaic's direction tests, where the last bit of
        // a float decides and a CPU and a GPU round apart: no more than one pixel in a million, and nothing else.
        #expect(d.p99 < 0.05 && d.mean < 0.001 && d.above * 1_000_000 <= d.count, "\(v.name), full size: \(d)")
        #expect(d.alpha == 0, "\(v.name): the clip coverage differs")

        let proxy = full.reduced(longEdge: v.longEdge, storage: v.storage).oriented(raw.mosaic.flip)
        let dp = PictureDifference(proxy, try v.picture(v.proxy, beside: url), matrix: matrix)
        print("raw file, \(v.name), proxy \(proxy.width) × \(proxy.height): \(dp)")
        #expect(dp.max < 0.5, "\(v.name), proxy: \(dp)")
    }
}
