// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The merge's contract (docs/PEER.md, "The rule"; docs/PANORAMA.md, "The same merge on the server"): three made-up
// panoramas merged, and what the merge decided of each kept in `contract/phone/panorama-merge.json`. Tonalité's server
// merges a panorama's package by the same method written again (tonality-editor, crates/merge/src/stitch); its own
// test draws the same pictures, merges them and is held to the same file. A change to what the merge computes fails
// here: if meant, `Merge.method` takes a new number, the file is written again and docs/PEER.md says so.

import Foundation
import Testing
@testable import Still
@testable import Stitch

/// The contract's world: a wall painted with noise, one unit ahead of the middle camera (the world's x = 1), seen by
/// pinhole cameras that turn and step about. Every number comes from additions, multiplications, divisions and square
/// roots alone, which every machine rounds alike (no sine, no exponential): the server's test draws the same pictures
/// to the bit (tonality-editor, crates/merge/src/stitch/contract.rs: a change here is a change there).
enum ContractWorld {
    /// A number from 0 to 1 for a point of a lattice.
    static func hash(_ i: Int, _ j: Int, _ seed: UInt64) -> Double {
        var z = (UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15) ^ (UInt64(bitPattern: Int64(j)) &* 0xC2B2_AE3D_27D4_EB4F)
            ^ (seed &* 0x1656_67B1_9E37_79F9)
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / 9_007_199_254_740_992
    }

    /// The lattice's numbers, blended smoothly between its points.
    static func smooth(_ x: Double, _ y: Double, _ seed: UInt64) -> Double {
        let i = x.rounded(.down), j = y.rounded(.down)
        let fx = x - i, fy = y - j
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let a = hash(Int(i), Int(j), seed), b = hash(Int(i) + 1, Int(j), seed)
        let c = hash(Int(i), Int(j) + 1, seed), d = hash(Int(i) + 1, Int(j) + 1, seed)
        let top = a + (b - a) * sx, bottom = c + (d - c) * sx
        return top + (bottom - top) * sy
    }

    /// Each cell of the lattice one number: hard edges and corners.
    static func block(_ x: Double, _ y: Double, _ seed: UInt64) -> Double {
        hash(Int(x.rounded(.down)), Int(y.rounded(.down)), seed)
    }

    /// The wall's linear colour at (u, v), in units of its distance: large soft shapes, blocks of two sizes, fine
    /// texture, and a hue that drifts.
    static func colour(_ u: Double, _ v: Double) -> (Double, Double, Double) {
        let soft = smooth(u * 3, v * 3, 1)
        let blocks = block(u * 14, v * 14, 2)
        let small = block(u * 45, v * 45, 3)
        let fine = smooth(u * 90, v * 90, 4)
        let light = 0.08 + 0.30 * soft + 0.22 * blocks + 0.10 * small + 0.08 * fine
        let hue = smooth(u * 5, v * 5, 5)
        return (light * (0.7 + 0.6 * hue), light, light * (1.3 - 0.6 * hue))
    }

    /// World → camera for a camera turned left by the angle whose sine is `yaw` and up by the one whose sine is
    /// `pitch` (`Rotation.camera`, with square roots for its cosines).
    static func rotation(yaw s: Double, pitch sp: Double) -> Rotation {
        let c = (1 - s * s).squareRoot(), cp = (1 - sp * sp).squareRoot()
        return Rotation([s, -c, 0, sp * c, sp * s, -cp, cp * c, cp * s, sp])
    }

    /// A camera's picture of the wall, as a merge keeps a developed frame: `rotation` world → camera, the camera
    /// standing at `position`, `gain` its exposure, `tint` what its red, green and blue are each multiplied by besides
    /// (the light's colour when it was taken), `vignette` how much darker its corners are. Each pixel the mean
    /// of four points across it. `bump`: its middle drawn that many pixels to the side (and half as many up), less
    /// and less towards its edges, as something near the camera sits against what is behind it: what no turn, lens
    /// or place of the camera explains, and a frame's warp takes up. `clipped`: nothing over 1, the sensor's white.
    static func picture(width: Int, height: Int, focal: Double, rotation: Rotation, position p: (Double, Double, Double),
                        gain: Double, tint: (Double, Double, Double) = (1, 1, 1), vignette: Double, bump: Double = 0,
                        clipped: Bool = false) -> Picture {
        var rgb = [UInt16](repeating: 0, count: width * height * 3)
        let r = rotation.m
        let cx = Double(width) / 2, cy = Double(height) / 2
        let half2 = Double(width * width + height * height) / 4
        // From 1 at the middle (t = ½) to nothing six tenths of the way to an edge.
        func hill(_ t: Double) -> Double {
            let q = 1 - (2 * t - 1) * (2 * t - 1) / 0.36
            return q > 0 ? q * q : 0
        }
        for y in 0..<height {
            for x in 0..<width {
                var sum = (0.0, 0.0, 0.0)
                let b = bump * hill((Double(x) + 0.5) / Double(width)) * hill((Double(y) + 0.5) / Double(height))
                for sy in 0..<2 {
                    for sx in 0..<2 {
                        let px = (Double(x) + 0.25 + 0.5 * Double(sx) + b - cx) / focal
                        let py = (Double(y) + 0.25 + 0.5 * Double(sy) - 0.5 * b - cy) / focal
                        // The ray in the world, and where it meets the wall.
                        let d = (r[0] * px + r[3] * py + r[6], r[1] * px + r[4] * py + r[7], r[2] * px + r[5] * py + r[8])
                        let t = (1 - p.0) / d.0
                        let c = colour(-(p.1 + t * d.1), -(p.2 + t * d.2))
                        sum = (sum.0 + c.0, sum.1 + c.1, sum.2 + c.2)
                    }
                }
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let k = gain * (1 - vignette * (dx * dx + dy * dy) / half2) / 4
                let i = (y * width + x) * 3
                let most: Float = clipped ? 1 : .infinity
                rgb[i] = Picture.code(min(most, Float(sum.0 * k * tint.0)))
                rgb[i + 1] = Picture.code(min(most, Float(sum.1 * k * tint.1)))
                rgb[i + 2] = Picture.code(min(most, Float(sum.2 * k * tint.2)))
            }
        }
        return Picture(width: width, height: height, rgb: rgb)
    }

    /// One frame of a case: where the phone's motion said it looked (the sines of its yaw and pitch), how far from
    /// there it truly looked, where the camera stood, and its exposure.
    struct Shot {
        var yaw: Double
        var pitch: Double
        var off: (yaw: Double, pitch: Double) = (0, 0)
        var position: (Double, Double, Double) = (0, 0, 0)
        var gain = 1.0
        var tint = (1.0, 1.0, 1.0)
        var bump = 0.0
        /// The light its exposure is said to have given it against the first's (seconds × ISO); 1, one exposure.
        var light = 1.0
        /// The stops its file states, at which the editor opens it (`Frame.opens`).
        var opens = Merge.editorExposure
    }

    struct Scene {
        var name: String
        /// The focal length the frames say, and the lens's own.
        var said: Double
        var focal: Double
        var vignette: Double
        var shots: [Shot]
        /// Its pictures end at the sensor's white, 1.
        var clipped = false
    }

    static let width = 384, height = 288

    /// Four frames, two over two, of a camera that only turned: each a little off where the motion said, the lens a
    /// hundredth longer than the frames say, each frame its own exposure, the corners darker; the third taken when
    /// the light was half as bright, redder and less blue.
    static let turned = Scene(name: "turned", said: 520, focal: 525.2, vignette: 0.25, shots: [
        Shot(yaw: 0.15, pitch: 0.11, off: (0.002, -0.001), gain: 1),
        Shot(yaw: -0.15, pitch: 0.11, off: (-0.003, 0.002), gain: 1.08),
        Shot(yaw: 0.15, pitch: -0.11, off: (0.001, 0.003), gain: 0.5, tint: (1.125, 1, 0.75)),
        Shot(yaw: -0.15, pitch: -0.11, off: (-0.002, -0.002), gain: 1.03),
    ])

    /// Five frames in a row of a camera that stepped towards the wall and along it as it turned: a turn alone
    /// leaves them apart. The second's middle is three pixels from where the others have it.
    static let moved = Scene(name: "moved", said: 520, focal: 520, vignette: 0.2, shots: (0..<5).map { k in
        let step = Double(k - 2)
        return Shot(yaw: -0.12 * step, pitch: 0.01 * step, position: (0.03 * step, 0.02 * step, 0), bump: k == 1 ? 3 : 0)
    })

    /// Four frames in a row, each given its own exposure and saying it, near enough: four times the first's light, twice
    /// and half, and opened by itself as its own file states. What is brightest in the second is lost there, and whole in the frames beside it where they see it.
    static let exposed = Scene(name: "exposed", said: 520, focal: 520, vignette: 0.2, shots: [
        Shot(yaw: 0.3, pitch: 0, off: (0.001, -0.002), gain: 0.4, opens: 1.9),
        Shot(yaw: 0.1, pitch: 0.01, off: (-0.002, 0.001), gain: 1.65, light: 4, opens: 0.4),
        Shot(yaw: -0.1, pitch: -0.01, off: (0.002, 0.001), gain: 0.78, light: 2, opens: 1.1),
        Shot(yaw: -0.3, pitch: 0, off: (-0.001, 0.002), gain: 0.2, light: 0.5, opens: 2.7),
    ], clipped: true)

    /// The scene's frames as a panorama's come in: looking where the motion said, and lost light as `Merge.develop` has
    /// it.
    static func frames(_ scene: Scene) -> [Frame] {
        scene.shots.enumerated().map { k, s in
            let picture = picture(width: width, height: height, focal: scene.focal,
                                  rotation: rotation(yaw: s.yaw + s.off.yaw, pitch: s.pitch + s.off.pitch),
                                  position: s.position, gain: s.gain, tint: s.tint, vignette: scene.vignette, bump: s.bump,
                                  clipped: scene.clipped)
            picture.whiten(by: Float(s.light))
            var frame = Frame(name: String(format: "%03d-main.dng", k + 1), lens: "main", picture: picture,
                              rotation: rotation(yaw: s.yaw, pitch: s.pitch),
                              camera: Intrinsics(focal: scene.said, cx: Double(width) / 2, cy: Double(height) / 2))
            frame.exposure = Steady.log(s.light)
            frame.opens = s.opens
            return frame
        }
    }
}

/// `contract/phone/panorama-merge.json`.
struct MergeContract: Codable {
    /// Frames that look somewhere, no pictures in them, and what each projection would make of them: which one the
    /// panorama takes by itself, and where each one's picture ends.
    struct View: Codable {
        struct Picture: Codable {
            var projection: Projection
            /// The share of what the frames saw that is beyond its edges.
            var leaves: Double
            var origin: [Double]
            var width: Int
            var height: Int
        }
        var name: String
        /// Each frame's size and focal length, pixels.
        var width: Int
        var height: Int
        var focal: Double
        /// Where each frame looks: yaw, pitch and roll, degrees.
        var frames: [[Double]]
        var own: Projection
        var pictures: [Picture]
    }

    struct Case: Codable {
        var name: String
        var notes: [String]
        /// What the merge decided, as a `merge.json` has it, but for its seams' runs and, in the file, its frames'
        /// warps.
        var solution: Merge.Solution
        /// The seams' runs (`Merge.Solution.Cut.runs`) in one line, a space between two numbers: a number a line,
        /// they would be most of this file.
        var seams: String?
        /// In the file, each frame's warp (`Merge.Solution.Placed.warp`) in one line, a space between two numbers,
        /// and nothing for a frame that has none: a frame moved to meet its neighbours has 1 682 numbers (`Meet`).
        var warps: [String?]?

        /// As the file has it: the frames' warps taken out of `solution` into `warps`.
        func packed() -> Case {
            var out = self
            out.warps = solution.frames.map { $0.warp.map { $0.map { "\($0)" }.joined(separator: " ") } }
            for i in out.solution.frames.indices { out.solution.frames[i].warp = nil }
            return out
        }

        /// As a merge has it: the frames' warps put back into `solution`. Nil if they are not numbers.
        func unpacked() -> Case? {
            var out = self
            guard let warps else { return out }
            guard warps.count == solution.frames.count else { return nil }
            for (i, line) in warps.enumerated() {
                guard let line else { continue }
                let numbers = line.split(separator: " ").map { Float($0) }
                guard !numbers.contains(where: { $0 == nil }) else { return nil }
                out.solution.frames[i].warp = numbers.compactMap { $0 }
            }
            out.warps = nil
            return out
        }
        /// The merged picture at `probes` places across and down (red, green, blue each, 1 the file's white).
        var probes: [[Float]]
        /// Where the picture is whole (`Stitcher.Result.whole`, the crop its file starts with): x0, y0, x1, y1 in
        /// its pixels; left out where that is all of it.
        var whole: [Int]?
    }

    var method: String
    var cases: [Case]
    var views: [View]

    /// The places read: eight across, six down, each the middle of its part of the picture.
    static func places(width: Int, height: Int) -> [(Int, Int)] {
        (0..<6).flatMap { j in (0..<8).map { i in ((2 * i + 1) * width / 16, (2 * j + 1) * height / 12) } }
    }

    /// What differs between two merges of one case, beyond what a machine's own rounding of a sine or a logarithm
    /// leaves (a Mac's and a Linux machine's differ in the last digit); empty, they are the same merge.
    static func differences(_ a: Case, _ b: Case) -> [String] {
        var out: [String] = []
        func near(_ what: String, _ x: [Double], _ y: [Double], _ within: Double, relative: Bool = false) {
            guard x.count == y.count else { out.append("\(what): \(x.count) numbers, \(y.count)"); return }
            for (k, (p, q)) in zip(x, y).enumerated() where !(abs(p - q) <= within * (relative ? max(abs(p), abs(q)) : 1)) {
                out.append("\(what)[\(k)]: \(p), \(q)")
                return
            }
        }
        func same<T: Equatable>(_ what: String, _ x: T, _ y: T) { if x != y { out.append("\(what): \(x), \(y)") } }
        let (s, t) = (a.solution, b.solution)
        same("method", s.method, t.method)
        same("root", s.root, t.root)
        same("frames", s.frames.map(\.name), t.frames.map(\.name))
        guard out.isEmpty else { return out }
        for (f, g) in zip(s.frames, t.frames) {
            near("\(f.name) rotation", f.rotation, g.rotation, 1e-7)
            near("\(f.name) focal", [f.focal], [g.focal], 1e-6, relative: true)
            near("\(f.name) middle", [f.cx, f.cy], [g.cx, g.cy], 1e-6)
            near("\(f.name) lens", [f.k1, f.k2], [g.k1, g.k2], 1e-6)
            same("\(f.name) stands", f.stand == nil, g.stand == nil)
            near("\(f.name) stand", f.stand ?? [], g.stand ?? [], 1e-6)
            same("\(f.name) warped", f.warp == nil, g.warp == nil)
            near("\(f.name) warp", (f.warp ?? []).map(Double.init), (g.warp ?? []).map(Double.init), 1e-3)
            near("\(f.name) gain", [f.gain], [g.gain], 1e-6)
            same("\(f.name) coloured", f.colour == nil, g.colour == nil)
            near("\(f.name) colour", f.colour ?? [], g.colour ?? [], 1e-6)
            near("\(f.name) tone", (f.tone ?? []).map(Double.init), (g.tone ?? []).map(Double.init), 1e-5)
        }
        same("surface", s.surface == nil, t.surface == nil)
        near("surface", s.surface ?? [], t.surface ?? [], 1e-6)
        same("lenses", s.falloff.keys.sorted(), t.falloff.keys.sorted())
        for (lens, v) in s.falloff { near("\(lens) fall-off", v, t.falloff[lens] ?? [], 1e-6) }
        same("projection", s.projection, t.projection)
        near("middle", s.middle, t.middle, 1e-7)
        near("plan's focal", [s.planFocal], [t.planFocal], 1e-6, relative: true)
        near("origin", s.origin, t.origin, 1e-3)
        same("size", [s.width, s.height], [t.width, t.height])
        same("seams", s.seams.map { [$0.cell, $0.width, $0.height] }, t.seams.map { [$0.cell, $0.width, $0.height] })
        // A cell or two may fall to the other frame where the two cost the same to the last digit.
        for (k, (p, q)) in zip(s.seams?.cells ?? [], t.seams?.cells ?? []).enumerated() where abs(p - q) > 2 + max(p, q) / 500 {
            out.append("seams: frame \(k) has \(p) cells, \(q)")
        }
        near("baseline exposure", [Double(s.baselineExposure)], [Double(t.baselineExposure)], 1e-5)
        near("headroom", [Double(s.headroom)], [Double(t.headroom)], 1e-5, relative: true)
        // The seams themselves, cell for cell, are for whoever draws from them (the server's test does): here a
        // cell may have gone to the other frame.
        same("seams written", a.seams == nil, b.seams == nil)
        // A pixel at the very edge of a frame may be seen on one machine and not on another.
        same("whole said", a.whole == nil, b.whole == nil)
        near("whole", (a.whole ?? []).map(Double.init), (b.whole ?? []).map(Double.init), 2)
        same("probes", a.probes.count, b.probes.count)
        // Half floats: a value on the edge of two of them is a part in a thousand apart.
        for (k, (p, q)) in zip(a.probes, b.probes).enumerated() {
            for c in 0..<min(p.count, q.count) where abs(p[c] - q[c]) > 2e-5 + 2.5e-3 * max(p[c], q[c]) {
                out.append("probe \(k): \(p), \(q)")
                break
            }
        }
        return out
    }
}

private let contract = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("contract/phone/panorama-merge.json")

private func merged(_ scene: ContractWorld.Scene) throws -> MergeContract.Case {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("contract-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let frames = ContractWorld.frames(scene)
    let developed = Merge.Developed(frames: frames, url: dir.appendingPathComponent("merged.dng"), taken: "2026-12-22T10:00:00Z",
                                    notes: ["panorama of \(frames.count) frames, main, exposure held"], mapped: false)
    let outcome = try Merge.panorama(developed)
    var solution = try #require(outcome.solution)
    let runs = solution.seams?.runs
    solution.seams?.runs = nil
    let probes = try MergeContract.places(width: outcome.result.width, height: outcome.result.height)
        .map { try LinearDNGWriter.pixel(outcome.url, x: $0.0, y: $0.1) }
    return MergeContract.Case(name: scene.name, notes: outcome.notes, solution: solution,
                              seams: runs.map { $0.map(String.init).joined(separator: " ") }, probes: probes,
                              whole: outcome.result.whole.map { [$0.x0, $0.y0, $0.x1, $0.y1] })
}

/// The contract's views, each frame 80° by 64°: what a panorama takes by itself on either side of each rule, and
/// pictures whose ends an outline's points do not say (all the way round, with a pole in it, cut).
private func views() -> [MergeContract.View] {
    let (width, height, focal) = (400, 298, 238.0)
    func rows(_ yaws: [Double], _ pitches: [Double]) -> [[Double]] { pitches.flatMap { p in yaws.map { [$0, p, 0] } } }
    let round = (0..<8).map { Double($0) * 45 - 170 }
    let looks: [(String, [[Double]])] = [
        ("narrow", rows([12, -8], [3])),
        ("cut", rows([48, 0, -48], [28, -20])),
        ("wide", rows([74, 37, 0, -37, -74], [2])),
        ("tall", rows([75, 25, -25, -75], [55, 0, -55])),
        ("round", rows(round, [4])),
        ("all", rows(round, [45, 0, -45]) + [[0, 90, 0], [0, -90, 0]]),
        ("up", rows([80, 0, -80], [5, 50]) + [[0, 88, 0]]),
        ("down", [[20, -88, 0], [20, -60, 0]]),
    ]
    return looks.map { name, looks in
        let frames = looks.enumerated().map { i, l in
            Frame(outline: "\(i)", lens: "main", width: width, height: height,
                  rotation: .camera(yaw: l[0] * .pi / 180, pitch: l[1] * .pi / 180, roll: l[2] * .pi / 180),
                  camera: Intrinsics(focal: focal, cx: Double(width) / 2, cy: Double(height) / 2))
        }
        let pictures = Projection.allCases.map { p in
            let plan = Merge.panoramaPlan(frames, as: p, focal: focal, maxPixels: .max)
            return MergeContract.View.Picture(projection: p, leaves: Merge.leftOut(frames, of: plan), origin: [plan.origin.x, plan.origin.y],
                                              width: plan.width, height: plan.height)
        }
        return .init(name: name, width: width, height: height, focal: focal, frames: looks, own: Merge.own(frames), pictures: pictures)
    }
}

@Test func theMergeIsTheOneInTheContract() throws {
    let now = MergeContract(method: Merge.method, cases: try [ContractWorld.turned, ContractWorld.moved, ContractWorld.exposed].map(merged),
                            views: views())
    for v in now.views {
        print("\(v.name): \(v.own.rawValue); " + v.pictures.map { "\($0.projection.rawValue) \($0.width) × \($0.height), leaves \($0.leaves)" }.joined(separator: "; "))
    }
    #expect(now.views.map(\.own) == [.flat, .flat, .cylinder, .sphere, .cylinder, .sphere, .sphere, .flat])
    for c in now.cases { print(c.name + ": " + c.notes.joined(separator: "\n  ")) }
    // The cases are what they are for: the first has its lens found (a hundredth longer than its frames say), every
    // frame's exposure levelled on the middle one's, and the frame taken in another light brought to the others in
    // brightness and colour; the second is placed by where the camera stood, and has frames warped.
    let (turned, moved) = (now.cases[0].solution, now.cases[1].solution)
    #expect(abs(turned.frames[0].focal / 520 - 1.01) < 0.004 && turned.surface == nil, "\(turned.frames[0].focal)")
    #expect(turned.seams != nil && !turned.falloff.isEmpty)
    // The gains: the frames' exposures against the middle of them (1 and 1.03: their mean in logs), within a twentieth.
    let level = (log(1.0) + log(1.03)) / 2
    for (f, gain) in zip(turned.frames, [1, 1.08, 0.5, 1.03]) {
        #expect(abs(f.gain + (f.colour?[1] ?? 0) - (log(gain) - level)) < 0.05, "\(f.name): gain \(f.gain), colour \(f.colour ?? [])")
    }
    // The third frame's colour: its red an eighth over its green, its blue a quarter under; the others' none.
    let third = try #require(turned.frames[2].colour)
    #expect(abs(third[0] - third[1] - log(1.125)) < 0.03 && abs(third[2] - third[1] - log(0.75)) < 0.03, "\(third)")
    for k in [0, 1, 3] {
        let c = try #require(turned.frames[k].colour)
        #expect(abs(c[0] - c[1]) < 0.03 && abs(c[2] - c[1]) < 0.03, "frame \(k): \(c)")
    }
    #expect(moved.frames.contains { $0.warp != nil }, "no frame of the second case was warped")
    // The third's frames, each exposed on its own, are brought to the first's brightness, and not to the middle one's:
    // each frame's gain is the light it had over the first's.
    let exposed = now.cases[2].solution
    let spread = zip(exposed.frames, [0.4, 1.65, 0.78, 0.2]).map { $0.gain + ($0.colour?[1] ?? 0) - log($1 / 0.4) }
    #expect((spread.max() ?? 0) - (spread.min() ?? 0) < 0.06, "\(spread)")
    #expect(abs(spread[0]) < 0.06, "\(spread)")
    // Each opens as bright as its own exposure and what its file states make it: 1.9, 2.4, 2.1 and 1.7 stops over the first's
    // values, the middle of them 2.
    #expect(abs(exposed.baselineExposure - Steady.log2(exposed.headroom) - 2) < 1e-5, "opens at \(exposed.baselineExposure)")
    // All have their frames made to meet along the seams, and say so; the second's are moved by it, on the finer grid.
    for c in now.cases { #expect(c.notes.contains { $0.hasPrefix("frames met at the seams") }, "\(c.name): \(c.notes)") }
    #expect(moved.frames.contains { $0.warp?.count == 2 * 29 * 29 }, "no frame of the second case was moved to meet its neighbours")
    #expect(moved.surface != nil && moved.frames.contains { $0.stand != nil })
    if ProcessInfo.processInfo.environment["TONALITE_CONTRACT_WRITE"] == "1" {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try (encoder.encode(MergeContract(method: now.method, cases: now.cases.map { $0.packed() }, views: now.views)) + Data("\n".utf8)).write(to: contract)
        return
    }
    var kept = try JSONDecoder().decode(MergeContract.self, from: Data(contentsOf: contract))
    kept.cases = try kept.cases.map { try #require($0.unpacked(), "the contract's warps are not numbers") }
    #expect(kept.method == now.method, """
        the merge's method is \(now.method) and the contract's \(kept.method): run this test with \
        TONALITE_CONTRACT_WRITE=1, commit contract/phone/panorama-merge.json and add a line to docs/PEER.md
        """)
    #expect(kept.cases.map(\.name) == now.cases.map(\.name))
    #expect(kept.views.map(\.name) == now.views.map(\.name))
    for (a, b) in zip(kept.views, now.views) {
        #expect(a.own == b.own && a.frames == b.frames, "\(a.name)")
        for (p, q) in zip(a.pictures, b.pictures) {
            #expect((p.projection, p.width, p.height) == (q.projection, q.width, q.height), "\(a.name)")
            #expect(abs(p.leaves - q.leaves) < 3e-4 && abs(p.origin[0] - q.origin[0]) < 1e-3 && abs(p.origin[1] - q.origin[1]) < 1e-3, "\(a.name)")
        }
    }
    for (a, b) in zip(kept.cases, now.cases) {
        let differences = MergeContract.differences(a, b)
        #expect(differences.isEmpty, """
            what the merge decides of "\(a.name)" changed (the contract's, then this merge's): \(differences.joined(separator: "; ")). \
            If meant, give Merge.method a new number, run this test with TONALITE_CONTRACT_WRITE=1, commit \
            contract/phone/panorama-merge.json and add a line to docs/PEER.md: the server's merge follows
            """)
    }
}

@Test func aMergeDrawnAsDecidedIsTheSameFile() throws {
    // What a merge decided is written beside its picture and travels with the package (`Merge.Decided`): from it and
    // the same frames, the picture is drawn again without anything searched or fitted, and is the same file to the
    // byte. The second case has all there is to carry: where the camera stood, a surface, warps (the finer ones of
    // frames made to meet along the seams among them), tones and seams.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("decided-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let frames = ContractWorld.frames(ContractWorld.moved)
    func developed(_ name: String) -> Merge.Developed {
        Merge.Developed(frames: frames, url: dir.appendingPathComponent(name), taken: "2026-12-22T10:00:00Z",
                        notes: ["panorama of \(frames.count) frames, main, exposure held"], mapped: false)
    }
    let first = try Merge.panorama(developed("first.dng"))
    let solution = try #require(first.solution)
    #expect(solution.seams?.runs != nil && solution.headroom > 0)
    #expect(solution.frames.contains { $0.warp?.count == 2 * 29 * 29 })
    // Through the file, as it travels.
    let file = dir.appendingPathComponent(Merge.decidedName)
    try Merge.Decided(notes: first.notes, solution: solution).write(to: file)
    let decided = try #require(Merge.Decided.read(dir))
    #expect(decided.solution == solution && decided.notes == first.notes && decided.method == Merge.method)
    let again = try Merge.panorama(developed("again.dng"), as: decided)
    #expect(again.notes == first.notes)
    #expect(again.solution == solution)
    #expect(try Data(contentsOf: again.url) == Data(contentsOf: first.url), "drawn as decided, the picture is another")
    // Another method's decisions, or other frames', are refused and not drawn wrongly.
    var other = decided
    other.solution.method = "another merge 7"
    #expect(throws: (any Error).self) { try Merge.panorama(developed("other.dng"), as: other) }
    var fewer = decided
    fewer.solution.frames.removeLast()
    #expect(throws: (any Error).self) { try Merge.panorama(developed("fewer.dng"), as: fewer) }
    var cut = decided
    cut.solution.seams?.runs = nil
    #expect(throws: (any Error).self) { try Merge.panorama(developed("cut.dng"), as: cut) }
}

@Test func ofFramesThatOverlapThePlacedOnesAlikeTheFirstIsPlacedFirst() throws {
    // Nothing of a merge may hang on the order a set or a dictionary gives its members in, which changes from one
    // run of the program to the next. Two frames far from the others see nothing of those placed so far, alike: the
    // one placed first stays where it was said to look and the other is turned to it, and which was which once
    // changed from run to run. It is the first of them.
    func frame(_ k: Int, yaw: Double, off: Double) -> Frame {
        Frame(name: "\(k)", lens: "main",
              picture: ContractWorld.picture(width: 192, height: 144, focal: 260, rotation: ContractWorld.rotation(yaw: yaw + off, pitch: 0),
                                             position: (0, 0, 0), gain: 1, vignette: 0),
              rotation: ContractWorld.rotation(yaw: yaw, pitch: 0), camera: Intrinsics(focal: 260, cx: 96, cy: 72))
    }
    var frames = [frame(0, yaw: 0.02, off: 0), frame(1, yaw: -0.02, off: 0), frame(2, yaw: 0.78, off: 0), frame(3, yaw: 0.82, off: 0.004)]
    let report = Align.refine(&frames, range: Merge.panoramaRange)
    #expect(report.root == 0)
    #expect(report.turned[2] == 0, "the third frame was turned \(report.turned[2])° to the fourth")
    #expect(report.turned[3] > 0.1 && report.turned[3] < 0.4, "the fourth frame was turned \(report.turned[3])°")
}
