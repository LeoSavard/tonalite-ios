// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's look, taken elsewhere (tonality-editor, web/src/lib/ui/LookTools.svelte, with
// web/src/lib/state/look-clipboard.ts and presets.ts; its DESIGN.md §15, "Presets, copy and paste, sync"): chosen
// sections copied and pasted onto another photo, and kept as presets — applied here, exported as files, imported
// from them. The web keeps the clipboard in the browser and presets on the person's server; the phone keeps both on
// the phone (UserDefaults, and a JSON file in Application Support). Files stands in for the web's upload, and the
// share sheet for its download.
//
// On the phone these are a version's, from History's version menu (HistoryPanel.swift): its look copied, or kept as a
// preset, in this sheet; Paste, and the presets applied, exported or deleted, from History's header. The owner's note,
// 2026-12-16: History's rows of buttons took the panel; the web's History still has them as rows.

import Develop
import Server
import SwiftUI
import UniformTypeIdentifiers

/// The look copied, as state (the web's `$lib/state/look.svelte`, 818c544): while there is one, Paste sits beside Undo
/// in the editor's top bar.
@MainActor
@Observable
final class CopiedLook {
    static let shared = CopiedLook()
    var copied: LookClipboard? = LookClipboard.read()
}

/// The copied look: a device-local clipboard, as the web's `sidecar:look-clipboard`.
struct LookClipboard: Codable, Equatable {
    var edit: EditRecipe
    /// The photo it was copied from, which labels the paste.
    var from: String
    var copiedAt: Date
    var sections: [EditSection]

    private static let key = "look.clipboard"
    private static let choiceKey = "look.sections"

    static func read() -> LookClipboard? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(LookClipboard.self, from: $0) }
    }

    /// Copies `sections` of `edit`; the choice is remembered for the next copy.
    @MainActor static func copy(_ edit: EditRecipe, from: String, sections: [EditSection]) {
        let entry = LookClipboard(edit: edit, from: from, copiedAt: Date(), sections: sections)
        UserDefaults.standard.set(try? JSONEncoder().encode(entry), forKey: key)
        UserDefaults.standard.set(sections.map(\.rawValue), forKey: choiceKey)
        CopiedLook.shared.copied = entry
    }

    /// Remembers `sections` as the choice for the next copy or preset.
    static func remember(_ sections: [EditSection]) {
        UserDefaults.standard.set(sections.map(\.rawValue), forKey: choiceKey)
    }

    /// The sections last chosen for a copy, or the look's.
    static func lastSections() -> [EditSection] {
        let s = (UserDefaults.standard.stringArray(forKey: choiceKey) ?? []).compactMap(EditSection.init(rawValue:))
        return s.isEmpty ? EditSection.look : s
    }
}

/// This iPhone's presets, by name (the web's are the person's, on their server).
@MainActor @Observable
final class PresetStore {
    static let shared = PresetStore()

    private(set) var presets: [Preset] = []
    @ObservationIgnored private let file: URL?

    init() {
        file = try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("presets.json")
        if let file, let data = try? Data(contentsOf: file) {
            presets = (try? JSONDecoder().decode([Preset].self, from: data)) ?? []
        }
    }

    func add(_ preset: Preset) {
        presets.append(preset)
        presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
    }

    func remove(_ id: String) {
        presets.removeAll { $0.id == id }
        save()
    }

    /// Reads the preset file at `url` (picked in Files) and keeps it; what the phone can't do of it, named.
    func importFile(at url: URL) throws -> [String] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let (preset, leftOut) = try Preset.read(Data(contentsOf: url), fileName: url.lastPathComponent)
        add(preset)
        return leftOut
    }

    /// The preset written as a file to hand to the share sheet.
    func exportFile(_ preset: Preset) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("presets", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(preset.fileName)
        try preset.file().write(to: url, options: .atomic)
        return url
    }

    private func save() {
        guard let file else { return }
        try? JSONEncoder().encode(presets).write(to: file, options: .atomic)
    }
}

/// A version's look, copied or kept as a preset: the sections to take, ticked (the web's chooser), and for a preset
/// its name.
struct LookSheet: View {
    enum Purpose { case copy, preset }

    struct Request: Identifiable {
        let purpose: Purpose
        let recipe: EditRecipe
        /// The version's name, as History shows it.
        let version: String
        var id: String { "\(purpose)-\(version)" }
    }

    let request: Request
    /// The photo the look is taken from, which labels a paste.
    let photo: String
    let done: () -> Void

    @State private var chosen: [EditSection] = LookClipboard.lastSections()
    @State private var name = ""
    @FocusState private var naming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(request.purpose == .copy ? "Copy the look" : "Save as preset")
                .font(.headline).foregroundStyle(Color.fg)
            Text("From “\(request.version)”. Tick what to take.")
                .font(.footnote).foregroundStyle(Color.fg2)
            chooser
            if request.purpose == .preset {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    .focused($naming)
                    .onSubmit { if canSave { save() } }
                    .accessibilityLabel("Preset name")
                    .accessibilityIdentifier("preset.name")
            }
            HStack(spacing: 6) {
                if request.purpose == .copy {
                    Button("Copy these") { copy() }
                        .chip(.primary)
                        .disabled(chosen.isEmpty)
                        .accessibilityIdentifier("look.copyThese")
                } else {
                    Button("Save preset") { save() }
                        .chip(.primary)
                        .disabled(!canSave)
                        .accessibilityIdentifier("preset.save")
                }
                Button("Cancel", action: done).controlButton(.quiet)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel)
    }

    /// The sections, ticked or not, two to a row.
    private var chooser: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 2) {
            ForEach(EditSection.allCases, id: \.self) { s in
                let on = chosen.contains(s)
                Button {
                    if on { chosen.removeAll { $0 == s } } else { chosen.append(s) }
                } label: {
                    Label(s.label, systemImage: on ? "checkmark.square.fill" : "square")
                        .font(.footnote)
                        .foregroundStyle(on ? Color.fg : Color.fg2)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s.label)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("look.section.\(s.rawValue)")
            }
        }
        .padding(8)
        .background(Color.raised.opacity(0.5), in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }

    private var canSave: Bool { !chosen.isEmpty && !name.trimmingCharacters(in: .whitespaces).isEmpty }

    private func copy() {
        LookClipboard.copy(request.recipe, from: photo, sections: chosen)
        done()
    }

    private func save() {
        PresetStore.shared.add(Preset(name: name.trimmingCharacters(in: .whitespaces), sections: chosen, from: request.recipe))
        LookClipboard.remember(chosen)
        done()
    }
}
