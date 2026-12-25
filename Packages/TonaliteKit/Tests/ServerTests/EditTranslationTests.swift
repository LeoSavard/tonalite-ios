// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The recipe as the server's edit and back (EditTranslation.swift), against the server's own JSON
// (tonality-editor, crates/color/src/params.rs; the web's edit-view.ts for the sliders).

import Develop
import Foundation
import Server
import Testing

/// An edit as the server's editor saves one: every field the phone knows set to something, and three it doesn't.
private let serversEdit = """
{"processVersion":12,"whiteBalance":{"mode":"custom","temperatureK":4800,"tint":-6},"exposure":{"ev":0.35},
 "tone":{"blackEv":-8.3,"whiteEv":3.23,"contrast":1.2,"curve":[[0,0],[0.25,0.2],[1,1]],"highlights":-30,"shadows":15,
         "perChannel":50,"toWhite":25,"gamutMap":100},
 "mixer":{"red":{"hue":0,"saturation":0,"luminance":0},"orange":{"hue":5,"saturation":-10,"luminance":0},
          "yellow":{"hue":0,"saturation":0,"luminance":0},"green":{"hue":0,"saturation":0,"luminance":0},
          "aqua":{"hue":0,"saturation":0,"luminance":0},"blue":{"hue":0,"saturation":0,"luminance":8},
          "purple":{"hue":0,"saturation":0,"luminance":0},"magenta":{"hue":0,"saturation":0,"luminance":0},"scene":true},
 "saturation":10,"vibrance":20,
 "colorGrading":{"shadows":{"hue":220,"saturation":15,"luminance":0},"midtones":{"hue":0,"saturation":0,"luminance":0},
                 "highlights":{"hue":40,"saturation":10,"luminance":5},"global":{"hue":0,"saturation":0,"luminance":0},
                 "blending":60,"balance":-10},
 "film":{"amount":80,"interlayer":45,"halation":0},
 "grain":{"amount":30,"size":60},
 "monochrome":{"film":"orthochromatic","filter":"yellow","developer":"acutance","development":1},
 "detail":{"sharpenAmount":0,"sharpenRadius":1,"sharpenIterations":1,"denoiseLuminance":0,"denoiseChroma":0},
 "presence":{"texture":0,"clarity":0,"dehaze":0},
 "someNewerField":{"a":1}}
"""

@Test func theServersEditReadsAsTheWebsSliders() throws {
    let e = try ServerEdit.decoded(Data(serversEdit.utf8))
    let r = e.recipe
    #expect(r.exposure == 0.35)
    #expect(abs(r.contrast - 20) < 1e-9)
    #expect(r.highlights == -30 && r.shadows == 15)
    // The web: whites = (3.63 − whiteEv) / 2 × 100; blacks = (−8 − blackEv) / 3 × 100.
    #expect(abs(r.whites - 20) < 1e-9)
    #expect(abs(r.blacks - 10) < 1e-9)
    #expect(r.curve == [CurvePoint(0, 0), CurvePoint(0.25, 0.2), CurvePoint(1, 1)])
    #expect(r.perChannel == 50 && r.toWhite == 25 && r.gamutMap == 100)
    #expect(r.whiteBalance?.temperature == 4800 && r.whiteBalance?.tint == -6)
    #expect(r.saturation == 10 && r.vibrance == 20)
    #expect(r.mixer.bands[1] == MixerBand(hue: 5, saturation: -10) && r.mixer.bands[5].luminance == 8)
    #expect(r.grading.shadows == GradeWheel(hue: 220, saturation: 15) && r.grading.blending == 60 && r.grading.balance == -10)
    #expect(r.film == Film(amount: 80, interlayer: 45))
    #expect(r.grain == Grain(amount: 30, size: 60))
    #expect(r.monochrome?.film == "orthochromatic" && r.monochrome?.filter == "yellow"
            && r.monochrome?.developer == "acutance" && r.monochrome?.development == 1)
    #expect(e.missing.isEmpty)
}

@Test func theRecipeWrittenBackKeepsWhatThePhoneDoesntKnow() throws {
    let e = try ServerEdit.decoded(Data(serversEdit.utf8))
    var r = e.recipe
    r.exposure = -1
    r.whites = -50
    r.monochrome = nil
    r.highlights = 0
    let out = ServerEdit(r, over: e)
    #expect(out.tree["someNewerField"] == .object(["a": .number(1)]))
    #expect(out.tree["detail"] == e.tree["detail"])
    // Halation is the phone's now: at 0 it is left out, as the server leaves it out.
    #expect(out.tree["film"]?["halation"] == nil && out.tree["film"]?["amount"] == .number(80))
    #expect(out.tree["exposure"]?["ev"] == .number(-1))
    #expect(out.tree["tone"]?["whiteEv"]?.number.map { abs($0 - 4.63) < 1e-9 } == true)
    #expect(out.tree["tone"]?["highlights"] == nil)
    #expect(out.tree["monochrome"] == nil)
    #expect(out.tree["processVersion"] == .number(14))
    // Read again, it is the recipe that was written.
    #expect(out.recipe == r)
}

@Test func aNewRecipeIsTheServersDefaultsButTheOwnersGamutChoice() throws {
    let e = ServerEdit(EditRecipe())
    let json = String(decoding: try e.json(), as: UTF8.self)
    #expect(json.contains(#""whiteBalance":{"mode":"asShot"}"#))
    #expect(json.contains(#""contrast":1"#))
    #expect(json.contains(#""whiteEv":3.63"#) && json.contains(#""blackEv":-8"#))
    #expect(json.contains(#""curve":[[0,0],[1,1]]"#))
    #expect(json.contains(#""gamutMap":0"#))
    #expect(!json.contains("film") && !json.contains("grain") && !json.contains("monochrome"))
    #expect(e.tree["tone"]?["highlights"] == nil && e.tree["tone"]?["shadows"] == nil)
    #expect(try ServerEdit.decoded(e.json()).recipe == EditRecipe())
}

@Test func whatThePhoneCantRenderIsNamed() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"geometry":{"rotate":1},"masks":[{"mask":"sky","exposure":-1}],"presence":{"clarity":20},
     "detail":{"sharpenAmount":40},"haze":0,"film":{"amount":100,"stock":"velvia"}}
    """.utf8))
    #expect(e.missing == ["Masks from models", "Film stock"])
    #expect(e.recipe.detail == Detail(sharpenAmount: 40))
}

/// A black-and-white stock is named where a film type would be (`Monochrome.film`), both ways; it is missing exactly
/// when its file is, as the web holds an edit back while `isMissing` says so.
@Test func aStockIsNamedBothWaysAndMissingWithoutItsFile() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"monochrome":{"film":"tri-x-400","filter":"yellow","developer":"acutance"}}
    """.utf8))
    #expect(e.stock == "tri-x-400")
    #expect(e.recipe.monochrome?.film == "tri-x-400" && e.recipe.monochrome?.stock == "tri-x-400")
    // The phone renders a stock, so nothing of the edit is beyond it; whether the file is here is the caller's to say.
    #expect(e.missing.isEmpty)
    #expect(e.missing(stocks: []) == ["Film stock"])
    #expect(e.missing(stocks: ["hp5-plus"]) == ["Film stock"])
    #expect(e.missing(stocks: ["hp5-plus", "tri-x-400"]).isEmpty)
    // Written back: the stock's id, and another chosen on the phone.
    var r = e.recipe
    #expect(ServerEdit(r, over: e).tree["monochrome"]?["film"] == .string("tri-x-400"))
    r.monochrome?.film = "hp5-plus"
    let back = ServerEdit(r, over: e)
    #expect(back.stock == "hp5-plus" && back.tree["monochrome"]?["developer"] == .string("acutance"))
    #expect(try ServerEdit.decoded(back.json()).recipe == r)
    // A film type is no stock; a colour stock is missing until its model is read, whatever files the phone has.
    r.monochrome?.film = "orthochromatic"
    #expect(ServerEdit(r, over: e).stock == nil && ServerEdit(r, over: e).missing(stocks: []).isEmpty)
    let colour = try ServerEdit.decoded(Data(#"{"processVersion":12,"film":{"amount":100,"stock":"a-slide"}}"#.utf8))
    #expect(colour.stock == nil && colour.missing(stocks: ["a-slide"]) == ["Film stock"])
    // Kept through the phone's write.
    #expect(ServerEdit(colour.recipe, over: colour).tree["film"]?["stock"] == .string("a-slide"))
}

/// A colour stock (`film.stock`) and its light go both ways, and hold the edit back only until the phone has the
/// stock's model and profile, or the server said it renders none (`missing(slides:)`): never on a developed file nor
/// under black and white, where the server renders without it too.
@Test func aColourStockGoesBothWays() throws {
    let e = try ServerEdit.decoded(Data(#"{"processVersion":12,"film":{"amount":70,"interlayer":45,"stock":"a-slide","light":"tungsten"}}"#.utf8))
    #expect(e.recipe.film == Film(amount: 70, interlayer: 45, stock: "a-slide", light: "tungsten"))
    #expect(e.colourStockID == "a-slide" && e.stock == nil)
    #expect(e.missing == ["Film stock"])
    #expect(e.missing(slides: ["a-slide"]).isEmpty)
    #expect(e.missing(slides: ["another"]) == ["Film stock"])
    #expect(e.missing(raw: false).isEmpty, "a developed file renders no stock, on the server either")
    var r = e.recipe
    #expect(ServerEdit(r, over: e) == e || ServerEdit(r, over: e).tree["film"] == e.tree["film"])
    r.film?.light = "daylight"
    r.film?.stock = ""
    let plain = ServerEdit(r, over: e).tree["film"]
    #expect(plain?["light"] == nil && plain?["stock"] == nil, "the defaults are left out, as the server writes them")
    #expect(try ServerEdit.decoded(ServerEdit(r, over: e).json()).recipe == r)
    // Edit without: the stock goes, the film's amount stays, in the tree and the recipe.
    let without = e.without(["Film stock"])
    #expect(without.tree["film"]?["stock"] == nil && without.tree["film"]?["amount"] == .number(70) && without.missing.isEmpty)
    #expect(ServerEdit.recipe(e.recipe, without: ["Film stock"]).film?.stock == "")
    let mono = try ServerEdit.decoded(Data(#"{"processVersion":12,"film":{"amount":70,"stock":"a-slide"},"monochrome":{"film":"panchromatic","filter":"none"}}"#.utf8))
    #expect(mono.missing.isEmpty, "black and white takes its place")
}

/// Primaries both ways (the web's Mixer, "Primaries"); all six at 0 leaves them out, as the web does.
@Test func primariesGoBothWays() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"primaries":{"redHue":12,"redSaturation":0,"greenHue":0,"greenSaturation":-20,"blueHue":0,"blueSaturation":30}}
    """.utf8))
    #expect(e.missing.isEmpty)
    #expect(e.recipe.primaries == Primaries(redHue: 12, greenSaturation: -20, blueSaturation: 30))
    var r = e.recipe
    #expect(try ServerEdit.decoded(ServerEdit(r, over: e).json()).recipe == r)
    r.primaries = Primaries()
    #expect(ServerEdit(r, over: e).tree["primaries"] == nil)
}

@Test func maskLayersGoBothWaysAndKeepWhatThePhoneDoesntRender() throws {
    // The server's: a gradient with a curve and an edge, a brush with a stroke, a
    // mixer and its own detail, a colour range.
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"masks":[
     {"mask":"gradient","invert":false,"amount":80,"exposure":-1,"contrast":0,"saturation":0,"temperature":20,"tint":0,
      "gradient":{"kind":"radial","centre":[0.4,0.6],"axes":[0.3,0.2],"angle":15,"feather":40},"curve":[[0,0],[0.5,0.6],[1,1]],
      "edge":{"width":0,"feather":12,"shift":-5}},
     {"mask":"brush","invert":true,"amount":100,"exposure":0.5,"contrast":10,"saturation":0,"temperature":0,"tint":0,"whites":-20,
      "sharpness":40,"noise":-25,"mixer":{"red":{"hue":10,"saturation":-20,"luminance":5},"blue":{"hue":0,"saturation":30,"luminance":0}},
      "strokes":[{"erase":false,"radius":0.03,"feather":0.5,"flow":1,"points":[[0.1,0.1],[0.2,0.15]]}]},
     {"mask":"color","invert":false,"amount":100,"exposure":0,"contrast":0,"saturation":-30,"temperature":0,"tint":0,
      "color":{"hue":40,"width":30,"saturation":[10,50],"feather":8,"uniformityHue":50}}]}
    """.utf8))
    #expect(e.missing.isEmpty)
    let r = e.recipe
    #expect(r.masks[0].edge == MaskEdge(width: 0, feather: 12, shift: -5) && r.masks[1].edge == nil)
    #expect(r.masks.count == 3)
    // A layer's curve, mixer and detail are read.
    #expect(r.masks[0].curve == [CurvePoint(0, 0), CurvePoint(0.5, 0.6), CurvePoint(1, 1)])
    #expect(r.masks[1].sharpness == 40 && r.masks[1].noise == -25)
    #expect(r.masks[1].mixer.bands[0] == MixerBand(hue: 10, saturation: -20, luminance: 5))
    #expect(r.masks[1].mixer.bands[5] == MixerBand(hue: 0, saturation: 30, luminance: 0))
    #expect(r.masks[0].gradient == .radial(centre: [0.4, 0.6], axes: [0.3, 0.2], angle: 15, feather: 40))
    #expect(r.masks[0].amount == 80 && r.masks[0].temperature == 20)
    #expect(r.masks[1].invert && r.masks[1].whites == -20 && r.masks[1].strokes.first?.points == [[0.1, 0.1], [0.2, 0.15]])
    #expect(r.masks[2].color?.hue == 40 && r.masks[2].color?.uniformityHue == 50 && r.masks[2].saturation == -30)
    // Written back over it: the edge is kept, a field at its default left out, and the recipe reads back the same.
    var changed = r
    changed.masks[0].exposure = -0.5
    changed.masks[0].highlights = -40
    changed.masks[1].whites = 0
    changed.masks[1].noise = 0
    changed.masks[2].sharpness = 15
    let back = ServerEdit(changed, over: e)
    let layers = back.tree["masks"]?.array ?? []
    #expect(layers[0]["edge"] != nil && layers[0]["exposure"] == .number(-0.5))
    #expect(layers[0]["curve"] == .array([[0, 0], [0.5, 0.6], [0.75, 0.69], [1, 1]].map { .array($0.map { .number($0) }) }))
    #expect(layers[1]["whites"] == nil && layers[1]["noise"] == nil && layers[1]["sharpness"] == .number(40))
    #expect(layers[1]["mixer"]?["red"]?["saturation"] == .number(-20) && layers[1]["mixer"]?["green"]?["hue"] == .number(0))
    #expect(layers[2]["sharpness"] == .number(15) && layers[2]["mixer"] == nil && layers[2]["curve"] == nil)
    #expect(try ServerEdit.decoded(back.json()).recipe.masks == changed.masks)
    // A curve and a mixer back at nothing are left out, as the server leaves them.
    var cleared = changed
    cleared.masks[0].curve = []
    cleared.masks[1].mixer = Mixer()
    let plain = ServerEdit(cleared, over: back).tree["masks"]?.array ?? []
    #expect(plain[0]["curve"] == nil && plain[1]["mixer"] == nil)
    // The gradient removed: the brush, now first, doesn't take the gradient's edge, and nothing is missing.
    changed.masks.removeFirst()
    #expect(ServerEdit(changed, over: back).tree["masks"]?.array?.first?["edge"] == nil)
    #expect(ServerEdit(changed, over: back).missing.isEmpty)
    // Of two gradients, the first removed: the second keeps its own stored fields, not the first's.
    var two = r
    two.masks = [r.masks[0], r.masks[0]]
    two.masks[1].exposure = 1
    // Neither has an edge of its own: the first's stored one must not pass to the second.
    (two.masks[0].edge, two.masks[1].edge) = (nil, nil)
    var stored = ServerEdit(two).tree
    stored["masks"] = .array([
        .object((stored["masks"]?.array?[0].object ?? [:]).merging(["future": .object(["feather": .number(10)])]) { $1 }),
        stored["masks"]?.array?[1] ?? .null,
    ])
    let twoStored = ServerEdit(tree: stored)
    two.masks.removeFirst()
    #expect(ServerEdit(two, over: twoStored).tree["masks"]?.array?.first?["future"] == nil)
    // No layers: no field.
    #expect(ServerEdit(EditRecipe(), over: e).tree["masks"] == nil)
}

@Test func sharpeningAndNoiseGoBothWays() throws {
    var r = EditRecipe()
    r.detail = Detail(sharpenAmount: 30, sharpenRadius: 1.5, denoiseLuminance: 20, denoiseChroma: 50)
    let e = ServerEdit(r)
    #expect(e.tree["detail"]?["sharpenRadius"] == .number(1.5) && e.tree["detail"]?["sharpenIterations"] == .number(10))
    #expect(e.recipe.detail == r.detail)
    // Nothing asked for: no `detail` at all, and a server's zeros stay zeros.
    #expect(ServerEdit(EditRecipe()).tree["detail"] == nil)
    r.detail = nil
    let off = ServerEdit(r, over: e)
    #expect(off.tree["detail"]?["sharpenAmount"] == .number(0) && off.tree["detail"]?["sharpenRadius"] == .number(1.5))
    #expect(off.recipe.detail == nil)
}

@Test func theGeometryGoesFieldForField() throws {
    var r = EditRecipe()
    var g = Geometry()
    g.rotate = 3
    g.flip = true
    g.angle = -2.5
    g.vertical = 20
    g.crop = Crop(left: 0.1, top: 0.2, right: 0.9, bottom: 0.8)
    g.ratio = 1.5
    r.geometry = g
    let e = ServerEdit(r)
    let json = String(decoding: try e.json(), as: UTF8.self)
    #expect(json.contains(#""geometry":{"angle":-2.5,"aspect":0,"crop":{"bottom":0.8,"left":0.1,"right":0.9,"top":0.2},"flip":true,"horizontal":0,"ratio":1.5,"rotate":3,"vertical":20}"#))
    #expect(try ServerEdit.decoded(e.json()).recipe.geometry == g)
    // The server's own, with a field left out, as its serde default reads it; none when the phone has none.
    let fromServer = try ServerEdit.decoded(Data(#"{"processVersion":12,"geometry":{"rotate":1,"crop":{"right":0.5}}}"#.utf8))
    #expect(fromServer.recipe.geometry?.rotate == 1 && fromServer.recipe.geometry?.crop.right == 0.5 && fromServer.recipe.geometry?.flip == false)
    #expect(ServerEdit(EditRecipe(), over: fromServer).tree["geometry"] == nil)
    // A frame in a panorama's view is this phone's alone (P-68), and the crop beside it would be another on the server.
    let around = Surround(projection: .sphere, left: -2, top: -1, right: 2, bottom: 1)
    r.geometry = g.with(pane: Pane(around: around, yaw: 0, across: 70, top: 20, bottom: -15))
    #expect(ServerEdit(r, over: fromServer).tree["geometry"] == nil)
}

@Test func aClipsEditGoesInTheServersWords() throws {
    var edit = ClipEditFixture.make()
    edit.volumeDB = -6
    edit.muted = true
    let s = ServerClipEdit(edit)
    let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
    #expect(json.contains(#""volumeDb":-6"#) && json.contains(#""muted":true"#) && json.contains(#""turns":0"#))
    #expect(json.contains(#""grade":{"#) && json.contains(#""ev":0.5"#))
    #expect(!json.contains("inS"))
}

@Test func presenceGoesFieldForFieldAndIsLeftOutAtZero() throws {
    var r = EditRecipe()
    r.presence = Presence(texture: 30, clarity: -10, dehaze: 45)
    let e = ServerEdit(r)
    let json = String(decoding: try e.json(), as: UTF8.self)
    #expect(json.contains(#""presence":{"clarity":-10,"dehaze":45,"texture":30}"#))
    #expect(try ServerEdit.decoded(e.json()).recipe.presence == r.presence)
    // The server's own, with a field left out, as its serde default reads it; none when all three are 0.
    let fromServer = try ServerEdit.decoded(Data(#"{"processVersion":12,"presence":{"clarity":20}}"#.utf8))
    #expect(fromServer.recipe.presence == Presence(clarity: 20))
    #expect(ServerEdit(EditRecipe(), over: fromServer).tree["presence"] == nil)
}

@Test func theLutGoesBothWays() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"lut":{"id":"0123456789abcdef","name":"Teal","amount":60,"space":"rec709"}}
    """.utf8))
    #expect(e.recipe.lut == LookLut(id: "0123456789abcdef", name: "Teal", amount: 60, space: .rec709))
    #expect(!e.missing.contains("LUT"))
    var r = e.recipe
    r.lut?.space = .displayP3
    let out = ServerEdit(r, over: e)
    #expect(out.tree["lut"]?["space"] == .string("display-p3"))
    #expect(out.recipe == r)
    r.lut = nil
    #expect(ServerEdit(r, over: e).tree["lut"] == nil)
}

@Test func aNegativeGoesBothWays() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"negative":{"base":[0.7,0.4,0.2],"gamma":0.55}}
    """.utf8))
    #expect(e.recipe.negative == Negative(base: [0.7, 0.4, 0.2], gamma: 0.55))
    #expect(!e.missing.contains("Negative"))
    var r = e.recipe
    r.negative?.gamma = 0.7
    let out = ServerEdit(r, over: e)
    #expect(out.tree["negative"]?["gamma"] == .number(0.7))
    #expect(out.recipe == r)
    r.negative = nil
    #expect(ServerEdit(r, over: e).tree["negative"] == nil)
}

@Test func editingWithoutTakesOutOnlyWhatIsMissing() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"exposure":{"ev":0.5},"lensBlur":{"amount":40},"haze":20,
     "film":{"amount":80,"stock":"portra-400","halation":30},
     "masks":[{"mask":"clothes","exposure":-1},{"mask":"subject","exposure":1,"edge":{"refine":true}},
              {"mask":"color","color":{"hue":200,"within":"skin"},"sharpness":20}]}
    """.utf8))
    // The phone renders a subject's layer now: only the server's own models are missing; a layer's detail renders too.
    // Halation renders here too (2026-12-16).
    #expect(e.missing == ["Lens blur", "Haze", "Masks from models", "Film stock"])
    let out = e.without(Set(e.missing))
    #expect(out.missing.isEmpty)
    #expect(out.tree["exposure"] == e.tree["exposure"])
    #expect(out.tree["film"]?["amount"] == .number(80) && out.tree["film"]?["halation"] == .number(30))
    #expect(e.recipe.film?.halation == 30)
    let layers = out.tree["masks"]?.array ?? []
    #expect(layers.map { $0["mask"]?.string } == ["subject", "color"])
    #expect(layers[1]["color"]?["hue"] == .number(200) && layers[1]["color"]?["within"] == nil)
    // Only what is named goes.
    #expect(e.without(["Haze"]).missing == ["Lens blur", "Masks from models", "Film stock"])
    // An edge's fields the phone doesn't know are kept through its write.
    let subject = (ServerEdit(e.recipe, over: e).tree["masks"]?.array ?? []).first { $0["mask"]?.string == "subject" }
    #expect(subject?["edge"]?["refine"] == .bool(true))
}

/// The server's `mixer.scene`: the phone's RAW mixer acts on the scene's light, so it writes `scene`, and a RAW's mixer
/// from before it (in OKLab after the tones) is one the phone can't show; a developed file's is the same on both.
@Test func theMixerActsWhereThePhoneHasIt() throws {
    var r = EditRecipe()
    r.mixer.bands[1].hue = 12
    let out = ServerEdit(r)
    #expect(out.tree["mixer"]?["scene"] == .bool(true))
    #expect(out.missing.isEmpty)
    #expect(ServerEdit(EditRecipe()).tree["mixer"]?["scene"] == nil)
    var layered = EditRecipe()
    layered.masks = [MaskLayer.new(.brush)]
    layered.masks[0].mixer.bands[3].saturation = 20
    #expect(ServerEdit(layered).tree["mixer"]?["scene"] == .bool(true))
    // An older edit's RAW mixer, after the tones: rendered there, and written back as it was.
    let old = try ServerEdit.decoded(Data("""
    {"processVersion":12,"mixer":{"orange":{"hue":12,"saturation":0,"luminance":0}}}
    """.utf8))
    #expect(old.missing.isEmpty && !old.recipe.mixerScene && old.recipe.mixer.bands[1].hue == 12)
    var moved = old.recipe
    moved.mixer.bands[1].hue = 20
    #expect(ServerEdit(moved, over: old).tree["mixer"]?["scene"] == nil)
    // One that moved nothing yet goes on the scene's light when first moved, as the web's editor does.
    let still = try ServerEdit.decoded(Data(#"{"processVersion":12,"mixer":{"orange":{"hue":0}}}"#.utf8))
    #expect(still.recipe.mixerScene)
    // A mask layer's bands follow the global flag on the web: without `scene`, after the tones, whether the global
    // mixer moves or not, and whether the edit has a `mixer` at all (the whole-develop vectors, 2026-12-22).
    let layerOnly = try ServerEdit.decoded(Data(#"""
    {"processVersion":14,"masks":[{"mask":"brush","mixer":{"blue":{"hue":0,"saturation":60,"luminance":-30}}}]}
    """#.utf8))
    #expect(!layerOnly.recipe.mixerScene && layerOnly.recipe.masks[0].mixer.bands[5].saturation == 60)
    #expect(ServerEdit(layerOnly.recipe, over: layerOnly).tree["mixer"]?["scene"] == nil)
    let layerScene = try ServerEdit.decoded(Data(#"""
    {"processVersion":14,"mixer":{"scene":true},"masks":[{"mask":"brush","mixer":{"blue":{"saturation":60}}}]}
    """#.utf8))
    #expect(layerScene.recipe.mixerScene)
}

/// Lens blur and haze by distance (the server's `lensBlur` and `haze`) go both ways; the phone renders them from the
/// photo's depth map, so they are missing exactly when the photo has none.
@Test func lensBlurAndHazeGoBothWaysAndAreMissingWithoutADepthMap() throws {
    let e = try ServerEdit.decoded(Data(#"{"processVersion":12,"lensBlur":{"amount":40,"focus":70,"range":25,"shape":"hex"},"haze":-20}"#.utf8))
    let r = e.recipe
    #expect(r.lensBlur == LensBlur(amount: 40, focus: 70, range: 25) && r.haze == -20)
    // A photo with no depth map can't show either; one with a map shows both.
    #expect(e.missing == ["Lens blur", "Haze"])
    #expect(e.missing(depth: false) == ["Lens blur", "Haze"])
    #expect(e.missing(depth: true).isEmpty)
    let plain = try ServerEdit.decoded(Data(#"{"processVersion":12}"#.utf8))
    #expect(e.without(["Lens blur", "Haze"]).recipe == plain.recipe)
    // Back: the fields the phone knows written, a field it doesn't kept.
    var changed = r
    changed.lensBlur?.focus = 55
    changed.haze = 35
    let back = ServerEdit(changed, over: e)
    #expect(back.tree["lensBlur"] == .object(["amount": .number(40), "focus": .number(55), "range": .number(25), "shape": .string("hex")]))
    #expect(back.tree["haze"] == .number(35))
    #expect(back.recipe.lensBlur == changed.lensBlur && back.recipe.haze == 35)
    // None is no field, as the web leaves them out.
    changed.lensBlur = nil
    changed.haze = 0
    let none = ServerEdit(changed, over: e)
    #expect(none.tree["lensBlur"] == nil && none.tree["haze"] == nil && none.missing.isEmpty)
    // Fields the server left out take its defaults (serde's: 50, 100, 10), and a new recipe writes them all.
    let partial = try ServerEdit.decoded(Data(#"{"processVersion":12,"lensBlur":{}}"#.utf8))
    #expect(partial.recipe.lensBlur == LensBlur(amount: 50, focus: 100, range: 10) && partial.recipe.haze == 0)
    var fresh = EditRecipe()
    fresh.lensBlur = LensBlur(amount: 30, focus: 80, range: 10)
    fresh.haze = 12
    let json = String(decoding: try ServerEdit(fresh).json(), as: UTF8.self)
    #expect(json.contains(#""lensBlur":{"amount":30,"focus":80,"range":10}"#) && json.contains(#""haze":12"#))
    #expect(ServerEdit(fresh).recipe.lensBlur == fresh.lensBlur)
}

/// A depth layer and its band of distance: read and written as the server's `range`, rendered where the photo has a
/// depth map, missing ("Masks from models") where it has none.
@Test func aDepthLayersBandGoesBothWays() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"masks":[
     {"mask":"depth","invert":false,"amount":100,"exposure":-0.7,"contrast":0,"saturation":0,"temperature":0,"tint":0,
      "range":{"from":20,"to":60,"feather":15}},
     {"mask":"brush","invert":false,"amount":100,"exposure":0.3,"contrast":0,"saturation":0,"temperature":0,"tint":0}]}
    """.utf8))
    #expect(e.recipe.masks[0].range == MaskRange(from: 20, to: 60, feather: 15) && e.recipe.masks[1].range == nil)
    #expect(e.missing(depth: false) == ["Masks from models"])
    #expect(e.missing(depth: true).isEmpty)
    // Without the photo's map, "Edit without" drops the depth layer; with it, nothing.
    #expect(e.without(["Masks from models"]).tree["masks"]?.array?.count == 1)
    #expect(e.without(["Masks from models"], depth: true).tree["masks"]?.array?.count == 2)
    var r = e.recipe
    r.masks[0].range?.to = 80
    r.masks[1].range = nil
    let back = ServerEdit(r, over: e)
    #expect(back.tree["masks"]?.array?[0]["range"] == .object(["from": .number(20), "to": .number(80), "feather": .number(15)]))
    #expect(back.tree["masks"]?.array?[1]["range"] == nil)
    #expect(try ServerEdit.decoded(back.json()).recipe.masks == r.masks)
}

/// A colour range kept to skin: the server's `within`, both ways.
@Test func aColourRangeOnSkinGoesBothWays() throws {
    let e = try ServerEdit.decoded(Data("""
    {"processVersion":12,"masks":[{"mask":"color","invert":false,"amount":100,"exposure":0.4,"contrast":0,"saturation":0,
     "temperature":0,"tint":0,"color":{"hue":50,"width":40,"saturation":[8,60],"feather":10,"within":"skin"}}]}
    """.utf8))
    #expect(e.recipe.masks[0].color?.within == "skin")
    var r = e.recipe
    r.masks[0].color?.within = nil
    #expect(ServerEdit(r, over: e).tree["masks"]?.array?[0]["color"]?["within"] == nil)
    r.masks[0].color?.within = "skin"
    #expect(try ServerEdit.decoded(ServerEdit(r).json()).recipe.masks == r.masks)
}

/// Halation, both ways: written while set, taken out at 0.
@Test func halationGoesBothWays() throws {
    var r = EditRecipe()
    r.film = Film(amount: 90, interlayer: 45, halation: 40)
    let out = ServerEdit(r)
    #expect(out.tree["film"]?["halation"] == .number(40))
    #expect(try ServerEdit.decoded(out.json()).recipe.film == r.film)
    r.film?.halation = 0
    #expect(ServerEdit(r, over: out).tree["film"]?["halation"] == nil)
}

/// "Edit without" holds after the save it makes (the owner's NEF, 2026-12-19): each part the phone can't render, taken
/// out of the server's form and of the recipe, isn't written back by the recipe, so the saved edit no longer needs it.
@Test func editWithoutHoldsAfterTheSave() throws {
    let json = #"""
    {"processVersion": 12,
     "lens": {"profile": "lensfun:Nikon/Nikon AF-S Nikkor 85mm f/1.8G 179", "distortion": 100, "lateralCa": 100, "vignetting": 100},
     "lensBlur": {"amount": 60, "focus": 80, "range": 10},
     "haze": 30,
     "cameraProfile": {"name": "Camera Standard"},
     "film": {"amount": 50, "interlayer": 0, "stock": "portra-400"},
     "masks": [{"mask": "sky", "exposure": {"ev": -0.5}}, {"mask": "brush", "exposure": {"ev": 0.3}},
               {"mask": "color", "color": {"within": "skin"}, "exposure": {"ev": 0.2}}]}
    """#
    let edit = try JSONDecoder().decode(ServerEdit.self, from: Data(json.utf8))
    let labels = Set(edit.missing(raw: true, stocks: nil, depth: false))
    #expect(labels.isSuperset(of: ["Lens", "Lens blur", "Haze", "Camera profile", "Film stock", "Masks from models"]))
    // Each alone, then all together: the save's form, made from the recipe over the server's form, needs none of them.
    for taken in labels.map({ Set([$0]) }) + [labels] {
        let saved = ServerEdit(ServerEdit.recipe(edit.recipe, without: taken), over: edit.without(taken))
        let still = Set(saved.missing(raw: true, stocks: nil, depth: false)).intersection(taken)
        #expect(still.isEmpty, "still needed after Edit without \(taken.sorted()): \(still.sorted())")
        // What wasn't taken out stays.
        #expect(Set(saved.missing(raw: true, stocks: nil, depth: false)) == labels.subtracting(taken))
    }
    // The brush layer stays; the sky goes; the colour range stays, no longer kept to skin.
    let saved = ServerEdit(ServerEdit.recipe(edit.recipe, without: ["Masks from models"]), over: edit.without(["Masks from models"]))
    #expect(saved.recipe.masks.map(\.mask) == ["brush", "color"] && saved.recipe.masks[1].color?.within == nil)
}

/// What the phone's controls write is what the web's write: Colour stock's chips and The scene's light
/// (FilmRendering.svelte's `choose`, `setLight`) and White balance's Profile (WhiteBalanceSection.svelte's
/// `setProfile`), each changing its one field of the server's edit and nothing beside it.
@Test func theControlsWriteWhatTheWebWrites() throws {
    let web = try ServerEdit.decoded(Data(#"{"processVersion":12,"exposure":{"ev":0.3},"film":{"amount":80,"interlayer":45,"halation":12}}"#.utf8))
    var r = web.recipe
    r.film?.stock = "e100"
    r.film?.light = "white-balance"
    r.cameraProfile = EditRecipe.fileProfile
    let chosen = ServerEdit(r, over: web)
    #expect(chosen.tree["film"] == .object(["amount": .number(80), "interlayer": .number(45), "halation": .number(12),
                                             "stock": .string("e100"), "light": .string("white-balance")]))
    #expect(chosen.tree["cameraProfile"] == .string("file"))
    #expect(chosen.tree["exposure"] == web.tree["exposure"])
    // None, Daylight and Camera matrix: the fields left out again, the edit as the recipe alone writes it over the
    // web's (the translation writes every field it renders; only these three are the controls').
    r.film?.stock = ""
    r.film?.light = "daylight"
    r.cameraProfile = nil
    let back = ServerEdit(r, over: chosen)
    #expect(back.tree["film"] == web.tree["film"])
    #expect(back.tree["cameraProfile"] == nil)
    #expect(back.tree == ServerEdit(web.recipe, over: web).tree)
}

/// The camera profile goes both ways by its name (the server's `cameraProfile: "file"`), and holds the edit back
/// only where the phone hasn't the photo's profile (`missing(cameraProfile:)`).
@Test func theCameraProfileGoesBothWaysAndIsMissingWithoutTheProfile() throws {
    let edit = try JSONDecoder().decode(ServerEdit.self, from: Data(#"{"processVersion": 12, "cameraProfile": "file", "exposure": {"ev": 0.5}}"#.utf8))
    #expect(edit.recipe.cameraProfile == EditRecipe.fileProfile)
    // Written back as it was; taken out, it is left out, as the server writes an edit without one.
    var recipe = edit.recipe
    #expect(ServerEdit(recipe, over: edit).tree["cameraProfile"] == .string("file"))
    #expect(ServerEdit(recipe).tree["cameraProfile"] == .string("file"))
    recipe.cameraProfile = nil
    #expect(ServerEdit(recipe, over: edit).tree["cameraProfile"] == nil)
    #expect(ServerEdit(EditRecipe()).tree["cameraProfile"] == nil)
    // Held back without the photo's profile, on a RAW; a developed file renders without one, as the server's does.
    #expect(edit.missing(raw: true) == ["Camera profile"])
    #expect(edit.missing(raw: true, cameraProfile: true).isEmpty)
    #expect(edit.missing(raw: false).isEmpty)
    // "Edit without" takes it out of both forms.
    let without = ServerEdit(ServerEdit.recipe(edit.recipe, without: ["Camera profile"]), over: edit.without(["Camera profile"]))
    #expect(without.tree["cameraProfile"] == nil && without.missing(raw: true).isEmpty)
    // A profile the phone doesn't know (not the file's, or not a name) stays in the server's form and stays missing,
    // whatever the phone has.
    for other in [#""adobe-standard""#, #"{"name": "Camera Standard"}"#] {
        let unknown = try JSONDecoder().decode(ServerEdit.self, from: Data(#"{"processVersion": 12, "cameraProfile": \#(other)}"#.utf8))
        #expect(unknown.missing(raw: true, cameraProfile: true) == ["Camera profile"])
        #expect(unknown.missing(raw: false, cameraProfile: true) == ["Camera profile"])
        #expect(ServerEdit(unknown.recipe, over: unknown).tree["cameraProfile"] == unknown.tree["cameraProfile"])
    }
}

/// A ProRAW's own tone map as the server resolves it (its S-25): absent, on from process version 13 and off before; the
/// edit's own wins. The phone writes 14 (the server's S-30), with the field where it is off, or the edit had it: an edit
/// read at 12 keeps its picture there.
@Test func theProRAWToneMapFollowsTheServersProcessVersion() throws {
    func edit(_ json: String) throws -> ServerEdit { try JSONDecoder().decode(ServerEdit.self, from: Data(json.utf8)) }
    let at12 = try edit(#"{"processVersion": 12}"#), at13 = try edit(#"{"processVersion": 13}"#)
    #expect(!at12.cameraToneMap && !at12.recipe.cameraToneMap && at13.cameraToneMap && at13.recipe.cameraToneMap)
    #expect(ServerEdit(EditRecipe()).recipe == EditRecipe())
    #expect(try !edit(#"{"processVersion": 13, "cameraToneMap": false}"#).recipe.cameraToneMap)
    #expect(try edit(#"{"processVersion": 12, "cameraToneMap": true}"#).recipe.cameraToneMap)
    #expect(!ServerEdit(tree: [:]).cameraToneMap)
    // An empty edit is a new one: the server's current version's default.
    #expect(ServerEdit(tree: [:]).recipe.cameraToneMap)

    // Back from 12: at 14, its tone map off written, so the server renders it as before.
    let back12 = ServerEdit(at12.recipe, over: at12)
    #expect(back12.processVersionRead == 14 && back12.tree["cameraToneMap"] == .bool(false) && !back12.cameraToneMap)
    // Turned on by the person: on, at 14, which an absent field resolves to; left out.
    var on = at12.recipe
    on.cameraToneMap = true
    let on14 = ServerEdit(on, over: at12)
    #expect(on14.processVersionRead == 14 && on14.cameraToneMap)
    // From 13: at 14, the default left out, off written.
    let same13 = ServerEdit(at13.recipe, over: at13)
    #expect(same13.processVersionRead == 14 && same13.tree["cameraToneMap"] == nil)
    var off = at13.recipe
    off.cameraToneMap = false
    let off13 = ServerEdit(off, over: at13)
    #expect(off13.tree["cameraToneMap"] == .bool(false) && !off13.recipe.cameraToneMap)
    // A new edit, over nothing: 14.
    #expect(ServerEdit(EditRecipe()).processVersionRead == ServerEdit.processVersion && ServerEdit.processVersion == 14)
}

/// Clarity by the edit's version (the server's S-28, S-30): from 14 the new one (the recipe's process 3), before it the
/// old (process 2). Written at 14, but an edit whose old Clarity isn't 0 keeps the version it was read at, so the
/// server renders the Clarity the phone shows; with Clarity at 0 the two are the same picture.
@Test func clarityFollowsTheEditsProcessVersion() throws {
    func edit(_ json: String) throws -> ServerEdit { try JSONDecoder().decode(ServerEdit.self, from: Data(json.utf8)) }
    let old12 = try edit(#"{"processVersion": 12, "presence": {"clarity": 40}}"#)
    let old13 = try edit(#"{"processVersion": 13, "presence": {"clarity": 40}, "cameraToneMap": false}"#)
    let new14 = try edit(#"{"processVersion": 14, "presence": {"clarity": 40}}"#)
    let unversioned = try edit(#"{"presence": {"clarity": 40}}"#)
    #expect(old12.recipe.process == 2 && old13.recipe.process == 2 && unversioned.recipe.process == 2)
    #expect(new14.recipe.process == 3 && new14.recipe.clarityCalibrated)
    // Kept at its own version, its Clarity as the phone shows it.
    #expect(ServerEdit(old12.recipe, over: old12).processVersionRead == 12)
    let back13 = ServerEdit(old13.recipe, over: old13)
    #expect(back13.processVersionRead == 13 && back13.tree["cameraToneMap"] == .bool(false))
    #expect(ServerEdit(old12.recipe, over: old12).recipe == old12.recipe)
    #expect(ServerEdit(new14.recipe, over: new14).processVersionRead == 14)
    // An old phone recipe with Clarity, written over nothing: 12, as the phone wrote before.
    var phone = EditRecipe()
    phone.process = 2
    phone.presence = Presence(clarity: 25)
    #expect(ServerEdit(phone).processVersionRead == 12)
    // Clarity at 0: 14 whatever the version read; read back, the new process.
    let still = try edit(#"{"processVersion": 12, "presence": {"texture": 30}}"#)
    #expect(still.recipe.process == 3)
    #expect(ServerEdit(still.recipe, over: still).processVersionRead == 14)
    var cleared = old12.recipe
    cleared.presence = nil
    #expect(ServerEdit(cleared, over: old12).processVersionRead == 14)
}

@Test("The channels go to the server and back, are left out at rest, and a field the phone doesn't know stays")
func channelsTranslate() throws {
    var r = EditRecipe()
    var c = Channels()
    c.trade(.red, .blue)
    c.toggle(.green)
    c.stage = .photosites
    c.background = Backdrop(hue: 200, saturation: 60, luminance: 45)
    c.fill = false
    r.channels = c
    let edit = ServerEdit(r)
    #expect(edit.recipe.channels == c)
    #expect(edit.tree["channels"]?["red"]?.string == "blue" && edit.tree["channels"]?["fill"]?.bool == false)
    #expect(edit.missing.isEmpty)
    r.channels = nil
    #expect(ServerEdit(r, over: edit).tree["channels"] == nil)
    let newer = try ServerEdit.decoded(Data(#"{"channels":{"red":"blue","blue":"red","later":1}}"#.utf8))
    #expect(ServerEdit(newer.recipe, over: newer).tree["channels"]?["later"]?.number == 1)
}
