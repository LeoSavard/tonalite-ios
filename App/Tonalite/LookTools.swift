// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A photo's look, taken elsewhere (tonality-editor, web/src/lib/ui/LookTools.svelte, with
// web/src/lib/state/look-clipboard.ts and presets.ts; its DESIGN.md §15, "Presets, copy and paste, sync"): chosen
// sections copied and pasted onto another photo, and kept as presets — applied here, exported as files, imported
// from them. The web keeps the clipboard in the browser and presets on the person's server; the phone keeps both on
// the phone (UserDefaults, and a JSON file in Application Support). Files stands in for the web's upload, and the
// share sheet for its download.

import Develop
import Server
import SwiftUI
import UniformTypeIdentifiers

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
    static func copy(_ edit: EditRecipe, from: String, sections: [EditSection]) {
        let entry = LookClipboard(edit: edit, from: from, copiedAt: Date(), sections: sections)
        UserDefaults.standard.set(try? JSONEncoder().encode(entry), forKey: key)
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

struct LookTools: View {
    let model: EditorModel
    private var store: PresetStore { PresetStore.shared }

    private enum Choosing { case copy, save }
    @State private var clipboard = LookClipboard.read()
    /// What the section chooser is open for, if anything, and what it has ticked.
    @State private var choosing: Choosing?
    @State private var chosen: [EditSection] = LookClipboard.lastSections()
    @State private var name = ""
    @FocusState private var naming: Bool
    @State private var error = ""
    @State private var note = ""
    @State private var armed: String?
    @State private var importing = false
    @State private var sharing: ExportSheet.ExportedFile?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Look").font(.caption).foregroundStyle(Color.fg2)
                Button("Copy…") { open(.copy) }
                    .chip(pressed: choosing == .copy)
                    .accessibilityLabel("Copy the look")
                    .accessibilityIdentifier("look.copy")
                Button("Paste") { paste() }
                    .chip()
                    .disabled(clipboard == nil)
                    .accessibilityLabel(clipboard.map { "Paste \(EditSection.describe($0.sections))" } ?? "Paste")
                    .accessibilityIdentifier("look.paste")
                if let clipboard {
                    Text("from \(clipboard.from)")
                        .font(.caption).foregroundStyle(Color.fg2).lineLimit(1).truncationMode(.middle)
                }
            }
            if choosing == .copy {
                chooser
                HStack(spacing: 6) {
                    Button("Copy these") { copy() }
                        .chip(.primary)
                        .disabled(chosen.isEmpty)
                        .accessibilityIdentifier("look.copyThese")
                    Button("Cancel") { choosing = nil }.controlButton(.quiet)
                }
            }
            HStack(spacing: 6) {
                Text("Presets").font(.caption).foregroundStyle(Color.fg2)
                Button("Save as preset…") { open(.save) }
                    .chip(pressed: choosing == .save)
                    .accessibilityIdentifier("preset.new")
                Button("Import…") { importing = true }
                    .chip()
                    .accessibilityLabel("Import a preset file")
                    .accessibilityIdentifier("preset.import")
            }
            .padding(.top, 2)
            if choosing == .save {
                chooser
                // The name and Save on one row, lifted above the keyboard while typed in (`typingRow`); Return saves.
                HStack(spacing: 6) {
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .focused($naming)
                        .onSubmit { if canSave { save() } }
                        .accessibilityLabel("Preset name")
                        .accessibilityIdentifier("preset.name")
                    Button("Save preset") { save() }
                        .chip(.primary)
                        .disabled(!canSave)
                        .accessibilityIdentifier("preset.save")
                    Button("Cancel") { choosing = nil }.controlButton(.quiet)
                }
                .typingRow(naming)
            }
            if !error.isEmpty {
                Text(error).font(.footnote).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
            }
            if !note.isEmpty {
                Caption(text: note)
            }
            ForEach(store.presets) { p in
                HStack(spacing: 6) {
                    Button {
                        apply(p)
                    } label: {
                        Text(p.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .chip()
                    .accessibilityLabel(p.name)
                    .accessibilityHint("Applies \(EditSection.describe(p.sections))")
                    .accessibilityIdentifier("preset.apply")
                    Button("Export") { export(p) }
                        .controlButton(.quiet)
                        .accessibilityLabel("Export \(p.name)")
                        .accessibilityIdentifier("preset.export")
                    Button(armed == p.id ? "Delete?" : "Delete") { remove(p) }
                        .controlButton(.quiet)
                        .foregroundStyle(armed == p.id ? Color.danger : Color.fg2)
                        .accessibilityLabel(armed == p.id ? "Confirm deleting \(p.name)" : "Delete \(p.name)")
                        .accessibilityIdentifier("preset.delete")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            error = ""
            note = ""
            do {
                let leftOut = try store.importFile(at: result.get())
                if !leftOut.isEmpty {
                    note = "Left out what this iPhone can’t do yet: \(leftOut.joined(separator: ", "))."
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
        .sheet(item: $sharing) { file in
            ShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .onAppear { clipboard = LookClipboard.read() }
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

    private func open(_ what: Choosing) {
        choosing = choosing == what ? nil : what
        error = ""
        note = ""
        chosen = LookClipboard.lastSections()
    }

    private func copy() {
        LookClipboard.copy(model.recipe, from: model.filename ?? "this photo", sections: chosen)
        clipboard = LookClipboard.read()
        choosing = nil
    }

    private func paste() {
        guard let clipboard = LookClipboard.read() else { return }
        EditSection.take(clipboard.sections, from: clipboard.edit, into: &model.recipe)
        model.commit()
    }

    private func save() {
        store.add(Preset(name: name.trimmingCharacters(in: .whitespaces), sections: chosen, from: model.recipe))
        choosing = nil
        name = ""
    }

    private func apply(_ p: Preset) {
        p.apply(to: &model.recipe)
        model.commit()
    }

    private func remove(_ p: Preset) {
        guard armed == p.id else { armed = p.id; return }
        store.remove(p.id)
        armed = nil
    }

    private func export(_ p: Preset) {
        do {
            sharing = ExportSheet.ExportedFile(url: try store.exportFile(p))
        } catch {
            self.error = error.localizedDescription
        }
    }
}
