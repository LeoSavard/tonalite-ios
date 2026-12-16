// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Virtual copies (tonality-editor, web/src/lib/modules/copies/VirtualCopies.svelte; its DESIGN.md §15, "Virtual
// copies"): further entries for this photo — two deliverable looks from one file — each with its own edit and history.
// The photo and its copies are listed here, once there is a copy; a new one is made from a version's menu in History
// (HistoryPanel.swift: the owner's note, 2026-12-16), from that version. The web keeps them in the
// photo's sidecar; the phone keeps each copy's edit beside the photo's (`PhotoEdit.copies`), and since Photos holds one
// edit per photo, the photo's own goes into the original and a copy leaves through Export, as a photo of its own.

import History
import SwiftUI

struct VirtualCopies: View {
    let model: EditorModel

    /// The copy whose name field is open, to rename it.
    @State private var naming: String?
    @State private var name = ""
    @FocusState private var typing: Bool
    @State private var armed: String?

    var body: some View {
        let copies = model.copies
        let current = model.copy
        VStack(alignment: .leading, spacing: 6) {
            if !copies.isEmpty {
                Text("Virtual copies").font(.caption).foregroundStyle(Color.fg2)
            }
            if naming != nil {
                HStack(spacing: 6) {
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .focused($typing)
                        .onSubmit(submit)
                        .accessibilityIdentifier("copy.name")
                    Button("Rename", action: submit)
                        .chip(.primary)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("copy.submit")
                }
                // Lifted above the keyboard with its button while typed in.
                .typingRow(typing)
            }
            if !copies.isEmpty {
                row(title: model.filename ?? "The photo", here: current == nil) { model.open(copy: nil) }
                ForEach(copies) { c in
                    HStack(spacing: 6) {
                        row(title: c.name, here: current?.id == c.id) { model.open(copy: c) }
                        Button("Rename") {
                            naming = c.id
                            name = c.name
                        }
                        .controlButton(.quiet)
                        .accessibilityLabel("Rename \(c.name)")
                        Button(armed == c.id ? "Remove?" : "Remove") {
                            if armed == c.id { armed = nil; model.removeCopy(c.id) } else { armed = c.id }
                        }
                        .controlButton(.quiet)
                        .foregroundStyle(armed == c.id ? Color.danger : Color.fg2)
                        .disabled(current?.id == c.id)
                        .accessibilityLabel(armed == c.id ? "Confirm removing \(c.name)" : "Remove \(c.name)")
                        .accessibilityIdentifier("copy.remove")
                    }
                }
                Caption(text: "Removing a copy takes its edit off this iPhone. A copy leaves through Export, as a photo of its own: Photos keeps one edit in the original, the photo's own.")
            }
        }
    }

    /// The photo or a copy: "· this one" where it is open, else a link to it.
    private func row(title: String, here: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Text(here ? "\(title) · this one" : title)
                .font(.subheadline)
                .underline(!here)
                .foregroundStyle(Color.fg)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(here)
        .accessibilityAddTraits(here ? .isSelected : [])
        .accessibilityIdentifier("copy.open")
    }

    private func submit() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let what = naming else { return }
        model.renameCopy(what, n)
        naming = nil
    }
}
