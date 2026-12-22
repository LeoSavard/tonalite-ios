// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Black and white's stock (tonality-editor, web/src/lib/modules/film/StockControls.svelte, its Stock part; its
// DESIGN.md §7, "Stocks"): a stock this iPhone has imported from its maker's datasheet, in place of the film type's
// class; importing, exporting and removing stock files. Files stands in for the web's upload, the share sheet for
// its download; a paired server's stocks come in through Import a stock file… → From the server (ServerStockImport).

import Develop
import SwiftUI
import UniformTypeIdentifiers

struct StockSection: View {
    let model: EditorModel
    let mono: Monochrome
    private var shelf: StockShelf { StockShelf.shared }

    @State private var helping = false

    @State private var importing = false
    @State private var fromServer = false
    @State private var busy = false
    @State private var error = ""
    @State private var sharing: ExportSheet.ExportedFile?

    var body: some View {
        let named = mono.stock
        let chosen = named.flatMap { id in shelf.stocks.first { $0.id == id } }
        SectionLabel(text: "Stock")
        Wrap {
            chip("None", on: named == nil, id: "stock.none") { choose(nil) }
            ForEach(shelf.stocks) { s in
                chip(s.name, on: named == s.id, id: "stock.\(s.id)") { choose(s.id) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stock")
        .padding(.vertical, 4)
        if let named, chosen == nil {
            Text("This edit names the stock “\(named)”, which this iPhone doesn’t have: the photo isn’t shown until its file is imported, or the edit goes on without it.")
                .font(.footnote).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
        } else if let chosen {
            let sheet = chosen.sheet
            Caption(text: "\(chosen.maker), from \(sheet.title)\(sheet.publication.map { " (\($0))" } ?? ""), \(sheet.date): its spectral sensitivity and characteristic curve.")
            HStack(spacing: 6) {
                Button("Export the file") { export(chosen.id) }
                    .controlButton(.quiet)
                    .accessibilityIdentifier("stock.export")
                Button("Remove from this iPhone") { shelf.remove(chosen.id) }
                    .controlButton(.quiet)
                    .disabled(busy)
                    .accessibilityIdentifier("stock.remove")
            }
        } else {
            Caption(text: "A stock is read from its maker’s datasheet into a stock file and imported here; Tonalité ships none.")
        }
        Button("How to make one") { helping = true }
            .controlButton(.quiet)
            .accessibilityIdentifier("stock.help")
            .sheet(isPresented: $helping) { StocksHelp() }
        // A menu (the owner, 2026-12-21): Local files, and From the server where one is paired.
        Menu {
            Button("Local files", systemImage: "folder") { importing = true }
                .accessibilityIdentifier("stock.import.files")
            if YourServer.shared.credentials != nil {
                Button("From the server", systemImage: "server.rack") { fromServer = true }
                    .accessibilityIdentifier("stock.import.server")
            }
        } label: {
            Text(busy ? "Reading the stock…" : "Import a stock file…")
        }
        .chip()
        .disabled(busy)
        .accessibilityIdentifier("stock.import")
        .padding(.vertical, 4)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            Task { await imported(result) }
        }
        .sheet(isPresented: $fromServer) {
            ServerStockImport { info in
                if info.kind == "black-and-white" { choose(info.id) }
                await model.loadStock()
            }
            .presentationDetents([.medium, .large])
        }
            .sheet(item: $sharing) { file in
                ShareSheet(url: file.url).presentationDetents([.medium, .large])
            }
        if !error.isEmpty {
            Text(error).font(.footnote).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chip(_ name: String, on: Bool, id: String, choose: @escaping () -> Void) -> some View {
        Button(name, action: choose)
            .chip(pressed: on)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    /// No stock: back to the class the film type section offers first.
    private func choose(_ id: String?) {
        model.setMonochrome { $0.film = id ?? "panchromatic" }
    }

    private func imported(_ result: Result<URL, Error>) async {
        busy = true
        error = ""
        defer { busy = false }
        do {
            let info = try await shelf.add(fileAt: result.get())
            if info.kind == "black-and-white" { choose(info.id) }
            await model.loadStock()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func export(_ id: String) {
        do {
            if let url = try shelf.exportFile(id) { sharing = ExportSheet.ExportedFile(url: url) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
