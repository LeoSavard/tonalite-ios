// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Focus peaking's measure (FocusMeasure.swift): plain Swift, so these run on Linux too. The server's own tests
// (tonality-editor, crates/engine/src/focus.rs), translated, then the phone's: the mask's bytes, the subject's
// weight, and a pooled size that isn't a whole fraction of the source's.

@testable import Develop
import Testing

@Suite("Focus measure")
struct FocusMeasureTests {
    static func flat(_ w: Int, _ h: Int, _ v: Float) -> [Float] { [Float](repeating: v, count: w * h * 3) }

    /// A hard step (its contrast in one pixel) against a ramp of the same contrast spread over the whole width: the
    /// sharp one has to win.
    @Test("A sharp edge outscores a blurred edge of the same contrast")
    func sharpOutscoresBlurred() {
        let (n, h) = (40, 8)
        var sharp = Self.flat(n, h, 0), blurred = Self.flat(n, h, 0)
        for y in 0..<h {
            for x in 0..<n {
                let s: Float = x >= n / 2 ? 1 : 0
                let b = min(max(Float(x) / Float(n), 0), 1)
                for c in 0..<3 {
                    sharp[3 * (y * n + x) + c] = s
                    blurred[3 * (y * n + x) + c] = b
                }
            }
        }
        let sharpPeak = FocusMeasure.energy(rgb: sharp, width: n, height: h).max()!
        let blurredPeak = FocusMeasure.energy(rgb: blurred, width: n, height: h).max()!
        #expect(sharpPeak > blurredPeak, "sharp \(sharpPeak) should beat blurred \(blurredPeak)")
        #expect(sharpPeak > 0.5, "a hard step should score high: \(sharpPeak)")
    }

    @Test("A flat field scores zero")
    func flatScoresZero() {
        #expect(FocusMeasure.energy(rgb: Self.flat(16, 16, 0.4), width: 16, height: 16).allSatisfy { $0 == 0 })
    }

    /// Caught live on the web: a smooth, noisy sky lit up almost entirely under peaking. A bare adjacent-pixel
    /// Laplacian over the local deviation scores per-pixel noise at a constant ratio whatever its amplitude, which
    /// sat above the threshold everywhere. The blur before the Laplacian is the fix; this pins it.
    @Test("Uncorrelated per-pixel noise scores low")
    func noiseScoresLow() {
        let n = 64
        var img = Self.flat(n, n, 0)
        var state: UInt32 = 12345
        for i in 0..<(n * n) {
            state = state &* 1_664_525 &+ 1_013_904_223
            let v = Float((state >> 16) & 0xff) / 255 * 0.1 + 0.4
            for c in 0..<3 { img[3 * i + c] = v }
        }
        let energy = FocusMeasure.energy(rgb: img, width: n, height: n)
        let mean = energy.reduce(0, +) / Float(energy.count)
        #expect(mean < 0.3, "pure per-pixel noise should score well below the peaking threshold: mean=\(mean)")
    }

    @Test("Max pooling keeps a single sharp pixel a uniform downsample would average away")
    func poolingKeepsOnePixel() {
        var mono = [Float](repeating: 0, count: 64)
        mono[3 * 8 + 3] = 1
        let pooled = FocusMeasure.maxPooled(mono, width: 8, height: 8, longEdge: 2)
        #expect((pooled.width, pooled.height) == (2, 2))
        #expect(pooled.values.contains(1), "\(pooled.values)")
    }

    @Test("Max pooling never upscales")
    func poolingNeverUpscales() {
        let pooled = FocusMeasure.maxPooled([Float](repeating: 0, count: 16), width: 4, height: 4, longEdge: 64)
        #expect((pooled.width, pooled.height) == (4, 4))
    }

    /// 10 source pixels to 4: each pooled pixel covers 2.5, so its span is every pixel that overlaps it, and a value
    /// on a shared pixel shows in both neighbours.
    @Test("A pooled pixel takes every source pixel that overlaps it")
    func spansOverlap() {
        #expect(FocusMeasure.spans(source: 10, pooled: 4) == [0..<3, 2..<5, 5..<8, 7..<10])
        #expect(FocusMeasure.spans(source: 8, pooled: 4) == [0..<2, 2..<4, 4..<6, 6..<8])
        var row = [Float](repeating: 0, count: 10)
        row[2] = 0.7
        #expect(FocusMeasure.maxPooled(row, width: 10, height: 1, toWidth: 4, toHeight: 1) == [0.7, 0.7, 0, 0])
    }

    @Test("The mask is the measure in bytes, and the subject's mask weighs it")
    func maskAndSubject() {
        let focus = FocusMeasure.mask([0, 0.5, 1, 0.75, 2, -1, 0.2, 0.498], width: 4, height: 2)
        #expect(focus.values == [0, 128, 255, 191, 255, 0, 51, 127])
        // The subject on the right half, at half the focus mask's size: read at its nearest pixel.
        let subject = ModelMask(width: 2, height: 1, values: [0, 255])
        #expect(FocusMeasure.weighByMask(focus, subject: subject).values == [0, 0, 255, 191, 0, 0, 51, 127])
        let half = ModelMask(width: 1, height: 1, values: [128])
        #expect(FocusMeasure.weighByMask(focus, subject: half).values == [0, 64, 128, 96, 128, 0, 26, 64])
    }
}
