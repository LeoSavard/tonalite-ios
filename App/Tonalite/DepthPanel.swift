// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Lens blur and haze by distance (tonality-editor, web/src/lib/modules/depth/DepthSection.svelte and
// web/src/lib/tools/depth/Panel.svelte; its DESIGN.md §15, "Depth effects"), in Effects. The web's depth comes from the
// server's model, asked for with the photo's other masks; on the phone it is the photo's own (a Portrait's, or the
// LiDAR's Tonalité's camera keeps in its DNG), read when this tool opens. A photo without one gets your server's, with
// its other masks (Server-assisted masks, the owner's ask of 2026-12-19), where a server that makes them is paired.

import Develop
import SwiftUI

struct DepthPanel: View {
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.depthState {
            case .notRead, .reading:
                Caption(text: "Reading how far everything in this photo is…")
                    .padding(.vertical, 6)
            case .none:
                Caption(text: "Lens blur and haze by distance need to know how far everything is, and this photo has no depth map: a Portrait has one, and so does a photo from Tonalité's camera with Depth on."
                        + (model.offersServerMasks ? " Your server can make one, with its other masks." : ""))
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("depth.none")
                ServerAssistButton(model: model)
            case .read(let source):
                controls(source: source)
            }
        }
        .task { model.readDepth() }
        .onDisappear { model.pickingFocus = false }
    }

    @ViewBuilder private func controls(source: String) -> some View {
        let blur = model.recipe.lensBlur ?? LensBlur(amount: 0, focus: 100, range: 10)
        Caption(text: model.depthCredit ?? "")
            .padding(.top, 6)
            .accessibilityIdentifier("depth.source")
        SectionLabel(text: "Lens blur")
        ToneSlider(
            label: "Amount", accessibilityName: "Lens blur amount",
            value: Binding(get: { blur.amount }, set: { v in setBlur { $0.amount = v } }),
            range: 0...100, format: { "\(Int($0.rounded()))" }, term: "depth-effects", onCommit: model.commit)
        if blur.amount > 0 {
            HStack {
                Text("Focus").font(.footnote).foregroundStyle(Color.fg2)
                Spacer()
                Button("Tap to focus") { model.pickingFocus.toggle() }
                    .chip(pressed: model.pickingFocus)
                    .accessibilityAddTraits(model.pickingFocus ? .isSelected : [])
                    .accessibilityIdentifier("depth.pick")
            }
            .padding(.vertical, 4)
            if model.pickingFocus {
                Caption(text: "Tap what should be sharp. Tap the button again to cancel.")
            }
            ToneSlider(
                label: "Focus distance", accessibilityName: "Focus distance",
                // The edit keeps nearness (100 the nearest), as the web's; a distance grows to the right (the owner,
                // 2026-12-24: "the slider to adjust the focus distance is backwards").
                value: Binding(get: { 100 - blur.focus }, set: { v in setBlur { $0.focus = 100 - v } }),
                range: 0...100, defaultValue: 0, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            ToneSlider(
                label: "Depth of field", accessibilityName: "Depth of field",
                value: Binding(get: { blur.range }, set: { v in setBlur { $0.range = v } }),
                range: 0...100, defaultValue: 10, format: { "\(Int($0.rounded()))" }, onCommit: model.commit)
            Caption(text: "Focus distance runs from the nearest part of the photo (0) to the farthest (100). Depth of field is how much around it stays sharp.")
                .padding(.top, 4)
        }
        SectionLabel(text: "Atmosphere")
        ToneSlider(
            label: "Haze", accessibilityName: "Haze",
            value: Binding(get: { model.recipe.haze }, set: { model.recipe.haze = $0 }),
            range: -100...100, bipolar: true, format: { signed($0, decimals: 0) }, onCommit: model.commit)
        Caption(text: "More haze the farther things are, toward the colour of the distance; below 0 it is taken away.")
            .padding(.top, 4)
    }

    /// The web's `setBlur`: no blur is no field, so the edit reads as one made before lens blur existed.
    private func setBlur(_ change: (inout LensBlur) -> Void) {
        var next = model.recipe.lensBlur ?? LensBlur(amount: 0, focus: 100, range: 10)
        change(&next)
        model.recipe.lensBlur = next.amount > 0 ? next : nil
    }
}
