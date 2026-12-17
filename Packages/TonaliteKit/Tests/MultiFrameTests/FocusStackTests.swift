// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The focus stack whole, on made-up photos (tonality-editor's `stack`, crates/devtools/src/merge.rs, has no test
// of its own): two frames each sharp over half the view come out sharp everywhere, through the shift and the
// change of scale that focusing by hand brings.

import Foundation
import Testing
@testable import MultiFrame

/// Two frames of one scene, the first focused on its left half, the second on its right (the other half blurred),
/// the first a little larger (focus breathing), a few pixels off and a third of a stop brighter: stacked, the
/// picture is sharp everywhere, at the reference's exposure, cropped to what both saw.
@Test func twoHalfFocusedFramesComeOutSharpEverywhere() throws {
    let (w, h, fine) = (512, 384, 3)
    let (sw, sh) = (w * fine, h * fine)
    let sharp = card(sw, sh, seed: 9, count: 1500, radius: (6, 40))
    let soft = gauss(sharp, sw, sh, sigma: 2 * Float(fine))
    var (leftSharp, rightSharp) = (soft, soft)
    for y in 0..<sh {
        for x in 0..<sw {
            if x < sw / 2 { leftSharp[y * sw + x] = sharp[y * sw + x] } else { rightSharp[y * sw + x] = sharp[y * sw + x] }
        }
    }
    let view = Homography([1.008, 0, 2.6, 0, 1.008, -1.9, 0, 0, 1])
    let first = frame(of: leftSharp, fine: fine, w: w, h: h, view: view).map { $0 * 1.25 }
    let second = frame(of: rightSharp, fine: fine, w: w, h: h)
    let truth = frame(of: sharp, fine: fine, w: w, h: h)
    let photos = [Photo(name: "near", width: w, height: h, rgb: grey3(first)), Photo(name: "far", width: w, height: h, rgb: grey3(second))]
    let dir = try scratch("stack")
    defer { try? FileManager.default.removeItem(at: dir) }
    var said: [String] = []
    let start = Date()
    let stacked = try FocusStack.merge(photos, to: dir.appendingPathComponent("stacked.dng")) { what, _ in
        if said.last != what { said.append(what) }
    }
    print(String(format: "stacked in %.1f s", Date().timeIntervalSince(start)))
    print(stacked.notes.joined(separator: "\n"))
    #expect(said == ["Reading the photos", "Aligning", "Finding what is sharp", "Blending", "Writing"])
    #expect(stacked.reference == 1 && stacked.notes[0].contains("the reference far"))
    #expect(abs(stacked.scales[0] * 1.25 - 1) < 0.01, "the first frame's exposure: \(stacked.scales[0])")
    // The first frame, moved, doesn't see the reference's first columns: cropped off, in whole blocks of 8.
    #expect(stacked.width == w - 8 && stacked.height == h && stacked.crop.x == 8 && stacked.crop.y == 0, "\(stacked.width) × \(stacked.height) from \(stacked.crop)")
    #expect(stacked.fullWidth == w && stacked.fullHeight == h)
    #expect(stacked.notes.contains { $0.hasPrefix("cropped to what every photo saw") })

    let file = try readLinearDNG(dir.appendingPathComponent("stacked.dng"))
    #expect(file.w == stacked.width && file.h == stacked.height)
    let unit = pow(2, file.baselineExposure)
    // Mean error against the sharp scene, over each half, away from the edges and the join of the two halves.
    func error(_ picture: (Int, Int) -> Float, left: Bool) -> Double {
        var (e, n) = (0.0, 0)
        for y in 16..<(stacked.height - 16) {
            for x in 16..<(stacked.width - 16) {
                let (fx, fy) = (x + stacked.crop.x, y + stacked.crop.y)
                guard left ? fx < w / 2 - 24 : fx >= w / 2 + 24 else { continue }
                e += Double(abs(picture(x, y) - truth[fy * w + fx]))
                n += 1
            }
        }
        return e / Double(n)
    }
    let stack: (Int, Int) -> Float = { x, y in file.rgb[(y * file.w + x) * 3 + 1] * unit }
    let reference: (Int, Int) -> Float = { x, y in second[(y + stacked.crop.y) * w + x + stacked.crop.x] }
    let (stackLeft, stackRight) = (error(stack, left: true), error(stack, left: false))
    let (referenceLeft, referenceRight) = (error(reference, left: true), error(reference, left: false))
    print(String(format: "mean error: stack %.4f left, %.4f right; the reference alone %.4f left (blurred), %.4f right (sharp)",
                 stackLeft, stackRight, referenceLeft, referenceRight))
    // The left half came from the other frame, moved and resampled: far nearer the sharp scene than the blur.
    #expect(stackLeft < 0.35 * referenceLeft, "left: stack \(stackLeft), the reference's blur \(referenceLeft)")
    // The right half is the reference's own, as sharp as it was.
    #expect(stackRight < 0.1 * referenceLeft, "right: stack \(stackRight)")
}

/// Photos that are not one stack are refused, with why; forced, they are stacked and the notes say.
@Test func photosThatAreNotOneStackAreRefused() throws {
    let (w, h) = (480, 320)
    let a = card(w, h, seed: 13, count: 700, radius: (3, 18))
    // The same view on its left third; something else on the rest.
    let other = card(w, h, seed: 77, count: 700, radius: (3, 18))
    var b = a
    for y in 0..<h { for x in (w / 3)..<w { b[y * w + x] = other[y * w + x] } }
    let dir = try scratch("not-a-stack")
    defer { try? FileManager.default.removeItem(at: dir) }
    let photos = [Photo(name: "a", width: w, height: h, rgb: grey3(a)), Photo(name: "b", width: w, height: h, rgb: grey3(b))]
    #expect(throws: MergeFailure.notOneStack(first: "b", second: "a", reason: "the scene itself changed, not only its focus")) {
        try FocusStack.merge(photos, to: dir.appendingPathComponent("refused.dng"))
    }
    // What the app shows of it: a sentence.
    let refusal = MergeFailure.notOneStack(first: "b", second: "a", reason: "the scene itself changed, not only its focus")
    #expect((refusal as NSError).localizedDescription == "b and a don't look like one focus stack (the scene itself changed, not only its focus)")
    #expect("\(refusal)" == refusal.localizedDescription)
    let forced = try FocusStack.merge(photos, to: dir.appendingPathComponent("forced.dng"), force: true)
    #expect(forced.notes.contains { $0.contains("stacked all the same (the scene itself changed") })
    // Nothing alike at all: nothing aligns, and no stack is made, forced or not.
    let unrelated = [photos[0], Photo(name: "c", width: w, height: h, rgb: grey3(other))]
    #expect(throws: MergeFailure.self) { try FocusStack.merge(unrelated, to: dir.appendingPathComponent("unrelated.dng"), force: true) }
    #expect(throws: MergeFailure.tooFew("a focus stack needs two photos")) { try FocusStack.merge([photos[0]], to: dir.appendingPathComponent("one.dng")) }
    #expect(FocusStack.maxPixels(budget: 120_000_000) == 15_000_000)
}

/// A stack on a tripod, read smaller than its photos to keep within a budget.
@Test func aStackWithinItsBudget() throws {
    let (w, h) = (512, 384)
    let sharp = card(w, h, seed: 9, count: 900, radius: (4, 24))
    let soft = gauss(sharp, w, h, sigma: 2.5)
    let frames = (0..<3).map { i in
        (0..<(w * h)).map { k -> Float in (k % w) * 3 / w == i ? sharp[k] : soft[k] }
    }
    let photos = frames.enumerated().map { Photo(name: "\($0.offset)", width: w, height: h, rgb: grey3($0.element)) }
    let dir = try scratch("stack-budget")
    defer { try? FileManager.default.removeItem(at: dir) }
    // A budget of 393 216 pixels of six bytes holds a result of 49 152: 256 × 192 of these.
    let stacked = try FocusStack.merge(photos, to: dir.appendingPathComponent("small.dng"), budget: 393_216)
    print(stacked.notes.joined(separator: "\n"))
    #expect(stacked.fullWidth == 256 && stacked.fullHeight == 192)
    // Nothing moved; an alignment a part of a pixel out still costs a block of 8 along an edge.
    #expect(stacked.width >= 256 - 32 && stacked.height >= 192 - 32, "\(stacked.width) × \(stacked.height)")
    #expect(stacked.notes[0].contains("read at 50 % of their size"))
    #expect(stacked.reference == 1)
}
