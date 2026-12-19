// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Sync across a selection (tonality-editor, web/src/lib/ui/SelectionBar.svelte and web/src/lib/state/batch.ts; its
// DESIGN.md §15, "Presets, copy and paste, sync"): the copied look, or a preset, applied to every photo chosen in
// Recent, each saved as a version of its own in that photo's history, so it shows the change and can undo it. The web
// saves into each photo's sidecar; the phone keeps each photo's edit in the app, so the new version is the photo's
// current one there, saved into Photos when the photo is next saved, as any edit is.

import Develop
import History
import Server
import SwiftUI

/// One photo of a batch: done, or why not.
struct BatchResult: Identifiable {
    let key: String
    let ok: Bool
    var reason: String?
    var id: String { key }
}

@MainActor
enum LookBatch {
    /// Applies `change` to each photo's edit in turn, each as a new version; `progress` hears of each as it is done.
    static func apply(
        _ keys: [String], change: (inout EditRecipe) -> Void, progress: ([BatchResult]) -> Void = { _ in }
    ) -> [BatchResult] {
        var done: [BatchResult] = []
        let store = try? EditStore.standard()
        let session = "batch-\(UUID().uuidString)"
        for key in keys {
            let result: BatchResult
            if key.hasPrefix(ServerPhoto.recentPrefix) {
                result = BatchResult(key: key, ok: false, reason: "it is on your server: open it to apply the look there")
            } else if let store {
                do {
                    if var edit = try store.load(key) {
                        var recipe = edit.current
                        change(&recipe)
                        edit.history.commit(recipe, base: edit.history.head, checkpoint: false, session: session)
                        edit.draft = nil
                        try store.save(edit, for: key)
                        result = BatchResult(key: key, ok: true)
                    } else {
                        result = BatchResult(key: key, ok: false, reason: "its edit isn’t kept on this iPhone yet: open it once first")
                    }
                } catch {
                    result = BatchResult(key: key, ok: false, reason: error.localizedDescription)
                }
            } else {
                result = BatchResult(key: key, ok: false, reason: "this iPhone can’t keep edits")
            }
            done.append(result)
            progress(done)
        }
        return done
    }
}

struct SelectionBar: View {
    let keys: [String]
    let names: [String: String]
    let onDone: () -> Void

    private var presets: PresetStore { PresetStore.shared }
    @State private var clipboard = LookClipboard.read()
    @State private var presetID = ""
    @State private var results: [BatchResult]?
    /// What the last run was: the words its results begin with.
    @State private var ran = "Applied to"
    @State private var exporting = false

    var body: some View {
        let preset = presets.presets.first { $0.id == presetID }
        let failed = results?.filter { !$0.ok } ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(keys.count) selected").font(.subheadline).foregroundStyle(Color.fg2)
                    // A batch export keeps the screen on (the owner, 2026-12-19).
                    .keepsScreenOn("batch export", while: exporting)
                Spacer()
                Button("Done", action: onDone)
                    .controlButton(.quiet)
                    .accessibilityIdentifier("selection.done")
            }
            Wrap {
                Button("Paste look") {
                    if let c = clipboard { run { EditSection.take(c.sections, from: c.edit, into: &$0) } }
                }
                    .chip()
                    .disabled(clipboard == nil || keys.isEmpty)
                    .accessibilityHint(clipboard.map { "\(EditSection.describe($0.sections)), from \($0.from)" } ?? "Copy a look in the editor first")
                    .accessibilityIdentifier("selection.paste")
                Menu {
                    ForEach(presets.presets) { p in Button(p.name) { presetID = p.id } }
                } label: {
                    Text(preset?.name ?? (presets.presets.isEmpty ? "No presets yet" : "Choose a preset…")).lineLimit(1)
                }
                .chip()
                .disabled(presets.presets.isEmpty)
                .accessibilityLabel("Preset")
                .accessibilityValue(preset?.name ?? "None")
                .accessibilityIdentifier("selection.preset")
                Button("Apply preset") { if let preset { run { preset.apply(to: &$0) } } }
                    .chip()
                    .disabled(preset == nil || keys.isEmpty)
                    .accessibilityHint(preset.map { EditSection.describe($0.sections) } ?? "")
                    .accessibilityIdentifier("selection.apply")
                Button(exporting ? "Exporting…" : "Export to Photos") { export() }
                    .chip()
                    .disabled(exporting || keys.isEmpty)
                    .accessibilityHint("Each photo through its edit, \(BatchExport.describe(ExportSheet.remembered())), as Export last made")
                    .accessibilityIdentifier("selection.export")
            }
            if let results {
                Text(exporting
                    ? "Exporting… \(results.count) of \(keys.count)"
                    : ran == "Applied to"
                        ? "Applied to \(results.count - failed.count) of \(keys.count)."
                        : "Exported \(results.count - failed.count) of \(keys.count) into Photos (\(BatchExport.describe(ExportSheet.remembered()))).")
                    .font(.footnote).foregroundStyle(Color.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("selection.result")
                ForEach(failed) { f in
                    Text("\(names[f.key] ?? f.key): \(f.reason ?? "")").font(.footnote).foregroundStyle(Color.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected photos")
        .onAppear { clipboard = LookClipboard.read() }
    }

    private func run(_ change: (inout EditRecipe) -> Void) {
        ran = "Applied to"
        let done = LookBatch.apply(keys, change: change)
        results = done
        // Recent shows each changed photo through its new look, redrawn one by one.
        let changed = done.filter(\.ok).map(\.key)
        if !changed.isEmpty { Task { await BatchExport.redrawRecent(changed) } }
    }

    private func export() {
        ran = "Exported"
        exporting = true
        results = []
        let keys = keys
        Task {
            results = await BatchExport.run(keys, settings: ExportSheet.remembered()) { results = $0 }
            exporting = false
        }
    }
}
