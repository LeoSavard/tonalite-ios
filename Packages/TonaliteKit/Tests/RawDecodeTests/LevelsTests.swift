// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The clip level's rules, as the server's own tests state them (tonality-editor, crates/color/src/levels.rs and
// crates/raw/src/lib.rs, their tests translated), and the pieces around the ingest: the phase, the crop, the
// orientation, half floats.

import Foundation
import Testing
@testable import RawDecode

@Suite struct LevelsTests {
    func ramp(top: Float, blown: Int = 3000, stuck: Int = 0) -> TopOfRange {
        var t = TopOfRange(declared: 16383, black: 512)
        for i in 0..<100_000 { t.add(512 + (Float(i) / 100_000) * (top - 512)) }
        for _ in 0..<blown { t.add(top) }
        for _ in 0..<stuck { t.add(16383) }
        return t
    }

    @Test func theIngestClipsAtTheLowestChannelThatSaturates() {
        #expect(Levels.ingestClip(whiteObserved: 1, thresholds: [0.995, 0.995, 0.995, 0.995]) == 0.98)
        #expect(Levels.ingestClip(whiteObserved: 0.3, thresholds: [0.995, 0.995, 0.995, 0.995]) == 0.985)
        let d7000 = Levels.ingestClip(whiteObserved: 1, thresholds: [0.995, 0.9629, 0.995, 0.9629])
        #expect(abs(d7000 - 0.98 * 0.9629) < 1e-6)
        #expect(Levels.ingestClip(whiteObserved: 0.9, thresholds: [0.995, 0.97, 0.995, 0.97]) == Float(0.98) * Float(0.9))
    }

    @Test func aSpikeBelowDeclaredIsTheRealSaturation() {
        let real: Float = (15000 - 512) / (16383 - 512)
        #expect(abs(ramp(top: 15000).threshold - real) < 0.03)
        // Ending is not saturating: no pile-up, no clipping.
        #expect(ramp(top: 11000, blown: 0).threshold > 0.99)
        #expect(ramp(top: 16383, blown: 0).threshold > 0.98)
        // One stuck pixel, or five, is not a spike.
        #expect(ramp(top: 15000, stuck: 1).threshold == ramp(top: 15000).threshold)
        #expect(ramp(top: 15000, stuck: 5).threshold == ramp(top: 15000).threshold)
        #expect(TopOfRange(declared: 16383, black: 512).threshold > 0.99)
        var bad = TopOfRange(declared: 100, black: 100)
        for s: Float in [50, 100, 200] { bad.add(s) }
        #expect(bad.threshold > 0.99)
    }

    @Test func levelsThatCannotNormaliseAreRefused() {
        let rggb = RawMosaic.bayerPattern([0, 1, 1, 2])
        func mosaic(white: Float, black: [Float], pattern: [UInt8] = rggb, period: Int = 2) -> RawMosaic {
            RawMosaic(width: 6, height: 4, data: [UInt16](repeating: 600, count: 24), black: black, white: white, pattern: pattern, period: period)
        }
        let ok: [Float] = [512, 512, 512, 512]
        #expect(mosaic(white: 16383, black: ok).unusable == nil)
        #expect(mosaic(white: 0, black: ok).unusable != nil)
        #expect(mosaic(white: 512, black: ok).unusable != nil)
        #expect(mosaic(white: 300, black: ok).unusable != nil)
        #expect(mosaic(white: .nan, black: ok).unusable != nil)
        #expect(mosaic(white: 16383, black: [.nan, .nan, .nan, .nan]).unusable != nil)
        // Only the colours the pattern names: a nonsense fourth level condemns a pattern that uses it, no other.
        var four = rggb
        four[7] = 3; four[21] = 3; four[35] = 3
        #expect(mosaic(white: 16383, black: [512, 512, 512, 1e9]).unusable == nil)
        #expect(mosaic(white: 16383, black: [512, 512, 512, 1e9], pattern: four, period: 6).unusable != nil)
    }

    @Test func thePhaseOfEachBayerLayout() throws {
        for (block, x, y) in [([0, 1, 1, 2], 0, 0), ([1, 0, 2, 1], 1, 0), ([1, 2, 0, 1], 0, 1), ([2, 1, 1, 0], 1, 1)] as [([UInt8], Int, Int)] {
            let p = try Ingest.phase(width: 101, height: 67, pattern: RawMosaic.bayerPattern(block), period: 2)
            #expect((p.x, p.y, p.sensor) == (x, y, 0))
            #expect((p.width, p.height) == ((101 - x) / 2 * 2, (67 - y) / 2 * 2))
        }
        #expect(throws: Ingest.Failure.self) { try Ingest.phase(width: 8, height: 8, pattern: RawMosaic.bayerPattern([0, 0, 1, 2]), period: 2) }
    }

    /// Cropping before orienting and after, through `Orientation.rect`, keep the same pixels, for all eight
    /// orientations (the server's test `a_crop_turns_with_the_image`).
    @Test func aCropTurnsWithTheImage() {
        let (w, h) = (7, 5)
        let image = LinearPicture(width: w, height: h, data: (0..<(w * h)).flatMap { [Float($0), 0, 0, 1] })
        let rect = RawMosaic.Rect(x: 1, y: 2, width: 4, height: 2)
        for flip in 0..<8 {
            let before = image.cropped(rect).oriented(flip)
            let after = image.oriented(flip).cropped(Orientation.rect(rect, in: (w, h), flip: flip))
            #expect(before == after, "flip \(flip)")
        }
    }

    @Test func halfFloatsRoundAndCutOff() {
        for v: Float in [0, 1, -1, 0.5, 1.5, 65504, 6.1035156e-5, 5.9604645e-8, 0.33325195] {
            #expect(Half.value(Half.bits(v)) == v, "\(v) is a half float")
            #expect(Half.value(Half.bits(v, .towardZero)) == v)
        }
        // Between two half floats: the nearest, or the one toward zero.
        let (low, high): (Float, Float) = (1, 1 + 1.0 / 1024)
        #expect(Half.value(Half.bits(1.0007, .nearest)) == high)
        #expect(Half.value(Half.bits(1.0007, .towardZero)) == low)
        #expect(Half.value(Half.bits(-1.0007, .towardZero)) == -low)
        #expect(Half.value(Half.bits(1.0002, .nearest)) == low)
        // A tie goes to the even one; a subnormal keeps what bits it can.
        #expect(Half.bits(1 + 1.0 / 2048) == Half.bits(1))
        #expect(Half.value(Half.bits(3e-7)) == 5 * 5.9604645e-8)
        #expect(Half.bits(1e9) == 0x7C00)
        #expect(Half.bits(1e9, .towardZero) == 0x7BFF)
    }
}
