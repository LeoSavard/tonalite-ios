// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The Masks tool (tonality-editor, web/src/lib/ui/MasksPanel.svelte): layers, each a mask (painted with the brush,
// drawn as a gradient or picked by colour, or made by a model: web/src/lib/modules/masks/Notice.svelte) and the
// light and colour it adds where it is. The masks only the server's models make (face and body skin, clothes, any
// camera's sky, depth) come with Server-assisted masks, and Refine edges with them. Not here yet, from the web: a colour
// range kept to skin (docs/PORT.md).

import Develop
import Server
import SwiftUI

struct MasksPanel: View {
    let model: EditorModel

    private static let temperatureTrack = [Color(hex: 0x5F7FB6), Color(hex: 0x9AA0A6), Color(hex: 0xC9A15F)]
    private static let tintTrack = [Color(hex: 0x6F9F6F), Color(hex: 0x9AA0A6), Color(hex: 0xB07AA6)]
    private static let hueTrack = stride(from: 0.0, through: 360, by: 60).map { Color(oklch: 0.7, 0.13, $0) }

    /// "Brush", "Not Brush", and a number after the first when a kind is used twice (the web's `label`: gradients
    /// count as one kind, linear or radial).
    static func label(_ masks: [MaskLayer], _ i: Int) -> String {
        let m = masks[i]
        let same = masks[..<i].filter { $0.mask == m.mask }.count
        return (m.invert ? "Not " : "") + m.kindLabel + (same > 0 ? " \(same + 1)" : "")
    }

    var body: some View {
        let masks = model.recipe.masks
        VStack(alignment: .leading, spacing: 0) {
            if !masks.isEmpty {
                Wrap {
                    ForEach(masks.indices, id: \.self) { i in
                        let on = model.maskSelected == i
                        Button(Self.label(masks, i)) { model.maskSelected = on ? nil : i }
                            .chip(pressed: on)
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("mask.\(i)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Mask layers")
                .padding(.vertical, 6)
            }
            if masks.count < MaskLayer.maxLayers {
                AddMenu(model: model)
            }
            ModelMaskNotice(model: model)
            if masks.isEmpty {
                Caption(text: "A mask chooses where an adjustment goes: painted with the brush, drawn as a gradient, or picked by colour. Each layer has its own light and colour, added to the edit's where its mask is.")
                    .padding(.top, 2)
            }
            if let i = model.maskSelected, masks.indices.contains(i) {
                LayerControls(model: model, i: i, layer: masks[i], name: Self.label(masks, i))
            }
        }
    }

    /// Add, in groups (the owner, 2026-12-21): Tools (brush, colour range), Gradients, People (the models' subject,
    /// skin, face and body skin, hair, clothes) and Features (depth, sky), each shown where it has something to add. A
    /// group opens with a tap and closes with a second, one open at a time; adding a mask closes it, the new layer's
    /// controls then below.
    private struct AddMenu: View {
        let model: EditorModel
        @State private var open: String?

        /// One choice of a group: a kind drawn on the phone, or a model's mask by its name.
        private enum Choice: Hashable {
            case drawn(MaskLayer.NewKind)
            case made(String)
            var label: String {
                switch self {
                case .drawn(let k): k.label
                case .made(let name): MaskLayer(mask: name).kindLabel
                }
            }
            var id: String {
                switch self {
                case .drawn(let k): k.rawValue
                case .made(let name): name
                }
            }
        }

        private static let people = ["subject", "skin", "face-skin", "body-skin", "hair", "clothes"]
        private static let features = ["depth", "sky"]

        private var groups: [(id: String, label: String, choices: [Choice])] {
            let made = model.modelMaskNames
            return [
                ("tools", "Tools", [.drawn(.brush), .drawn(.color)]),
                ("gradients", "Gradients", [.drawn(.linear), .drawn(.radial)]),
                // Each person's own mask after the rest (`person-1`…, the server's S-26), as the web lists them.
                ("people", "People", (Self.people.filter(made.contains) + made.filter { MaskLayer.person($0) != nil }).map(Choice.made)),
                ("features", "Features", Self.features.filter(made.contains).map(Choice.made)),
            ].filter { !$0.choices.isEmpty }
        }

        var body: some View {
            let groups = groups
            VStack(alignment: .leading, spacing: 0) {
                Wrap {
                    Text("Add").font(.subheadline).foregroundStyle(Color.fg2)
                    ForEach(groups, id: \.id) { g in
                        let on = open == g.id
                        Button {
                            open = on ? nil : g.id
                        } label: {
                            HStack(spacing: 4) {
                                Text(g.label)
                                Image(systemName: on ? "chevron.up" : "chevron.down").font(.caption2.weight(.semibold))
                            }
                        }
                        .chip(pressed: on)
                        .accessibilityLabel(g.label)
                        .accessibilityValue(on ? "Open" : "Closed")
                        .accessibilityHint(g.choices.map(\.label).joined(separator: ", "))
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("mask.group.\(g.id)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Add a mask")
                .padding(.vertical, 6)
                if let g = groups.first(where: { $0.id == open }) {
                    Wrap {
                        ForEach(g.choices, id: \.self) { c in
                            Button(c.label) { add(c) }
                                .chip()
                                .accessibilityLabel("Add \(c.label.lowercased())")
                                .accessibilityIdentifier("mask.add.\(c.id)")
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(g.label)
                    .padding(.leading, 12)
                    .padding(.bottom, 6)
                }
            }
        }

        private func add(_ c: Choice) {
            open = nil
            switch c {
            case .drawn(let k): model.addMask(k)
            case .made(let name): model.addModelMask(name)
            }
        }
    }

    /// Under Add (the web's masks module Notice): which models made the photo's masks, or that they are being made, or
    /// why they couldn't be. The iPhone's own photo has its masks made when it opens (Vision's subject, so that Subject
    /// is offered only where one was found); with a server that makes masks paired, "Server-assisted masks" asks for
    /// its, which arrive as a new branch of History (the owner, 2026-12-18). A photo on your server asks for the
    /// server's with the same button.
    private struct ModelMaskNotice: View {
        let model: EditorModel
        /// The web's order, and its words for each mask.
        private static let words = [
            "subject": "subject", "skin": "skin", "face-skin": "face", "body-skin": "body", "hair": "hair",
            "clothes": "clothes", "person": "each person", "depth": "depth", "sky": "sky",
        ]
        /// The order credits are listed in: each person's masks credited once, as "each person" (the web's Notice).
        private static let creditOrder = ["subject", "skin", "face-skin", "body-skin", "hair", "clothes", "person", "depth", "sky"]

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                switch model.modelMaskState {
                case .notAsked:
                    if model.isServerPhoto {
                        Button("Server-assisted masks") { model.askModelMasks() }
                            .chip()
                            .accessibilityIdentifier("mask.models")
                        Caption(text: "Your server finds the subject, sky, skin, hair and clothes in this photo with its models, as its editor does. Brush, gradients and colour ranges don't need them.")
                    }
                case .making:
                    Caption(text: model.isServerPhoto || model.usesServerMasks
                        ? "Your server is finding the subject, sky, skin, hair and clothes in this photo…"
                        : "Finding the subject, sky, skin and hair in this photo…")
                case .failed(let why):
                    Text("The masks couldn't be made: \(why)").font(.footnote).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { model.askModelMasks() }
                        .chip()
                        .accessibilityIdentifier("mask.models.retry")
                case .made(let names, let madeBy):
                    let credits = Self.credits(names: names, madeBy: madeBy)
                    if credits.isEmpty {
                        Caption(text: "No subject, sky, skin, hair or clothes found in this photo.")
                    }
                    ForEach(credits, id: \.model) { c in
                        Text("\(Text(c.model).foregroundStyle(Color.fg))\(Text(": \(c.masks)").foregroundStyle(Color.fg2))")
                            .font(.footnote)
                    }
                    // The faces your server's models found (the web's Notice: "N faces found.").
                    if let n = model.serverMaskSet?.faces.count, n > 0 {
                        Caption(text: "\(n) \(n == 1 ? "face" : "faces") found.")
                            .accessibilityIdentifier("mask.faces")
                    }
                }
                if model.usesServerMasks, let why = model.serverMasksMissing {
                    Text("This version uses your server's masks, which couldn't be read: \(why) The iPhone's own are shown meanwhile.")
                        .font(.footnote).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try again") { model.retryServerMasks() }
                        .chip()
                        .accessibilityIdentifier("mask.server.reread")
                } else if model.usesServerMasks, case .made = model.modelMaskState {
                    Caption(text: "This version uses your server's masks. Versions before \u{201C}Your server's masks\u{201D} in History use the iPhone's own.")
                }
                ServerAssistButton(model: model)
                // The server's own extras: Refine edges (the web's Notice), and forgetting the photo there.
                if model.refining {
                    Caption(text: "Your server is refining the subject's edge…")
                } else if model.offersRefine {
                    Button("Refine edges") { model.refineServerMasks() }
                        .chip()
                        .accessibilityIdentifier("mask.refine")
                        .accessibilityHint("Your server refines the subject's edge, hair and fur included, with its matting model")
                }
                if let why = model.refineFailed {
                    Text("The edge couldn't be refined: \(why)").font(.footnote).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.heldOnServer, case .made = model.modelMaskState, model.usesServerMasks {
                    Button("Forget this photo on your server") { model.forgetOnServer() }
                        .chip()
                        .accessibilityIdentifier("mask.server.forget")
                        .accessibilityHint("Your server keeps a photo for its masks a week after its last use; this removes it now")
                }
                // The photo's own depth; your server's is credited with its other masks above.
                if model.hasOwnDepth, let credit = model.depthCredit {
                    Caption(text: credit)
                }
            }
            .padding(.bottom, 6)
        }

        /// Each maker with the masks it made, in the web's order: "Apple's Vision: subject".
        static func credits(names: [String], madeBy: [String: String]) -> [(model: String, masks: String)] {
            var out: [(model: String, masks: [String])] = []
            let people = names.contains { MaskLayer.person($0) != nil }
            for name in creditOrder where name == "person" ? people : names.contains(name) {
                guard let maker = madeBy[name] else { continue }
                let word = words[name] ?? name
                if let i = out.firstIndex(where: { $0.model == maker }) { out[i].masks.append(word) } else { out.append((maker, [word])) }
            }
            return out.map { ($0.model, $0.masks.joined(separator: ", ")) }
        }
    }

    /// The selected layer's controls.
    private struct LayerControls: View {
        let model: EditorModel
        let i: Int
        let layer: MaskLayer
        let name: String
        @State private var band = 1
        @State private var mixerOpen = false
        @State private var curveOpen = false

        /// A binding onto one of the layer's numbers.
        private func value(_ path: WritableKeyPath<MaskLayer, Double>) -> Binding<Double> {
            Binding(get: { layer[keyPath: path] }, set: { v in model.setMask(i) { $0[keyPath: path] = v } })
        }

        var body: some View {
            HStack(spacing: 6) {
                Text(name).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg).lineLimit(1)
                Spacer(minLength: 4)
                Button("Show") { model.maskShown.toggle() }
                    .chip(pressed: model.maskShown)
                    .accessibilityAddTraits(model.maskShown ? .isSelected : [])
                    .accessibilityLabel("Show mask")
                    .accessibilityIdentifier("mask.show")
                Button("Invert") {
                    model.setMask(i) { $0.invert.toggle() }
                    model.commit()
                }
                .chip(pressed: layer.invert)
                .accessibilityAddTraits(layer.invert ? .isSelected : [])
                .accessibilityIdentifier("mask.invert")
                Button { model.removeMask(i) } label: { Image(systemName: "xmark").font(.footnote.weight(.medium)) }
                    .chip()
                    .accessibilityLabel("Remove \(name)")
                    .accessibilityIdentifier("mask.remove")
            }
            .padding(.vertical, 6)
            ToneSlider(
                label: "Amount", accessibilityName: "Mask amount", value: value(\.amount), range: 0...100,
                defaultValue: 100, format: { "\(Int($0.rounded())) %" }, term: "masks", onCommit: model.commit)
            edge
            if let g = layer.gradient, layer.mask == MaskLayer.gradientKind { shape(g) }
            if layer.mask == MaskLayer.colorKind { colours(layer.color ?? ColorRange()) }
            if layer.mask == "depth" { distance }
            brush
            SectionLabel(text: "Light")
            ToneSlider(
                label: "Exposure", accessibilityName: "Mask exposure", value: value(\.exposure), range: -4...4, step: 0.01,
                bipolar: true, format: { signed($0, decimals: 2) + " EV" }, onCommit: model.commit)
            ToneSlider(
                label: "Contrast", accessibilityName: "Mask contrast", value: value(\.contrast), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Highlights", accessibilityName: "Mask highlights", value: value(\.highlights), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Shadows", accessibilityName: "Mask shadows", value: value(\.shadows), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Whites", accessibilityName: "Mask whites", value: value(\.whites), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Blacks", accessibilityName: "Mask blacks", value: value(\.blacks), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            SectionLabel(text: "Colour")
            ToneSlider(
                label: "Temperature", accessibilityName: "Mask temperature", value: value(\.temperature), range: -100...100,
                bipolar: true, gradient: MasksPanel.temperatureTrack, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Tint", accessibilityName: "Mask tint", value: value(\.tint), range: -100...100,
                bipolar: true, gradient: MasksPanel.tintTrack, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Saturation", accessibilityName: "Mask saturation", value: value(\.saturation), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            DisclosureGroup(isExpanded: $mixerOpen) {
                BandSwatches(selected: $band) { !layer.mixer.bands[$0].isZero }
                let bandName = MixerBands.names[band]
                ForEach([("hue", \MixerBand.hue), ("saturation", \MixerBand.saturation), ("luminance", \MixerBand.luminance)], id: \.0) { word, field in
                    ToneSlider(
                        label: LocalizedStringKey("\(bandName) \(word)"), accessibilityName: "Mask \(bandName) \(word)",
                        value: value((\MaskLayer.mixer.bands[band]).appending(path: field)), range: -100...100,
                        bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
                }
                .id(band)
            } label: {
                Text(layer.mixer.isZero ? "Colour mixer" : "Colour mixer · edited").font(.footnote).foregroundStyle(Color.fg2)
            }
            .accessibilityIdentifier("mask.mixer")
            DisclosureGroup(isExpanded: $curveOpen) {
                CurveEditor(
                    points: Binding(
                        get: { layer.curve.isEmpty ? CurvePoint.identity : layer.curve },
                        set: { pts in model.setMask(i) { $0.curve = pts == CurvePoint.identity ? [] : pts } }),
                    onCommit: model.commit)
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
                HStack {
                    Spacer()
                    Button("Reset curve") {
                        model.setMask(i) { $0.curve = [] }
                        model.commit()
                    }
                    .controlButton(.quiet)
                    .disabled(!layer.hasCurve)
                }
            } label: {
                Text(layer.hasCurve ? "Curve · edited" : "Curve").font(.footnote).foregroundStyle(Color.fg2)
            }
            .accessibilityIdentifier("mask.curve")
            SectionLabel(text: "Detail")
            Caption(text: "Added to the Detail section's settings where this mask is; seen in the 1:1 loupe and in exports.")
            ToneSlider(
                label: "Sharpness", accessibilityName: "Mask sharpness", value: value(\.sharpness), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            ToneSlider(
                label: "Noise reduction", accessibilityName: "Mask noise reduction", value: value(\.noise), range: -100...100,
                bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
        }

        /// Change the layer's edge (the web's `setEdge`): an edge of no width is none; moving any control first gives
        /// it a width.
        /// The binding's setter is a closure written here, not a function value passed in: a function value given to
        /// `Binding(set:)` is converted to its `@isolated(any) @Sendable` type, a race Swift 6 warns of (and the
        /// conversion of a main-actor one crashes Swift 6.3's optimiser).
        private func setEdge(_ value: Double, _ change: @escaping @Sendable (inout MaskEdge, Double) -> Void) -> Binding<Double> {
            Binding(get: { value }, set: { [model, i] v in
                model.setMask(i) {
                    var next = $0.edge ?? MaskEdge(width: 0, feather: 100, shift: 0)
                    if next.width == 0 { next.width = 20 }
                    change(&next, v)
                    $0.edge = next.width > 0 ? next : nil
                }
            })
        }

        @ViewBuilder private var edge: some View {
            SectionLabel(text: "Edge")
            ToneSlider(
                label: "Edge width", accessibilityName: "Mask edge width",
                value: setEdge(layer.edge?.width ?? 0) { $0.width = $1 },
                range: 0...100, defaultValue: 0, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            if let e = layer.edge {
                ToneSlider(
                    label: "Feather", accessibilityName: "Mask edge feather",
                    value: setEdge(e.feather) { $0.feather = $1 },
                    range: 0...100, defaultValue: 100, format: { "\(Int($0.rounded())) %" }, onCommit: model.commit)
                ToneSlider(
                    label: "Shift", accessibilityName: "Mask edge shift",
                    value: setEdge(e.shift) { $0.shift = $1 },
                    range: -100...100, bipolar: true,
                    format: { v in
                        let n = Int(abs(v).rounded())
                        return n == 0 ? "0" : v < 0 ? "\(n) in" : "\(n) out"
                    },
                    onCommit: model.commit)
                Caption(text: "Width is how far the edge reaches; Feather how soft it is across that width; Shift moves it inward or outward.")
                    .padding(.top, 4)
            }
        }

        /// A depth layer's band of distance (the web's masks module LayerControls.svelte): Near edge, Far edge and
        /// Feather. No band is the map as it is, nearness all through.
        @ViewBuilder private var distance: some View {
            let r = layer.range ?? MaskRange(from: 0, to: 100, feather: 0)
            let set = { (value: Double, change: @escaping @Sendable (inout MaskRange, Double) -> Void) -> Binding<Double> in
                Binding(get: { value }, set: { [model, i] v in model.setMask(i) { var next = $0.range ?? r; change(&next, v); $0.range = next } })
            }
            SectionLabel(text: "Distance")
            Caption(text: "0 is the farthest part of the photo, 100 the nearest. Show the mask to see the band.")
            ToneSlider(
                label: "Near edge", accessibilityName: "Depth near edge", value: set(r.to) { $0.to = $1 },
                range: 0...100, defaultValue: 100, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            ToneSlider(
                label: "Far edge", accessibilityName: "Depth far edge", value: set(r.from) { $0.from = $1 },
                range: 0...100, defaultValue: 50, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            ToneSlider(
                label: "Feather", accessibilityName: "Depth feather", value: set(r.feather) { $0.feather = $1 },
                range: 0...50, defaultValue: 15, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
        }

        @ViewBuilder private func shape(_ g: MaskGradient) -> some View {
            SectionLabel(text: "Shape")
            switch g.kind {
            case .linear:
                Caption(text: "Full effect at the larger handle, none at the smaller, falling evenly between — as a graduated ND filter's density does. Drag either end, or the line to move both.")
            case .radial:
                Caption(text: "Full effect inside, fading to none at the outline. Drag the centre to move it, the handles to size and turn it; Invert puts the effect outside.")
                let axes = (g.axes.first ?? 0.25, g.axes.count > 1 ? g.axes[1] : 0.18)
                ToneSlider(
                    label: "Size", accessibilityName: "Gradient size",
                    value: Binding(get: { (axes.0 * 100).rounded() }, set: { v in
                        model.setMask(i) { $0.gradient?.axes = [v / 100, axes.1 * v / 100 / max(axes.0, 0.01)] }
                    }),
                    range: 1...100, defaultValue: 25, format: { "\(Int($0.rounded())) %" }, onCommit: model.commit)
                ToneSlider(
                    label: "Roundness", accessibilityName: "Gradient roundness",
                    value: Binding(get: { (axes.1 / max(axes.0, 0.01) * 100).rounded() }, set: { v in
                        model.setMask(i) { $0.gradient?.axes = [axes.0, axes.0 * v / 100] }
                    }),
                    range: 5...100, defaultValue: 72, format: { "\(Int($0.rounded())) %" }, onCommit: model.commit)
                ToneSlider(
                    label: "Angle", accessibilityName: "Gradient angle",
                    value: Binding(get: { g.angle }, set: { v in model.setMask(i) { $0.gradient?.angle = v } }),
                    range: -90...90, bipolar: true, format: { "\(signed($0, decimals: 0))°" }, onCommit: model.commit)
                ToneSlider(
                    label: "Feather", accessibilityName: "Gradient feather",
                    value: Binding(get: { g.feather }, set: { v in model.setMask(i) { $0.gradient?.feather = v } }),
                    range: 0...100, defaultValue: 50, format: { "\(Int($0.rounded())) %" }, onCommit: model.commit)
            }
        }

        @ViewBuilder private func colours(_ c: ColorRange) -> some View {
            SectionLabel(text: "Colours")
            LinearGradient(colors: MasksPanel.hueTrack, startPoint: .leading, endPoint: .trailing)
                .frame(height: 8).clipShape(Capsule()).accessibilityHidden(true)
                .padding(.bottom, 4)
            let set = { (value: Double, change: @escaping @Sendable (inout ColorRange, Double) -> Void) -> Binding<Double> in
                Binding(get: { value }, set: { [model, i] v in model.setMask(i) { var r = $0.color ?? ColorRange(); change(&r, v); $0.color = r } })
            }
            ToneSlider(
                label: "Hue", accessibilityName: "Range hue", value: set(c.hue) { $0.hue = $1 },
                range: 0...360, defaultValue: 55, format: { "\(Int($0.rounded()))°" }, onCommit: model.commit)
            ToneSlider(
                label: "Width", accessibilityName: "Range width", value: set(c.width) { $0.width = $1 },
                range: 5...180, defaultValue: 40, format: { "\(Int($0.rounded()))°" }, onCommit: model.commit)
            ToneSlider(
                label: "Saturation from", accessibilityName: "Range saturation from",
                value: set(c.saturation.first ?? 8) { $0.saturation = [$1, $0.saturation.count > 1 ? $0.saturation[1] : 60] },
                range: 0...100, defaultValue: 8, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            ToneSlider(
                label: "to", accessibilityName: "Range saturation to",
                value: set(c.saturation.count > 1 ? c.saturation[1] : 60) { $0.saturation = [$0.saturation.first ?? 8, $1] },
                range: 0...100, defaultValue: 60, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            ToneSlider(
                label: "Softness", accessibilityName: "Range softness", value: set(c.feather) { $0.feather = $1 },
                range: 1...40, defaultValue: 10, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            // The web's "Where: Anywhere / On skin", as one chip: tapped again it is Anywhere (the phone's rule).
            if model.modelMaskNames.contains("skin") {
                let on = c.within == "skin"
                Wrap {
                    Button("On skin") {
                        model.setMask(i) { $0.color?.within = on ? nil : "skin" }
                        model.commit()
                    }
                    .chip(pressed: on)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("mask.onSkin")
                }
                .padding(.top, 4)
                Caption(text: "On skin keeps the range to people.")
            }
            SectionLabel(text: "Uniformity")
            ToneSlider(
                label: "Hue", accessibilityName: "Uniformity hue",
                value: set(c.uniformityHue) { $0.uniformityHue = $1 },
                range: 0...100, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            ToneSlider(
                label: "Saturation", accessibilityName: "Uniformity saturation",
                value: set(c.uniformitySaturation) { $0.uniformitySaturation = $1 },
                range: 0...100, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            Caption(text: "Uniformity pulls the hue and saturation of what the range selects toward its centre, evening out blotches and redness while keeping lightness.")
                .padding(.top, 4)
            Caption(text: "Hue and saturation as the eye sees them (OKLab), judged after the white balance. It starts on skin tones. Show the mask to see what it picks.")
                .padding(.top, 4)
        }

        /// Paint and Erase; the chosen one tapped again turns the brush off (the phone's rule for a choice that can
        /// be none, where the web has an Off chip).
        @ViewBuilder private var brush: some View {
            SectionLabel(text: "Brush")
            Wrap {
                ForEach([false, true], id: \.self) { erase in
                    let on = model.brush.erase == erase
                    Button(erase ? "Erase" : "Paint") { model.brush.erase = on ? nil : erase }
                        .chip(pressed: on)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier(erase ? "brush.erase" : "brush.paint")
                }
                if !layer.strokes.isEmpty {
                    Button("Clear strokes") {
                        model.setMask(i) { $0.strokes = [] }
                        model.commit()
                    }
                    .chip()
                    .accessibilityIdentifier("brush.clear")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Brush")
            if model.brush.erase != nil {
                Caption(text: "One finger paints; two pinch and pan.").padding(.top, 4)
                ToneSlider(
                    label: "Size", accessibilityName: "Brush size",
                    value: Binding(get: { model.brush.size }, set: { model.brush.size = $0 }),
                    range: 0...100, defaultValue: 50, format: { "\(Int($0.rounded()))" })
                ToneSlider(
                    label: "Feather", accessibilityName: "Brush feather",
                    value: Binding(get: { model.brush.feather }, set: { model.brush.feather = $0 }),
                    range: 0...100, defaultValue: 50, format: { "\(Int($0.rounded())) %" })
                ToneSlider(
                    label: "Flow", accessibilityName: "Brush flow",
                    value: Binding(get: { model.brush.flow }, set: { model.brush.flow = $0 }),
                    range: 1...100, defaultValue: 100, format: { "\(Int($0.rounded())) %" })
            }
        }
    }
}

extension Color {
    /// An OKLCh colour (lightness 0…1, chroma, hue in degrees), as CSS's `oklch()`, in sRGB.
    init(oklch l: Double, _ c: Double, _ h: Double) {
        let a = c * cos(h * .pi / 180), b = c * sin(h * .pi / 180)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let (lc, mc, sc) = (l_ * l_ * l_, m_ * m_ * m_, s_ * s_ * s_)
        let r = 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
        let g = -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
        let bl = -0.0041960863 * lc - 0.7034186147 * mc + 1.7076127010 * sc
        self.init(.sRGBLinear, red: max(r, 0), green: max(g, 0), blue: max(bl, 0))
    }
}

/// "Server-assisted masks" for the iPhone's own photo: the button, then the photo going to the server and its
/// masks being made, or why they couldn't be. Pressing it is the person's ask: nothing leaves the phone before.
struct ServerAssistButton: View {
    let model: EditorModel

    var body: some View {
        switch model.serverMaskAsk {
        case .idle:
            if model.offersServerMasks, model.modelMaskState != .making {
                Button("Server-assisted masks") { model.askServerAssistedMasks() }
                    .chip()
                    .accessibilityIdentifier("mask.server")
                    .accessibilityHint("Sends this photo to your server, unless it has it already, for the masks its models make")
                Caption(text: "Your server finds the subject, sky, skin, hair, clothes and depth with its models, finer than the iPhone can. The photo goes to it only if it hasn't it already, and is kept there a week. The masks arrive as a new branch of History, from the original, with your edit made again on them.")
            }
        case .sending:
            Caption(text: "Sending this photo to your server…")
        case .making:
            Caption(text: "Your server is finding the subject, sky, skin, hair and clothes in this photo…")
        case .failed(let why):
            Text("Your server's masks couldn't be made: \(why)").font(.footnote).foregroundStyle(Color.danger)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") { model.askServerAssistedMasks() }
                .chip()
                .accessibilityIdentifier("mask.server.retry")
        }
    }
}
