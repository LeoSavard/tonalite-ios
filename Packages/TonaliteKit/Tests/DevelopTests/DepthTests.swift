// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens blur and haze by distance, the plain-Swift reference: Tonalité's own cases (tonality-editor,
// crates/color/src/depth.rs and crates/engine/src/depth.rs `tests`), at sizes plain Swift gets through quickly.

import Develop
import Foundation
import Testing

/// A map `w` × `h`: the left half near (nearness 1), the right half far (0).
private func halves(_ w: Int, _ h: Int) -> DepthMap {
    DepthMap(width: w, height: h, nearness: (0..<(w * h)).map { $0 % w < w / 2 ? 1 : 0 })
}

@Test func theRecipeKeepsLensBlurAndHazeAndOldRecipesHaveNeither() throws {
    var r = EditRecipe()
    #expect(r.lensBlur == nil && r.haze == 0 && !DepthParams.wanted(r))
    r.lensBlur = LensBlur(amount: 40, focus: 80, range: 20)
    r.haze = -30
    let back = try EditRecipe.decoded(try r.encoded())
    #expect(back == r && DepthParams.wanted(back))
    // A recipe stored before depth existed, and a lens blur with fields left out: the web's defaults.
    let old = try EditRecipe.decoded(Data(#"{"process":2,"exposure":0.5}"#.utf8))
    #expect(old.lensBlur == nil && old.haze == 0)
    let partial = try EditRecipe.decoded(Data(#"{"process":2,"lensBlur":{"amount":25}}"#.utf8))
    #expect(partial.lensBlur == LensBlur(amount: 25, focus: 100, range: 10))
    #expect(LensBlur() == LensBlur(amount: 50, focus: 100, range: 10))
}

/// Nothing to do is no pass; the blur is sized by the frame's long edge and gathered at a scale that keeps its disc
/// within 16 texels; haze is signed (the web's `packs_from_the_edit`).
@Test func theParametersComeFromTheEdit() throws {
    let air = SIMD3(0.5, 0.6, 0.7)
    #expect(DepthParams(EditRecipe(), airlight: air, frame: SIMD2(6000, 4000)) == nil)
    var off = EditRecipe()
    off.lensBlur = LensBlur(amount: 0)
    #expect(DepthParams(off, airlight: air, frame: SIMD2(6000, 4000)) == nil, "a blur of 0 is none")
    var edit = EditRecipe()
    edit.lensBlur = LensBlur(amount: 100, focus: 80, range: 20)
    edit.haze = -50
    let p = try #require(DepthParams(edit, airlight: air, frame: SIMD2(6000, 4000), offset: SIMD2(10, 20)))
    #expect(p.radius == 150 && p.focus == 0.8 && p.band == 0.1 && p.blurs)
    #expect(p.scale == 10, "150 px gathered at a tenth: 15 texels")
    #expect(p.haze == -1.5 && p.airlight == air)
    #expect(p.offset == SIMD2(10, 20) && p.frame == SIMD2(6000, 4000))
    #expect(p.reach == 170)
    #expect(p.at(SIMD2(1, 2)).offset == SIMD2(1, 2))
    let proxy = try #require(DepthParams(edit, airlight: air, frame: SIMD2(1500, 1000)))
    #expect(proxy.radius == 37.5 && proxy.scale == 3, "the same blur on a proxy, in its pixels")
    var hazy = EditRecipe()
    hazy.haze = 30
    let h = try #require(DepthParams(hazy, airlight: air, frame: SIMD2(100, 100)))
    #expect(!h.blurs && h.reach == 0)
}

/// A refined map is the frame, capped on its long edge; the taps are a texel of the map's own apart, and a frame no
/// bigger than the map has nothing to repair unless a lens correction moved the picture under it.
@Test func theRefinementIsSizedByTheFrameAndSpacedByTheMapsOwnTexel() {
    #expect(DepthRefine.refinedSize(SIMD2(1600, 1000)) == SIMD2(1600, 1000))
    #expect(DepthRefine.refinedSize(SIMD2(6000, 4000)) == SIMD2(2048, 1365))
    #expect(DepthRefine.refinedSize(SIMD2(4000, 6000)) == SIMD2(1365, 2048))
    #expect(abs(DepthRefine.spacing(SIMD2(6000, 4000), mapWidth: 518, mapHeight: 518) - 6000.0 / 518) < 1e-9)
    #expect(DepthRefine.spacing(SIMD2(400, 518), mapWidth: 518, mapHeight: 518) == 1, "the long edge decides")
    #expect(DepthRefine.size(frame: SIMD2(8064, 6048), mapWidth: 768, mapHeight: 576, moved: false) == SIMD2(2048, 1536))
    #expect(DepthRefine.size(frame: SIMD2(400, 300), mapWidth: 768, mapHeight: 576, moved: false) == nil)
    #expect(DepthRefine.size(frame: SIMD2(400, 300), mapWidth: 768, mapHeight: 576, moved: true) == SIMD2(768, 576))
}

/// The web's `haze_moves_the_far_half_to_the_airlight_and_leaves_the_near_one`.
@Test func hazeMovesTheFarHalfToTheAirlightAndLeavesTheNearOne() throws {
    let (w, h) = (64, 16)
    let src = [Float](repeating: 0.2, count: w * h * 3)
    let depth = halves(w, h)
    var edit = EditRecipe()
    edit.haze = 100
    let added = try #require(DepthParams(edit, airlight: SIMD3(1, 0.5, 0), frame: SIMD2(w, h)))
    var out = DepthEffects.apply(rgb: src, width: w, height: h, depth: depth, added)
    let near = out[8 * w + 4], far = out[8 * w + 60]
    #expect(abs(near.x - 0.2) < 1e-6 && abs(near.z - 0.2) < 1e-6)
    let t = exp(-3.0)
    for (c, a) in [(0, 1.0), (1, 0.5), (2, 0.0)] { #expect(abs(far[c] - (0.2 * t + a * (1 - t))) < 1e-6) }
    edit.haze = -100
    let removed = try #require(DepthParams(edit, airlight: SIMD3(repeating: 0.1), frame: SIMD2(w, h)))
    out = DepthEffects.apply(rgb: src, width: w, height: h, depth: depth, removed)
    #expect(abs(out[8 * w + 60].x - (0.2 - 0.1 * 0.8) / 0.2) < 1e-6, "removing haze, the transmittance floored at 0.2")
    #expect(abs(out[8 * w + 4].x - 0.2) < 1e-6)
    // Never below black.
    let dark = DepthEffects.apply(rgb: [Float](repeating: 0.01, count: w * h * 3), width: w, height: h, depth: depth, removed)
    #expect(dark[8 * w + 60] == .zero)
}

/// The web's `the_blur_spreads_far_points_into_discs_and_keeps_the_focus_sharp`, at a quarter of its size: the
/// same 20-pixel disc gathered at half size, through a frame said to be 800 across.
@Test func theBlurSpreadsFarPointsIntoDiscsAndKeepsTheFocusSharp() throws {
    let (w, h) = (200, 100)
    var src = [Float](repeating: 0, count: w * h * 3)
    for y in 0..<h { for x in 0..<(w / 2) { for c in 0..<3 { src[3 * (y * w + x) + c] = 1 } } }
    for c in 0..<3 { src[3 * (50 * w + 150) + c] = 400 }
    var edit = EditRecipe()
    edit.lensBlur = LensBlur(amount: 100, focus: 100, range: 0)
    // The picture is the middle of a frame 800 wide whose map is near on the left of the picture's middle.
    let frame = SIMD2(800, 400), offset = SIMD2(300.0, 150.0)
    let depth = DepthMap(width: 800, height: 1, nearness: (0..<800).map { $0 < 400 ? 1 : 0 })
    let p = try #require(DepthParams(edit, airlight: .zero, frame: frame, offset: offset))
    #expect(p.radius == 20 && p.scale == 2)
    let out = DepthEffects.apply(rgb: src, width: w, height: h, depth: depth, p)
    func at(_ x: Int, _ y: Int) -> Double { out[y * w + x].x }
    #expect(at(30, 30) == 1, "in focus, untouched")
    #expect(at(99, 50) == 1, "in focus right up to the edge")
    #expect(at(150, 50) < 20, "the point is spread out: \(at(150, 50))")
    #expect(at(160, 50) > 0.05 && at(150, 40) > 0.05, "into a disc: \(at(160, 50)) \(at(150, 40))")
    #expect(at(190, 50) < 0.01, "and no farther than its radius: \(at(190, 50))")
    var light = 0.0
    for y in 10..<90 { for x in 110..<190 { light += at(x, y) } }
    #expect(abs(light - 400) < 400 * 0.25, "about the light it had: \(light)")
    #expect(at(112, 80) < 0.05, "the sharp bright half doesn't bleed into the blurred far side: \(at(112, 80))")
}

/// The web's `refinement_puts_the_depth_edge_where_the_photo_has_one`: a frame ten times the map's own edge.
@Test func refinementPutsTheDepthEdgeWhereThePhotoHasOne() {
    let (w, h) = (500, 40)
    let texel = 10.0, edge = Double(w / 2)
    var photo = [Float](repeating: 0, count: w * h * 3)
    for y in 0..<h {
        for x in 0..<w {
            let v: Float = Double(x) >= edge ? 0.8 + ((x + y) % 2 == 0 ? 0.02 : -0.02) : 0.1
            for c in 0..<3 { photo[3 * (y * w + x) + c] = v }
        }
    }
    // The map as stretching leaves it: the step smeared over two of its texels. Kept at the frame's size, and said
    // to be 50 across by the spacing its taps take, as the web's test stretches its map before refining.
    let coarse = DepthMap(width: w, height: h, nearness: (0..<(w * h)).map { i in
        Float(1 - min(max((Double(i % w) - edge) / (2 * texel) + 0.5, 0), 1))
    })
    #expect(DepthRefine.spacing(SIMD2(w, h), mapWidth: 50, mapHeight: 4) == texel)
    let refined = refineStretched(coarse, photo: photo, width: w, height: h, texels: 50)
    func n(_ x: Int) -> Double { Double(refined.nearness[20 * w + x]) }
    func before(_ x: Int) -> Double { Double(coarse.nearness[20 * w + x]) }
    let inside = Int(edge) - 5, outside = Int(edge) + 5
    #expect(before(inside) < 0.8)
    #expect(1 - n(inside) < (1 - before(inside)) / 2, "near, at the photo's edge: \(n(inside)) (was \(before(inside)))")
    #expect(n(outside) < before(outside) / 2, "far, right after it: \(n(outside)) (was \(before(outside)))")
    let stepWas = before(Int(edge) - 1) - before(Int(edge) + 1), stepNow = n(Int(edge) - 1) - n(Int(edge) + 1)
    #expect(stepNow > 4 * stepWas && stepNow > 0.5, "the step moved to the photo's edge: \(stepNow), against \(stepWas)")
    #expect(n(50) > 0.95 && n(w - 50) < 0.05, "interiors keep their depth")
    let far = (w - 110..<w - 60).map(n)
    #expect(far.max()! - far.min()! < 0.02, "fine texture is not depth")
}

/// `DepthRefine.refine` with the taps `texels` of the map along the long edge apart, for a map already stretched
/// to the frame: a map `texels` across read through a linear filter is what the stretched one holds.
private func refineStretched(_ stretched: DepthMap, photo: [Float], width: Int, height: Int, texels: Int) -> DepthMap {
    // Sample the stretched map down to its own texels, then refine: the refinement reads it back through the same
    // linear filter.
    let (mw, mh) = (texels, max(height * texels / width, 1))
    var own = [Float](repeating: 0, count: mw * mh)
    for y in 0..<mh { for x in 0..<mw { own[y * mw + x] = Float(stretched.sample((Double(x) + 0.5) / Double(mw), (Double(y) + 0.5) / Double(mh))) } }
    return DepthRefine.refine(
        DepthMap(width: mw, height: mh, nearness: own), photo: photo, photoWidth: width, photoHeight: height, width: width, height: height)
}

/// With taps under a pixel apart the map is copied; through a lens correction it is read where the lens reads the
/// picture.
@Test func aMapAtTheFramesSizeIsCopiedAndALensMovesIt() {
    let map = DepthMap(width: 64, height: 48, nearness: (0..<(64 * 48)).map { Float($0 % 64) / 63 })
    let photo = [Float](repeating: 0.3, count: 32 * 24 * 3)
    let copy = DepthRefine.refine(map, photo: photo, photoWidth: 32, photoHeight: 24, width: 32, height: 24)
    #expect(abs(Double(copy.nearness[12 * 32 + 10]) - map.sample(10.5 / 32, 12.5 / 24)) < 1e-6)
    let profile = LensProfile(id: "t", label: "t", center: SIMD2(0.5, 0.5), distortion: LensCurve([SIMD2(0, 1), SIMD2(1, 0.9)]))
    let lens = LensModel.Params(LensModel.effective(profile, Lens(), aspect: 4.0 / 3), center: profile.center, frame: SIMD2(640, 480))
    let moved = DepthRefine.refine(
        map, photo: photo, photoWidth: 32, photoHeight: 24, width: 32, height: 24, lens: lens, lensFrame: SIMD2(640, 480))
    let from = lens.sources(SIMD2(610, 250)).green
    #expect(abs(Double(moved.nearness[12 * 32 + 30]) - map.sample(from.x / 640, from.y / 480)) < 1e-6)
    #expect(abs(from.x - 610) > 2, "the correction moves this pixel: read from \(from.x)")
}

/// The web's `a_tile_with_its_margin_matches_the_whole`.
@Test func aTileWithItsMarginMatchesTheWhole() throws {
    let (w, h) = (320, 160)
    var src = [Float](repeating: 0, count: w * h * 3)
    for i in 0..<(w * h) {
        let v = abs(sin(Double(i % w) * 0.37)) * 2 + abs(cos(Double(i / w) * 0.21))
        src[3 * i] = Float(v); src[3 * i + 1] = Float(v * 0.5); src[3 * i + 2] = Float(v * 0.25)
    }
    let depth = DepthMap(width: w, height: h, nearness: (0..<(w * h)).map { Float($0 % w) / Float(w) })
    var edit = EditRecipe()
    edit.lensBlur = LensBlur(amount: 60, focus: 90, range: 5)
    edit.haze = 40
    let p = try #require(DepthParams(edit, airlight: SIMD3(0.3, 0.3, 0.4), frame: SIMD2(w, h)))
    let whole = DepthEffects.apply(rgb: src, width: w, height: h, depth: depth, p)
    // A tile at (128, 48), 64 × 64, cut with the margin the blur needs, rounded to the low-resolution grid.
    let k = p.scale, m = (p.reach + k - 1) / k * k
    let x0 = 128 - m, y0 = max(48 - m, 0) / k * k
    let cw = min(128 + 64 + m, w) - x0, ch = min(48 + 64 + m, h) - y0
    var cut = [Float](repeating: 0, count: cw * ch * 3)
    for y in 0..<ch { for x in 0..<cw { for c in 0..<3 { cut[3 * (y * cw + x) + c] = src[3 * ((y + y0) * w + x + x0) + c] } } }
    let tile = DepthEffects.apply(rgb: cut, width: cw, height: ch, depth: depth, p.at(SIMD2(Double(x0), Double(y0))))
    var worst = 0.0
    for y in 48..<112 { for x in 128..<192 { worst = max(worst, abs(tile[(y - y0) * cw + x - x0].x - whole[y * w + x].x)) } }
    #expect(worst < 0.01, "worst difference \(worst)")
}

/// The airlight is the photo's mean over the farthest 3 % of the map (the web's `airlight`), read at each of the
/// map's texels.
@Test func theAirlightIsTheFarthestPartsColour() {
    // A map 10 × 10: one row at the top farthest (0), the rest nearer; the photo 20 × 20, its top tenth blue.
    let map = DepthMap(width: 10, height: 10, nearness: (0..<100).map { $0 < 10 ? 0 : 0.5 + Float($0) / 400 })
    var rgb = [Float](repeating: 0.2, count: 20 * 20 * 3)
    for i in 0..<40 { rgb[3 * i] = 0.1; rgb[3 * i + 1] = 0.3; rgb[3 * i + 2] = 0.9 }
    let air = map.airlight(rgb: rgb, width: 20, height: 20)
    #expect(abs(air.x - 0.1) < 1e-6 && abs(air.y - 0.3) < 1e-6 && abs(air.z - 0.9) < 1e-6)
    #expect(map.airlightPixel(9, 0, width: 20, height: 20) == (19, 1))
}

/// Disparity and metres become nearness between the map's own farthest and nearest readings; a pixel without a
/// reading takes its neighbour's, not the farthest point's.
@Test func disparityAndMetresBecomeNearness() throws {
    // 1 m to 10 m across a row; a hole in the middle, another at the end.
    var metres: [Float] = (0..<200).map { 1 + 9 * Float($0) / 199 }
    metres[100] = .nan
    metres[199] = 0
    let map = try #require(DepthMap(width: 200, height: 1, metres: metres))
    #expect(map.nearness[0] == 1 && map.nearness[198] == 0, "the nearest is 1, the farthest 0")
    #expect(map.nearness[100] == map.nearness[99] && map.nearness[199] == map.nearness[198], "holes take their neighbour's")
    // Nearness is linear in disparity (1 / metres), not in metres: 2 m of 1…10 m is near the middle of the scale
    // (0.45 between the very ends; the scale's ends are the 1st and 99th percentiles, a little inside them).
    let two = map.nearness[22]
    #expect(abs(Double(two) - (1 / Double(metres[22]) - 0.1) / 0.9) < 0.06 && two > 0.4)
    let same = try #require(DepthMap(width: 200, height: 1, disparity: metres.map { $0 > 0 ? 1 / $0 : .nan }))
    #expect(same == map)
    #expect(DepthMap(width: 2, height: 1, disparity: [.nan, 0]) == nil, "no readings, no map")
    // A row with no reading takes the column's.
    let rows = try #require(DepthMap(width: 2, height: 2, disparity: [1, 2, .nan, .nan]))
    #expect(rows.nearness[2] == rows.nearness[0] && rows.nearness[3] == rows.nearness[1])
}

/// Your server's depth mask is the depth of a photo without its own (the owner, 2026-12-19): nearness at eight bits,
/// 255 the nearest, so a map through the mask comes back within half a step of 255.
@Test func aDepthMaskGivesBackItsMap() {
    let w = 17, h = 9
    let nearness = (0..<(w * h)).map { Float(($0 * 37) % 101) / 100 }
    let map = DepthMap(width: w, height: h, nearness: nearness)
    let back = ModelMask(depth: map).depth
    #expect(back.width == w && back.height == h)
    #expect(zip(back.nearness, nearness).allSatisfy { abs($0 - $1) <= 0.5 / 255 + 1e-6 })
    #expect(ModelMask(width: 2, height: 1, values: [0, 255]).depth.nearness == [0, 1])
}
