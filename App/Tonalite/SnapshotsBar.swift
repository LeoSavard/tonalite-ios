// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Snapshots (tonality-editor, web/src/lib/ui/SnapshotsBar.svelte; its DESIGN.md §15, "Snapshots"): named versions of
// this photo's edit, taken in one tap, to go back to or to set beside the edit in the split. A snapshot is a labelled
// version in the photo's history, kept with everything else and never folded into a later step.

import History
import SwiftUI

struct SnapshotsBar: View {
    let model: EditorModel
    let history: History

    @State private var naming = false
    @State private var name = ""
    @State private var busy = false

    var body: some View {
        let snapshots = history.nodes.filter { $0.label != nil }.reversed()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Snapshots").font(.caption).foregroundStyle(Color.fg2)
                Button("Take snapshot") {
                    naming.toggle()
                    name = "Snapshot \(snapshots.count + 1)"
                }
                .chip(pressed: naming)
                .accessibilityIdentifier("snapshot.take")
            }
            if naming {
                HStack(spacing: 6) {
                    TextField("Snapshot name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(take)
                        .accessibilityIdentifier("snapshot.name")
                    Button(busy ? "Saving…" : "Keep", action: take)
                        .chip(.primary)
                        .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("snapshot.keep")
                }
            }
            ForEach(Array(snapshots)) { s in
                let label = s.label ?? ""
                HStack(spacing: 6) {
                    Text(s.id == history.head ? "\(label) · current" : label)
                        .font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Open") { model.open(version: s.id) }
                        .controlButton(.quiet)
                        .accessibilityLabel("Open \(label)")
                        .accessibilityIdentifier("snapshot.open")
                    Button("Side by side") {
                        model.comparedWith = s.id
                        model.split = true
                    }
                    .controlButton(.quiet)
                    .accessibilityLabel("\(label) beside the edit")
                    .accessibilityIdentifier("snapshot.split")
                }
            }
        }
    }

    private func take() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !busy else { return }
        busy = true
        Task {
            await model.takeSnapshot(n)
            busy = false
            naming = false
            name = ""
        }
    }
}
