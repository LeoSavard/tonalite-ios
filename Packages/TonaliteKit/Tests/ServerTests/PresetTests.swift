// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Presets (Preset.swift) and their files, against the web's (tonality-editor, web/src/lib/state/presets.ts).

import Develop
import Foundation
import Server
import Testing

@Suite("Presets")
struct PresetTests {
    private func edited() -> EditRecipe {
        var r = EditRecipe()
        r.exposure = 0.5
        r.whites = -12
        r.curve = [CurvePoint(0, 0), CurvePoint(0.5, 0.6), CurvePoint(1, 1)]
        r.saturation = 15
        r.geometry = Geometry()
        r.geometry?.angle = 2
        r.grain = Grain(amount: 30, size: 60)
        return r
    }

    @Test("A preset keeps only its sections, over a fresh edit, and applies only them")
    func keepsItsSections() {
        let p = Preset(name: "Bright", sections: [.curve, .light], from: edited())
        #expect(p.sections == [.light, .curve])
        #expect(p.edit.exposure == 0.5 && p.edit.whites == -12 && p.edit.curve == edited().curve)
        #expect(p.edit.saturation == 0 && p.edit.geometry == nil && p.edit.grain == nil)
        var target = EditRecipe()
        target.saturation = -40
        target.grain = Grain(amount: 80, size: 20)
        p.apply(to: &target)
        #expect(target.exposure == 0.5 && target.saturation == -40 && target.grain == Grain(amount: 80, size: 20))
    }

    @Test("A preset goes out as the web's file and comes back the same")
    func roundTrip() throws {
        let p = Preset(name: "Warm / film", sections: [.wb, .light, .film, .curve, .color], from: edited())
        #expect(p.fileName == "Warm _ film.sidecar-preset.json")
        let data = try p.file()
        let o = try #require(try JSONDecoder().decode(JSONValue.self, from: data).object)
        #expect(o["format"]?.string == "tonality-preset" && o["version"]?.number == 1)
        #expect(o["sections"] == .array(["wb", "light", "film", "curve", "color"].map { .string($0) }))
        #expect(o["edit"]?["tone"]?["curve"] != nil)
        let (back, leftOut) = try Preset.read(data, fileName: p.fileName)
        #expect(back.name == p.name && back.sections == p.sections && leftOut.isEmpty)
        #expect(back.edit.exposure == p.edit.exposure && back.edit.curve == p.edit.curve && back.edit.grain == p.edit.grain)
    }

    @Test("A preset the web wrote opens: an older format, no name, and what the phone can't do named")
    func readsTheWebs() throws {
        let file = """
        {"format":"sidecar-preset","version":1,"sections":["light","depth","color"],
         "edit":{"exposure":{"ev":1},"saturation":25,"primaries":{"redHue":4},"haze":10}}
        """
        let (p, leftOut) = try Preset.read(Data(file.utf8), fileName: "Punchy.sidecar-preset.json")
        #expect(p.name == "Punchy" && p.sections == [.light, .depth, .color])
        #expect(p.edit.exposure == 1 && p.edit.saturation == 25 && p.edit.primaries?.redHue == 4 && p.edit.haze == 10)
        #expect(leftOut.isEmpty)
    }

    @Test("Files that aren't presets are refused in the web's words")
    func refuses() {
        func error(_ s: String) -> String? {
            do { _ = try Preset.read(Data(s.utf8), fileName: "x.json"); return nil } catch { return error.localizedDescription }
        }
        #expect(error("not json") == "x.json isn't a preset file.")
        #expect(error(#"{"format":"other","version":1,"edit":{},"sections":[]}"#) == "x.json isn't a Tonalité preset.")
        #expect(error(#"{"format":"tonality-preset","version":2,"edit":{},"sections":["light"]}"#) == "x.json was written by a newer Tonalité.")
        #expect(error(#"{"format":"tonality-preset","version":1,"edit":{},"sections":["sound"]}"#) == "x.json carries no section this Tonalité knows.")
    }
}
