// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The storyline in whole frames (Cut/Project.swift: `frames(of:)`, `shown`, `starts`, `duration`, `locate`, `split`):
// the web's test (tonality-editor web/scripts/cut.test.mjs, "the storyline is laid in whole frames"), on the same
// timelines with the same answers, which are the server's export's (`Timeline::frames_of`).

import Foundation
@testable import Cut
import Testing

private func timeline(fps: Int, cuts: [Double]) throws -> Project {
    let items = cuts.enumerated().map { #"{"id": "i\#($0)", "key": "k", "in_s": 0, "out_s": \#($1)}"# }.joined(separator: ",")
    let json = #"{"id": "t", "name": "n", "width": 1920, "height": 1080, "fps_num": \#(fps), "fps_den": 1, "items": [\#(items)]}"#
    return try JSONDecoder().decode(Project.self, from: Data(json.utf8))
}

@Test func theStorylineIsLaidInWholeFramesAsAnExportHasIt() throws {
    // A hundred cuts of ten frames of 23.976 footage (10 × 1001/24000 s) on a 24 fps timeline: each is ten frames
    // there, where its seconds added up would run a whole frame late by the hundredth.
    let cut = 10.0 * 1001 / 24000
    let t = try timeline(fps: 24, cuts: Array(repeating: cut, count: 100))
    #expect(t.frames(of: t.items[0]) == 10 && t.shown(t.items[0]) == 10.0 / 24)
    let at = t.starts
    #expect(abs(at[99] - 990.0 / 24) < 1e-9 && 99 * cut - at[99] > 0.04)
    #expect(abs(t.duration - 1000.0 / 24) < 1e-9 && t.length == t.duration)
    // The playhead on a cut is in the clip that starts there, at its first moment.
    let on = t.locate(at[50])
    #expect(on?.index == 50 && on?.offset == 0 && t.locate(at[50] - 0.001)?.index == 49)
    // A sound separated there is laid on the frame its clip starts on.
    var apart = t
    apart.separateSound(50)
    #expect(abs(apart.sounds[0].atS - 500.0 / 24) < 1e-9)
    // A cut shorter than a frame still takes one, as in an export.
    let short = try timeline(fps: 24, cuts: [0.001, 1])
    #expect(short.starts == [0, 1.0 / 24])
}

@Test func aClipCutInTwoKeepsItsFramesAndNothingAfterItMoves() throws {
    // A length that ends half way through a frame (813.55 s at 30: frame 24406 and a half) takes the frame before,
    // cut or not; the cut is on the whole frame nearest the playhead.
    let tie = try timeline(fps: 30, cuts: [813.55, 1])
    #expect(tie.frames(of: tie.items[0]) == 24406)
    for at in [80.63333333333333, 0.05, 400.0166, 813.5] {
        var halves = tie
        let cut = halves.split(at: at)
        #expect(cut && halves.items.count == 3)
        #expect(halves.duration == tie.duration && halves.starts[2] == tie.starts[1], "cut at \(at)")
        #expect((halves.starts[1] * 30).rounded() == (at * 30).rounded())
    }
    var near = tie
    let refused = near.split(at: 0.01)
    #expect(!refused && near == tie)
}
