// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

import Foundation
import Testing
@testable import Still
@testable import Stitch

private let deg = Double.pi / 180

// What the merge's loop over its pixels reads (plain numbers, held for the loop: `Frame.eyes`, `Photometric.curves`)
// says what the frames and the fit themselves say.

@Test func theLoopsViewOfAFrameSaysWhatTheFrameSays() {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    var rgb = [UInt16](repeating: 0, count: 320 * 240 * 3)
    for i in rgb.indices { rgb[i] = UInt16((i * 2654435761) % 60000) }
    let picture = Picture(width: 320, height: 240, rgb: rgb)
    var plain = Frame(name: "a", lens: "main", picture: picture, rotation: .camera(yaw: 0.3, pitch: 0.1, roll: 0.05), camera: k)
    plain.priority = 1
    // The second with all a frame can have: a lens that bends, a warp, a place the camera stood.
    var full = Frame(name: "b", lens: "main", picture: picture, rotation: .camera(yaw: 0.1, pitch: -0.05, roll: -0.02), camera: k)
    full.distortion = Distortion(k1: -0.08, k2: 0.01)
    var dx = [Float](repeating: 0, count: 64), dy = dx
    for i in 0..<64 { dx[i] = Float(i % 8) * 0.4 - 1; dy[i] = Float(i / 8) * -0.3 + 0.5 }
    full.warp = Warp(width: 320, height: 240, dx: dx, dy: dy)
    full.stand = Stand((0.03, -0.02, 0.01), surface: Surface(round: 0.6, x: 0.8, y: 0.05, z: -0.1))
    // A third warped as well, on a finer grid (as a frame moved to meet its neighbours has, `Meet`): each view reads
    // its own warp, whatever its size.
    var third = full
    var (fx, fy) = ([Float](repeating: 0, count: 29 * 29), [Float](repeating: 0, count: 29 * 29))
    for i in 0..<(29 * 29) { fx[i] = Float(i % 29) * -0.11 + 1.2; fy[i] = Float((i / 29) % 7) * 0.25 - 0.6 }
    third.warp = Warp(width: 320, height: 240, dx: fx, dy: fy)
    third.stand = nil
    let frames = [plain, full, third]
    Frame.eyes(frames) { eyes in
        #expect(eyes.count == 3)
        #expect(eyes[0].priority == 1 && eyes[1].priority == frames[1].priority)
        var seen = 0
        for i in frames.indices {
            for y in stride(from: 5.0, to: 240, by: 23.5) {
                for x in stride(from: 5.0, to: 320, by: 31.25) {
                    // Directions this frame sees, and (from the next one) some it does not.
                    for d in [frames[i].direction(x, y), frames[(i + 1) % 3].direction(x * 3 - 320, y)] {
                        let (a, b) = (frames[i].project(d), eyes[i].project(d))
                        #expect((a == nil) == (b == nil), "frame \(i) at (\(x), \(y))")
                        guard let a, let b else { continue }
                        #expect(a.0 == b.0 && a.1 == b.1, "frame \(i): \(a) and \(b)")
                        seen += 1
                        let (p, q) = (frames[i].picture.sampleCubic(a.0, a.1), eyes[i].pixels.sampleCubic(b.0, b.1))
                        #expect((p == nil) == (q == nil))
                        if let p, let q { #expect(p == q) }
                    }
                }
            }
        }
        #expect(seen > 300, "\(seen) places compared")
    }
    // Where the frame's own direction comes back to (the warp and the stand undone), as before.
    for (x, y) in [(40.0, 30.0), (160, 120), (290, 200)] {
        guard let p = full.project(full.direction(x, y)) else { Issue.record("(\(x), \(y)) is seen nowhere"); continue }
        #expect(abs(p.0 - x) < 0.02 && abs(p.1 - y) < 0.02, "(\(x), \(y)) came back \(p)")
    }
}

@Test func theLoopsViewOfTheExposuresSaysWhatTheFitSays() {
    let k = Intrinsics(fieldOfView: 60, width: 320, height: 240)
    let picture = Picture(width: 320, height: 240, rgb: [UInt16](repeating: 100, count: 320 * 240 * 3))
    let frames = ["main", "wide", "main"].enumerated().map { i, lens in
        Frame(name: "\(i)", lens: lens, picture: picture, rotation: .camera(yaw: Double(i) * 0.2, pitch: 0), camera: k)
    }
    var fit = Photometric(gains: [0.1, -0.25, 0.03], falloff: ["main": (-0.3, 0.05), "wide": (-0.6, 0.2)])
    fit.reach = ["main": 0.7]
    // Gains and fall-off alone; then a colour a frame; then three tone grids a frame too.
    for step in 0..<3 {
        if step == 1 { fit.colour = [[0.02, -0.01, 0.05], [-0.2, 0, 0.31], [0, 0, 0]] }
        if step == 2 {
            let nodes = Photometric.toneGrid * Photometric.toneGrid
            fit.tone = (0..<3).map { f in (0..<3 * nodes).map { Float(sin(Double($0 * (f + 2)) * 0.7)) * 0.05 } }
        }
        let (curves, tones) = fit.curves(frames)
        tones.withUnsafeBufferPointer { tones in
            for i in frames.indices {
                for (x, y) in [(0.0, 0.0), (17.3, 200.8), (160, 120), (319, 239), (250.5, 3.25)] {
                    let (a, b) = (fit.factors(i, frames[i], x: x, y: y), curves[i].factors(x: x, y: y, tones: tones))
                    for (p, q) in [(a.0, b.0), (a.1, b.1), (a.2, b.2)] {
                        #expect(abs(p - q) <= 2e-6 * abs(p), "frame \(i) at (\(x), \(y)), step \(step): \(a) and \(b)")
                    }
                    // The luminance's is among the three: all of them, where the frame has no colour of its own.
                    let l = fit.factor(i, frames[i], x: x, y: y)
                    #expect(l >= min(a.0, a.1, a.2) * (1 - 1e-6) && l <= max(a.0, a.1, a.2) * (1 + 1e-6), "\(l) of \(a)")
                    if step == 0 { #expect(a.0 == l && a.1 == l && a.2 == l) }
                }
            }
        }
    }
}
