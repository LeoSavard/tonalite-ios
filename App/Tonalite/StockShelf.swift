// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The film stocks kept on this iPhone (tonality-editor, web/src/lib/modules/film/stocks.ts, and its server's
// crates/api/src/stocks.rs): stock files a person imported, each a maker's datasheet read into Tonalité's stock format
// (its docs/STOCKS.md), kept in Application Support by the engine's `StockLibrary` (the web keeps them on the server).
// Black and white renders from them; a colour stock is kept but not offered yet. Fitting a stock's curve takes a
// moment, so the shelf does it off the main thread.

import Develop
import Foundation
import Observation

@MainActor @Observable
final class StockShelf {
    static let shared = StockShelf()

    /// The black-and-white stocks kept, by maker then name: what the Stock chips offer.
    private(set) var stocks: [StockInfo] = []
    @ObservationIgnored let library: StockLibrary

    init() {
        let dir = (try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        library = StockLibrary(directory: dir.appendingPathComponent("Stocks", isDirectory: true))
        refresh()
    }

    /// The ids of every stock kept: what a server's edit is judged against (`ServerEdit.missing(stocks:)`).
    var ids: Set<String> { Set(library.list().map(\.id)) }

    func isMissing(_ id: String) -> Bool { library.isMissing(id) }

    /// Takes in the stock file at `url` (picked in Files); throws the library's words when it isn't one.
    func add(fileAt url: URL) async throws -> StockInfo {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let library = library
        let info = try await Task.detached { try library.store(data) }.value
        refresh()
        return info
    }

    /// Takes in a stock file's bytes (one your server sent for an edit that names it).
    func add(_ data: Data) async throws -> StockInfo {
        let library = library
        let info = try await Task.detached { try library.store(data) }.value
        refresh()
        return info
    }

    /// Stock `id`'s model, fitted off the main thread; nil when this iPhone hasn't its file.
    func model(_ id: String) async -> StockModel? {
        let library = library
        return await Task.detached { library.model(id) }.value
    }

    /// The file as imported, written where the share sheet can hand it on.
    func exportFile(_ id: String) throws -> URL? {
        guard let data = library.file(id) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stocks", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(id).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    func remove(_ id: String) {
        library.remove(id)
        refresh()
    }

    private func refresh() {
        stocks = library.list().filter { $0.kind == "black-and-white" }
    }
}
