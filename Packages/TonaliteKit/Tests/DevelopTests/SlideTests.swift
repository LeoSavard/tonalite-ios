// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Colour film stocks (Develop/Slide.swift; tonality-editor, crates/color/src/slide.rs and shaders/develop/slide.wgsl):
// the phone's per-pixel rendering held to the server's own code by ΔE2000 (docs/TESTING.md, "Against the server's own
// code"), the profile's bytes as the server writes them, and where the stage sits in the develop. Plain Swift: these
// run on Linux too.

import ColorScience
@testable import Develop
import Foundation
import Testing

struct SlideReferenceTests {
    /// A vectors file of the `slide` case (dev/reference/src/slide.rs).
    struct Vectors: Decodable {
        let name: String
        let standards: String
        /// The model as the stock's route answers it (`slide`).
        let model: SlideModel
        /// The profile as its route answers it (`SlideProfile::to_bytes`), base64.
        let profile: String
        /// Scene light, linear Rec. 2020, white-balanced, middle grey 0.18, before each edit's exposure.
        let samples: [[Double]]
        let edits: [Edit]

        struct Edit: Decodable {
            let label: String
            let light: String
            let temperature: Double
            let ev: Double
            /// Each sample's slide on the light table, seen on the display: linear Rec. 2020, the table's white at 1.
            let colours: [[Double]]
            /// The same through the server's own develop pass on the GPU (`--gpu`): the shader itself, in half
            /// precision (the pass reads and writes RGBA16F). Absent from vectors made without a GPU.
            let gpu: [[Double]]?
            /// The light the GPU's stage saw for each sample: the camera RGB as its half-precision texture held it,
            /// carried forward by the uniform's numbers. The phone renders from these for that comparison.
            let gpuScene: [[Double]]?
        }

        func stock() throws -> SlideStock {
            let bytes = try #require(Data(base64Encoded: profile))
            let p = try #require(SlideProfile(bytes: bytes), "the profile reads")
            return try #require(SlideStock(model: model, profile: p), "the model and its profile agree")
        }
    }

    static let files = ReferenceVectors.files(case: "slide")

    @Test("The vectors kept in the repository are found")
    func found() {
        for name in ["slide-synthetic.json", "slide-slow.json", "slide-fast.json"] {
            #expect(Self.files.contains { $0.lastPathComponent == name }, "\(name)")
        }
    }

    /// The owner's aim: max ΔE2000 under 0.5. Both sides read the same single-precision tables in the same way, the
    /// server's (written out from its shader) and the phone's in double precision; the phone builds its own exposure
    /// table from the model, where the server's is single precision. What is left is rounding: held a hundred times
    /// tighter than the aim, so a slip in a table's reading, the meter's constants or a spectrum shows.
    static let limit = 0.005

    @Test("Each sample under each light and exposure is the server's slide", arguments: files)
    func againstTheServer(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let stock = try v.stock()
        #expect(!v.samples.isEmpty && !v.edits.isEmpty)
        var all: (got: [RGB], want: [RGB]) = ([], [])
        for edit in v.edits {
            let spectrum = try #require(Spectral.light(edit.light, temperature: edit.temperature))
            let table = try #require(Slide.exposureTable(stock.model, light: spectrum))
            let scale = exp2(edit.ev)
            let got = v.samples.map { Slide.colour(ReferenceVectors.colour($0) * scale, exposures: table, stock: stock) }
            let want = edit.colours.map(ReferenceVectors.colour)
            let d = ReferenceVectors.Difference(got, want)
            print("slide, \(v.name), \(edit.label): \(d)")
            #expect(d.max < Self.limit, "\(v.name), \(edit.label): \(d); sample \(v.samples[d.worst])")
            all.got += got
            all.want += want
        }
        print("slide, \(v.name), every edit: \(ReferenceVectors.Difference(all.got, all.want))")
    }

    /// Against the server's shader itself, run on the GPU: the same within half precision's rounding of the output
    /// (a step of 2⁻¹¹ relative; the light it saw is given exactly). That rounding alone is worth up to about 0.065
    /// ΔE2000 on the brighter greys (2026-12-20, all four vectors: max 0.064, mean 0.009), so the limit is 0.1, a fifth
    /// of the owner's 0.5; the CPU's copy of the shader is held to 0.005 above.
    static let gpuLimit = 0.1

    @Test("Each sample is what the server's own develop pass renders on the GPU", arguments: files)
    func againstTheServersShader(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let stock = try v.stock()
        var all: (got: [RGB], want: [RGB]) = ([], [])
        for edit in v.edits {
            guard let gpu = edit.gpu, let seen = edit.gpuScene else { continue }
            let spectrum = try #require(Spectral.light(edit.light, temperature: edit.temperature))
            let table = try #require(Slide.exposureTable(stock.model, light: spectrum))
            let got = seen.map { Slide.colour(ReferenceVectors.colour($0), exposures: table, stock: stock) }
            let want = gpu.map(ReferenceVectors.colour)
            let d = ReferenceVectors.Difference(got, want)
            print("slide, \(v.name), \(edit.label), the server's GPU: \(d)")
            #expect(d.max < Self.gpuLimit, "\(v.name), \(edit.label): \(d); sample \(v.samples[d.worst])")
            all.got += got
            all.want += want
        }
        if !all.got.isEmpty {
            print("slide, \(v.name), every edit, the server's GPU: \(ReferenceVectors.Difference(all.got, all.want))")
        }
    }

    /// The vectors do exercise the stock: another light moves the slide by more than the limit, many times over.
    @Test("The light changes the slide", arguments: files)
    func theLightMatters(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let daylight = try #require(v.edits.first { $0.label == "daylight" })
        let tungsten = try #require(v.edits.first { $0.label == "tungsten" })
        let d = ReferenceVectors.Difference(
            daylight.colours.map(ReferenceVectors.colour), tungsten.colours.map(ReferenceVectors.colour))
        #expect(d.mean > 2, "\(d)")
    }

    /// The stage in the develop: a RAW whose film names the stock, every tone at its default, renders the slide
    /// itself (within the display's gamut, which the output then clips to), from the scene's light as it stands
    /// after the light stage.
    @Test("The develop renders the slide where the edit names the stock", arguments: files)
    func inTheDevelop(file: URL) throws {
        let v = try ReferenceVectors.read(Vectors.self, file)
        let stock = try v.stock()
        let edit = try #require(v.edits.first { $0.label == "daylight" })
        var r = EditRecipe()
        r.film = Film(amount: 100, stock: stock.id)
        let p = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, slide: stock)
        #expect(p.slide === stock && p.slideAmount == 1)
        #expect(p.filmAmount == 0 && p.filmSpread == 0 && p.halation == 0, "the chain is the sheet's alone")
        let got = v.samples.map { Develop.apply(ReferenceVectors.colour($0), p) }
        // The server's slide (Rec. 2020 out) through the same output: Display P3, clipped, where the develop ends.
        let want = edit.colours.map { Develop.output(ReferenceVectors.colour($0), p) }
        let d = ReferenceVectors.Difference(got, want, in: .displayP3)
        print("slide, \(v.name), through the develop: \(d)")
        #expect(d.max < Self.limit, "\(d)")
    }
}

struct SlideTests {
    static func stock(side: Int = 3) -> SlideStock {
        let model = SlideModel(
            id: "s", name: "S", sensitivity: (0..<3).map { k in
                (0..<Spectral.samples).map { i in exp(-pow((Double(i) - Double(26 - 8 * k)) / 4, 2)) }
            }, iso: 100, offsets: [1.2, 1.2, 1.2], scale: 0.2, side: side)
        // A slide that is its layers' log H, each channel darker the more its layer is exposed: enough to see where
        // the table is read.
        var response: [Float] = []
        for z in 0..<side { for y in 0..<side { for x in 0..<side {
            response += [Float(-x), Float(-y), Float(-z), 0]
        } } }
        return SlideStock(
            model: model, profile: SlideProfile(offsets: [1.2, 1.2, 1.2], scale: 0.2, side: side, response: response))!
    }

    @Test("A profile survives the trip to bytes and back; nothing else reads as one")
    func profileBytes() throws {
        let p = SlideProfile(offsets: [0.1, 0.2, 0.3], scale: 0.25, side: 2, response: (0..<32).map { Float($0) / 7 })
        #expect(p.bytes.count == 32 + 32 * 4)
        #expect(SlideProfile(bytes: p.bytes) == p)
        #expect(SlideProfile(bytes: p.bytes.dropLast(4)) == nil, "a truncated profile is no profile")
        #expect(SlideProfile(bytes: Data(count: 64)) == nil, "zeroes are no profile")
        var other = p.bytes
        other[4] = 9
        #expect(SlideProfile(bytes: other) == nil, "another version is no profile")
    }

    @Test("A model and a profile of different sides are no stock")
    func sidesAgree() {
        let s = Self.stock()
        var model = s.model
        model.side = 4
        #expect(SlideStock(model: model, profile: SlideProfile(offsets: .zero, scale: 0.2, side: 3, response: s.response)) == nil)
    }

    @Test("The stock renders only for a RAW in colour whose film names it, with a light Tonalité knows")
    func whenItRenders() {
        let s = Self.stock()
        var r = EditRecipe()
        r.film = Film(amount: 60, halation: 40, stock: "s")
        let on = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, slide: s)
        #expect(on.slide != nil && on.slideAmount == 0.6 && on.slideExposures.count == Spectral.grid * Spectral.grid * Spectral.grid * 4)
        #expect(on.filmAmount == 0 && on.halation == 0)
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false, slide: s).slide == nil, "a developed file")
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true).slide == nil, "not given")
        let fallback = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(fallback.filmAmount == 0.6 && fallback.halation > 0, "without it, the per-channel curves")
        var other = r
        other.film?.stock = "another"
        #expect(DevelopParameters(other, asShot: WhitePoint.d65, headroom: 1, isRAW: true, slide: s).slide == nil)
        var mono = r
        mono.monochrome = Monochrome(film: "panchromatic", filter: "none")
        #expect(DevelopParameters(mono, asShot: WhitePoint.d65, headroom: 1, isRAW: true, slide: s).slide == nil, "black and white")
        var unknown = r
        unknown.film?.light = "candle"
        #expect(DevelopParameters(unknown, asShot: WhitePoint.d65, headroom: 1, isRAW: true, slide: s).slide == nil)
        var tungsten = r
        tungsten.film?.light = "tungsten"
        #expect(DevelopParameters(tungsten, asShot: WhitePoint.d65, headroom: 1, isRAW: true, slide: s).slideExposures != on.slideExposures)
    }

    @Test("Black is the film's full density; more light, a lighter slide")
    func darkAndLight() {
        let s = Self.stock()
        let table = Slide.exposureTable(s.model, light: Spectral.light("daylight", temperature: 6504)!)!
        let black = Slide.colour(.zero, exposures: table, stock: s)
        #expect(abs(black.x - exp2(0)) < 1e-12, "an unexposed frame reads the table's first corner")
        let y = { (v: Double) in dot(Slide.colour(RGB(repeating: v), exposures: table, stock: s), luma2020) }
        #expect(y(0.01) >= y(0.18) && y(0.18) >= y(2), "this table darkens with exposure, as it was made to")
    }

    @Test("Film's fields go out as the server writes them and come back")
    func filmCodable() throws {
        let plain = try JSONEncoder().encode(Film(amount: 80))
        let text = String(decoding: plain, as: UTF8.self)
        #expect(!text.contains("stock") && !text.contains("light"))
        let stocked = Film(amount: 80, stock: "a-slide", light: "tungsten")
        #expect(try JSONDecoder().decode(Film.self, from: JSONEncoder().encode(stocked)) == stocked)
    }
}
