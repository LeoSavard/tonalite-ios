// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Mac-only: the ingest on this machine's GPU (RawIngest's MosaicIngest, what the phone runs) against the server's own
// GPU ingest, by the same vectors as the plain Swift ingest (docs/TESTING.md, "The RAW decode"): the made mosaics kept
// here, and a real file when TONALITE_RAW_FILE and TONALITE_RAW_VECTORS name one (`dev/raw-check`).

#if canImport(Metal)
import ColorScience
import Foundation
import Metal
import MetalKernels
import RawIngest
import Testing
@testable import RawDecode

@Suite struct MetalIngestTests {
    @Test func theMetalIngestIsTheServers() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let ingest = MosaicIngest(kernels: try Kernels(device: device))
        for url in IngestVectors.files() {
            let v = try IngestVectors.read(url)
            guard v.mosaic.data != nil, v.mosaic.period == 2 else { continue }   // the kept Bayer mosaics
            let m = try v.rawMosaic(beside: url)
            let matrix = IngestReferenceTests.balanced(v.mosaic.wb)
            for schedule in [MosaicIngest.Schedule.tiles, .passes] {
                ingest.schedule = schedule
                let developed = try ingest.demosaic(m, wb: v.mosaic.wb)
                let d = PictureDifference(developed.picture(), try v.picture(v.full, beside: url), matrix: matrix)
                print("Metal ingest (\(schedule)), \(v.name), full size: \(d)")
                #expect(d.max < 0.2 && d.mean < 0.001 && d.alpha == 0, "\(v.name), \(schedule), full size: \(d)")
                let proxy = developed.proxy(longEdge: v.longEdge).oriented(m.flip)
                let dp = PictureDifference(proxy, try v.picture(v.proxy, beside: url), matrix: matrix)
                print("Metal ingest (\(schedule)), \(v.name), proxy: \(dp)")
                #expect(dp.max < 0.2 && dp.mean < 0.001, "\(v.name), \(schedule), proxy: \(dp)")
            }
        }
    }

    @Test func aRealFileOnTheGPUDecodesAsTheServerDoes() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["TONALITE_RAW_FILE"], let vectors = environment["TONALITE_RAW_VECTORS"] else { return }
        let url = URL(fileURLWithPath: vectors)
        let v = try IngestVectors.read(url)
        let raw = try DNGFile.unpack(Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe))
        let device = try #require(MTLCreateSystemDefaultDevice())
        let ingest = MosaicIngest(kernels: try Kernels(device: device))
        try ingest.kernels.prepare(ingest.kernelNames)
        let matrix = raw.camera.proxyMatrix(developed: false)
        var started = Date()
        let developed = try ingest.demosaic(raw.mosaic, wb: raw.wb)
        print(String(format: "%@: the ingest on %@, %d × %d, %.2f s", v.name, device.name, developed.width, developed.height, Date().timeIntervalSince(started)))
        started = Date()
        let proxy = developed.proxy(longEdge: v.longEdge).oriented(raw.mosaic.flip)
        print(String(format: "%@: its proxy, %d × %d, %.2f s", v.name, proxy.width, proxy.height, Date().timeIntervalSince(started)))
        let dp = PictureDifference(proxy, try v.picture(v.proxy, beside: url), matrix: matrix)
        print("raw file on the GPU, \(v.name), proxy \(proxy.width) × \(proxy.height): \(dp)")
        #expect(dp.max < 0.5, "\(v.name), proxy: \(dp)")
        let d = PictureDifference(developed.picture(), try v.picture(v.full, beside: url), matrix: matrix)
        print("raw file on the GPU, \(v.name), full size \(developed.width) × \(developed.height): \(d)")
        for line in d.far { print("  more than ΔE 0.5 apart: \(line)") }
        #expect(d.p99 < 0.05 && d.mean < 0.001 && d.above * 1_000_000 <= d.count && d.alpha == 0, "\(v.name), full size: \(d)")
    }
}
#endif
