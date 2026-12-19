// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Film stocks as files: Tonalité's own tests (tonality-editor, crates/color/src/stock.rs, and what
// crates/color/src/params/pack.rs and crates/api/src/stocks.rs check of a stock), translated, on its own fixtures
// (crates/color/testdata/synthetic-stock.json and synthetic-colour-stock.json, copied as they are). Plain Swift: these
// run on Linux too.

import ColorScience
@testable import Develop
import Foundation
import Testing

enum StockFixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// The synthetic stock the tests use: made for the purpose, named so nobody takes it for a product.
    static var synthetic: Data { get throws { try data("synthetic-stock") } }
    static var colour: Data { get throws { try data("synthetic-colour-stock") } }

    /// What the synthetic stock's curve was made from (its file's notes).
    static let madeFrom = StockFit(fog: 0.2, gradient: 0.65, e0: -2.5, w: 0.3, e1: 0.2, v: 0.2, c: 0.3)

    /// `json` with the value at `path` (keys, and indices into arrays) replaced by what `change` makes of it.
    static func edited(_ json: Any, _ path: ArraySlice<Any>, _ change: (Any?) -> Any) -> Any {
        guard let step = path.first else { return change(json) }
        if let key = step as? String {
            var o = json as? [String: Any] ?? [:]
            o[key] = edited(o[key] as Any, path.dropFirst(), change)
            return o
        }
        var a = json as? [Any] ?? []
        let i = step as? Int ?? 0
        a[i] = edited(a[i], path.dropFirst(), change)
        return a
    }

    /// The fixture `data` with one value changed, read as a stock file.
    static func with(_ data: Data, _ path: [Any], _ change: (Any?) -> Any) throws -> StockFile {
        let json = try JSONSerialization.jsonObject(with: data)
        return try StockFile.parse(JSONSerialization.data(withJSONObject: edited(json, path[...], change)))
    }

    /// The refusal a change brings.
    static func refusal(_ data: Data, _ path: [Any], _ change: (Any?) -> Any) throws -> StockRefusal {
        do {
            _ = try with(data, path, change)
        } catch let e as StockRefusal {
            return e
        }
        Issue.record("not refused: \(path)")
        return StockRefusal(quantity: "", problem: "")
    }

    /// A curve's points with those `keep` keeps.
    static func points(_ keep: @escaping (Double) -> Bool) -> (Any?) -> Any {
        { ($0 as? [[Double]] ?? []).filter { keep($0[0]) } }
    }
}

@Suite("Film stocks as files")
struct StockTests {
    @Test func theSyntheticStockReadsAndFitsBackWhatItWasMadeFrom() throws {
        let f = try StockFile.parse(StockFixture.synthetic)
        let points = try #require(f.blackAndWhite).curve.points
        let fit = try #require(f.fit())
        let made = StockFixture.madeFrom
        #expect(fit.rms(points) < 0.002, "rms \(fit.rms(points))")
        for e in [-3.5, -2.5, -1.5, 0.0, 0.8] {
            #expect(abs(fit.density(e) - made.density(e)) < 0.005, "at \(e): \(fit.density(e)) against \(made.density(e))")
        }
        #expect(abs(fit.speedPoint() - made.speedPoint()) < 0.01)
        let m = try #require(f.model())
        #expect(m.sensitivity.count == Spectral.samples)
        #expect(m.sensitivity.max() == 1)
        #expect((m.id, m.name) == ("tonality-synthetic", "Synthetic test stock (not a product)"))
        // The web's own fit of this file (tonality-editor at 6e8d612, `StockFile::model`, printed by a Rust example):
        // the same curve, so the print is the server's.
        let web = StockCurve(
            toeAt: -3.5863051082347157, toeWidth: 0.9970411695687028, shoulderAt: 5.383880136997436,
            shoulderWidth: 0.6667446295443732, shoulder: 0.30032385586823)
        for (ours, theirs) in [
            (m.curve.toeAt, web.toeAt), (m.curve.toeWidth, web.toeWidth), (m.curve.shoulderAt, web.shoulderAt),
            (m.curve.shoulderWidth, web.shoulderWidth), (m.curve.shoulder, web.shoulder),
            (m.curve.floor, -3.7125855229352336), (fit.fog, 0.19996847719126876), (fit.gradient, 0.6500597058091258),
            (m.sensitivity[0], 0.4730164247849135), (m.sensitivity[30], 0.06943599548101155), (m.sensitivity[31], 0),
        ] {
            #expect(abs(ours - theirs) < 1e-6, "\(ours) against the web's \(theirs)")
        }
        // The check's own fit is the model's.
        #expect(try StockFile.parsed(StockFixture.synthetic).model == m)
        #expect(f.info == StockInfo(
            id: "tonality-synthetic", name: "Synthetic test stock (not a product)", maker: "Tonalité's tests",
            kind: "black-and-white",
            sheet: StockFile.Sheet(title: "Made for Tonalité's tests: no datasheet, no product", date: "2026-11")))
    }

    /// Every stock's print keeps grey and its slope there, and flattens into fog below its toe.
    @Test func aCurveKeepsGreyAndBendsAtItsEnds() {
        let c = StockFixture.madeFrom.curve()
        #expect(abs(c.printStops(0)) < 1e-12)
        let slope = (c.printStops(0.01) - c.printStops(-0.01)) / 0.02
        #expect(abs(slope - 1) < 1e-3, "slope \(slope)")
        #expect(c.floor < -2.5, "floor \(c.floor)")
        let top = (c.printStops(6.01) - c.printStops(5.99)) / 0.02
        #expect(top < 0.9, "the shoulder: slope \(top) six stops over grey")
        // On the film's exposure: grey stays grey, the deepest shadows end at the floor.
        #expect(abs(c.print(0.18) - 0.18) < 1e-12)
        #expect(abs(log2(c.print(0) / 0.18) - c.floor) < 1e-6)
    }

    /// What doesn't cover what the model needs is refused, saying which quantity and which range — never completed by
    /// holding the last value.
    @Test func whatTheSheetDoesNotCoverIsRefused() throws {
        let synthetic = try StockFixture.synthetic
        func refusal(_ path: [Any], _ change: @escaping (Any?) -> Any) throws -> StockRefusal {
            try StockFixture.refusal(synthetic, path, change)
        }
        var e = try refusal(["version"]) { _ in 2 }
        #expect(e.quantity == "version")
        #expect(e.problem == "format version 2; this Tonalité reads version 1")
        e = try refusal(["format"]) { _ in "lut" }
        #expect(e.quantity == "format")
        #expect(e.description == "format: not a stock file (format must be \"tonality-stock\")")
        // What a stock file said before Tonalité is still read.
        #expect(try StockFixture.with(synthetic, ["format"]) { _ in "sidecar-stock" }.id == "tonality-synthetic")

        e = try refusal(["blackAndWhite", "sensitivity", "covers"]) { _ in [400, 700] }
        #expect(e.quantity == "spectral sensitivity")
        #expect(e.problem == "the sheet covers 400–700 nm; the model needs 380–730 nm, and the trace has not reached "
            + "zero by 400 nm: a spectrum is never extended past what its sheet shows")

        e = try refusal(["blackAndWhite", "sensitivity", "values", 3]) { _ in NSNull() }
        #expect(e.problem == "no value at 410 nm: on a linear scale the film's nothing is 0, written as 0")

        // The toe cut off: the speed point can't be read.
        e = try refusal(["blackAndWhite", "curve", "points"], StockFixture.points { $0 > -2 })
        #expect(e.quantity == "characteristic curve")
        #expect(e.problem.contains("toe down to fog"), "\(e)")
        #expect(e.problem.hasPrefix("it starts at log E -1.90, but its speed point (fog + 0.1) is at "), "\(e)")

        // The top cut off: white is past the data.
        e = try refusal(["blackAndWhite", "curve", "points"], StockFixture.points { $0 < -1 })
        #expect(e.problem.contains("the model needs it to"), "\(e)")
        #expect(e.problem.hasPrefix("it ends at log E -1.10; the model needs it to "), "\(e)")
        #expect(e.problem.hasSuffix(", white at 3.63 stops over middle grey"), "\(e)")

        e = try refusal(["id"]) { _ in "HP5 Plus" }
        #expect(e.quantity == "id")
        e = try refusal(["unknownField"]) { _ in 1 }
        #expect(e.problem == "unknown field `unknownField`, expected one of `format`, `version`, `id`, `name`, `maker`, "
            + "`sheet`, `blackAndWhite`, `colour`, `notes`")
        e = try refusal(["maker"]) { _ in NSNull() }
        #expect(e.problem == "invalid type: null, expected a string")
        e = try refusal(["blackAndWhite", "curve", "points"]) { _ in [[0, 1], [2, 1], [1, 1], [3, 1], [4, 1], [5, 1], [6, 1], [7, 1]] }
        #expect(e.problem == "log exposure must increase: 1 comes after 2")
        e = try refusal(["blackAndWhite", "curve", "points"], StockFixture.points { $0 < -3.5 })
        #expect(e.problem == "5 points; at least 8 are needed to fit a toe, a straight line and a shoulder")
        e = try refusal(["blackAndWhite", "iso"]) { _ in -100 }
        #expect(e.description == "iso: must be a positive number")
        e = try refusal(["blackAndWhite"]) { _ in NSNull() }
        #expect(e.description == "neither blackAndWhite nor colour data")

        // Not JSON, and too large to be a stock file.
        #expect(throws: StockRefusal.self) { try StockFile.parse(Data("TITLE \"a LUT\"".utf8)) }
        do {
            _ = try StockFile.parse(Data(repeating: 0x20, count: StockFile.fileLimit + 1))
            Issue.record("not refused")
        } catch let e as StockRefusal {
            #expect(e.description == "larger than 256 KB: not a stock file")
        }
    }

    /// A colour stock is a reversal one, its layers' curves in lux·seconds and flat at both ends. It is read and
    /// checked, and has no black-and-white model.
    @Test func aColourStockIsCheckedAsTheSlideModelReadsIt() throws {
        let colour = try StockFixture.colour
        let f = try StockFile.parse(colour)
        #expect(f.model() == nil && f.colour != nil && f.kind == "colour")
        func refusal(_ path: [Any], _ change: @escaping (Any?) -> Any) throws -> StockRefusal {
            try StockFixture.refusal(colour, path, change)
        }
        var e = try refusal(["colour", "red", "curve", "exposure"]) { _ in "relative" }
        #expect(e.quantity == "red layer's characteristic curve")
        #expect(e.problem == "its exposure is relative; a colour stock's layers are placed by their curves' lux·seconds")
        e = try refusal(["colour", "green", "curve", "points"]) { Array(($0 as? [[Double]] ?? []).reversed()) }
        #expect(e.problem == "log exposure must increase from point to point")
        e = try refusal(["colour", "green", "curve", "points"]) { ($0 as? [[Double]] ?? []).map { [$0[0], 3.5 - $0[1]] } }
        #expect(e.problem == "density rises with exposure: a colour negative, and Tonalité renders reversal stocks only")
        // The shoulder cut off: D-min is not shown.
        e = try refusal(["colour", "blue", "curve", "points"], StockFixture.points { $0 < -1 })
        #expect(e.quantity == "blue layer's characteristic curve")
        #expect(e.problem == "the curve is not flat over its last 0.2 log H at log H -1.05: the sheet does not show its "
            + "D-min, and the model needs it to")
        e = try refusal(["colour", "iso"]) { _ in 0 }
        #expect(e.quantity == "iso")
        e = try refusal(["colour", "cyan", "unit"]) { _ in "percent" }
        #expect(e.problem == "unknown variant `percent`, expected one of `relative`, `log10`, `density`")
        e = try refusal(["colour", "yellow"]) { _ in NSNull() }
        #expect(e.problem == "invalid type: null, expected struct Spectrum")
    }

    /// Zero stays zero: a graph that ends short of what the model samples is read as nothing past its end, where its
    /// trace had already reached nothing inside it — and is refused where it had not, or where the file carries a
    /// value from past the graph.
    @Test func aTraceAtZeroAtItsGraphsEndIsZeroPastIt() throws {
        func refusal(_ s: StockFile.Spectrum) -> String {
            do { try s.check("x") } catch let e as StockRefusal { return e.problem } catch {}
            return ""
        }
        func shape(_ i: Int) -> Double { 1 - abs(Double(i) - 17) / 20 }
        let linear = StockFile.Spectrum(
            unit: .relative, covers: [400, 700],
            values: (0..<Spectral.samples).map { (400...700).contains(StockFile.nm($0)) ? shape($0) : nil })
        // 400 nm and 700 nm are inside the graph and not zero there.
        #expect(throws: StockRefusal.self) { try linear.check("x") }
        var reached = linear
        reached.values[2] = 0
        reached.values[32] = 0
        try reached.check("x")
        let n = reached.normalised()
        #expect([n[0], n[1], n[2], n[17], n[35]] == [0, 0, 0, 1, 0])
        // One end at zero doesn't excuse the other.
        var oneEnd = reached
        oneEnd.values[32] = 0.2
        #expect(refusal(oneEnd).contains("not reached zero by 700 nm"), "\(refusal(oneEnd))")
        // Nothing is carried from past the graph.
        var past = reached
        past.values[34] = 0
        #expect(refusal(past) == "a value at 720 nm, outside the 400–700 nm the sheet covers")

        // On a log scale, nothing is below the floor.
        let log = StockFile.Spectrum(
            unit: .log10, covers: [350, 698], floor: 0,
            values: (0..<Spectral.samples).map { $0 < 30 ? 2 - Double($0) * 0.05 : nil })
        try log.check("x")
        #expect(log.normalised()[33] == 0)
        var notYet = log
        notYet.values[31] = 0.1
        #expect(throws: StockRefusal.self) { try notYet.check("x") }
    }

    /// A log scale's floor: below it the sheet shows the film seeing nothing, which is read as none.
    @Test func aLogSpectrumBelowItsFloorIsNone() throws {
        let s = StockFile.Spectrum(
            unit: .log10, covers: [250, 750], floor: 0,
            values: (0..<Spectral.samples).map { $0 < 30 ? 2 - Double($0) * 0.05 : nil })
        try s.check("x")
        let n = s.normalised()
        #expect(n[0] == 1)
        #expect(n[31] == 0)
        var noFloor = s
        noFloor.floor = nil
        #expect(throws: StockRefusal.self) { try noFloor.check("x") }
    }

    @Test func anIdIsWhatAnEditAndAFileNameCanHold() {
        #expect(StockFile.validID("tri-x-400") && StockFile.validID("a"))
        for bad in ["", "-x", "HP5", "hp5 plus", "é", "a/b", String(repeating: "a", count: 49)] {
            #expect(!StockFile.validID(bad), "\(bad)")
        }
        #expect(Monochrome(film: "tri-x-400").stock == "tri-x-400")
        for film in Monochrome.classes {
            #expect(Monochrome(film: film).stock == nil)
            #expect(Spectral.filmSensitivity(film) != nil)
        }
    }

    /// The develop takes a stock from its model (the web's `pack_with`): the file's sensitivity in the film type's
    /// place, its curve from a RAW, the print's black on its fog. Without the model the stock renders as the
    /// panchromatic class, its curve left out, and the edit keeps naming it.
    @Test func aStockRendersFromItsModelAndAsPanchromaticWithoutIt() throws {
        let model = try #require(try StockFile.parsed(StockFixture.synthetic).model)
        var r = EditRecipe()
        r.blacks = -20
        r.monochrome = Monochrome(film: "panchromatic")
        let pan = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        r.monochrome?.film = model.id
        let missing = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(missing.monoTable == pan.monoTable)
        #expect(missing.stockCurve == nil && missing.stock == nil)
        #expect((missing.black, missing.toeK, missing.toePivot) == (pan.black, pan.toeK, pan.toePivot))

        let with = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: model)
        #expect(with.stockCurve == model.curve && with.stock == model)
        #expect(with.monoTable == Spectral.monoTable(sensitivity: model.sensitivity, filter: "none", light: SpectralData.d65))
        #expect(with.monoTable != pan.monoTable)
        // Black half a stop under the curve's floor, Blacks moving it from there; the steepness follows the range.
        #expect(abs(with.black - (0.6 + model.curve.floor - 0.5)) < 1e-12)
        #expect(with.white == pan.white)
        #expect(abs(with.toeK - Tone.contrastScale * (with.white - with.black) / (pan.white - pan.black)) < 1e-12)
        #expect(with.toePivot == Tone.pivot(black: with.black, white: with.white, k: with.toeK))
        // The curve bends what the film type's rendering would leave: the deepest shadows stop at the stock's fog.
        var plain = with
        plain.stockCurve = nil
        let grey = RGB(repeating: 0.18), dark = RGB(repeating: 0.18 * exp2(-12))
        #expect(abs(Develop.apply(grey, with).x - Develop.apply(grey, plain).x) < 1e-9)
        #expect(Develop.apply(dark, plain).x == 0)
        var atZero = r
        atZero.blacks = 0
        let print = DevelopParameters(atZero, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: model)
        #expect(Develop.apply(dark, print).x > 0)

        // A developed file: the stock's sensitivity, not its curve (its tones were set by whatever wrote it).
        let file = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false, stock: model)
        #expect(file.monoTable == with.monoTable && file.stockCurve == nil)
        #expect(file.black == DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: false).black)
        // Another stock's model, a film type, and colour take nothing from it.
        var other = model
        other.id = "another"
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: other).monoTable == pan.monoTable)
        r.monochrome?.film = "orthochromatic"
        #expect(DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: model).stockCurve == nil)
        r.monochrome = nil
        let colour = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: model)
        #expect(colour.stockCurve == nil && colour.monoTable.isEmpty)
        // A mask layer's tone map is made with the same stock: Blacks moves its black from the stock's.
        r.monochrome = Monochrome(film: model.id)
        var layer = MaskLayer(mask: "brush")
        layer.blacks = 40
        r.masks = [layer]
        let layers = MaskParameters(r, global: with, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(abs((layers.layers.first??.black ?? 0) - -1.2) < 1e-12)
    }

    /// With a stock, a mask layer has its own steepness (the web's `tone_params(&layer_edit(edit, m), …, stock)` in
    /// crates/color/src/params/pack.rs, summed by `mask_add` in shaders/develop/masks.wgsl as
    /// `tone += w * (layer.tone_map - tone)`): the range between the print's black and the white the layer's Whites
    /// moved, over the range without a stock. Without a stock the steepness is the rendering's own, and no layer's.
    @Test func aLayersWhitesWithAStockChangesTheSteepness() throws {
        let model = try #require(try StockFile.parsed(StockFixture.synthetic).model)
        var r = EditRecipe()
        r.blacks = -20
        r.monochrome = Monochrome(film: model.id)
        var layer = MaskLayer(mask: "brush")
        layer.whites = 30
        r.masks = [layer]
        let global = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: model)
        let masks = MaskParameters(r, global: global, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        let l = try #require(masks.layers.first ?? nil)
        // The web's arithmetic, written out: Whites +30 is −0.6 EV of white; the black is the stock's, unmoved.
        let white = global.white - 0.6
        let pointsBlack = Tone.cameraBlackEV + 0.6
        let k = Tone.contrastScale * (white - global.black) / (white - pointsBlack)
        #expect(abs(l.white - -0.6) < 1e-12 && l.black == 0)
        #expect(abs(l.toeK - (k - global.toeK)) < 1e-12)
        #expect(l.toeK < -0.01, "a narrower range from white to the stock's black, less steep: \(l.toeK)")
        #expect(abs(l.toePivot - (Tone.pivot(black: global.black, white: white, k: k) - global.toePivot)) < 1e-12)
        // Under the mask the steepness is summed by the weight, as the points and the pivot are.
        let half = masks.mix([0.5]).shape(global)
        #expect(abs(half.toeK - (global.toeK + 0.5 * l.toeK)) < 1e-12)
        // At full weight the layer is the edit with its Whites there: the same picture in the shadows, where the
        // toe is, which the global steepness would not give.
        var whole = r
        whole.whites = 30
        whole.masks = []
        let edit = DevelopParameters(whole, asShot: WhitePoint.d65, headroom: 1, isRAW: true, stock: model)
        var kept = masks
        kept.layers[0]?.toeK = 0
        for stops in [-6.0, -4, -2.5, -1, -0.25] {
            let c = RGB(repeating: 0.18 * exp2(stops))
            let want = Develop.apply(c, edit).x
            #expect(abs(Develop.apply(c, global, masks: masks.mix([1])).x - want) < 1e-9, "\(stops) stops")
            // Deeper down the stock's fog holds both to the same black.
            if stops >= -2.5 {
                #expect(abs(Develop.apply(c, global, masks: kept.mix([1])).x - want) > 1e-4, "\(stops) stops")
            }
        }

        // Without the stock's model nothing moves the steepness.
        let plain = DevelopParameters(r, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        let none = MaskParameters(r, global: plain, asShot: WhitePoint.d65, headroom: 1, isRAW: true)
        #expect(none.layers.first??.toeK == 0)
    }

    /// The model goes to JSON as the web's `StockModel` does (its `GET /api/stocks/{id}`'s `model`).
    @Test func theModelReadsTheWebsJSON() throws {
        let json = """
        {"id":"tonality-synthetic","name":"Synthetic","sensitivity":[0.5,1],
         "curve":{"toeAt":-7.9,"toeWidth":1,"shoulderAt":1.1,"shoulderWidth":0.66,"shoulder":0.3}}
        """
        let m = try JSONDecoder().decode(StockModel.self, from: Data(json.utf8))
        #expect(m.curve == StockCurve(toeAt: -7.9, toeWidth: 1, shoulderAt: 1.1, shoulderWidth: 0.66, shoulder: 0.3))
        #expect(try JSONDecoder().decode(StockModel.self, from: JSONEncoder().encode(m)) == m)
    }

    /// The stocks kept (the web's crates/api/src/stocks.rs): a file stored exactly as it came under its id, listed by
    /// maker then name, replaced by a file of the same id, refused in the web's words.
    @Test func stocksAreKeptAsTheyCame() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stocks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = StockLibrary(directory: directory)
        #expect(library.list().isEmpty && library.isMissing("tonality-synthetic") && library.model("tonality-synthetic") == nil)

        let synthetic = try StockFixture.synthetic, colour = try StockFixture.colour
        let info = try library.store(synthetic)
        #expect(info.id == "tonality-synthetic" && info.kind == "black-and-white")
        #expect(try library.store(colour).kind == "colour")
        #expect(library.file(info.id) == synthetic)
        #expect(library.info(info.id) == info)
        #expect(!library.isMissing(info.id))
        // Both are Tonalité's tests': by name, "Synthetic colour…" before "Synthetic test…".
        #expect(library.list().map(\.id) == ["tonality-synthetic-colour", "tonality-synthetic"])
        let model = try #require(library.model(info.id))
        #expect(model == (try StockFile.parse(synthetic).model()))
        // Read again from the folder, by a library that has fitted nothing yet.
        #expect(StockLibrary(directory: directory).model(info.id) == model)
        // A colour stock is kept and listed, and has no model here.
        #expect(library.model("tonality-synthetic-colour") == nil && !library.isMissing("tonality-synthetic-colour"))

        // A corrected reading under the same id replaces the stock.
        let json = try JSONSerialization.jsonObject(with: synthetic)
        let renamed = try JSONSerialization.data(withJSONObject: StockFixture.edited(json, ["name"][...]) { _ in "Corrected" })
        #expect(try library.store(renamed).name == "Corrected")
        #expect(library.list().count == 2 && library.model(info.id)?.name == "Corrected")

        do {
            try library.store(Data(#"{"format":"tonality-stock","version":3}"#.utf8))
            Issue.record("not refused")
        } catch let e as StockLibrary.NotStored {
            #expect(e.description == "Not a usable stock file. version: format version 3; this Tonalité reads version 1")
            #expect(e.localizedDescription == e.description)
        }
        library.remove(info.id)
        #expect(library.isMissing(info.id) && library.model(info.id) == nil && library.list().count == 1)
        #expect(library.file("../tonality-synthetic") == nil)
    }
}
