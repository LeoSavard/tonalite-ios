// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The colour stocks of the paired server (tonality-editor, web/src/lib/modules/film/stocks.ts: `list`, `load`,
// `slideFor`; its server's crates/api/src/stocks.rs, under `/api/device/library/stocks`). A colour stock is rendered
// from two tables only the server can make, its model and its profile, since they are measured through two licensed
// standards the phone doesn't carry (docs/DESIGN.md, "Colour film stocks"): so the Colour stock section lists the
// server's, and a stock renders on any RAW, the phone's own included, once the server has sent them. Without a server
// paired there are none to offer. Import and remove are the browser's alone for now (docs/PEER.md, P-23).

import Develop
import Foundation
import Observation
import Server

@MainActor @Observable
final class ColourStocks {
    static let shared = ColourStocks()

    /// The server's colour stocks, as it lists them: what the Colour stock chips offer.
    private(set) var stocks: [StockInfo] = []
    /// Whether the list has come back (or failed) since the section last asked: "isn't on this server" waits for it.
    private(set) var listed = false
    /// Why the list couldn't be read, in the server's words.
    private(set) var error: String?

    /// Stocks ready to render, by server and id (the web's `models`): the few last used, each a 4.4 MB table.
    @ObservationIgnored private var kept: [(key: String, stock: SlideStock)] = []
    @ObservationIgnored private let client = ServerClient()
    @ObservationIgnored private var listing: Task<Void, Never>?

    var isPaired: Bool { YourServer.shared.credentials != nil }

    /// Asks the server for its stocks again, keeping the colour ones (the web's `colour(await list())`).
    func refresh() {
        guard listing == nil else { return }
        guard let (server, token) = YourServer.shared.credentials else {
            stocks = []
            listed = true
            error = nil
            return
        }
        let client = client
        listing = Task {
            defer { listing = nil }
            do {
                let all = try await client.stocks(server: server, token: token)
                stocks = all.filter { $0.kind == "colour" }
                error = nil
            } catch {
                stocks = []
                self.error = (error as? ServerError)?.description ?? error.localizedDescription
            }
            listed = true
        }
    }

    /// Stock `id`'s model and profile, from the server's routes or kept: nil where the server can't profile the stock
    /// (it lacks the standards; it renders the film's per-channel curves then, as the phone does). By the routes
    /// `…/render` names for a server photo's saved edit, or by the id.
    func stock(_ id: String, route: String? = nil, profile: String? = nil) async throws -> SlideStock? {
        guard let (server, token) = YourServer.shared.credentials else { throw ColourStockError.notPaired }
        let key = server.absoluteString + "\n" + id
        if let i = kept.firstIndex(where: { $0.key == key }) { return kept[i].stock }
        let stock = if let route {
            try await client.filmStock(server: server, token: token, route: route, profile: profile)
        } else {
            try await client.filmStock(server: server, token: token, id: id)
        }
        if let stock {
            kept.removeAll { $0.key == key }
            kept.append((key, stock))
            if kept.count > 2 { kept.removeFirst(kept.count - 2) }
        }
        return stock
    }
}

enum ColourStockError: Error, CustomStringConvertible {
    case notPaired
    var description: String {
        switch self {
        case .notPaired: "Colour stocks come from your server, and this iPhone isn’t paired with one."
        }
    }
}
