// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Export, as Tonalité's sheet (tonality-editor, web/src/lib/ui/ExportSheet.svelte): a file of the edit — JPEG or a
// 16-bit TIFF, at full size or a long edge, in sRGB, Display P3 or Rec.2020 — then added to Photos as a photo of its
// own, or shared. Its choices are remembered, except the colour, which starts from Settings' output space.
//
// The phone's one addition: the edit can also be saved into the photo itself in Photos (Photos shows it and keeps the
// original), which is what Tonalité's sidecar is to the web editor.

import Export
import Library
import SwiftUI

struct ExportSheet: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSheet.remembered()
    @State private var phase = Phase.idle
    @State private var confirmingRevert = false

    enum Phase: Equatable {
        case idle, running
        case done(URL, addedToPhotos: Bool)
        case failed(String)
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
            }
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
        if case .failed(let error) = phase {
            Text(error).font(.subheadline).foregroundStyle(Color.danger)
        }
        Button(phase == .idle ? "Export" : "Try again") { start() }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(Color.ground)
            .background(Color.fg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .buttonStyle(.plain)
            .accessibilityIdentifier("export.start")
        inPhotos
    }

    /// The edit saved into the photo itself: what Photos shows, the original kept.
    private var inPhotos: some View {
        group("The photo in Photos") {
            Text("Save the edit into the photo: Photos shows it everywhere and keeps the original. Reverting in Photos takes it back out.")
                .font(.caption).foregroundStyle(Color.fg2)
            Wrap {
                Button("Save the edit to the photo") {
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
            Wrap {
                Button(added ? "Added to Photos" : "Add to Photos") {
                    Task {
                        do {
                            try await PhotoLibrary.addPhoto(file: url)
                            phase = .done(url, addedToPhotos: true)
                        } catch {
                            phase = .failed("Couldn’t add it to Photos: \(error.localizedDescription)")
                        }
                    }
                }
                .chip()
                .disabled(added)
                ShareLink("Share…", item: url)
                    .chip()
            }
            Button("Export another") { phase = .idle }
                .font(.subheadline).foregroundStyle(Color.fg2).buttonStyle(.plain)
        }
    }

    private func start() {
        Self.remember(settings)
        phase = .running
        Task {
            do {
                let url = try await model.exportFile(settings)
                phase = .done(url, addedToPhotos: false)
            } catch {
                phase = .failed("Couldn’t export: \(error.localizedDescription)")
            }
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

    private static func remember(_ s: ExportSettings) {
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "exportSettings") }
    }
}
