// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The glossary, as Tonalité's (tonality-editor, web/src/routes/help/glossary): every concept the editor names, with what
// it does to the photo and the formulas it is computed by. The entries are Tonalité's own, copied by
// dev/sync-from-web into Resources/glossary.json; an entry is drawn by WebKit, which draws their MathML as the web
// editor's pages do.

import SwiftUI
import WebKit

struct Glossary: Decodable {
    struct Formula: Decodable { let tex: String; let says: String }
    struct Code: Decodable { let file: String; let symbol: String }
    struct Source: Decodable { let title: String; let url: String? }
    struct Entry: Decodable, Identifiable, Hashable {
        let id: String
        let term: String
        let symbol: String?
        let short: String
        let body: [String]
        let formulas: [Formula]?
        let units: String?
        let code: [Code]
        let sources: [Source]?
        let related: [String]?

        static func == (a: Entry, b: Entry) -> Bool { a.id == b.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    let source: String
    let entries: [Entry]
    let mathml: [String: [String]]

    static let shared: Glossary? = Bundle.main.url(forResource: "glossary", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode(Glossary.self, from: $0) }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }
}

struct GlossaryView: View {
    @State private var path: [Glossary.Entry] = []
    var start: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Text("What each control does to the photo, in the editor’s own terms, with the formulas it is computed by.")
                        .font(.subheadline).foregroundStyle(Color.fg2)
                        .listRowBackground(Color.clear)
                }
                ForEach(Array(sorted.enumerated()), id: \.element.id) { i, e in
                    NavigationLink(value: e) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.term).foregroundStyle(Color.fg)
                            Text(e.short).font(.caption).foregroundStyle(Color.fg2)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .identified("glossary.\(i)")
                    .listRowBackground(Color.panel)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Glossary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.tint(Color.fg) }
            }
            .navigationDestination(for: Glossary.Entry.self) { e in
                GlossaryEntryView(entry: e) { id in
                    if let next = Glossary.shared?.entry(id) { path.append(next) }
                }
            }
        }
        .onAppear {
            if let start, let e = Glossary.shared?.entry(start), path.isEmpty { path = [e] }
        }
    }

    private var sorted: [Glossary.Entry] {
        (Glossary.shared?.entries ?? []).sorted { $0.term.localizedCaseInsensitiveCompare($1.term) == .orderedAscending }
    }
}

/// One entry, drawn as a page: its paragraphs, formulas (MathML) with what they say, units, sources, related entries.
struct GlossaryEntryView: View {
    let entry: Glossary.Entry
    let open: (String) -> Void
    @Environment(\.openURL) private var openURL
    @State private var page: WebPage?
    /// The page has drawn: until then the web view stays hidden, or its white shows for a moment before the page's
    /// own grey (the owner's report, 2026-12-08: a bright flash on the first entry, while WebKit starts).
    @State private var drawn = false

    var body: some View {
        // Not an empty Group: one that holds nothing never appears, and the page would never load.
        ZStack {
            Color.ground.ignoresSafeArea()
            if let page {
                WebView(page).scrollContentBackground(.hidden)
                    .opacity(drawn ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: drawn)
            }
        }
        .navigationTitle(entry.term)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Back from a related entry, or a load cut short: show what there is.
            guard page == nil else { drawn = true; return }
            let p = WebPage(navigationDecider: Links(open: open, openURL: { openURL($0) }))
            page = p
            do {
                for try await event in p.load(html: html) { if case .finished = event { break } }
            } catch {}
            drawn = true
        }
    }

    /// Links stay out of the page: another entry opens in the glossary, a source in the browser.
    private struct Links: WebPage.NavigationDeciding {
        let open: (String) -> Void
        let openURL: (URL) -> Void

        func decidePolicy(
            for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences
        ) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.scheme != "about" else { return .allow }
            if url.scheme == "glossary" { open(url.host() ?? url.absoluteString.replacingOccurrences(of: "glossary:", with: "")) }
            else { openURL(url) }
            return .cancel
        }
    }

    private var html: String {
        let maths = Glossary.shared?.mathml[entry.id] ?? []
        var out = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: dark; }
        body { font: -apple-system-body; background: #3a3a3a; color: #eeeeee; margin: 16px; line-height: 1.45; }
        p { margin: 0 0 12px; } .short { color: #c8c8c8; } .muted { color: #b4b4b4; font-size: 0.85em; }
        h2 { font-size: 0.8em; font-weight: 600; letter-spacing: 0.04em; text-transform: uppercase; color: #b4b4b4; margin: 20px 0 8px; }
        .formula { background: #333333; border-radius: 8px; padding: 10px 12px; margin: 0 0 10px; overflow-x: auto; }
        math { font-size: 1.1em; } a { color: #eeeeee; } code { font-size: 0.85em; color: #c8c8c8; }
        </style></head><body>
        """
        out += "<p class=\"short\">\(escape(entry.short))</p>"
        for paragraph in entry.body { out += "<p>\(escape(paragraph))</p>" }
        if let formulas = entry.formulas, !formulas.isEmpty {
            out += "<h2>Formulas</h2>"
            for (i, f) in formulas.enumerated() {
                out += "<div class=\"formula\">\(i < maths.count ? maths[i] : "<code>\(escape(f.tex))</code>")"
                out += "<p class=\"muted\">\(escape(f.says))</p></div>"
            }
        }
        if let units = entry.units { out += "<h2>Units</h2><p>\(escape(units))</p>" }
        if let sources = entry.sources, !sources.isEmpty {
            out += "<h2>Sources</h2>"
            for s in sources {
                out += s.url.map { "<p><a href=\"\(escape($0))\">\(escape(s.title))</a></p>" } ?? "<p>\(escape(s.title))</p>"
            }
        }
        if let related = entry.related, !related.isEmpty {
            out += "<h2>Related</h2><p>"
            out += related.compactMap { id in Glossary.shared?.entry(id) }
                .map { "<a href=\"glossary://\($0.id)\">\(escape($0.term))</a>" }.joined(separator: " · ")
            out += "</p>"
        }
        let code = entry.code.map { "<code>\(escape($0.file))</code> · \(escape($0.symbol))" }.joined(separator: "<br>")
        out += "<h2>Computed in Tonalité</h2><p class=\"muted\">\(code)</p></body></html>"
        return out
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
