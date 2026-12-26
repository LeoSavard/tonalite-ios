// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The develop kernel's uniforms as the phone fills them (`DevelopPack`) against the server's own bytes (dev/reference's
// `pack` case, `params::pack_with` on each edit; docs/TESTING.md, "Against the server's own code"). Each edit is the
// server's JSON, read as the phone reads a server's edit (`ServerEdit` → `EditRecipe` → `DevelopParameters`), then
// packed and compared byte for byte: every field the same bits, but the camera matrix and the photosites' rows under
// Primaries, which the phone's Primaries port rounds a few ulps of a Float at 1 apart (`primariesTolerance`). Plain
// Swift: runs on Linux too.

import ColorScience
@testable import Develop
import DevelopUniforms
import Foundation
import Server
import Testing

@Suite("The develop kernel's uniforms against the server's pack")
struct PackReferenceTests {
    struct File: Decodable {
        let server: ReferenceVectors.Header.Server
        let display: String
        let camera: CameraColor
        let profile: CameraProfile
        /// The black-and-white stock's id (the synthetic one, `StockFixture.synthetic`) and the colour stock's (the
        /// slide case's synthetic model at `slideSide`).
        let stock: String
        let slide: String
        let slideSide: Int
        let edits: [Edit]

        struct Edit: Decodable {
            let name: String
            let source: String
            let edit: ServerEdit
            let params: String
            let masks: String
            let maskCount: UInt32
            let monoLut: Bool
            let slideExposure: Bool
            let profilePass: Bool
            /// The channels' pass over the finished picture (`ChannelParams`), where the server packs one: not a
            /// kernel of the phone's, so its bytes are only read for whether they are there.
            let channels: String?
        }
    }

    /// The slide case's synthetic model and profile, the colour stock the pack edits name.
    struct SlideFile: Decodable {
        let model: SlideModel
        let profile: String
    }

    static let files = ReferenceVectors.files(case: "pack")

    /// Every field is exact — the tone's points from the sliders the recipe holds (`blackEv` → Blacks → black), the
    /// light's contrast from the slider, a layer's tone map and gains, the camera's multipliers and matrices through
    /// the phone's own matrix routines, the photosites' channel rows, the processes' colours, all come out the same
    /// bits — but under Primaries, where the phone's `Primaries.matrix` (`Develop/Colour.swift`, the JMh port) and the
    /// server's `jmh::primaries_matrix` round their way to the same matrix a few ulps of a Float apart: `cam_to_work`
    /// (up to 5 ulps seen on its entries near 1; an entry near 0.001 is the same distance off in 77 of its own, finer
    /// ulps) and `sites`, made over that matrix. That is the Primaries port's agreement (`PrimariesTests`), not the
    /// pack's; allowed here within `primariesTolerance`, an absolute difference of eight ulps of a Float at 1. And
    /// `sites` is `cam_to_work`'s f64 turned over itself (the server's steps, `DevelopPack.siteUniform`): that matrix's
    /// last digits are the phone's camera port's own (the same Float in every lane), so a lane of the rows rounds to
    /// the neighbouring Float now and then (one lane, one ulp, seen); allowed within an ulp of the lane.
    static let primariesTolerance: Float = 8 * Float.ulpOfOne
    static let underPrimaries: Set<String> = ["cam_to_work", "sites"]

    @Test("The vectors kept in the repository are found")
    func found() {
        #expect(Self.files.contains { $0.lastPathComponent == "pack-edits.json" })
    }

    @Test("Every edit's uniforms are the server's, byte for byte (the camera matrix and the photosites' rows under Primaries within a few ulps of 1)")
    func bytes() throws {
        for url in Self.files {
            let f = try ReferenceVectors.read(File.self, url)
            #expect(f.display == "display-p3")
            #expect(f.edits.count >= 15)
            let slide = try Self.slide(f)
            let stock = try StockFile.parse(StockFixture.synthetic).model()
            #expect(stock?.id == f.stock)
            var offRoute: [String] = []
            for e in f.edits {
                let r = e.edit.recipe
                let isRAW = e.source == "raw"
                let source = r.cameraProfile == EditRecipe.fileProfile ? CameraProfileSource(camera: f.camera, profile: f.profile) : nil
                let p = DevelopParameters(
                    r, asShot: f.camera.asShot, headroom: 1, isRAW: isRAW, stock: stock, camera: source,
                    slide: slide.id == f.slide ? slide : nil)
                // What the server packed beside the bytes, so a wrong turn is named before the bytes are.
                #expect(p.mono == e.monoLut, "\(e.name): black and white")
                #expect((p.slide != nil) == e.slideExposure, "\(e.name): the colour stock")
                #expect((p.profile != nil) == e.profilePass, "\(e.name): the profile pass")
                #expect((p.finish != nil) == (e.channels != nil), "\(e.name): the channels' pass")
                let camera = DevelopPack.Camera(color: f.camera, profile: f.profile, white: r.whiteBalance?.chromaticity)
                let (params, masks) = DevelopPack.fill(p, recipe: r, display: .displayP3, camera: camera)
                #expect(masks.count == e.maskCount, "\(e.name): \(masks.count) layers counted, the server \(e.maskCount)")
                let want = try Self.hex(e.params), wantMasks = try Self.hex(e.masks)
                #expect(want.count == DevelopParams.byteSize && wantMasks.count == MaskParams.byteSize)
                var fields = Self.compare(params.bytes, want, DevelopParams.layout, base: 0, prefix: "")
                fields += Self.compare(masks.bytes, wantMasks, MaskParams.layout.filter { $0.name != "layers" }, base: 0, prefix: "")
                for i in 0..<8 {
                    fields += Self.compare(masks.bytes, wantMasks, MaskLayer.layout, base: 32 + i * MaskLayer.byteSize, prefix: "layers.")
                }
                for (field, ulps, apart) in fields {
                    let primaries = Self.underPrimaries.contains(field) && r.primaries != nil && apart <= Self.primariesTolerance
                    let allowed = primaries || (field == "sites" && ulps <= 1)
                    #expect(allowed, "\(e.name): \(field) differs by \(ulps) ulp, \(apart) apart")
                    if allowed { offRoute.append("\(e.name): \(field) \(ulps) ulp, \(apart) apart") }
                }
            }
            // For the record of what is held exactly and what within a few ulps (docs/TESTING.md).
            print("pack vectors \(url.lastPathComponent), server \(f.server.commit.prefix(7)): \(f.edits.count) edits; off the server's bits: \(offRoute.isEmpty ? "nothing" : offRoute.joined(separator: "; "))")
        }
    }

    @Test("The edits cover what the plan asks: tone, light, colour, the mixer, film, black and white, masks, a developed file")
    func coverage() throws {
        for url in Self.files {
            let f = try ReferenceVectors.read(File.self, url)
            let names = Set(f.edits.map(\.name))
            #expect(names.count == f.edits.count)
            let recipes = f.edits.map(\.edit.recipe)
            #expect(recipes.contains { $0.contrast != 0 && $0.highlights != 0 && $0.curve != CurvePoint.identity })
            #expect(recipes.contains { $0.whiteBalance != nil && $0.saturation != 0 && $0.primaries != nil })
            #expect(recipes.contains { !$0.mixer.isZero && $0.mixerScene } && recipes.contains { !$0.mixer.isZero && !$0.mixerScene })
            #expect(recipes.contains { $0.film != nil && $0.grain?.layered == true })
            #expect(recipes.contains { $0.film?.stock == f.slide })
            #expect(recipes.contains { $0.monochrome?.stock == f.stock && $0.monochrome?.process == "cyanotype" })
            #expect(recipes.contains { $0.monochrome?.process == "tintype" })
            #expect(recipes.contains { $0.negative != nil && $0.presence != nil })
            #expect(recipes.contains { $0.process == 2 })
            #expect(recipes.contains { $0.masks.count >= 6 })
            #expect(recipes.contains { $0.cameraProfile == EditRecipe.fileProfile })
            #expect(f.edits.contains { $0.source == "developed" && !$0.edit.recipe.masks.isEmpty })
            // The channels' tool (S-68): on the photosites alone and under Primaries, on the picture with a background,
            // and asked of a developed file, which has no photosites left.
            #expect(recipes.contains { $0.channels?.stage == .photosites && $0.channels?.isIdentity == false && $0.primaries == nil })
            #expect(recipes.contains { $0.channels?.stage == .photosites && $0.primaries != nil })
            #expect(recipes.contains { $0.channels?.stage == .picture && $0.channels?.fill == true && $0.channels?.background != Backdrop() })
            #expect(f.edits.contains { $0.source == "developed" && $0.edit.recipe.channels?.stage == .photosites })
        }
    }

    /// The colour stock as the phone builds it from the slide case's kept vectors (`SlideStock`).
    static func slide(_ f: File) throws -> SlideStock {
        let url = try #require(ReferenceVectors.files(case: "slide").first { $0.lastPathComponent == "slide-synthetic.json" })
        let s = try ReferenceVectors.read(SlideFile.self, url)
        #expect(s.model.id == f.slide && s.model.side == f.slideSide)
        let bytes = try #require(Data(base64Encoded: s.profile))
        let profile = try #require(SlideProfile(bytes: bytes))
        return try #require(SlideStock(model: s.model, profile: profile))
    }

    static func hex(_ s: String) throws -> [UInt8] {
        let chars = Array(s.utf8)
        try #require(chars.count % 2 == 0)
        return try stride(from: 0, to: chars.count, by: 2).map { i in
            try #require(UInt8(String(decoding: chars[i..<i + 2], as: UTF8.self), radix: 16))
        }
    }

    /// The fields of `layout` (from `base`) where `got` differs from `want`: each with how far apart, in ulps of a
    /// Float lane (0 for bytes that are not a Float's: the mask count) and as the largest absolute difference.
    static func compare(
        _ got: [UInt8], _ want: [UInt8], _ layout: [(name: String, offset: Int, size: Int)], base: Int, prefix: String
    ) -> [(String, Int, Float)] {
        var out: [(String, Int, Float)] = []
        for f in layout {
            let range = (base + f.offset)..<(base + f.offset + f.size)
            if got[range] == want[range] { continue }
            var worst = 0
            var apart: Float = 0
            for at in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                let a = got[at..<at + 4].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
                let b = want[at..<at + 4].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
                worst = max(worst, ulps(a, b))
                apart = max(apart, abs(a - b))
            }
            out.append((prefix + f.name, worst, apart))
        }
        return out
    }

    /// How many representable Floats apart, both finite; `Int.max` across a sign change or for a NaN; 1 for a +0
    /// against a −0 (equal, not the same bits).
    static func ulps(_ a: Float, _ b: Float) -> Int {
        guard a.isFinite, b.isFinite else { return a.bitPattern == b.bitPattern ? 0 : Int.max }
        if a == b { return a.bitPattern == b.bitPattern ? 0 : 1 }
        if (a < 0) != (b < 0) { return Int.max }
        return abs(Int(a.bitPattern) - Int(b.bitPattern))
    }
}
