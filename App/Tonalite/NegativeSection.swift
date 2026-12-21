// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A scanned film negative (tonality-editor, web/src/lib/modules/film/FilmSection.svelte; its DESIGN.md §7,
// "Negatives"): inverted by its density, its base picked from the rebate, its contrast γ. Shown under B&W and film's
// Film type menu when Film negative is chosen there (the owner, 2026-12-21: the web's Film negative chip and its "This
// photo is a scan of a negative" row folded into the menu). The edit keeps a negative apart from the look, so a negative
// is rendered in colour, as colour film or as black and white: chosen here, a second tap going back to colour. A RAW
// only; the menu doesn't offer it for a developed file, as the web shows nothing for one.

import Develop
import SwiftUI

struct NegativeSection: View {
    let model: EditorModel

    var body: some View {
        let look = model.look
        VStack(alignment: .leading, spacing: 0) {
            Wrap {
                Button("Pick the film base") { model.pickingBase.toggle() }
                    .chip(pressed: model.pickingBase)
                    .accessibilityAddTraits(model.pickingBase ? .isSelected : [])
                    .accessibilityIdentifier("negative.base")
                InfoButton(term: "negative", label: "Film negative")
            }
            .padding(.vertical, 6)
            ToneSlider(
                label: "Film contrast (γ)", accessibilityName: "Film contrast",
                value: Binding(get: { model.recipe.negative?.gamma ?? 0.6 }, set: { model.recipe.negative?.gamma = $0 }),
                range: 0.3...1.5, step: 0.01, defaultValue: 0.6, format: { String(format: "%.2f", $0) }, term: "negative", onCommit: model.commit)
            Caption(text: model.pickingBase
                ? "Tap the film between frames, or its unexposed edge."
                : "Inverted by density: the base (the clear film, orange mask and all) is divided out and γ, the film's contrast, undone. Colour negative is about 0.6. Set the white balance on something grey afterwards.")
                .padding(.top, 6)
            SectionLabel(text: "Rendered as")
            Wrap {
                chip("Colour film", on: look == .film, id: "negative.look.film") { model.setLook(look == .film ? .colour : .film) }
                chip("Black & white", on: look == .mono, id: "negative.look.mono") { model.setLook(look == .mono ? .colour : .mono) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Rendered as")
            .padding(.vertical, 4)
            Caption(text: "Neither chosen, the negative is inverted to colour as it is.")
        }
    }

    private func chip(_ name: String, on: Bool, id: String, choose: @escaping () -> Void) -> some View {
        Button(name, action: choose)
            .chip(pressed: on)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier(id)
    }
}
