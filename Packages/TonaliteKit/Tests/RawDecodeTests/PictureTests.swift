// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The linear picture's reductions against the server's arithmetic (tonality-editor, crates/engine/src/ingest.rs
// `downsample`; crates/engine/src/lib.rs `RgbaF32::downsampled`): the size a proxy gets.

import Foundation
import Testing
@testable import RawDecode

@Suite struct PictureTests {
    /// The server's `downsample` sizes a proxy in double precision: `scale = min(long_edge / max(w, h), 1)`, each
    /// side `max(round(side × scale), 1)`, `round` half away from zero. Written here again, step by step, from the
    /// server's text; the phone's `reducedSize` must give the same for every long edge a proxy is asked at.
    static func serversSize(_ w: Int, _ h: Int, _ longEdge: Int) -> (Int, Int) {
        let scale = Swift.min(Double(longEdge) / Double(Swift.max(w, h)), 1.0)
        func side(_ s: Int) -> Int {
            let scaled = Double(s) * scale
            // Half away from zero: the fraction .5 goes up for a positive number.
            let floor = scaled.rounded(.down)
            let rounded = scaled - floor >= 0.5 ? floor + 1 : floor
            return Swift.max(Int(rounded), 1)
        }
        return (side(w), side(h))
    }

    @Test(arguments: [(6000, 4000), (4000, 6000), (4032, 3024), (3024, 4032), (6048, 4024), (101, 67), (1, 1), (7, 3)])
    func aProxysSizeIsTheServers(size: (Int, Int)) {
        let (w, h) = size
        var checked = 0
        for longEdge in 1...4096 {
            let got = LinearPicture.reducedSize(width: w, height: h, longEdge: longEdge)
            let want = Self.serversSize(w, h, longEdge)
            #expect(got.width == want.0 && got.height == want.1, "\(w) × \(h) at a long edge of \(longEdge): \(got) for \(want)")
            #expect(got.width >= 1 && got.height >= 1 && Swift.max(got.width, got.height) <= Swift.max(longEdge, 1))
            checked += 1
        }
        #expect(checked == 4096)
        // Never enlarged.
        let same = LinearPicture.reducedSize(width: w, height: h, longEdge: Swift.max(w, h) * 2)
        #expect(same.width == w && same.height == h)
    }

    @Test func aPictureReducedHasThatSize() {
        let picture = LinearPicture(width: 101, height: 67, data: [Float](repeating: 0.5, count: 101 * 67 * 4))
        for longEdge in [1, 2, 3, 40, 50, 67, 100, 101, 200] {
            let want = LinearPicture.reducedSize(width: 101, height: 67, longEdge: longEdge)
            let got = picture.reduced(longEdge: longEdge)
            #expect(got.width == want.width && got.height == want.height, "long edge \(longEdge): \(got.width) × \(got.height) for \(want)")
        }
    }
}
