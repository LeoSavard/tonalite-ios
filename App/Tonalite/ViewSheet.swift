// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// View, as Tonalité's sheet on a phone (tonality-editor, web/src/lib/editor/ViewControls.svelte): how the photo is
// looked at, not what is done to it — the split against the version compared, the camera's own rendering beside the
// edit — and Match the camera, offered where the camera's own rendering is (a RAW). The version compared is chosen
// here as well as in History (the owner, 2026-12-08: the comparison with another point of the edit belongs in View).
// Focus peaking first, as on the web, with Subject beside it once it is on and the subject's mask has been made; a
// chosen chip tapped again turns it off. The measure is made on the phone the first time (the web's comes from the
// server with the proxy), so a line says so while it runs. The web sheet's other aids (soft proofing, the AF point)
// come with their features (docs/PORT.md). The sheet is as tall as what it holds.

import Export
import History
import SwiftUI

struct ViewSheet: View {
    let model: EditorModel
    @Bindable private var settings = AppSettings.shared
    @State private var height: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("View").font(.headline).foregroundStyle(Color.fg)
                .frame(maxWidth: .infinity).padding(.bottom, 6)
            @Bindable var model = model
            Wrap {
                if model.hasPeaking {
                    Button("Focus peaking") { model.peaking.toggle() }
                        .chip(pressed: model.peaking)
                        .accessibilityHint("What is in focus, marked in yellow over the photo")
                        .accessibilityAddTraits(model.peaking ? .isSelected : [])
                        .accessibilityIdentifier("view.peaking")
                    if model.peaking && model.hasSubjectMask {
                        Button("Subject") { model.peakSubject.toggle() }
                            .chip(pressed: model.peakSubject)
                            .accessibilityHint("Peak only on the subject: is the subject sharp?")
                            .accessibilityAddTraits(model.peakSubject ? .isSelected : [])
                            .accessibilityIdentifier("view.peaking.subject")
                    }
                }
                Button("Split") { model.split.toggle() }
                    .chip(pressed: model.split)
                    .accessibilityHint("The compared version left of a line you can drag, the edit right of it")
                    .accessibilityAddTraits(model.split ? .isSelected : [])
                    .accessibilityIdentifier("view.split")
                if !model.isDeveloped {
                    Button("Camera's rendering") { model.showCamera.toggle() }
                        .chip(pressed: model.showCamera)
                        .accessibilityHint("The camera's own rendering beside the edit")
                        .accessibilityAddTraits(model.showCamera ? .isSelected : [])
                        .accessibilityIdentifier("view.camera")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Viewing aids")
            if model.peaking && model.focusMeasuring {
                Text("Measuring the focus…").font(.caption).foregroundStyle(Color.fg2)
                    .accessibilityIdentifier("view.peaking.measuring")
            }
            Wrap {
                Text("Compared with").font(.subheadline).foregroundStyle(Color.fg2)
                Menu {
                    Picker("Compared with", selection: $model.comparedWith) {
                        Text(model.isDeveloped ? "As saved" : "As shot").tag(String?.none)
                        if let history = model.history {
                            ForEach(history.nodes.reversed().filter { $0.id != History.original }) { node in
                                Text(HistoryPanel.title(node, in: history)).tag(Optional(node.id))
                            }
                        }
                    }
                } label: {
                    Text(model.comparedName).lineLimit(1)
                }
                .chip()
                .accessibilityIdentifier("view.compared")
            }
            Text("Press and hold the photo to see the version compared; the split shows it beside the edit.")
                .font(.caption).foregroundStyle(Color.fg2)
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
