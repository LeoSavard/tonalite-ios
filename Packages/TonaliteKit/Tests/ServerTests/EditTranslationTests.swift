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
          "purple":{"hue":0,"saturation":0,"luminance":0},"magenta":{"hue":0,"saturation":0,"luminance":0}},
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
    #expect(out.tree["film"]?["halation"] == .number(0))
    #expect(out.tree["exposure"]?["ev"] == .number(-1))
    #expect(out.tree["tone"]?["whiteEv"]?.number.map { abs($0 - 4.63) < 1e-9 } == true)
    #expect(out.tree["tone"]?["highlights"] == nil)
    #expect(out.tree["monochrome"] == nil)
    #expect(out.tree["processVersion"] == .number(12))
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
    #expect(e.missing == ["Masks", "Film stock"])
    #expect(e.recipe.detail == Detail(sharpenAmount: 40))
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
