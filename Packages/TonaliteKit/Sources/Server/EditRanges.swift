// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The range each develop control offers, for every number of an edit a slider sets (tonality-editor,
// crates/color/src/ranges.rs `RANGES`, `clamp_value`; its S-75). The server keeps every saved edit to it and names what
// it kept (`clamped`); the phone keeps what it takes in from a file to the same, and knows a corrected answer by it.
// The table is held to the server's copy, `contract/server/edit-ranges.json`, by `EditRangesTests`.
//
// A path is the field's in the edit as it is saved: `[]` any item of a list, `*` any key of an object. A value in its range
// is never touched; one outside goes to the nearer end or, for one that goes round (a hue, a quarter turn), back by
// whole turns. Not in it, as on the server: what no slider sets (curve points, the crop, positions, a brush).

import Develop
import Foundation

public enum EditRanges {
    public struct Range: Equatable, Sendable {
        public let min, max: Double
        /// For a value that goes round: one outside is brought back by whole turns of this.
        public let period: Double?

        init(_ min: Double, _ max: Double, period: Double? = nil) { (self.min, self.max, self.period) = (min, max, period) }

        func keep(_ x: Double) -> Double {
            if x >= min, x <= max { return x }
            guard let period else { return Swift.min(Swift.max(x, min), max) }
            let r = (x - min).truncatingRemainder(dividingBy: period)
            return min + (r < 0 ? r + period : r)
        }
    }

    public static let table: [String: Range] = [
        "channels.background.hue": .init(0, 360, period: 360),
        "channels.background.luminance": .init(0, 100),
        "channels.background.saturation": .init(0, 100),
        "colorGrading.*.hue": .init(0, 360, period: 360),
        "colorGrading.*.luminance": .init(-100, 100),
        "colorGrading.*.saturation": .init(0, 100),
        "colorGrading.balance": .init(-100, 100),
        "colorGrading.blending": .init(0, 100),
        "defringe.green": .init(0, 100),
        "defringe.greenHue[]": .init(0, 360, period: 360),
        "defringe.purple": .init(0, 100),
        "defringe.purpleHue[]": .init(0, 360, period: 360),
        "detail.denoiseChroma": .init(0, 100),
        "detail.denoiseLuminance": .init(0, 100),
        "detail.sharpenAmount": .init(0, 100),
        "detail.sharpenRadius": .init(0.5, 2),
        "exposure.ev": .init(-5, 5),
        "film.amount": .init(0, 100),
        "film.halation": .init(0, 100),
        "film.interlayer": .init(0, 100),
        "geometry.angle": .init(-45, 45),
        "geometry.aspect": .init(-100, 100),
        "geometry.horizontal": .init(-100, 100),
        "geometry.rotate": .init(0, 3, period: 4),
        "geometry.vertical": .init(-100, 100),
        "grain.amount": .init(0, 100),
        "grain.size": .init(0, 100),
        "haze": .init(-100, 100),
        "lens.distortion": .init(0, 200),
        "lens.lateralCa": .init(0, 200),
        "lens.vignetting": .init(0, 200),
        "lensBlur.amount": .init(0, 100),
        "lensBlur.focus": .init(0, 100),
        "lensBlur.range": .init(0, 100),
        "lut.amount": .init(0, 100),
        "masks[].amount": .init(0, 100),
        "masks[].blacks": .init(-100, 100),
        "masks[].color.feather": .init(1, 40),
        "masks[].color.hue": .init(0, 360, period: 360),
        "masks[].color.saturation[]": .init(0, 100),
        "masks[].color.uniformityHue": .init(0, 100),
        "masks[].color.uniformitySaturation": .init(0, 100),
        "masks[].color.width": .init(5, 180),
        "masks[].contrast": .init(-100, 100),
        "masks[].edge.feather": .init(0, 100),
        "masks[].edge.shift": .init(-100, 100),
        "masks[].edge.width": .init(0, 100),
        "masks[].exposure": .init(-4, 4),
        "masks[].gradient.feather": .init(0, 100),
        "masks[].mixer.*.hue": .init(-100, 100),
        "masks[].mixer.*.luminance": .init(-100, 100),
        "masks[].mixer.*.saturation": .init(-100, 100),
        "masks[].noise": .init(-100, 100),
        "masks[].range.feather": .init(0, 50),
        "masks[].range.from": .init(0, 100),
        "masks[].range.to": .init(0, 100),
        "masks[].saturation": .init(-100, 100),
        "masks[].sharpness": .init(-100, 100),
        "masks[].temperature": .init(-100, 100),
        "masks[].tint": .init(-100, 100),
        "masks[].whites": .init(-100, 100),
        "mixer.*.hue": .init(-100, 100),
        "mixer.*.luminance": .init(-100, 100),
        "mixer.*.saturation": .init(-100, 100),
        "monochrome.development": .init(-2, 2),
        "negative.gamma": .init(0.3, 1.5),
        "presence.clarity": .init(-100, 100),
        "presence.dehaze": .init(-100, 100),
        "presence.texture": .init(-100, 100),
        "primaries.*": .init(-100, 100),
        "saturation": .init(-100, 100),
        "spots[].feather": .init(0, 100),
        "spots[].opacity": .init(0, 100),
        "spots[].radius": .init(0.002, 0.1),
        "tone.blackEv": .init(-11, -5),
        "tone.contrast": .init(0.3, 2),
        "tone.gamutMap": .init(0, 100),
        "tone.highlights": .init(-100, 100),
        "tone.perChannel": .init(0, 100),
        "tone.shadows": .init(-100, 100),
        "tone.toWhite": .init(0, 100),
        "tone.whiteEv": .init(1.63, 5.63),
        "vibrance": .init(-100, 100),
        "whiteBalance.temperatureK": .init(2000, 12000),
        "whiteBalance.tint": .init(-150, 150),
    ]

    /// The table's paths as steps, in the paths' order.
    private static let steps: [([String], Range)] = table.sorted { $0.key < $1.key }.map { path, range in
        (path.split(separator: ".").flatMap { part -> [String] in
            var key = String(part), lists: [String] = []
            while key.hasSuffix("[]") { key.removeLast(2); lists.append("[]") }
            return [key] + lists
        }, range)
    }

    /// An edit as JSON kept to the ranges, and what was outside: by path, each list's index in it (`masks[1].exposure`).
    /// With nothing outside, the edit as it was.
    public static func keep(_ tree: [String: JSONValue]) -> (tree: [String: JSONValue], clamped: [String]) {
        var v = JSONValue.object(tree), out: [String] = []
        for (steps, range) in steps { v = visit(v, steps[...], "", range, &out) }
        return out.isEmpty ? (tree, []) : (v.object ?? tree, out)
    }

    private static func visit(_ v: JSONValue, _ steps: ArraySlice<String>, _ at: String, _ range: Range, _ out: inout [String]) -> JSONValue {
        guard let step = steps.first else {
            guard let x = v.number, x.isFinite else { return v }
            let kept = range.keep(x)
            if kept == x { return v }
            out.append(at)
            return .number(kept)
        }
        let rest = steps.dropFirst()
        func named(_ key: String) -> String { at.isEmpty ? key : at + "." + key }
        switch (step, v) {
        case ("[]", .array(let items)):
            return .array(items.enumerated().map { i, x in visit(x, rest, at + "[\(i)]", range, &out) })
        case ("*", .object(var o)):
            for k in o.keys.sorted() { o[k] = visit(o[k]!, rest, named(k), range, &out) }
            return .object(o)
        case (_, .object(var o)):
            guard let x = o[step] else { return v }
            o[step] = visit(x, rest, named(step), range, &out)
            return .object(o)
        default:
            return v
        }
    }
}

extension ServerEdit {
    /// This edit kept to the sliders' ranges, and the fields that were outside.
    public var inRange: (edit: ServerEdit, clamped: [String]) {
        let (kept, clamped) = EditRanges.keep(tree)
        return clamped.isEmpty ? (self, []) : (ServerEdit(tree: kept), clamped)
    }
}

extension EditRecipe {
    /// This edit as the server keeps it when it is saved: the same where every value is in its slider's range.
    public var inRange: EditRecipe {
        let (kept, clamped) = ServerEdit(self).inRange
        return clamped.isEmpty ? self : kept.recipe
    }
}
