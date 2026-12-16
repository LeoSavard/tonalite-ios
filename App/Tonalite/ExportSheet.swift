// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Export, as Tonalité's sheet (tonality-editor, web/src/lib/ui/ExportSheet.svelte): a file of the edit — JPEG or a
// 16-bit TIFF, at full size or a long edge, in sRGB, Display P3 or Rec.2020 — handed over the moment it is made, in
// one step, to where Save to says (the web's `ExportDestination`: Immich or this device; here Photos, as a photo of
// its own, or the share sheet). Its choices are remembered, except the colour, which starts from Settings' output
// space.
//
// The phone's own: Export sits in the sheet's top bar, where a sheet's action is, away from the home indicator, and
// the sheet opens at full height so every choice shows (the owner's report, 2026-12-08: at half height the button sat
// against the home indicator and the rest hid below it). And the edit can also be saved into the original in Photos
// (Photos shows it and keeps the original), which is what Tonalité's sidecar is to the web editor.

import Export
import Library
import History
import SwiftUI

struct ExportSheet: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSheet.remembered()
    @State private var destination = ExportSheet.rememberedDestination()
    @State private var phase = Phase.idle
    @State private var confirmingRevert = false
    /// The file the share sheet is showing.
    @State private var sharing: ExportedFile?
    /// Something that went wrong after the file was made (adding it to Photos).
    @State private var afterward: String?
    /// The file is going into Photos.
    @State private var adding = false

    enum Phase: Equatable {
        case idle, running
        case done(URL, addedToPhotos: Bool)
        case failed(String)
    }

    /// Where the file goes once made: the web's Save to.
    enum Destination: String, CaseIterable {
        case photos, share
    }

    struct ExportedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private static let sizes: [(String, Int?)] = [("Full size", nil), ("4096 px", 4096), ("2048 px", 2048), ("1024 px", 1024)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch phase {
                    case .idle, .failed: choices
                    case .running: running
                    case .done(let url, let added): done(url, added: added)
                    }
                }
                .padding(16)
            }
            .background(Color.ground)
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(phase == .running ? "Hide" : "Close") { dismiss() }
                }
                if phase == .idle || isFailed {
                    ToolbarItem(placement: .confirmationAction) {
                        // Filled, as the web's Export: the sheet's one action.
                        Button { start() } label: {
                            Text("Export").fontWeight(.semibold).foregroundStyle(Color.ground)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Color.fg)
                        .accessibilityIdentifier("export.start")
                    }
                }
            }
        }
        .sheet(item: $sharing) { file in
            ShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .confirmationDialog("Revert to the original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
            Button("Revert to original", role: .destructive) {
                model.revert()
                dismiss()
            }
        } message: {
            Text("Removes every edit from this photo in your library, other apps’ edits included. Your versions stay in History.")
        }
    }

    // MARK: Choosing

    @ViewBuilder private var choices: some View {
        group("Format") {
            row(ExportSettings.Format.allCases, label: { $0 == .jpeg ? "JPEG" : "TIFF, 16-bit" }, \.format)
        }
        if settings.format == .jpeg {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Quality").font(.caption).foregroundStyle(Color.fg2)
                    Spacer()
                    Text("\(settings.quality)").font(.caption.monospacedDigit()).foregroundStyle(Color.fg)
                }
                Slider(value: Binding(get: { Double(settings.quality) }, set: { settings.quality = Int($0.rounded()) }),
                       in: 60...100, step: 1)
            }
        }
        group("Size") {
            HStack(spacing: 6) {
                ForEach(Self.sizes, id: \.0) { label, value in
                    pill(label, on: settings.longEdge == value) { settings.longEdge = value }
                }
            }
        }
        group("Colour") {
            row(ExportSettings.Space.allCases, label: { [.srgb: "sRGB", .displayP3: "Display P3", .rec2020: "Rec.2020"][$0]! }, \.colorSpace)
            if settings.colorSpace == .rec2020 {
                Text("The widest of the three, for further editing or print. No screen shows all of it, and it shows its full range only where the file is opened colour-managed; a 16-bit TIFF keeps the most.")
                    .font(.caption).foregroundStyle(Color.fg2)
            }
        }
        group("Save to") {
            HStack(spacing: 6) {
                pill("Photos", on: destination == .photos) { destination = .photos }
                pill("Share", on: destination == .share) { destination = .share }
            }
            Text(destination == .photos
                 ? "Added to your Photos library as a photo of its own, beside the original."
                 : "The share sheet opens as soon as it’s ready: Save to Files, AirDrop, Mail or another app.")
                .font(.caption).foregroundStyle(Color.fg2)
        }
        if case .failed(let error) = phase {
            Text(error).font(.subheadline).foregroundStyle(Color.danger)
        }
        inPhotos
    }

    private var isFailed: Bool {
        if case .failed = phase { true } else { false }
    }

    /// The edit saved into the photo itself: what Photos shows, the original kept. A photo shared from another app
    /// isn't in the library: its edit is kept in Tonalité, and the export above is the photo made from it.
    @ViewBuilder private var inPhotos: some View {
        if let copy = model.copy {
            group("A virtual copy") {
                Text("“\(copy.name)” is a virtual copy: Photos keeps one edit in the original, the photo’s own, so a copy leaves through Export above, as a photo of its own.")
                    .font(.caption).foregroundStyle(Color.fg2)
            }
            .padding(.top, 12)
        } else if model.inLibrary {
            libraryPhoto
        } else {
            group("A shared photo") {
                Text("This photo came from another app, so it isn’t in your Photos library: its edit is kept in Tonalité, and shared again it continues. Export makes the photo of it.")
                    .font(.caption).foregroundStyle(Color.fg2)
            }
            .padding(.top, 12)
        }
    }

    private var libraryPhoto: some View {
        group("The original in Photos") {
            Text("Instead of a new photo, the edit can go into the original itself: Photos shows it everywhere and keeps the original. Reverting in Photos takes it back out.")
                .font(.caption).foregroundStyle(Color.fg2)
            Wrap {
                Button("Save the edit into the original") {
                    model.save()
                    dismiss()
                }
                .chip()
                .disabled(!model.hasUnsavedChanges || model.phase != .showing)
                Button("Revert to original") { confirmingRevert = true }
                    .chip()
                    .disabled(!model.canRevert || model.phase != .showing)
            }
        }
        .padding(.top, 12)
    }

    // MARK: Rendering and after

    private var running: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Developing at full size…").font(.subheadline).foregroundStyle(Color.fg)
            ProgressView().tint(Color.fg)
            Text("This can take a few seconds for a large RAW.").font(.caption).foregroundStyle(Color.fg2)
        }
    }

    private func done(_ url: URL, added: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Exported \(url.lastPathComponent)\(added ? ", into Photos" : "").")
                .font(.subheadline).foregroundStyle(Color.fg)
            if let afterward {
                Text(afterward).font(.subheadline).foregroundStyle(Color.danger)
            }
            Wrap {
                if !added {
                    Button("Add to Photos") { Task { await addToPhotos(url) } }
                        .chip()
                        .disabled(adding)
                }
                ShareLink(item: url) { Text(destination == .share && !added ? "Share again…" : "Share…") }
                    .chip()
            }
            Button("Export another") {
                afterward = nil
                phase = .idle
            }
            .font(.subheadline).foregroundStyle(Color.fg2).buttonStyle(.plain)
        }
    }

    /// One step, as the web's: the file is made, then handed to where Save to says.
    private func start() {
        Self.remember(settings)
        UserDefaults.standard.set(destination.rawValue, forKey: "exportDestination")
        let destination = destination
        afterward = nil
        phase = .running
        Task {
            let url: URL
            do {
                url = try await model.exportFile(settings)
            } catch {
                phase = .failed("Couldn’t export: \(error.localizedDescription)")
                return
            }
            switch destination {
            case .photos:
                // Still running until it is in Photos: the sheet shows it done once, there.
                await addToPhotos(url)
            case .share:
                phase = .done(url, addedToPhotos: false)
                sharing = ExportedFile(url: url)
            }
        }
    }

    private func addToPhotos(_ url: URL) async {
        guard !adding else { return }
        adding = true
        defer { adding = false }
        do {
            try await PhotoLibrary.addPhoto(file: url)
            afterward = nil
            phase = .done(url, addedToPhotos: true)
        } catch {
            let reason = error is PhotoLibraryError ? "\(error)" : error.localizedDescription
            afterward = "Exported, but couldn’t add it to Photos: \(reason)"
            phase = .done(url, addedToPhotos: false)
        }
    }

    // MARK: Parts

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(Color.fg2)
            content()
        }
    }

    private func row<T: Hashable>(_ values: [T], label: @escaping (T) -> String, _ path: WritableKeyPath<ExportSettings, T>) -> some View {
        HStack(spacing: 6) {
            ForEach(values, id: \.self) { v in
                pill(label(v), on: settings[keyPath: path] == v) { settings[keyPath: path] = v }
            }
        }
    }

    private func pill(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.caption)
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(on ? Color.ground : Color.fg)
                .background(on ? Color.fg : Color.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Remembered choices

    private static func remembered() -> ExportSettings {
        var s = UserDefaults.standard.data(forKey: "exportSettings")
            .flatMap { try? JSONDecoder().decode(ExportSettings.self, from: $0) } ?? ExportSettings()
        // As Tonalité's: the colour always starts from the output space; the rest is as last time.
        s.colorSpace = AppSettings.shared.outputSpace
        return s
    }

    private static func rememberedDestination() -> Destination {
        UserDefaults.standard.string(forKey: "exportDestination").flatMap(Destination.init(rawValue:)) ?? .photos
    }

    private static func remember(_ s: ExportSettings) {
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "exportSettings") }
    }
}
