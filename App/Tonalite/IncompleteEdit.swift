// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Over the photo when the edit needs what the phone doesn't have (tonality-editor, web/src/lib/ui/IncompleteEdit.svelte
// and web/src/lib/modules/luts/LutLoader.svelte; its DESIGN.md §4, "What an edit needs"): the photo isn't shown as
// something it isn't. It says what is missing, offers to bring in a missing LUT's or stock's file, or to go on editing
// without it all.

import Develop
import SwiftUI
import UniformTypeIdentifiers

struct IncompleteEdit: View {
    let model: EditorModel

    @State private var importing: (id: String, name: String)?
    @State private var error = ""
    @State private var stocksHelp = false
    @State private var importingStock: String?

    var body: some View {
        let missing = model.incomplete
        ZStack {
            Color.ground
            VStack(alignment: .leading, spacing: 10) {
                Text("This edit can’t be shown here").font(.headline)
                Caption(text: "It was made with something the phone doesn’t have, and a photo is never shown as something it isn’t. Load what is missing, or go on editing without it.")
                ForEach(missing, id: \.self) { need in
                    VStack(alignment: .leading, spacing: 6) {
                        switch need {
                        case .server(let label):
                            Text("\(Text(label).bold()): Tonalité for iPhone doesn’t render it yet.")
                        case .profile(let failure):
                            if let failure {
                                Text("\(Text("The file’s camera profile").bold()): it couldn’t be read from your server. \(failure)")
                                Button("Try again") { model.askCameraProfile() }
                                    .chip()
                                    .accessibilityIdentifier("incomplete.profile")
                            } else {
                                Text("\(Text("The file’s camera profile").bold()): reading it from your server…")
                            }
                        case .slide(let id, let failure):
                            if let failure {
                                Text("\(Text("The film stock “\(id)”").bold()): it couldn’t be read from your server. \(failure)")
                                Button("Try again") { model.askFilmStock() }
                                    .chip()
                                    .accessibilityIdentifier("incomplete.slide")
                            } else {
                                Text("\(Text("The film stock “\(id)”").bold()): reading it from your server…")
                            }
                        case .lut(let id, let name):
                            Text("The LUT \(Text("“\(name)”").bold()): it isn’t on this iPhone.")
                            Button("Import its .cube file…") { importing = (id, name) }
                                .chip()
                                .accessibilityIdentifier("incomplete.lut")
                        case .stock(let id):
                            Text("The film stock \(Text("“\(id)”").bold()): it isn’t on this iPhone.")
                            HStack(spacing: 6) {
                                Button("Import its stock file…") { importingStock = id }
                                    .chip()
                                    .accessibilityIdentifier("incomplete.stock")
                                Button("How to get a stock file") { stocksHelp = true }
                                    .controlButton(.quiet)
                                    .accessibilityIdentifier("incomplete.stockHelp")
                            }
                        }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.raised, in: RoundedRectangle(cornerRadius: 6))
                }
                if !error.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                }
                Button(missing.count == 1 ? "Edit without it" : "Edit without them") { model.editWithout() }
                    .chip(.primary)
                    .accessibilityIdentifier("incomplete.without")
                Caption(text: "Takes those parts out and keeps the rest of the edit, as a new version: the one with them stays in History.")
            }
            .padding(14)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 440)
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Incomplete edit")
        .background {
            Color.clear.fileImporter(
                isPresented: Binding(get: { importingStock != nil }, set: { if !$0 { importingStock = nil } }),
                allowedContentTypes: [.json]
            ) { result in
                guard let need = importingStock else { return }
                importingStock = nil
                error = ""
                Task {
                    do {
                        let info = try await StockShelf.shared.add(fileAt: result.get())
                        if info.id != need {
                            error = "That file is another stock (“\(info.name)”): this edit was made with “\(need)”. It is kept with your stocks."
                        } else {
                            await model.loadStock()
                        }
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
        }
        .fileImporter(
            isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
            allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data]
        ) { result in
            guard let need = importing else { return }
            importing = nil
            error = ""
            do {
                let info = try LutLibrary.shared.add(fileAt: result.get())
                if info.id != need.id {
                    error = "That file is another LUT (“\(info.name)”): this edit was made with “\(need.name)”. It is kept with your LUTs."
                } else {
                    model.loadLookTable()
                }
            } catch {
                self.error = "\(error)"
            }
        }
        .sheet(isPresented: $stocksHelp) { StocksHelp() }
    }
}
