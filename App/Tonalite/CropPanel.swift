// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Crop and straighten: the tool's controls, as Tonalité's CropSection (tonality-editor,
// web/src/lib/ui/sections/CropSection.svelte). The geometry is fitted by the model, which has the picture's size, so
// this panel only asks for changes; the crop itself is drawn on the photo (CropOverlay). Upright (Level, Vertical,
// Full) asks the model, which has the developed picture to find lines in (`EditorModel.upright`).
//
// A panorama is cropped in the view too (`EditorModel.looking`): a frame placed between the camera and the scene, whose
// controls are here in place of the straighten's and the keystone's, which it needs none of (FrameOverlay.swift).

import Develop
import SwiftUI

struct CropPanel: View {
    let model: EditorModel
    // The proportions fold into one pill (the owner, 2026-11-19, on the web): they are chosen once, and six pills
    // took two rows.
    @State private var choosing = false
    @State private var uprightNote = ""

    private struct Ratio: Identifiable {
        let label: String
        let value: Double
        var id: String { label }
    }

    private var geometry: Geometry { model.recipe.geometry ?? Geometry() }

    private var ratios: [Ratio] {
        [Ratio(label: "Free", value: 0), Ratio(label: "Original", value: model.originalRatio), Ratio(label: "1:1", value: 1),
         Ratio(label: "4:5", value: 4 / 5), Ratio(label: "3:2", value: 3 / 2), Ratio(label: "16:9", value: 16 / 9)]
    }

    private func isOn(_ r: Ratio) -> Bool {
        let g = geometry
        if r.value == 0 { return g.ratio == 0 }
        return abs(g.ratio - r.value) < 1e-3 || (r.label != "Original" && r.value != 1 && abs(g.ratio - 1 / r.value) < 1e-3)
    }

    /// What the folded pill says: the proportions chosen, the way round they are now (3:2 or 2:3).
    private var current: String {
        guard let r = ratios.first(where: isOn) else { return "Custom" }
        if r.value == 0 || r.label == "Original" || r.value == 1 { return r.label }
        let parts = r.label.split(separator: ":")
        return (geometry.ratio > 1) == (r.value > 1) ? r.label : "\(parts[1]):\(parts[0])"
    }

    private func once(_ change: @escaping (inout Geometry) -> Void) {
        model.setGeometry(change)
        model.commit()
    }

    var body: some View {
        let g = geometry
        VStack(alignment: .leading, spacing: 8) {
            if model.canLook { frameRow }
            Wrap(spacing: 6) {
                Button {
                    choosing.toggle()
                } label: {
                    // Icon and word together: the chip style shows a Label's icon alone.
                    HStack(spacing: 6) {
                        Image(systemName: "aspectratio").accessibilityHidden(true)
                        Text(current)
                    }
                }
                .chip(pressed: choosing)
                .accessibilityLabel("Proportions: \(current)")
                .accessibilityAddTraits(choosing ? .isSelected : [])
                .accessibilityIdentifier("crop.proportions")
                Button("⇄") { once { $0.ratio = 1 / g.ratio } }
                    .chip()
                    .disabled(g.ratio == 0 || g.ratio == 1)
                    .accessibilityLabel("Swap portrait and landscape")
                    .accessibilityIdentifier("crop.swap")
                if !model.looking {
                    Button("⟲ Left") { model.turn(by: -1) }
                        .chip()
                        .accessibilityLabel("Turn left")
                        .accessibilityIdentifier("crop.left")
                    Button("⟳ Right") { model.turn(by: 1) }
                        .chip()
                        .accessibilityLabel("Turn right")
                        .accessibilityIdentifier("crop.right")
                    Button("Mirror") { once { $0.flip.toggle() } }
                        .chip(pressed: g.flip)
                        .accessibilityAddTraits(g.flip ? .isSelected : [])
                        .accessibilityIdentifier("crop.mirror")
                }
            }
            if choosing {
                Wrap(spacing: 6) {
                    ForEach(ratios) { r in
                        let on = isOn(r)
                        Button(r.label) {
                            once { $0.ratio = r.value }
                            choosing = false
                        }
                        .chip(pressed: on)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("crop.ratio.\(r.label)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Crop proportions")
            }
            Wrap(spacing: 6) {
                // A frame stands upright by itself, and what it shows is no photo to find lines in.
                if g.pane == nil, !model.looking {
                    Text("Upright").font(.caption).foregroundStyle(Color.fg2)
                    ForEach(Upright.Mode.allCases, id: \.self) { mode in
                        Button(mode.rawValue.capitalized) { upright(mode) }
                            .chip()
                            .disabled(model.uprighting)
                            .accessibilityLabel("Upright: \(mode.rawValue.capitalized)")
                            .accessibilityIdentifier("crop.upright.\(mode.rawValue)")
                    }
                }
                // At the end of this row, which has room for it: the row above is full (the owner, 2026-11-19).
                Button("Reset") { model.resetGeometry() }
                    .chip()
                    .disabled(!(model.recipe.geometry?.isResettable ?? false))
                    .accessibilityLabel("Reset crop and straighten")
                    .accessibilityIdentifier("crop.reset")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(g.pane == nil && !model.looking ? "Upright" : "Reset")
            if model.uprighting {
                Text("Finding the photo's lines…").font(.footnote).foregroundStyle(Color.fg2)
            } else if model.workingOut {
                Text("Finding how the panorama lies from its straight lines…").font(.footnote).foregroundStyle(Color.fg2)
            } else if !uprightNote.isEmpty {
                Text(uprightNote).font(.footnote).foregroundStyle(Color.fg2)
            }
            if model.looking {
                looking
            } else {
                slider("Straighten", range: -45...45, step: 0.1, format: { "\(signed($0, decimals: 1))°" }, \.angle)
                slider("Vertical", range: -100...100, step: 1, format: { signed($0, decimals: 0) }, \.vertical)
                slider("Horizontal", range: -100...100, step: 1, format: { signed($0, decimals: 0) }, \.horizontal)
                slider("Aspect", range: -100...100, step: 1, format: { signed($0, decimals: 0) }, \.aspect)
                Text("Drag the frame's corners and edges to crop, or inside it to move it. Straighten and keystone keep the crop inside the photo.")
                    .font(.footnote).foregroundStyle(Color.fg2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    /// The frame in a panorama's view: placed, found again, taken away; or the way there.
    private var frameRow: some View {
        Wrap(spacing: 6) {
            if !model.looking {
                Button(geometry.pane == nil ? "Look around to crop" : "Adjust the frame in the view") {
                    model.lookAround(true, atFrame: true)
                }
                .chip()
                .disabled(model.workingOut)
                .accessibilityIdentifier("crop.look")
            } else if geometry.pane == nil {
                Button("Place a frame") { model.placeFrame() }
                    .chip()
                    .accessibilityIdentifier("frame.place")
            } else {
                Button("Find the frame") { model.faceFrame() }
                    .chip()
                    .accessibilityIdentifier("frame.find")
                Button("Remove the frame") { model.removeFrame() }
                    .chip()
                    .accessibilityIdentifier("frame.remove")
                Button("Show the result") { model.looking = false }
                    .chip()
                    .accessibilityIdentifier("frame.result")
            }
        }
    }

    /// The frame's curve, and what to do, while looking around.
    @ViewBuilder private var looking: some View {
        if let pane = geometry.pane {
            Wrap(spacing: 6) {
                shape("Flat", id: "flat", on: pane.arc == 0, hint: "Every straight line stays straight") { model.shapeFrame(flat: true) }
                shape("Curved", id: "curved", on: pane.arc == 100, hint: pane.curvesBothWays ? "Curves around you, sideways and up and down" : "Curves around you, sideways") { model.shapeFrame(flat: false) }
                shape("Automatic", id: "auto", on: pane.arc == nil, hint: "Flat, and curved when it is very wide") { model.shapeFrame(flat: nil) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("The frame's shape")
            ToneSlider(
                label: "Arc", accessibilityName: "Arc",
                value: Binding(get: { pane.curve * 100 }, set: { model.setArc($0) }),
                range: 0...100, step: 1, defaultValue: 0, format: { signed($0, decimals: 0) }, onCommit: model.commit)
            Text("Drag the frame's corners and edges to size it, its middle to move it, and anywhere else to look around. Flat keeps every straight line straight, up to 140° across. \(pane.curvesBothWays ? "Curved goes wider and higher and bows every line gently, sideways and up and down, as this sphere does." : "Curved goes wider and bows level lines, as the panorama does.") Arc is anything between.")
                .font(.footnote).foregroundStyle(Color.fg2).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Look where you want the picture, then place a frame: what is outside it is cropped, and what is inside is drawn with its lines straight. Reset gives it all back.")
                .font(.footnote).foregroundStyle(Color.fg2).fixedSize(horizontal: false, vertical: true)
        }
        if !model.aroundIsSaid, let around = model.around { lying(around) }
    }

    /// How the panorama lies, for one whose file doesn't say: as worked out, and set by hand until straight things look
    /// straight.
    @ViewBuilder private func lying(_ around: Surround) -> some View {
        Wrap(spacing: 6) {
            Text("Panorama").font(.caption).foregroundStyle(Color.fg2)
            ForEach(Surround.Projection.allCases, id: \.self) { p in
                Button(p.rawValue.capitalized) {
                    model.setLying(p)
                    lies()
                }
                .chip(pressed: around.projection == p)
                .accessibilityLabel("Panorama: \(p.rawValue)")
                .accessibilityAddTraits(around.projection == p ? .isSelected : [])
                .accessibilityIdentifier("lies.\(p.rawValue)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The panorama's projection")
        ToneSlider(
            label: "Width", accessibilityName: "Width of the panorama",
            value: Binding(get: { around.degreesAcross }, set: { model.setLying(degrees: $0) }),
            range: 20...360, step: 1, defaultValue: 360, format: { "\(Int($0.rounded()))°" }, onCommit: lies)
        ToneSlider(
            label: "Horizon", accessibilityName: "Horizon of the panorama",
            value: Binding(get: { (1 - around.level) * 100 }, set: { model.setLying(level: 1 - $0 / 100) }),
            range: 5...95, step: 0.5, defaultValue: 50, format: { "\($0.formatted(.number.precision(.fractionLength(1)))) %" }, onCommit: lies)
        Text(model.lying == .unsure
            ? "This photo doesn’t say how it was merged, and has too few straight lines to tell: this is a guess. Change these until straight things look straight."
            : model.lying == .found
                ? "This photo doesn’t say how it was merged: this was worked out from its straight lines. Change these if straight things don’t look straight."
                : "Set by you, and kept for this photo.")
            .font(.footnote).foregroundStyle(Color.fg2).fixedSize(horizontal: false, vertical: true)
    }

    /// The panorama's projection, width or horizon was set: kept with the photo, and the frame it moved with the edit.
    private func lies() {
        model.keepLying()
        model.commit()
    }

    private func shape(_ name: String, id: String, on: Bool, hint: String, _ choose: @escaping () -> Void) -> some View {
        Button(name, action: choose)
            .chip(pressed: on)
            .accessibilityLabel("Frame: \(name)")
            .accessibilityHint(hint)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("frame.shape.\(id)")
    }

    private func upright(_ mode: Upright.Mode) {
        uprightNote = ""
        Task {
            if !(await model.upright(mode)) { uprightNote = "Not enough straight lines in this photo for that." }
        }
    }

    /// One of the geometry's numbers on a Tonalité slider: each change refits the crop (`EditorModel.setGeometry`).
    /// The web's `term`s for these sliders (`geo-angle`, `geo-vertical`).
    private static let terms = ["Straighten": "crop", "Vertical": "keystone"]

    private func slider(
        _ label: String, range: ClosedRange<Double>, step: Double, format: @escaping (Double) -> String,
        _ field: WritableKeyPath<Geometry, Double>
    ) -> some View {
        let value = Binding(
            get: { (model.recipe.geometry ?? Geometry())[keyPath: field] },
            set: { v in model.setGeometry { $0[keyPath: field] = v } })
        return ToneSlider(
            label: LocalizedStringKey(label), accessibilityName: label, value: value, range: range, step: step,
            defaultValue: 0, bipolar: true, format: format, term: Self.terms[label], onCommit: model.commit)
    }
}
