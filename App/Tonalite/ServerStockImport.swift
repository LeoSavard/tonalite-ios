// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Import a stock file… → From the server (the owner, 2026-12-21; a device's own, the web imports from local files
// alone): the paired server's stocks (`GET /api/device/library/stocks`), less those this iPhone keeps already, each
// marked with its kind; one chosen is downloaded (`…/stocks/{id}/file`) into this iPhone's shelf as a file from Files
// would be. A colour stock's file is kept too, and its profile is read once into the kept profiles (`ProfileCache`), so
// that the next photo naming it asks only whether it changed; its model still comes from the server each time, so a
// colour stock renders only while the server answers.

import Develop
import Server
import SwiftUI

struct ServerStockImport: View {
    /// Called with the stock taken in, before the sheet closes.
    let imported: (StockInfo) async -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Phase { case reading, listed([StockInfo]), failed(String) }
    @State private var state = Phase.reading
    @State private var fetching: String?
    @State private var error = ""

    var body: some View {
        NavigationStack {
            List {
                switch state {
                case .reading:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Reading your server’s stocks…").foregroundStyle(Color.fg2)
                    }
                case .failed(let why):
                    Text("Your server’s stocks couldn’t be read: \(why)").foregroundStyle(Color.danger)
                case .listed(let stocks) where stocks.isEmpty:
                    Text("Every stock on your server is on this iPhone already.").foregroundStyle(Color.fg2)
                        .accessibilityIdentifier("stock.server.none")
                case .listed(let stocks):
                    Section {
                        ForEach(stocks) { s in row(s) }
                    } footer: {
                        Text("Downloaded into this iPhone, as a file imported from Files would be. Those already here aren’t listed.")
                    }
                }
                if !error.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(Color.danger)
                }
            }
            .navigationTitle("From the server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .task { await list() }
        }
        .accessibilityIdentifier("stock.server")
    }

    private func row(_ s: StockInfo) -> some View {
        Button {
            Task { await fetch(s) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).foregroundStyle(Color.fg)
                    Text("\(s.kind == "colour" ? "Colour" : "Black and white") · \(s.maker)")
                        .font(.footnote).foregroundStyle(Color.fg2)
                }
                Spacer(minLength: 8)
                if fetching == s.id { ProgressView() }
            }
            .contentShape(Rectangle())
        }
        .disabled(fetching != nil)
        .accessibilityLabel("\(s.name), \(s.kind == "colour" ? "colour" : "black and white")")
        .accessibilityIdentifier("stock.server.\(s.id)")
    }

    private func list() async {
        guard let (server, token) = YourServer.shared.credentials else {
            state = .failed(ColourStockError.notPaired.description)
            return
        }
        do {
            let kept = await StockShelf.shared.ids
            let all = try await ServerClient().stocks(server: server, token: token)
            state = .listed(all.filter { !kept.contains($0.id) })
        } catch {
            state = .failed((error as? ServerError)?.description ?? error.localizedDescription)
        }
    }

    private func fetch(_ s: StockInfo) async {
        guard let (server, token) = YourServer.shared.credentials else { return }
        fetching = s.id
        error = ""
        defer { fetching = nil }
        do {
            let client = ServerClient()
            let data = try await client.stockFile(server: server, token: token, id: s.id)
            let info = try await StockShelf.shared.add(data)
            // A colour stock's profile into the kept profiles; one that can't be had now is asked for when used.
            if info.kind == "colour" { _ = try? await client.filmStock(server: server, token: token, id: info.id) }
            await imported(info)
            dismiss()
        } catch {
            self.error = "“\(s.name)” couldn’t be had from your server: \((error as? ServerError)?.description ?? error.localizedDescription)"
        }
    }
}
