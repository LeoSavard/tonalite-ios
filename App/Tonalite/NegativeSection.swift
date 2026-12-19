// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A scanned film negative (tonality-editor, web/src/lib/modules/film/FilmSection.svelte; its DESIGN.md §7,
// "Negatives"), at the top of B&W and film: inverted by its density, its base picked from the rebate, its contrast γ.
// A RAW only; nothing is shown for a developed file, as on the web.

import Develop
import SwiftUI

struct NegativeSection: View {
    let model: EditorModel

    var body: some View {
        let negative = model.recipe.negative
        VStack(alignment: .leading, spacing: 0) {
            Wrap {
                Button("Film negative") { model.setNegative(negative == nil) }
                    .chip(pressed: negative != nil)
                    .accessibilityAddTraits(negative != nil ? .isSelected : [])
                    .accessibilityIdentifier("negative")
                if negative == nil {
                    Text("This photo is a scan of a negative").font(.subheadline).foregroundStyle(Color.fg2)
                } else {
                    Button("Pick the film base") { model.pickingBase.toggle() }
                        .chip(pressed: model.pickingBase)
                        .accessibilityAddTraits(model.pickingBase ? .isSelected : [])
                        .accessibilityIdentifier("negative.base")
                }
                InfoButton(term: "negative", label: "Film negative")
            }
            .padding(.vertical, 6)
            if negative != nil {
                ToneSlider(
                    label: "Film contrast (γ)", accessibilityName: "Film contrast",
                    value: Binding(get: { model.recipe.negative?.gamma ?? 0.6 }, set: { model.recipe.negative?.gamma = $0 }),
                    range: 0.3...1.5, step: 0.01, defaultValue: 0.6, format: { String(format: "%.2f", $0) }, term: "negative", onCommit: model.commit)
                Caption(text: model.pickingBase
                    ? "Tap the film between frames, or its unexposed edge."
                    : "Inverted by density: the base (the clear film, orange mask and all) is divided out and γ, the film's contrast, undone. Colour negative is about 0.6. Set the white balance on something grey afterwards.")
                    .padding(.top, 6)
            }
        }
    }
}
