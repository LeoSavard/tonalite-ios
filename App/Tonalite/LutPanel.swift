// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The LUT tool (tonality-editor, web/src/lib/modules/luts/LutControls.svelte, and LutLoader.svelte's other file): a 3D
// LUT as a look, one of those kept on this iPhone or a .cube file brought in from Files now; how much of it; and the
// space it was built in, which the file itself doesn't say. Files stands in for the web's upload.

import Develop
import SwiftUI
import UniformTypeIdentifiers

struct LutPanel: View {
    let model: EditorModel
    private var library: LutLibrary { LutLibrary.shared }

    @State private var importing = false
    @State private var error = ""
    /// The LUT whose Remove was tapped once: a second tap removes it.
    @State private var removing: String?

    private static let cubeTypes: [UTType] = [UTType(filenameExtension: "cube") ?? .data]

    var body: some View {
        let lut = model.recipe.lut
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Menu {
                    item("None", on: lut == nil) { choose(nil) }
                    ForEach(library.luts) { l in item(l.name, on: lut?.id == l.id) { choose(l) } }
                } label: {
                    HStack {
                        Text(lut.map { library.isMissing($0.id) ? "\($0.name) (not on this iPhone)" : $0.name } ?? "None")
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote)
                    }
                    .frame(maxWidth: .infinity)
                }
                .chip()
                .accessibilityLabel("LUT")
                .accessibilityValue(lut?.name ?? "None")
                .identified("lut.choice")
                Button("Import .cube") { importing = true }
                    .chip()
                    .accessibilityLabel("Import a .cube LUT")
                    .identified("lut.import")
            }
            .padding(.top, 6)
            if !error.isEmpty {
                Text(error).font(.footnote).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
            }
            if lut == nil {
                Caption(text: library.luts.isEmpty
                    ? "A LUT is a look kept in a .cube file, from a film emulation or a colourist. It applies after everything else, to the picture as displayed. Import one from Files: it stays on this iPhone, for any photo."
                    : "A LUT is a look kept in a .cube file. It applies after everything else, to the picture as displayed. Choose one of those on this iPhone, or import another from Files.")
            }
            if let lut {
                if library.isMissing(lut.id) {
                    Text("This iPhone doesn’t have “\(lut.name)”: the look isn’t shown until its .cube file is imported again, or the edit goes on without it.")
                        .font(.footnote).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
                }
                ToneSlider(
                    label: "Amount", accessibilityName: "LUT amount",
                    value: Binding(get: { model.recipe.lut?.amount ?? 100 }, set: { model.recipe.lut?.amount = $0 }),
                    range: 0...100, defaultValue: 100, format: { "\(Int($0.rounded())) %" }, term: "lut", onCommit: model.commit)
                Wrap {
                    ForEach(LutSpace.allCases, id: \.self) { space in
                        let on = lut.space == space
                        Button(space.label) {
                            model.recipe.lut?.space = space
                            model.commit()
                        }
                        .chip(pressed: on)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .identified("lut.space.\(space.rawValue)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Built for")
                Caption(text: "\(lut.space.note) A LUT applies after everything else, to the picture as displayed; pick the space it was built in, which the file doesn’t say.")
                if !library.isMissing(lut.id) {
                    let asked = removing == lut.id
                    Button(asked ? "Remove “\(lut.name)”? Edits that use it lose it" : "Remove from this iPhone") {
                        if asked {
                            library.remove(lut.id)
                            removing = nil
                            model.forgetLookTable(lut.id)
                        } else {
                            removing = lut.id
                        }
                    }
                    .controlButton(.quiet)
                    .identified("lut.remove")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.cubeTypes) { result in
            error = ""
            do {
                let info = try library.add(fileAt: result.get())
                choose(info)
            } catch {
                self.error = "\(error)"
            }
        }
    }

    /// The menu's line, ticked where it is what stands.
    private func item(_ name: String, on: Bool, choose: @escaping () -> Void) -> some View {
        Button(action: choose) { if on { Label(name, systemImage: "checkmark") } else { Text(name) } }
    }

    /// The web's `choose`: a LUT keeps the amount and space the edit had for the one before.
    private func choose(_ info: LutLibrary.Info?) {
        if let info {
            model.recipe.lut = LookLut(
                id: info.id, name: info.name, amount: model.recipe.lut?.amount ?? 100, space: model.recipe.lut?.space ?? .srgb)
        } else {
            model.recipe.lut = nil
        }
        // The same LUT, its file brought in again: the recipe is as it was, the table is new.
        model.loadLookTable()
        model.commit()
    }
}
