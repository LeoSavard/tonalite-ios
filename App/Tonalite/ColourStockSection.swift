// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Colour film's stock (tonality-editor, web/src/lib/modules/film/FilmRendering.svelte; its DESIGN.md §7, "Colour film,
// spectrally"; docs/STOCKS.md): a colour stock your server has imported, rendered from its datasheet end to end in place
// of the per-channel curves, and the scene's light it was exposed under. The stocks are the paired server's
// (`ColourStocks`): their model and profile are measured through standards only the server has, so without a server
// there are none to choose. The web's Import a stock file… and Remove from this install aren't offered to a device by
// the server yet (docs/PEER.md, P-23); Export the file is the share sheet, as for black and white's stocks.

import Develop
import Server
import SwiftUI

struct ColourStockSection: View {
    let model: EditorModel
    let film: Film
    private var stocks: ColourStocks { ColourStocks.shared }

    @State private var helping = false
    @State private var sharing: ExportSheet.ExportedFile?
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        let named = film.stock.isEmpty ? nil : film.stock
        let chosen = named.flatMap { id in stocks.stocks.first { $0.id == id } }
        SectionLabel(text: "Colour stock")
        if stocks.isPaired {
            Wrap {
                chip("None", on: named == nil, id: "colourStock.none") { model.setColourStock(nil) }
                ForEach(stocks.stocks) { s in
                    // The chosen stock tapped again goes back to none (a second tap turns it off).
                    chip(s.name, on: named == s.id, id: "colourStock.\(s.id)") {
                        model.setColourStock(named == s.id ? nil : s.id)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Colour stock")
            .padding(.vertical, 4)
        }
        if !stocks.isPaired {
            if let named {
                warning("“\(named)” is a colour stock from a server, and this iPhone isn’t paired with one: pair it in Settings → Your server, or edit without it.")
            } else {
                Caption(text: "Film’s response in general. Colour stocks come from your server: pair one in Settings → Your server to render one film.")
                    .accessibilityIdentifier("colourStock.unpaired")
            }
        } else if model.colourStockUnmeasured {
            warning("“\(chosen?.name ?? named ?? "")” needs two standards files your server lacks: edit without it meanwhile.")
        } else if let named, chosen == nil, stocks.listed, stocks.error == nil {
            warning("“\(named)” isn’t on your server: import its file there, or edit without it.")
        } else if let chosen {
            let sheet = chosen.sheet
            Caption(text: "\(chosen.maker), from \(sheet.title)\(sheet.publication.map { " (\($0))" } ?? ""), \(sheet.date). As a slide on a light table: darker than neutral.")
            Button(busy ? "Getting the file…" : "Export the file") { Task { await export(chosen) } }
                .controlButton(.quiet)
                .disabled(busy)
                .accessibilityIdentifier("colourStock.export")
        } else {
            Caption(text: "Film’s response in general. A colour stock imported on your server renders one film.")
        }
        if let why = stocks.error {
            Text("Your server’s stocks couldn’t be read: \(why)")
                .font(.footnote).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
        if !error.isEmpty {
            Text(error).font(.footnote).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
        }
        Button("How to make one") { helping = true }
            .controlButton(.quiet)
            .accessibilityIdentifier("colourStock.help")
            .sheet(isPresented: $helping) { StocksHelp() }
            .sheet(item: $sharing) { file in
                ShareSheet(url: file.url).presentationDetents([.medium, .large])
            }
            .task { stocks.refresh() }
        SliderRow(model: model, adjustment: .filmAmount)
        if named != nil {
            SectionLabel(text: "The scene's light")
            Wrap {
                ForEach(MonoPanel.lights, id: \.id) { l in
                    let on = film.light == l.id
                    // The chosen light tapped again goes back to Daylight, the default.
                    chip(l.label, on: on, id: "colourStock.light.\(l.id)") {
                        model.setFilmLight(on ? "daylight" : l.id)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("The scene's light")
            .padding(.vertical, 4)
            Caption(text: "Colour film isn’t white balanced; set Blacks and Whites as for a scanned slide.")
        } else {
            SliderRow(model: model, adjustment: .filmInterlayer)
            SliderRow(model: model, adjustment: .filmHalation)
            Caption(text: "Each colour gets its own tone curve, so highlights fade to white and midtones gain colour. Interlayer effects spread colours apart as film's layers hold each other back; greys stay grey. Halation is light that crossed the film, reflected off the back of its base and exposed the red layer again: a red glow just beside bright things. 100 is a film with no anti-halation backing.")
                .padding(.top, 6)
        }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("colourStock.warning")
    }

    private func chip(_ name: String, on: Bool, id: String, choose: @escaping () -> Void) -> some View {
        Button(name, action: choose)
            .chip(pressed: on)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    /// The stock's file exactly as it was imported on the server (`…/stocks/{id}/file`), handed to the share sheet.
    private func export(_ stock: StockInfo) async {
        guard let (server, token) = YourServer.shared.credentials else { return }
        busy = true
        error = ""
        defer { busy = false }
        do {
            let data = try await ServerClient().stockFile(server: server, token: token, id: stock.id)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(stock.id).json")
            try data.write(to: url, options: .atomic)
            sharing = ExportSheet.ExportedFile(url: url)
        } catch {
            self.error = "The file couldn’t be had from your server: \((error as? ServerError)?.description ?? error.localizedDescription)"
        }
    }
}
