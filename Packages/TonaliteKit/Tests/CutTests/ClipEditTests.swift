// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Cut
import Develop
import Foundation
import Testing

@Test func aClipsEditKeepsItsLevelAndGradeAndLeavesTheUntouchedOut() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ClipEditStore(folder: dir)
    var loud = ClipEdit()
    loud.volumeDB = -6
    var graded = ClipEdit()
    graded.grade = EditRecipe()
    graded.gradeFrom = "shared:abc"
    try store.save(["Takes/a/developed.mov": loud, "Videos/b.mov": graded, "Videos/c.mov": ClipEdit()])
    let back = store.load()
    #expect(back.count == 2)
    #expect(back["Takes/a/developed.mov"]?.volumeDB == -6)
    #expect(abs((back["Takes/a/developed.mov"]?.volume ?? 0) - 0.501) < 0.001)
    #expect(back["Videos/b.mov"]?.gradeFrom == "shared:abc")
    var muted = loud
    muted.muted = true
    #expect(muted.volume == 0)
    // An older file, or the server's, with fields missing: their defaults.
    let bare = try JSONDecoder().decode(ClipEdit.self, from: Data("{}".utf8))
    #expect(bare.isEmpty)
}

@Test func steadyingFollowsASmoothPathAndUndoesTheShake() {
    // Five seconds at 30 fps: a slow pan right (0.002 of the frame a frame) and a shake of ±0.01 every other frame.
    let n = 150
    let times = (0..<n).map { Double($0) / 30 }
    let shake = (0..<n).map { $0 % 2 == 0 ? 0.01 : -0.01 }
    var motion: [(Double, Double)] = [(0, 0)]
    for k in 1..<n { motion.append((0.002 + shake[k] - shake[k - 1], shake[k] - shake[k - 1])) }
    let s = Steadying.from(times: times, motion: motion)
    // Where each frame's picture ends up: its path plus its shift. Steadied, it moves as the pan, not the shake.
    var px = 0.0, py = 0.0
    var jumps: [Double] = []
    var previous: (Double, Double)?
    for k in 0..<n {
        if k > 0 { px += motion[k].0; py += motion[k].1 }
        let at = (px + Double(s.dx[k]), py + Double(s.dy[k]))
        if let p = previous, k > 10, k < n - 10 { jumps.append(abs(at.1 - p.1) + abs(at.0 - p.0 - 0.002)) }
        previous = at
    }
    let worst = jumps.max() ?? 1
    #expect(worst < 0.002, "a steadied frame still jumps \(worst)")
    #expect(s.zoom > 1 && s.zoom <= 1 + 2 * Steadying.margin)
    // Between two analysed frames, in proportion.
    let mid = s.shift(at: (times[20] + times[21]) / 2)
    #expect(abs(mid.0 - (s.dx[20] + s.dx[21]) / 2) < 1e-6)
    #expect(s.shift(at: -1).0 == s.dx[0] && s.shift(at: 99).1 == s.dy[n - 1])
}
