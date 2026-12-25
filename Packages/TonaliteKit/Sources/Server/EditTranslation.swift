// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The phone's recipe as the server's edit (tonality-editor, crates/color/src/params.rs: `EditParams`, camelCase JSON,
// as a photo's sidecar and a clip's grade hold it), and back. Process 2 is the server's develop math, so each field
// maps one for one; the units are the same but for Whites and Blacks, which the server stores as the white and black
// points in stops (`tone.whiteEv`, `tone.blackEv`; the web's `edit-view.ts` reads the sliders from them as here).
// The edit is kept as a JSON tree: whatever the phone doesn't know (a field of a newer server, a tool the phone
// hasn't yet) stays in it untouched, so an edit that went through the phone loses nothing (docs/DESIGN.md, "The
// edit format").

import ColorScience
import Develop
import Foundation

/// A JSON value, as the tree an edit is kept in.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var number: Double? { if case .number(let n) = self { n } else { nil } }
    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var object: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }
    public var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
    public var isNull: Bool { self == .null }

    public subscript(key: String) -> JSONValue? { object?[key] }
}

/// The server's edit (`EditParams`): a JSON tree, read into the phone's recipe and written from it.
public struct ServerEdit: Codable, Equatable, Sendable {
    /// The server's `PROCESS_VERSION` the phone writes (its S-30: "14 throughout"): whites and blacks are offsets from
    /// the camera's points (`CAMERA_POINTS_VERSION`, 12), as the phone's process 2 has them (`Tone.cameraWhiteEV`); a
    /// ProRAW's own tone map is on unless the edit says otherwise (13); Clarity is calibrated to the common range
    /// (`CLARITY_VERSION`, 14), as the recipe's process 3 has it.
    public static let processVersion = 14
    /// The server's process version from which a ProRAW's own tone map is on unless the edit says otherwise
    /// (`CAMERA_TONE_MAP_VERSION`, its S-25). It differs from 12 by that alone.
    public static let cameraToneMapVersion = 13
    /// The server's process version from which Clarity is calibrated to the common range (`CLARITY_VERSION`, its
    /// S-28): the recipe's process 3 (`EditRecipe.clarityProcess`). It differs from 13 by that alone.
    public static let clarityVersion = 14
    /// What a server that doesn't say (`Capabilities.Build.processVersion` absent: older than its S-30) writes.
    public static let unsaidProcessVersion = 12

    /// The process version a recipe is written at. 14 for every edit (the server's S-30), but one: an edit whose
    /// Clarity is the one from before 14 (the recipe's process 2) and not 0 keeps the version it was read at, 12 or
    /// 13 (12 when it came from nowhere), so the server renders the Clarity the phone shows. With Clarity at 0 the
    /// two Clarities are the same picture, and 14 is written; the ProRAW tone map, the one other difference, is
    /// written as a field where it isn't 14's default.
    public static func version(for r: EditRecipe, over base: ServerEdit?) -> Int {
        guard !r.clarityCalibrated, (r.presence?.clarity ?? 0) != 0 else { return processVersion }
        return base?.processVersionRead == cameraToneMapVersion ? cameraToneMapVersion : unsaidProcessVersion
    }

    /// The process version the edit was saved at, where it says.
    public var processVersionRead: Int? { tree["processVersion"]?.number.map { Int($0) } }

    /// A ProRAW's own tone map, as the server resolves it (`EditParams::camera_tone_map`): the edit's `cameraToneMap`,
    /// else on for an edit at process version 13 or later and off for one saved before (today's server, at 12: off).
    public var cameraToneMap: Bool {
        tree["cameraToneMap"]?.bool ?? ((processVersionRead ?? 0) >= Self.cameraToneMapVersion)
    }
    /// Where the Whites slider reads 0, in stops over grey: the server's `DEFAULT_WHITE_EV` (the web's `WHITE_ZERO_EV`).
    public static let whiteZeroEV = 3.63
    /// Where Blacks reads 0: `DEFAULT_BLACK_EV`.
    public static let blackZeroEV = -8.0

    public var tree: [String: JSONValue]

    public init(tree: [String: JSONValue] = [:]) { self.tree = tree }

    public init(from decoder: Decoder) throws {
        tree = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(tree)
    }

    public static func decoded(_ data: Data) throws -> ServerEdit { try JSONDecoder().decode(ServerEdit.self, from: data) }

    /// JSON with sorted keys: the same edit is the same bytes.
    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    // MARK: Recipe → edit

    /// The recipe written over `base` (an edit the server sent, whose other fields are kept), or over nothing.
    public init(_ r: EditRecipe, over base: ServerEdit? = nil) {
        var t = base?.tree ?? [:]
        // 14, unless the recipe's Clarity is the one from before (`version(for:over:)`).
        let version = Self.version(for: r, over: base)
        t["processVersion"] = .number(Double(version))
        t["exposure"] = .object(Self.set(t["exposure"], ["ev": .number(r.exposure)]))
        var tone: [String: JSONValue] = [
            "contrast": .number(1 + r.contrast / 100),
            "whiteEv": .number(Self.whiteZeroEV - r.whites * 2 / 100),
            "blackEv": .number(Self.blackZeroEV - r.blacks * 3 / 100),
            "curve": .array(r.curve.map { .array([.number($0.x), .number($0.y)]) }),
            "perChannel": .number(r.perChannel), "toWhite": .number(r.toWhite), "gamutMap": .number(r.gamutMap),
        ]
        // Left out at 0, as the server leaves them.
        tone["highlights"] = r.highlights == 0 ? nil : .number(r.highlights)
        tone["shadows"] = r.shadows == 0 ? nil : .number(r.shadows)
        var toneTree = Self.set(t["tone"], tone)
        if r.highlights == 0 { toneTree["highlights"] = nil }
        if r.shadows == 0 { toneTree["shadows"] = nil }
        t["tone"] = .object(toneTree)
        // Left out when all three are 0, as the web leaves it.
        if let p = r.presence, !p.isZero {
            t["presence"] = .object(Self.set(t["presence"], [
                "texture": .number(p.texture), "clarity": .number(p.clarity), "dehaze": .number(p.dehaze),
            ]))
        } else {
            t["presence"] = nil
        }
        // Left out when it does nothing, as the web leaves it; the radius and iterations ride along.
        if let d = r.detail, !d.isNoop {
            t["detail"] = .object(Self.set(t["detail"], [
                "sharpenAmount": .number(d.sharpenAmount), "sharpenRadius": .number(d.sharpenRadius),
                "sharpenIterations": .number(Double(d.sharpenIterations)),
                "denoiseLuminance": .number(d.denoiseLuminance), "denoiseChroma": .number(d.denoiseChroma),
            ]))
        } else if var d = t["detail"]?.object {
            // Turned off on the phone: the server's radius and iterations stay, the amounts go to 0.
            for key in ["sharpenAmount", "denoiseLuminance", "denoiseChroma"] where d[key] != nil { d[key] = .number(0) }
            t["detail"] = .object(d)
        }
        // The lens correction and the defringe: left out when off, as the web leaves them.
        if let l = r.lens {
            t["lens"] = .object(Self.set(t["lens"], [
                "profile": .string(l.profile), "distortion": .number(l.distortion),
                "lateralCa": .number(l.lateralCa), "vignetting": .number(l.vignetting),
            ]))
        } else {
            t["lens"] = nil
        }
        if let d = r.defringe, !d.isZero {
            t["defringe"] = .object(Self.set(t["defringe"], [
                "purple": .number(d.purple), "purpleHue": .array(d.purpleHue.map { .number($0) }),
                "green": .number(d.green), "greenHue": .array(d.greenHue.map { .number($0) }),
            ]))
        } else {
            t["defringe"] = nil
        }
        // Lens blur and haze by distance: left out when none, as the web leaves them.
        if let b = r.lensBlur {
            t["lensBlur"] = .object(Self.set(t["lensBlur"], [
                "amount": .number(b.amount), "focus": .number(b.focus), "range": .number(b.range),
            ]))
        } else {
            t["lensBlur"] = nil
        }
        t["haze"] = r.haze == 0 ? nil : .number(r.haze)
        // The spots, as the server's `Spot`; left out when there are none.
        t["spots"] = r.spots.isEmpty ? nil : .array(r.spots.map { s in
            .object([
                "kind": .string(s.kind.rawValue), "at": .array(s.at.map { .number($0) }), "from": .array(s.from.map { .number($0) }),
                "radius": .number(s.radius), "feather": .number(s.feather), "opacity": .number(s.opacity),
            ])
        })
        // The mask layers, as the server's `MaskAdjustment`: each written over the layer it was read from when the
        // kind is the same, so what the phone doesn't render of it (an edge, a depth layer's band) is kept; left out
        // when there are none.
        let wereLayers = t["masks"]?.array ?? []
        let stored = Self.storedLayers(for: r.masks, in: wereLayers)
        t["masks"] = r.masks.isEmpty ? nil : .array(r.masks.enumerated().map { i, m in
            .object(Self.maskLayer(m, over: stored[i].map { wereLayers[$0] }))
        })
        // A film negative, as the server's `Negative`; left out for a positive.
        t["negative"] = r.negative.map { n in
            .object(["base": .array(n.base.map { .number($0) }), "gamma": .number(n.gamma)])
        }
        // The LUT, as the server's `LookLut`; left out when there is none.
        t["lut"] = r.lut.map { l in
            .object(["id": .string(l.id), "name": .string(l.name), "amount": .number(l.amount), "space": .string(l.space.rawValue)])
        }
        if let w = r.whiteBalance {
            t["whiteBalance"] = .object(Self.set(t["whiteBalance"], ["mode": .string("custom"), "temperatureK": .number(w.temperature), "tint": .number(w.tint)]))
        } else {
            t["whiteBalance"] = .object(Self.set(t["whiteBalance"], ["mode": .string("asShot")]))
        }
        // The camera profile by its name (`"file"`), left out for the camera's matrices alone, as the server writes
        // it. A form the recipe didn't read (not a name) stays as it was: it is the server's to keep.
        if let profile = r.cameraProfile {
            t["cameraProfile"] = .string(profile)
        } else if t["cameraProfile"]?.string != nil {
            t["cameraProfile"] = nil
        }
        t["saturation"] = .number(r.saturation)
        t["vibrance"] = .number(r.vibrance)
        var mixer = t["mixer"]?.object ?? [:]
        for (name, band) in zip(Mixer.bandNames, r.mixer.bands) {
            mixer[name] = .object(["hue": .number(band.hue), "saturation": .number(band.saturation), "luminance": .number(band.luminance)])
        }
        // Where a RAW's bands act (`Mixer::scene`, `EditRecipe.mixerScene`): the scene's light, the phone's own and
        // what the web sets when a mixer is first moved, or after the tones, an older edit's. (A developed file's is
        // in OKLab after the tones on both, whatever `scene` says.) A mask layer's follows it. Left as it was while
        // nothing moves, and absent when false, as the server writes it.
        if !r.mixer.isZero || r.masks.contains(where: { !$0.mixer.isZero }) {
            mixer["scene"] = r.mixerScene ? .bool(true) : nil
        }
        t["mixer"] = .object(mixer)
        // All six back at 0 leaves `primaries` out, as the web's Mixer does.
        if let p = r.primaries, !p.isZero {
            t["primaries"] = .object([
                "redHue": .number(p.redHue), "redSaturation": .number(p.redSaturation),
                "greenHue": .number(p.greenHue), "greenSaturation": .number(p.greenSaturation),
                "blueHue": .number(p.blueHue), "blueSaturation": .number(p.blueSaturation),
            ])
        } else {
            t["primaries"] = nil
        }
        let g = r.grading
        t["colorGrading"] = .object(Self.set(t["colorGrading"], [
            "shadows": Self.wheel(g.shadows), "midtones": Self.wheel(g.midtones), "highlights": Self.wheel(g.highlights),
            "global": Self.wheel(g.global), "blending": .number(g.blending), "balance": .number(g.balance),
        ]))
        if let f = r.film {
            var film = Self.set(t["film"], ["amount": .number(f.amount), "interlayer": .number(f.interlayer)])
            film["halation"] = f.halation == 0 ? nil : .number(f.halation)
            // A colour stock and the scene's light, left out at their defaults, as the server writes them.
            film["stock"] = f.stock.isEmpty ? nil : .string(f.stock)
            film["light"] = f.light == "daylight" ? nil : .string(f.light)
            t["film"] = .object(film)
        } else {
            t["film"] = nil
        }
        if let m = r.monochrome {
            var mono = Self.set(t["monochrome"], ["film": .string(m.film), "filter": .string(m.filter)])
            // The server leaves each default out; a kept value that is now the default goes too.
            mono["light"] = m.light == "daylight" ? nil : .string(m.light)
            mono["developer"] = m.developer == "standard" ? nil : .string(m.developer)
            mono["development"] = m.development == 0 ? nil : .number(m.development)
            mono["process"] = m.process.isEmpty ? nil : .string(m.process)
            t["monochrome"] = .object(mono)
        } else {
            t["monochrome"] = nil
        }
        if let gr = r.grain {
            var grain = Self.set(t["grain"], ["amount": .number(gr.amount), "size": .number(gr.size)])
            grain["layered"] = gr.layered ? .bool(true) : nil
            t["grain"] = .object(grain)
        } else {
            t["grain"] = nil
        }
        // The channels, as the server's `Channels`; left out at rest.
        if let c = r.channels, !c.isAtRest {
            t["channels"] = .object(Self.set(t["channels"], [
                "alpha": .string(c.alpha.rawValue), "green": .string(c.green.rawValue), "red": .string(c.red.rawValue),
                "blue": .string(c.blue.rawValue), "off": .array(c.off.map { .string($0.rawValue) }), "stage": .string(c.stage.rawValue),
                "background": .object([
                    "hue": .number(c.background.hue), "saturation": .number(c.background.saturation),
                    "luminance": .number(c.background.luminance),
                ]),
                "fill": .bool(c.fill),
            ]))
        } else {
            t["channels"] = nil
        }
        if let g = r.geometry, g.pane == nil {
            // Field for field: the names and units are the server's (`Geometry`).
            t["geometry"] = .object([
                "rotate": .number(Double(g.rotate)), "flip": .bool(g.flip), "angle": .number(g.angle),
                "vertical": .number(g.vertical), "horizontal": .number(g.horizontal), "aspect": .number(g.aspect),
                "crop": .object(["left": .number(g.crop.left), "top": .number(g.crop.top), "right": .number(g.crop.right), "bottom": .number(g.crop.bottom)]),
                "ratio": .number(g.ratio),
            ])
        } else {
            // Nor a crop made in the view of a panorama (`Pane`, docs/PEER.md P-68): the server has no such pane yet,
            // and the crop beside it is of what the pane shows, not of the picture. The server's copy stays whole.
            t["geometry"] = nil
        }
        // A ProRAW's own tone map: written to an edit at 13 or later, whose server knows the field (its S-25), where it
        // isn't what an absent one resolves to there (on), or the edit had it; at 12 the server has no such field.
        if version >= Self.cameraToneMapVersion, t["cameraToneMap"] != nil || !r.cameraToneMap {
            t["cameraToneMap"] = .bool(r.cameraToneMap)
        }
        tree = t
    }

    /// A layer as the server's `MaskAdjustment`, over what was stored for it: the fields past `tint` left out at
    /// their defaults, as the server writes them.
    private static func maskLayer(_ m: MaskLayer, over was: JSONValue?) -> [String: JSONValue] {
        var o = set(was, [
            "mask": .string(m.mask), "invert": .bool(m.invert), "amount": .number(m.amount), "exposure": .number(m.exposure),
            "contrast": .number(m.contrast), "saturation": .number(m.saturation), "temperature": .number(m.temperature),
            "tint": .number(m.tint),
        ])
        o["whites"] = m.whites == 0 ? nil : .number(m.whites)
        o["blacks"] = m.blacks == 0 ? nil : .number(m.blacks)
        o["sharpness"] = m.sharpness == 0 ? nil : .number(m.sharpness)
        o["noise"] = m.noise == 0 ? nil : .number(m.noise)
        o["curve"] = m.curve.isEmpty ? nil : .array(m.curve.map { .array([.number($0.x), .number($0.y)]) })
        o["edge"] = m.edge.map {
            .object(set(was?["edge"], ["width": .number($0.width), "feather": .number($0.feather), "shift": .number($0.shift)]))
        }
        o["range"] = m.range.map {
            .object(set(was?["range"], ["from": .number($0.from), "to": .number($0.to), "feather": .number($0.feather)]))
        }
        // A mixer that moves nothing is left out, as the server leaves it.
        if m.mixer.isZero {
            o["mixer"] = nil
        } else {
            var mixer = was?["mixer"]?.object ?? [:]
            for (name, band) in zip(Mixer.bandNames, m.mixer.bands) {
                mixer[name] = .object(["hue": .number(band.hue), "saturation": .number(band.saturation), "luminance": .number(band.luminance)])
            }
            o["mixer"] = .object(mixer)
        }
        func point(_ p: [Double]) -> JSONValue { .array(p.map { .number($0) }) }
        o["gradient"] = m.gradient.map { g in
            switch g.kind {
            case .linear: .object(["kind": .string("linear"), "from": point(g.from), "to": point(g.to)])
            case .radial:
                .object(["kind": .string("radial"), "centre": point(g.centre), "axes": point(g.axes),
                         "angle": .number(g.angle), "feather": .number(g.feather)])
            }
        }
        if let c = m.color {
            var range = set(was?["color"], [
                "hue": .number(c.hue), "width": .number(c.width), "saturation": point(c.saturation), "feather": .number(c.feather),
            ])
            range["uniformityHue"] = c.uniformityHue == 0 ? nil : .number(c.uniformityHue)
            range["uniformitySaturation"] = c.uniformitySaturation == 0 ? nil : .number(c.uniformitySaturation)
            range["within"] = c.within.map { .string($0) }
            o["color"] = .object(range)
        } else {
            o["color"] = nil
        }
        o["strokes"] = m.strokes.isEmpty ? nil : .array(m.strokes.map { s in
            .object(["erase": .bool(s.erase), "radius": .number(s.radius), "feather": .number(s.feather), "flow": .number(s.flow),
                     "points": .array(s.points.map(point))])
        })
        return o
    }

    /// Which stored layer each of the recipe's layers was read from: first one it reads as exactly (a layer that
    /// didn't change, wherever it moved when another was removed), then, for one that changed, the stored layer in
    /// its place if it is of the same kind and not taken. Nil for a new layer.
    private static func storedLayers(for layers: [MaskLayer], in stored: [JSONValue]) -> [Int?] {
        let read = stored.map(maskLayer)
        var taken = Set<Int>()
        var out = [Int?](repeating: nil, count: layers.count)
        for (i, m) in layers.enumerated() {
            if let j = read.indices.first(where: { !taken.contains($0) && read[$0] == m }) {
                out[i] = j
                taken.insert(j)
            }
        }
        for (i, m) in layers.enumerated() where out[i] == nil {
            if i < read.count, !taken.contains(i), read[i]?.mask == m.mask {
                out[i] = i
                taken.insert(i)
            }
        }
        return out
    }

    /// A layer from the server's `MaskAdjustment`.
    private static func maskLayer(_ v: JSONValue) -> MaskLayer? {
        guard let name = v["mask"]?.string else { return nil }
        var m = MaskLayer(mask: name)
        m.invert = v["invert"]?.bool ?? false
        m.amount = v["amount"]?.number ?? 100
        m.exposure = v["exposure"]?.number ?? 0
        m.contrast = v["contrast"]?.number ?? 0
        m.saturation = v["saturation"]?.number ?? 0
        m.temperature = v["temperature"]?.number ?? 0
        m.tint = v["tint"]?.number ?? 0
        m.whites = v["whites"]?.number ?? 0
        m.blacks = v["blacks"]?.number ?? 0
        m.sharpness = v["sharpness"]?.number ?? 0
        m.noise = v["noise"]?.number ?? 0
        m.curve = (v["curve"]?.array ?? []).compactMap { p in
            guard let a = p.array, a.count == 2, let x = a[0].number, let y = a[1].number else { return nil }
            return CurvePoint(x, y)
        }
        if let mixer = v["mixer"]?.object {
            m.mixer.bands = Mixer.bandNames.map { name in
                let b = mixer[name]
                return MixerBand(hue: b?["hue"]?.number ?? 0, saturation: b?["saturation"]?.number ?? 0, luminance: b?["luminance"]?.number ?? 0)
            }
        }
        if let e = v["edge"], !e.isNull {
            m.edge = MaskEdge(width: e["width"]?.number ?? 20, feather: e["feather"]?.number ?? 100, shift: e["shift"]?.number ?? 0)
        }
        if let r = v["range"], !r.isNull {
            m.range = MaskRange(from: r["from"]?.number ?? 0, to: r["to"]?.number ?? 100, feather: r["feather"]?.number ?? 0)
        }
        func point(_ p: JSONValue?, _ fallback: [Double]) -> [Double] {
            let a = p?.array?.compactMap(\.number) ?? []
            return a.count == 2 ? a : fallback
        }
        if let g = v["gradient"], !g.isNull {
            if g["kind"]?.string == "radial" {
                m.gradient = .radial(
                    centre: point(g["centre"], [0.5, 0.5]), axes: point(g["axes"], [0.25, 0.18]),
                    angle: g["angle"]?.number ?? 0, feather: g["feather"]?.number ?? 50)
            } else {
                m.gradient = .linear(from: point(g["from"], [0.5, 0.2]), to: point(g["to"], [0.5, 0.55]))
            }
        }
        if let c = v["color"], !c.isNull {
            var range = ColorRange()
            range.hue = c["hue"]?.number ?? 55
            range.width = c["width"]?.number ?? 40
            range.saturation = point(c["saturation"], [8, 60])
            range.feather = c["feather"]?.number ?? 10
            range.uniformityHue = c["uniformityHue"]?.number ?? 0
            range.uniformitySaturation = c["uniformitySaturation"]?.number ?? 0
            range.within = c["within"]?.string
            m.color = range
        }
        m.strokes = (v["strokes"]?.array ?? []).map { s in
            Stroke(
                erase: s["erase"]?.bool ?? false, radius: s["radius"]?.number ?? 0.05, feather: s["feather"]?.number ?? 0.5,
                flow: s["flow"]?.number ?? 1,
                points: (s["points"]?.array ?? []).compactMap { p in
                    let a = p.array?.compactMap(\.number) ?? []
                    return a.count == 2 ? a : nil
                })
        }
        return m
    }

    private static func set(_ existing: JSONValue?, _ fields: [String: JSONValue]) -> [String: JSONValue] {
        var o = existing?.object ?? [:]
        for (k, v) in fields { o[k] = v }
        return o
    }

    private static func wheel(_ w: GradeWheel) -> JSONValue {
        .object(["hue": .number(w.hue), "saturation": .number(w.saturation), "luminance": .number(w.luminance)])
    }

    // MARK: Edit → recipe

    /// The recipe the phone renders from this edit: each field the phone knows, read as the web's sliders read it;
    /// the rest stays in `tree`. `missing` names what the phone can't render of it (docs/PARITY.md: an edit with a
    /// field the phone lacks is not to be rendered as something it isn't).
    public var recipe: EditRecipe {
        var r = EditRecipe()
        let t = tree
        // The edit's own choice where it has one; absent, as the server resolves it: on at 13 or later, off before
        // (`cameraToneMap`). The phone writes 14 with the field where it is off, so an edit read at 12 keeps its
        // picture there.
        // An empty edit is a new one (a photo the server has no edit for), at the server's current version: on.
        if !t.isEmpty { r.cameraToneMap = cameraToneMap }
        // Clarity as the edit's version says: from 14 the new one (process 3); before, the old (process 2), but where
        // Clarity is 0, which renders the same under either and is written back at 14.
        let clarity = t["presence"]?["clarity"]?.number ?? 0
        if (processVersionRead ?? Self.unsaidProcessVersion - 1) < Self.clarityVersion, clarity != 0 { r.process = 2 }
        r.exposure = t["exposure"]?["ev"]?.number ?? 0
        let tone = t["tone"]
        if let c = tone?["contrast"]?.number { r.contrast = (c - 1) * 100 }
        r.highlights = tone?["highlights"]?.number ?? 0
        r.shadows = tone?["shadows"]?.number ?? 0
        if let w = tone?["whiteEv"]?.number { r.whites = (Self.whiteZeroEV - w) / 2 * 100 }
        if let b = tone?["blackEv"]?.number { r.blacks = (Self.blackZeroEV - b) / 3 * 100 }
        if let points = tone?["curve"]?.array {
            let curve = points.compactMap { p -> CurvePoint? in
                guard let a = p.array, a.count == 2, let x = a[0].number, let y = a[1].number else { return nil }
                return CurvePoint(x, y)
            }
            if curve.count >= 2 { r.curve = curve }
        }
        // Absent is 0 on the server (an edit saved before the field existed); the pad's start is for a new edit only.
        r.perChannel = tone?["perChannel"]?.number ?? 0
        r.toWhite = tone?["toWhite"]?.number ?? 0
        r.gamutMap = tone?["gamutMap"]?.number ?? 0
        if let wb = t["whiteBalance"], wb["mode"]?.string == "custom" {
            r.whiteBalance = WhiteBalance(temperature: wb["temperatureK"]?.number ?? 5500, tint: wb["tint"]?.number ?? 0)
        }
        r.cameraProfile = t["cameraProfile"]?.string
        if let p = t["presence"], !p.isNull {
            let presence = Presence(
                texture: p["texture"]?.number ?? 0, clarity: p["clarity"]?.number ?? 0, dehaze: p["dehaze"]?.number ?? 0)
            r.presence = presence.isZero ? nil : presence
        }
        if let d = t["detail"], !d.isNull {
            let detail = Detail(
                sharpenAmount: d["sharpenAmount"]?.number ?? 0, sharpenRadius: d["sharpenRadius"]?.number ?? 1,
                sharpenIterations: Int((d["sharpenIterations"]?.number ?? 10).rounded()),
                denoiseLuminance: d["denoiseLuminance"]?.number ?? 0, denoiseChroma: d["denoiseChroma"]?.number ?? 0)
            r.detail = detail.isNoop ? nil : detail
        }
        if let l = t["lens"], !l.isNull {
            r.lens = Lens(
                profile: l["profile"]?.string ?? "", distortion: l["distortion"]?.number ?? 100,
                lateralCa: l["lateralCa"]?.number ?? 100, vignetting: l["vignetting"]?.number ?? 100)
        }
        if let d = t["defringe"], !d.isNull {
            var defringe = Defringe(purple: d["purple"]?.number ?? 0, green: d["green"]?.number ?? 0)
            if let h = d["purpleHue"]?.array?.compactMap(\.number), h.count == 2 { defringe.purpleHue = h }
            if let h = d["greenHue"]?.array?.compactMap(\.number), h.count == 2 { defringe.greenHue = h }
            r.defringe = defringe.isZero ? nil : defringe
        }
        // The server's `LensBlur` defaults (serde's, for a field left out): 50, 100, 10.
        if let b = t["lensBlur"], !b.isNull {
            r.lensBlur = LensBlur(
                amount: b["amount"]?.number ?? 50, focus: b["focus"]?.number ?? 100, range: b["range"]?.number ?? 10)
        }
        r.haze = t["haze"]?.number ?? 0
        if let spots = t["spots"]?.array {
            r.spots = spots.compactMap { s in
                guard let at = s["at"]?.array?.compactMap(\.number), at.count == 2 else { return nil }
                let from = s["from"]?.array?.compactMap(\.number)
                return Spot(
                    kind: SpotKind(rawValue: s["kind"]?.string ?? "heal") ?? .heal, at: at, from: from?.count == 2 ? from! : at,
                    radius: s["radius"]?.number ?? 0.02, feather: s["feather"]?.number ?? 0, opacity: s["opacity"]?.number ?? 100)
            }
        }
        r.masks = (t["masks"]?.array ?? []).compactMap(Self.maskLayer)
        r.negative = t["negative"].flatMap { n -> Negative? in
            guard n.object != nil else { return nil }
            let base = n["base"]?.array?.compactMap(\.number) ?? []
            return Negative(base: base.count == 3 ? base : [1, 1, 1], gamma: n["gamma"]?.number ?? 0.6)
        }
        r.lut = t["lut"].flatMap { l in
            l["id"]?.string.map { id in
                LookLut(
                    id: id, name: l["name"]?.string ?? "", amount: l["amount"]?.number ?? 100,
                    space: l["space"]?.string.flatMap(LutSpace.init(rawValue:)) ?? .srgb)
            }
        }
        r.saturation = t["saturation"]?.number ?? 0
        r.vibrance = t["vibrance"]?.number ?? 0
        if let mixer = t["mixer"]?.object {
            r.mixer.bands = Mixer.bandNames.map { name in
                let b = mixer[name]
                return MixerBand(hue: b?["hue"]?.number ?? 0, saturation: b?["saturation"]?.number ?? 0, luminance: b?["luminance"]?.number ?? 0)
            }
            // An edit whose mixer moves without `scene` keeps its bands after the tones; one that moves nothing yet
            // goes on the scene's light when first moved, as the web's editor does. A mask layer's bands follow the
            // global flag on the web (`mask_add` adds them to `local.mixer`, read where `Mixer::scene` says), so an
            // edit whose layers move bands without `scene` keeps them after the tones too: the whole-develop vectors
            // showed the phone putting them on the scene's light (2026-12-22).
            r.mixerScene = mixer["scene"]?.bool == true || r.mixer.isZero
        }
        if t["mixer"]?["scene"]?.bool != true, r.masks.contains(where: { !$0.mixer.isZero }) { r.mixerScene = false }
        if let p = t["primaries"], !p.isNull {
            let read = Primaries(
                redHue: p["redHue"]?.number ?? 0, redSaturation: p["redSaturation"]?.number ?? 0,
                greenHue: p["greenHue"]?.number ?? 0, greenSaturation: p["greenSaturation"]?.number ?? 0,
                blueHue: p["blueHue"]?.number ?? 0, blueSaturation: p["blueSaturation"]?.number ?? 0)
            r.primaries = read.isZero ? nil : read
        }
        if let g = t["colorGrading"] {
            r.grading.shadows = Self.wheel(g["shadows"])
            r.grading.midtones = Self.wheel(g["midtones"])
            r.grading.highlights = Self.wheel(g["highlights"])
            r.grading.global = Self.wheel(g["global"])
            r.grading.blending = g["blending"]?.number ?? 50
            r.grading.balance = g["balance"]?.number ?? 0
        }
        if let f = t["film"], !f.isNull {
            r.film = Film(
                amount: f["amount"]?.number ?? 100, interlayer: f["interlayer"]?.number ?? 45,
                halation: f["halation"]?.number ?? 0, stock: f["stock"]?.string ?? "",
                light: f["light"]?.string ?? "daylight")
        }
        if let m = t["monochrome"], !m.isNull {
            var mono = Monochrome(film: m["film"]?.string ?? "panchromatic", filter: m["filter"]?.string ?? "none")
            mono.light = m["light"]?.string ?? "daylight"
            mono.developer = m["developer"]?.string ?? "standard"
            mono.development = m["development"]?.number ?? 0
            mono.process = m["process"]?.string ?? ""
            r.monochrome = mono
        }
        if let g = t["grain"], !g.isNull {
            var grain = Grain(amount: g["amount"]?.number ?? 40, size: g["size"]?.number ?? 50)
            grain.layered = g["layered"]?.bool ?? false
            r.grain = grain
        }
        if let c = t["channels"], !c.isNull {
            var channels = Channels()
            for k in Channels.columns { channels[k] = c[k.rawValue]?.string.flatMap(Channel.init) ?? k }
            channels.off = (c["off"]?.array ?? []).compactMap { $0.string.flatMap(Channel.init) }
            channels.stage = c["stage"]?.string.flatMap(ChannelStage.init) ?? .picture
            let b = c["background"]
            channels.background = Backdrop(
                hue: b?["hue"]?.number ?? 0, saturation: b?["saturation"]?.number ?? 0, luminance: b?["luminance"]?.number ?? 0)
            channels.fill = c["fill"]?.bool ?? true
            r.channels = channels
        }
        if let g = t["geometry"], !g.isNull {
            var geo = Geometry()
            geo.rotate = Int(g["rotate"]?.number ?? 0)
            geo.flip = g["flip"]?.bool ?? false
            geo.angle = g["angle"]?.number ?? 0
            geo.vertical = g["vertical"]?.number ?? 0
            geo.horizontal = g["horizontal"]?.number ?? 0
            geo.aspect = g["aspect"]?.number ?? 0
            let c = g["crop"]
            geo.crop = Crop(left: c?["left"]?.number ?? 0, top: c?["top"]?.number ?? 0, right: c?["right"]?.number ?? 1, bottom: c?["bottom"]?.number ?? 1)
            geo.ratio = g["ratio"]?.number ?? 0
            r.geometry = geo
        }
        return r
    }

    private static func wheel(_ v: JSONValue?) -> GradeWheel {
        GradeWheel(hue: v?["hue"]?.number ?? 0, saturation: v?["saturation"]?.number ?? 0, luminance: v?["luminance"]?.number ?? 0)
    }

    /// The black-and-white stock the edit names (the server's `Need::Stock`, from `Monochrome.film` when it is no
    /// film class): the edit renders as it was made only where that stock's file is (`StockLibrary`).
    public var stock: String? {
        guard let m = tree["monochrome"], !m.isNull, let film = m["film"]?.string else { return nil }
        return Monochrome.classes.contains(film) ? nil : film
    }

    /// `missing`'s word for a stock: black and white's whose file isn't here, or a colour one not yet read.
    public static let filmStockLabel = "Film stock"

    /// The colour stock the edit's film names (`film.stock`), rendered spectrally from the server's model and profile.
    public var colourStockID: String? {
        guard let id = tree["film"]?.object?["stock"]?.string, !id.isEmpty else { return nil }
        return id
    }

    /// `missing`'s word for the camera profile.
    public static let cameraProfileLabel = "Camera profile"

    /// The edit renders with the camera profile the photo's file carries (`cameraProfile: "file"`): missing only
    /// until the phone has read it from the server (`ServerClient.cameraProfile`).
    public var asksFileProfile: Bool { tree["cameraProfile"]?.string == EditRecipe.fileProfile }

    /// The masks a layer can be on that the phone renders on a server's photo: drawn, picked, or the subject, which
    /// Vision finds in any picture. The phone's sky, skin and hair come from the iPhone's own mattes, which a proxy
    /// from the server doesn't carry; depth from the photo's own depth map, where it has one (`phoneMasks(depth:)`).
    static let phoneMasks: Set<String> = ["brush", "gradient", "color", "subject"]

    static func phoneMasks(depth: Bool) -> Set<String> { depth ? phoneMasks.union(["depth"]) : phoneMasks }

    /// This edit with what `missing` names taken out (the web's `EditParams::without`): what "Edit without" saves, as
    /// a new version, so the photo shows as it then is. Everything else is kept as it was.
    /// `depth`: whether the photo has a depth map, as `missing` was given it.
    public func without(_ labels: Set<String>, depth: Bool = false) -> ServerEdit {
        var t = tree
        func drop(_ key: String) { t[key] = nil }
        if labels.contains("Lens") { drop("lens") }
        if labels.contains("Lens blur") { drop("lensBlur") }
        if labels.contains(Self.cameraProfileLabel) { drop("cameraProfile") }
        if labels.contains("Haze") { drop("haze") }
        if var film = t["film"]?.object {
            if labels.contains(Self.filmStockLabel) { film["stock"] = nil }
            t["film"] = .object(film)
        }
        if var layers = t["masks"]?.array {
            if labels.contains("Masks from models") {
                layers = layers.filter { Self.phoneMasks(depth: depth).contains($0["mask"]?.string ?? "") }.map { l in
                    guard var o = l.object, var c = o["color"]?.object, c["within"] != nil else { return l }
                    c["within"] = nil
                    o["color"] = .object(c)
                    return .object(o)
                }
            }
            layers = layers.map { l in
                guard var o = l.object else { return l }
                if labels.contains("Mask curve") { o["curve"] = nil }
                if labels.contains("Mask colour mixer") { o["mixer"] = nil }
                if labels.contains("Mask range") { o["range"] = nil }
                if labels.contains("Mask edge") { o["edge"] = nil }
                if labels.contains("Mask detail") { o["sharpness"] = nil; o["noise"] = nil }
                return .object(o)
            }
            t["masks"] = layers.isEmpty ? nil : .array(layers)
        }
        var out = self
        out.tree = t
        return out
    }

    /// The phone's recipe of an edit without what `labels` names: what "Edit without" keeps, beside `without` for the
    /// server's form. The recipe holds the lens correction, lens blur, haze and the mask layers as the server's edit
    /// had them, and a save writes the recipe over the server's form (`init(_:over:)`): taken out of the server's form
    /// alone, they came back with the next save, and the edit stayed held back (the owner's NEF, 2026-12-19: its
    /// lensfun correction), and so do the camera profile and a colour stock.
    public static func recipe(_ recipe: EditRecipe, without labels: Set<String>, depth: Bool = false) -> EditRecipe {
        var r = recipe
        if labels.contains(cameraProfileLabel) { r.cameraProfile = nil }
        if labels.contains(filmStockLabel), r.film?.stock.isEmpty == false { r.film?.stock = "" }
        if labels.contains("Lens"), r.lens?.profile != "dng" { r.lens = nil }
        if labels.contains("Lens blur") { r.lensBlur = nil }
        if labels.contains("Haze") { r.haze = 0 }
        if labels.contains("Masks from models") {
            r.masks = r.masks.filter { phoneMasks(depth: depth).contains($0.mask) }.map { m in
                var m = m
                m.color?.within = nil
                return m
            }
        }
        return r
    }

    /// What the phone can't render of this edit, by the server's names (`tonality_color::needs`), for a RAW: a field
    /// set to something other than its default. Empty: the recipe renders the whole edit, given the files it names (a
    /// LUT's table, and a black-and-white stock's model: `missing(raw:stocks:)` judges that one), and for a photo
    /// without a depth map, so lens blur and haze by distance are named: `missing(raw:stocks:depth:)` with the
    /// photo's.
    public var missing: [String] { missing(raw: true, stocks: nil) }

    /// What the phone can't render of this edit, on a RAW (`raw`) or a developed file (the phone renders the same of
    /// both since a RAW's mixer after the tones, 2026-12-15; `raw` stays for the callers), with the files at hand:
    /// `stocks` holds the ids of the black-and-white stocks this iPhone has (`StockLibrary`). A stock renders from its
    /// file, so the edit's stock is missing ("Film stock") exactly when its file is: the web doesn't show an edit
    /// whose stock the install lacks until the file is imported or the edit goes on without it (`needs.rs`,
    /// `stocks.ts`'s `isMissing`).
    /// `slides`: the colour stocks (`film.stock`) the phone renders as the server does: it has the stock's model and
    /// profile (the server's, `ServerClient.filmStock`), or the server said it can't profile the stock, where it too
    /// renders the film's per-channel curves. A colour stock is never missing under black and white or on a developed
    /// file, which take its place on the server too.
    /// `depth`: whether the photo has a depth map (a portrait's, photo mode's LiDAR). Lens blur and haze by distance
    /// render from it, so they are missing ("Lens blur", "Haze") exactly when the photo has none, as the web holds
    /// such an edit back without its `depth` module.
    /// `masks`: the models' masks this photo has on the phone beyond Vision's subject (your server's, read: sky,
    /// skin, hair, clothes…), so layers on them and a colour range kept to skin render.
    /// `lenses`: the lens profiles the phone has for this photo beyond a DNG's own (the server's, sent as opcodes:
    /// `ServerRender.lensProfile`), so a correction set against one of them renders.
    /// `cameraProfile`: whether the phone renders the file's camera profile for this photo as the server does: it has
    /// the profile (the server's, `ServerClient.cameraProfile`), or the server said the file carries none, where the
    /// server too renders with the camera's matrices. A developed file's is never missing: the server leaves it out
    /// of one. Any other profile than the file's (`EditRecipe.fileProfile`) the phone doesn't know.
    public func missing(raw: Bool = true, stocks: Set<String>? = nil, depth: Bool = false, masks: Set<String> = [],
                        lenses: Set<String> = [], cameraProfile: Bool = false, slides: Set<String> = []) -> [String] {
        var out: [String] = []
        let t = tree
        func on(_ key: String, _ label: String) { if let v = t[key], !v.isNull { out.append(label) } }
        func nonZero(_ v: JSONValue?) -> Bool { (v?.number ?? 0) != 0 }
        // The phone reads a DNG's own profile; the server's tables (Sony's, Fujifilm's, lensfun) it has not.
        if let l = t["lens"], !l.isNull, let p = l["profile"]?.string, p != "dng", !lenses.contains(p) { out.append("Lens") }
        if !depth { on("lensBlur", "Lens blur") }
        if let p = t["cameraProfile"], !p.isNull, p.string != EditRecipe.fileProfile || (raw && !cameraProfile) {
            out.append(Self.cameraProfileLabel)
        }
        if !depth, nonZero(t["haze"]) { out.append("Haze") }
        // Masks: the brush, gradients, colour ranges, the subject and, with the photo's map, depth (`phoneMasks`)
        // render here, with a layer's curve, mixer, detail, edge and band; the server's other models' masks, not yet.
        let layers = t["masks"]?.array ?? []
        func any(_ test: (JSONValue) -> Bool) -> Bool { layers.contains(where: test) }
        func set(_ v: JSONValue?) -> Bool { v.map { !$0.isNull } ?? false }
        let renders = Self.phoneMasks(depth: depth).union(masks)
        if any({ l in !renders.contains(l["mask"]?.string ?? "") || (l["color"]?["within"]?.string).map { !renders.contains($0) } ?? false }) {
            out.append("Masks from models")
        }
        let mono = t["monochrome"].map { !$0.isNull } ?? false
        let colourStock = colourStockID.map { raw && !mono && !slides.contains($0) } ?? false
        let stockAbsent = stock.map { id in stocks.map { !$0.contains(id) } ?? false } ?? false
        if colourStock || stockAbsent { out.append(Self.filmStockLabel) }
        return out
    }
}
