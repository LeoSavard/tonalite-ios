// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip on its own (docs/VIDEO-EDITOR.md, "A clip's own edit"; the owner, 2026-12-13: "a way to go into a video and
// edit it separately from the timeline, audio levels, stabilisation, colour grading, etc. and the changes must be
// applied in the timeline"): its grade (a still of it edited in the photo editor), its sound's level, and its
// steadying. Kept as Cut's ClipEdit by the clip's key, and applied wherever the clip is used. The web editor has no
// such page yet: this is the phone's.

import AVFoundation
import AVKit
import Cut
import Export
import SwiftUI

@MainActor
@Observable
final class ClipModel {
    let key: String
    let player = AVPlayer()
    let library = VideoLibrary.shared
    /// The level while the slider is held, before it is kept.
    var level: Double = 0
    /// The steadying's measure, 0 to 1, while it runs.
    var measuring: Double?
    private var measure: Task<Void, Never>?

    init(key: String) {
        self.key = key
        level = library.edit(key).volumeDB
    }

    var clip: Footage? { library.clip(key) }
    var edit: ClipEdit { library.edit(key) }
    var playhead: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }

    func load() async {
        await library.load()
        level = edit.volumeDB
        await show()
    }

    /// The whole clip, as edited, in the viewer, where it was.
    func show() async {
        guard let clip else { return }
        let at = player.currentItem == nil ? 0 : playhead
        var p = Project.create(name: clip.name)
        p.add(key: key, duration: clip.duration)
        do {
            let s = try await StorylineComposition.make(p, clips: library.clips, edits: library.edits, scale: 0.5)
            player.replaceCurrentItem(with: s.playerItem())
            await player.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } catch {
            library.problem = "\(error)"
        }
    }

    private func change(_ body: (inout ClipEdit) -> Void) {
        var e = edit
        body(&e)
        library.setEdit(key, e)
        Task { await show() }
    }

    func keepLevel() { change { $0.volumeDB = (level * 2).rounded() / 2 } }
    func setMuted(_ muted: Bool) { change { $0.muted = muted } }
    func clearGrade() { change { $0.grade = nil; $0.gradeFrom = nil } }

    /// Steadied: by the phone's motion where the take has it beside its film (Tonalité's camera writes it), each
    /// frame turned about all three axes; otherwise measured on the picture (each frame against the one before) and
    /// shifted. Then kept. Off: forgotten.
    func setSteady(_ on: Bool) {
        guard on else {
            measure?.cancel()
            measuring = nil
            change { $0.steady = nil }
            return
        }
        guard let url = clip?.url, measuring == nil else { return }
        measuring = 0
        measure = Task {
            do {
                let steady = try await Task.detached(priority: .userInitiated) {
                    if SteadyAnalysis.hasMotion(url), let byMotion = try? await SteadyAnalysis.fromMotion(url) { return byMotion }
                    return try await SteadyAnalysis.measure(url) { p in Task { @MainActor in if self.measuring != nil { self.measuring = p } } }
                }.value
                guard !Task.isCancelled, measuring != nil else { return }
                measuring = nil
                change { $0.steady = steady }
            } catch {
                measuring = nil
                library.problem = "The clip could not be steadied: \(error)"
            }
        }
    }

    /// The clip is a take of Tonalité's camera, with the phone's motion beside its film.
    var hasMotion: Bool { clip.map { SteadyAnalysis.hasMotion($0.url) } ?? false }

    func gradeStill() async -> URL? {
        player.pause()
        return await library.gradeStill(key, at: playhead)
    }
}

struct ClipEditorView: View {
    let key: String
    /// Opens a still in the photo editor (Home's `openFile`).
    let edit: (URL) -> Void
    @State private var model: ClipModel
    @State private var library = VideoLibrary.shared
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    init(key: String, edit: @escaping (URL) -> Void) {
        self.key = key
        self.edit = edit
        _model = State(initialValue: ClipModel(key: key))
    }

    /// What a clip's edit does, in a few words.
    static func summary(_ e: ClipEdit) -> String {
        var parts: [String] = []
        if e.gradeFrom != nil { parts.append(e.grade == nil ? "graded as it came" : "graded") }
        if e.muted { parts.append("muted") } else if e.volumeDB != 0 { parts.append(String(format: "%+.1f dB", e.volumeDB)) }
        if let s = e.steady { parts.append(s.byMotion ? "steadied by motion" : "steadied") }
        return parts.isEmpty ? "As it came" : parts.joined(separator: " · ").capitalizedFirst
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VideoPlayer(player: model.player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
                Text("What is done here applies wherever this clip is used: "
                     + (library.uses(key).isEmpty ? "no timeline uses it yet." : library.uses(key).map(\.name).joined(separator: ", ") + "."))
                    .font(.footnote).foregroundStyle(Color.fg2)
                    .accessibilityIdentifier("clip.uses")
                grade
                sound
                steady
            }
            .padding(16)
        }
        .background(Color.ground)
        .navigationTitle(model.clip?.name ?? "Clip")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.clip?.imported == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Delete this video", systemImage: "trash", role: .destructive) { deleting = true }
                    } label: { Label("Clip", systemImage: "ellipsis.circle") }
                }
            }
        }
        .confirmationDialog("Delete this video from the phone?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete the video", role: .destructive) {
                model.player.pause()
                library.deleteImported(key)
                dismiss()
            }
        } message: {
            Text("It is taken out of every timeline that uses it. The original in Photos or Files stays.")
        }
        .alert("Can’t do that", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(library.problem ?? "") }
        .task { await model.load() }
        .onAppear { library.refreshGrades(); Task { await model.show() } }
        .onDisappear { model.player.pause() }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(Color.fg)
    }

    private var grade: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Grade")
            HStack {
                Button {
                    Task { if let still = await model.gradeStill() { edit(still) } }
                } label: { Text("Grade").fixedSize().padding(.horizontal, 12) }
                .buttonStyle(ControlButtonStyle(tone: .primary))
                .accessibilityHint("Opens the frame under the playhead in the photo editor; the clip takes its edit")
                .accessibilityIdentifier("clip.grade")
                Spacer()
                let e = model.edit
                Text(e.grade == nil ? (e.gradeFrom == nil ? "Not graded" : "Graded as it came") : "Graded")
                    .font(.footnote).foregroundStyle(Color.fg2)
                if e.gradeFrom != nil {
                    Button("Clear the grade") { model.clearGrade() }.buttonStyle(ControlButtonStyle(tone: .quiet))
                        .accessibilityIdentifier("clip.clearGrade")
                }
            }
            Text("The frame under the playhead opens in the photo editor: whatever is done to it there grades every frame of the clip.")
                .font(.footnote).foregroundStyle(Color.fg2)
        }
    }

    private var sound: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Sound")
            HStack {
                Text("Level").foregroundStyle(Color.fg)
                Slider(value: $model.level, in: ClipEdit.volumeRange, step: 0.5) { editing in
                    if !editing { model.keepLevel() }
                }
                .accessibilityLabel("Level")
                .accessibilityValue(String(format: "%+.1f decibels", model.level))
                .accessibilityIdentifier("clip.level")
                .disabled(model.edit.muted)
                Text(String(format: "%+.1f dB", model.level)).font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2)
                    .frame(minWidth: 60, alignment: .trailing)
            }
            Toggle("Mute", isOn: Binding(get: { model.edit.muted }, set: { model.setMuted($0) }))
                .accessibilityIdentifier("clip.mute")
        }
    }

    private var steady: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Steadying")
            Toggle("Steady the picture", isOn: Binding(get: { model.edit.steady != nil || model.measuring != nil },
                                                       set: { model.setSteady($0) }))
                .accessibilityIdentifier("clip.steady")
            if let m = model.measuring {
                ProgressView(value: m) { Text("Measuring the shake…").font(.footnote) }.tint(Color.pick)
                    .accessibilityIdentifier("clip.steady.progress")
            } else if let s = model.edit.steady {
                Text(s.byMotion
                     ? String(format: "Steadied by the phone's motion, recorded with the take: each frame turned back onto a smooth path, its roll included, the picture enlarged by %.0f %% so that its edges don't show.",
                              (s.zoom - 1) * 100)
                     : String(format: "Steadied by the picture: each frame shifted against the shake, the picture enlarged by %.0f %% so that its edges don't show.",
                              (s.zoom - 1) * 100))
                    .font(.footnote).foregroundStyle(Color.fg2)
                    .accessibilityIdentifier("clip.steady.how")
            } else if model.hasMotion {
                Text("This take has the phone's motion beside it: each frame is turned back onto a smooth path, turns and roll included. The picture is enlarged a little.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            } else {
                Text("Measures how the picture shakes from frame to frame and shifts each frame along a smooth path. The picture is enlarged a little; turns of the camera are not undone.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
