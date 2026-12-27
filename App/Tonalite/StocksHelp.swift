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
                    VStack(alignment: .leading, spacing: 4) {
                        Text("A film stock is a small file: its maker’s datasheet, read into numbers.")
                        Text("Tonalité ships none. An edit made with a stock needs that stock’s file.")
                    }
                    part("If someone has the file") {
                        VStack(alignment: .leading, spacing: 6) {
                            step(1, "Ask whoever made the edit for the stock’s file.")
                            step(2, "In their Tonalité: Black and white → Stock → *Export the file*.")
                            step(3, "On the panel that says the edit can’t be shown, choose *Import its stock file…*.")
                            step(4, "Or: Effects → Black and white → Stock → *Import a stock file…*.")
                        }
                    }
                    part("Making one from the datasheet") {
                        VStack(alignment: .leading, spacing: 6) {
                            step(1, "Get the film’s technical datasheet from its maker (a PDF).")
                            step(2, "Read its **spectral sensitivity** into numbers: every 10 nm, from 380 to 730 nm.")
                            step(3, "Read its **characteristic curve**: density against log exposure, as points.")
                            step(4, "Note the developer and time the curve was made with.")
                            step(5, "Write them into a stock file. Tonalité’s STOCKS.md gives the format, field by field.")
                            step(6, "Its stock scripts do this for two kinds of sheet.")
                            step(7, "Check it with `tonality-dev stock check <file>` on a computer, then import it.")
                        }
                    }
                    part("When a file is refused") {
                        Text("Tonalité never fills in what a sheet doesn’t show.")
                        Text("A graph that stops before 730 nm is refused.")
                        Text("So is a curve that misses the shadows down to fog, or highlights to white.")
                        Text("The refusal says which part and range. The edit can go on without the stock.")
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
