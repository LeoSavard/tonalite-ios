// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// View, as Tonalité's sheet on a phone (tonality-editor, web/src/lib/editor/ViewControls.svelte): how the photo is
// looked at, not what is done to it — and Match the camera, offered where the camera's own rendering is (a RAW). The
// web sheet's other aids (focus peaking, the split, the camera's rendering beside the edit, soft proofing, the AF
// point) come with their features (docs/PORT.md). The sheet is as tall as what it holds.

import Export
import SwiftUI

struct ViewSheet: View {
    let model: EditorModel
    @Bindable private var settings = AppSettings.shared
    @State private var height: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("View").font(.headline).foregroundStyle(Color.fg)
                .frame(maxWidth: .infinity).padding(.bottom, 6)
            if !model.isDeveloped {
                VStack(alignment: .leading, spacing: 4) {
                    Wrap {
                        Button(model.matching ? "Matching…" : "Match the camera") { model.matchCamera() }
                            .chip()
                            .disabled(model.matching)
                        InfoButton(term: "match-camera", label: "Match the camera")
                    }
                    if let note = model.matchStatus {
                        Text(note).font(.caption).foregroundStyle(Color.fg2)
                    }
                }
            }
            // "Output", not "Display": the space decides the export as well as the screen.
            Wrap {
                Text("Output").font(.subheadline).foregroundStyle(Color.fg2)
                ForEach([ExportSettings.Space.srgb, .displayP3], id: \.self) { space in
                    Button(space == .srgb ? "sRGB" : "Display P3") { settings.outputSpace = space }
                        .chip(pressed: settings.outputSpace == space)
                        .accessibilityAddTraits(settings.outputSpace == space ? .isSelected : [])
                }
                InfoButton(term: "colour-space", label: "sRGB and Display P3")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Viewing and exporting in")
        }
        .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.ground)
        .presentationDetents([.height(height)])
    }
}
