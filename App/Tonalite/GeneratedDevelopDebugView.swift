// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Settings → Debug → Generated develop (Debug builds only): docs/SHADER-COMPARISON.md step 3 on this phone. A photo
// from Recent is opened as the editor opens it (its own `EditorModel`, since Settings is reached with no photo open),
// then the develop tonality-editor generates from its WGSL and the hand-written one run twenty times each on the same
// texture under the photo's saved edit (`PhotoRenderer.compareGeneratedDevelop`): mean and 99th-percentile ΔE2000
// between the two pictures, median and 95th-percentile GPU time of each, written as JSON into the app's Documents
// folder (Files → On My iPhone → Tonalité) to share. Nothing the editor shows comes from the generated kernel.
//
// Written without a Mac to compile it: the owner runs it on a real DNG.

#if DEBUG
import Develop
import Render
import SwiftUI

struct GeneratedDevelopDebugView: View {
    @State private var model = EditorModel()
    @State private var recent = RecentStore.shared
    @State private var report: GeneratedDevelopComparison?
    @State private var written: URL?
    @State private var problem: String?
    @State private var running = false
    @State private var chosen: String?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let longEdge = Int((max(geometry.size.width, geometry.size.height) * displayScale).rounded(.up))
            Form {
                Section {
                    Text("Both kernels on the photo's own texture at the screen's size, under its saved edit, 20 runs each. The hand-written kernel is what the editor shows; nothing here changes that.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                } header: { Text("Generated against hand-written") }
                Section("Photo") {
                    if recent.entries.isEmpty {
                        Text("Nothing in Recent: open a photo in the editor first.").foregroundStyle(Color.muted)
                    }
                    ForEach(recent.entries) { entry in
                        Button {
                            report = nil
                            written = nil
                            problem = nil
                            chosen = entry.key
                            model.openRecent(entry.key, longEdge: longEdge)
                        } label: {
                            HStack {
                                Text(entry.fileName).lineLimit(1)
                                Spacer()
                                if chosen == entry.key, model.phase == .showing { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityIdentifier("debug.generated.photo")
                    }
                    status
                }
                Section("Comparison") {
                    Button(running ? "Running…" : "Run both kernels 20 times") { run() }
                        .disabled(model.phase != .showing || running)
                        .accessibilityIdentifier("debug.generated.run")
                    if let report {
                        Text(report.summary).font(.footnote.monospacedDigit()).textSelection(.enabled)
                        ForEach(report.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(Color.fg2) }
                    }
                    if let written {
                        Text("Written to \(written.lastPathComponent) in the app's Documents folder.").font(.footnote).foregroundStyle(Color.fg2)
                    }
                    if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
                }
                .listRowBackground(Color.panel)
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
        }
        .navigationTitle("Generated develop")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.closePhoto() }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .empty: Text("Choose a photo.").font(.footnote).foregroundStyle(Color.muted)
        case .loading: Text("Opening…").font(.footnote).foregroundStyle(Color.muted)
        case .showing:
            if let info = model.info {
                Text("\(info.pixelWidth) × \(info.pixelHeight), \(info.isRAW ? "a RAW" : "a developed file")")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
        case .saving: Text("Saving…").font(.footnote).foregroundStyle(Color.muted)
        case .failed(let why): Text(why).font(.footnote).foregroundStyle(.red)
        }
    }

    /// Runs on the main actor, where the renderer lives: the screen waits while the GPU works (a few seconds).
    private func run() {
        guard let renderer = model.renderer else {
            problem = "No renderer: the GPU could not be set up."
            return
        }
        running = true
        problem = nil
        Task { @MainActor in
            defer { running = false }
            do {
                let r = try renderer.compareGeneratedDevelop(runs: 20)
                report = r
                written = try Self.write(r)
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// The report as JSON in the app's Documents folder, named by the moment.
    static func write(_ r: GeneratedDevelopComparison) throws -> URL {
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let stamp = r.date.replacingOccurrences(of: ":", with: "-")
        let url = documents.appendingPathComponent("generated-develop-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(r).write(to: url, options: .atomic)
        return url
    }
}
#endif
