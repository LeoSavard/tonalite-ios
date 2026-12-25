// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Help → Film stocks (tonality-editor, web/src/lib/modules/film/StocksHelp.svelte and routes/help/stocks): how to get
// a film stock into Tonalité, the short version of the web's docs/STOCKS.md, for the person in front of an edit that
// names a stock this iPhone doesn't have. The steps name the phone's own buttons.

import SwiftUI

struct StocksHelp: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("A film stock in Tonalité is a small file: what the film’s maker publishes about it, read into numbers. Tonalité ships none, so each install has the stocks someone imported. An edit made with a stock needs that stock’s file to be shown.")
                    part("If someone has the file") {
                        Text("Ask whoever made the edit for the stock’s file (in their Tonalité: Black and white → Stock → *Export the file*). Then, in the editor, choose *Import its stock file…* on the panel that says the edit can’t be shown, or Effects → Black and white → Stock → *Import a stock file…*.")
                    }
                    part("Making one from the datasheet") {
                        VStack(alignment: .leading, spacing: 6) {
                            step(1, "Get the film’s technical datasheet from its maker (a PDF).")
                            step(2, "Read two graphs off it into numbers: the **spectral sensitivity** (sampled every 10 nm from 380 to 730 nm) and the **characteristic curve** (density against log exposure, as points), with the developer and time it was made with.")
                            step(3, "Write them into a stock file. The format, field by field, and how to read a graph, are in Tonalité’s documentation on stocks (STOCKS.md, with its source); its stock scripts do it for two kinds of sheet.")
                            step(4, "Check it with `tonality-dev stock check <file>` on a computer, then import it.")
                        }
                    }
                    part("When a file is refused") {
                        Text("Tonalité never fills in what a sheet doesn’t show. If the sheet’s graph stops before 730 nm, or its curve doesn’t show the shadows down to the film’s fog or the highlights up to white, the file is refused, saying which part and which range. Then the sheet doesn’t support the stock, and the edit can go on without it.")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Color.fg2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color.ground)
            .navigationTitle("Film stocks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.tint(Color.fg) }
            }
        }
        .identified("help.stocks")
    }

    private func part<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.fg)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n).").monospacedDigit()
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }
}
