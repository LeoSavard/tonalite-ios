// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The dark screen for the merges of the queue (WorkingScreen.swift), a tap away at the top right while they run (the owner, 2027-01-02:
// "When the merges are launched in the library, i don't find an easy way to move to the dark screen that keeps the app alive. It would
// be useful to have that, let's say at the top right of the app, make the icon a phone display with a black screen and a progress
// bar"): on Home and on Photos. No web counterpart.

import SwiftUI

extension View {
    /// The button, while photos merge, and its screen.
    func mergingScreen() -> some View { modifier(MergingScreen()) }
}

private struct MergingScreen: ViewModifier {
    @State private var queue = MergeQueue.shared
    @State private var dark = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                if queue.isBusy {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { dark = true } label: { DarkPhone(share: queue.progress) }
                            .accessibilityLabel("Merging, on a dark screen")
                            .accessibilityValue("\(Int((queue.progress * 100).rounded())) %")
                            .accessibilityHint("Keeps the screen on, and dim, while the photos merge")
                            .identified("merging.dark")
                    }
                }
            }
            // On the page, not on the button, which goes as the last merge ends.
            .fullScreenCover(isPresented: $dark) {
                WorkingScreen(title: queue.lastRun == nil ? "Merging photos" : "Photos", step: queue.standing, fraction: queue.progress,
                              note: "The screen stays on while they merge. They go on if you go back.", since: queue.began, back: { dark = false }) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let run = queue.lastRun { Text(Self.words(run)).font(.body).foregroundStyle(Working.quiet).identified("merging.ended") }
                        WorkingButton("Back") { dark = false }.identified("merging.back")
                    }
                }
            }
    }

    private static func words(_ run: (merged: Int, failed: Int)) -> String {
        let (n, f) = run
        return (n == 1 ? "1 photo merged" : "\(n) photos merged") + (f == 0 ? "." : ", \(f) could not be: the library says why.")
    }
}

/// A phone, its screen black, with a bar for how far it is.
private struct DarkPhone: View {
    let share: Double

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape.fill(Color.black).strokeBorder(Color.fg, lineWidth: 1.5)
            .overlay {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.line)
                    Capsule().fill(Color.fg).frame(width: max(2, 10 * min(max(share, 0), 1)))
                }
                .frame(width: 10, height: 3)
            }
            .frame(width: 17, height: 27)
            .frame(minWidth: 36, minHeight: 36)
            .contentShape(Rectangle())
    }
}
