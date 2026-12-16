// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline (docs/VIDEO-EDITOR.md), translated from Tonalité NLE's web editor (tonality-nle crates/nle/web:
// index.html, app.js; projects as crates/nle/src/project.rs keeps them, Cut's Project): the viewer, the cut's in and
// out set from the player, the storyline with Play and Export, and the exports. Videos are added from the phone's
// clips, Photos or Files (the owner, 2026-12-13). Each clip's own edit (grade, sound, steadying) is made in the clip
// editor (ClipEditor.swift) and applies here; the grade goes through the photo editor's develop (Export's
// VideoGrade.swift).

import AVFoundation
import AVKit
import Cut
import Export
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class VideoModel {
    var project: Project
    var selected: Int?
    /// What the viewer says, as the web's `#now`.
    var now = "Pick a clip of the storyline."
    var exports: [URL] = []
    var exporting: Double?
    var problem: String?
    let player = AVPlayer()
    let library = VideoLibrary.shared
    private let exportsFolder: URL

    init(project: Project) {
        self.project = project
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        exportsFolder = documents.appendingPathComponent("Exports", isDirectory: true)
    }

    func load() async {
        try? FileManager.default.createDirectory(at: exportsFolder, withIntermediateDirectories: true)
        await library.load()
        if let p = library.project(project.id) { project = p }
        loadExports()
    }

    private func save() { library.save(project) }

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        project.name = String(trimmed.prefix(80))
        save()
    }

    /// A change to the timeline's settings (TimelineSettingsView), saved; the viewer shows the storyline again in
    /// the new frame and colour.
    func update(_ change: (inout Project) -> Void) {
        let before = project
        change(&project)
        guard project != before else { return }
        save()
        Task {
            if let i = selected { await select(i) } else if player.currentItem != nil { await show(project, at: playhead) }
        }
    }

    /// What the storyline is: its length, rate, colour and codec.
    var summary: String {
        let p = project
        return "\(Self.time(p.duration)) · \(p.width)×\(p.height) · \(p.fps.formatted()) fps · \(p.encoding.colour.short) · \(p.encoding.video.short)"
    }

    // MARK: The viewer

    /// A clip of the storyline in the viewer: the whole clip, as edited, at its in point, so that its in and out can
    /// be set from the player.
    func select(_ i: Int) async {
        guard project.items.indices.contains(i), let d = library.durations[project.items[i].key] else { return }
        selected = i
        var whole = project
        whole.items = [project.items[i]]
        whole.items[0].inS = 0
        whole.items[0].outS = d
        now = "Storyline \(i + 1): \(library.clip(project.items[i].key)?.name ?? "") · set its in and out from the player"
        await show(whole, at: project.items[i].inS)
    }

    private func show(_ p: Project, at time: Double) async {
        do {
            await library.provideGradeFiles(p)
            let s = try await StorylineComposition.make(p, clips: library.clips, edits: library.edits, turns: library.turns, scale: 0.5)
            player.replaceCurrentItem(with: s.playerItem())
            await player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } catch {
            problem = "\(error)"
        }
    }

    func playAll() async {
        selected = nil
        await show(project, at: 0)
        player.play()
        now = "The storyline, \(Self.time(project.duration))"
    }

    var playhead: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }

    // MARK: The cut

    func setIn() {
        guard let i = selected, let d = library.durations[project.items[i].key] else { return }
        project.trim(i, inS: playhead, clipDuration: d)
        save()
    }

    func setOut() {
        guard let i = selected, let d = library.durations[project.items[i].key] else { return }
        project.trim(i, outS: playhead, clipDuration: d)
        save()
    }

    /// Clips added whole at the end, in order.
    func add(_ keys: [String]) {
        for key in keys {
            guard let d = library.durations[key] else { continue }
            project.add(key: key, duration: d)
        }
        if !keys.isEmpty { save() }
    }

    func move(by step: Int) {
        guard let i = selected, project.items.indices.contains(i + step) else { return }
        project.move(from: i, to: i + step)
        selected = i + step
        save()
    }

    func remove() {
        guard let i = selected else { return }
        project.remove(at: i)
        selected = nil
        player.replaceCurrentItem(with: nil)
        now = "Pick a clip of the storyline."
        save()
    }

    // MARK: Exports

    func loadExports() {
        let files = (try? FileManager.default.contentsOfDirectory(at: exportsFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // The phone's exports (.mov) and the renders back from your server (.mp4, ServerJobs.swift).
        exports = files.filter { ["mov", "mp4"].contains($0.pathExtension) }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    func export() async {
        do {
            try project.validate(durations: library.durations)
            await library.provideGradeFiles(project)
            let s = try await StorylineComposition.make(project, clips: library.clips, edits: library.edits, turns: library.turns)
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let name = FootagePathName.cleaned(project.name) + "-" + f.string(from: Date()) + ".mov"
            let out = exportsFolder.appendingPathComponent(name)
            exporting = 0
            try await s.export(to: out, project: project) { p in Task { @MainActor in self.exporting = p } }
            exporting = nil
            loadExports()
        } catch {
            exporting = nil
            problem = "\(error)"
        }
    }

    static func time(_ s: Double) -> String {
        let t = max(0, s)
        return String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
}

/// Where videos come from, for a timeline or for the clips: the phone's clips, Photos or Files.
struct AddVideoMenu: View {
    /// Shows the phone's own clips to choose from; nil where they are already in view.
    var fromClips: (() -> Void)?
    let added: ([String]) -> Void
    @State private var choosing = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var browsing = false

    var body: some View {
        Menu {
            if let fromClips {
                Button("From your clips", systemImage: "film.stack", action: fromClips)
                    .accessibilityIdentifier("video.add.clips")
            }
            Button("From Photos", systemImage: "photo.on.rectangle") { choosing = true }
                .accessibilityIdentifier("video.add.photos")
            Button("From Files", systemImage: "folder") { browsing = true }
                .accessibilityIdentifier("video.add.files")
        } label: {
            Label("Add video", systemImage: "plus").fixedSize().padding(.horizontal, 8)
        }
        .buttonStyle(ControlButtonStyle(tone: .primary))
        .accessibilityIdentifier("video.addVideo")
        .photosPicker(isPresented: $choosing, selection: $picked, matching: .videos, photoLibrary: .shared())
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { added(await VideoLibrary.shared.bringIn(items)) }
        }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { added(await VideoLibrary.shared.bringIn(urls)) } }
        }
    }
}

struct VideoEditorView: View {
    /// Opens a still in the photo editor (Home's `openFile`).
    let edit: (URL) -> Void
    @State private var model: VideoModel
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting = false
    @State private var pickingClips = false
    @State private var settings = false
    @State private var sharing: URL?
    @State private var playing: URL?
    @State private var library = VideoLibrary.shared
    @State private var navigation = HomeNavigation.shared
    @Environment(\.dismiss) private var dismiss

    init(project: Project, edit: @escaping (URL) -> Void) {
        self.edit = edit
        _model = State(initialValue: VideoModel(project: project))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                viewer
                if model.selected != nil { cut }
                storyline
                exportsSection
            }
            .padding(16)
        }
        .background(Color.ground)
        .navigationTitle(model.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") { newName = model.project.name; naming = true }
                        .accessibilityIdentifier("video.rename")
                    Button("Settings", systemImage: "slider.horizontal.3") { settings = true }
                        .accessibilityIdentifier("video.settings")
                    Button("Delete this timeline", systemImage: "trash", role: .destructive) { deleting = true }
                        .accessibilityIdentifier("video.delete")
                } label: {
                    Label("Timeline", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("video.project")
            }
        }
        .alert("Name of the timeline", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Rename") { model.rename(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(model.project.name)”?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete the timeline", role: .destructive) {
                model.player.pause()
                library.delete(model.project.id)
                dismiss()
            }
        } message: {
            Text("Its clips and exports stay.")
        }
        .alert("Can’t do that", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.problem ?? "") }
        .sheet(isPresented: $settings) {
            TimelineSettingsView(model: model)
        }
        .sheet(isPresented: $pickingClips) {
            ClipPicker(inStoryline: model.project.items.map(\.key)) { keys in model.add(keys) }
        }
        .sheet(item: Binding(get: { sharing.map(SharedFile.init) }, set: { sharing = $0?.url })) { file in
            ShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .sheet(item: Binding(get: { playing.map(SharedFile.init) }, set: { playing = $0?.url })) { file in
            VideoPlayer(player: AVPlayer(url: file.url)).ignoresSafeArea()
        }
        .task { await model.load() }
        .onDisappear { model.player.pause() }
    }

    private var viewer: some View {
        VStack(alignment: .leading, spacing: 8) {
            VideoPlayer(player: model.player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            Text(model.now).font(.footnote).foregroundStyle(Color.fg2)
                .accessibilityIdentifier("video.now")
        }
    }

    /// The selected clip's in and out, its place, and the way to its own edit.
    private var cut: some View {
        VStack(spacing: 8) {
            if let i = model.selected, model.project.items.indices.contains(i) {
                let it = model.project.items[i]
                HStack {
                    Button { model.setIn() } label: { Text("Set in").fixedSize().padding(.horizontal, 8) }.buttonStyle(ControlButtonStyle())
                        .accessibilityIdentifier("video.setIn")
                    Spacer()
                    Text("\(VideoModel.time(it.inS)) → \(VideoModel.time(it.outS))").font(.footnote.monospacedDigit())
                        .foregroundStyle(Color.fg)
                    Spacer()
                    Button { model.setOut() } label: { Text("Set out").fixedSize().padding(.horizontal, 8) }.buttonStyle(ControlButtonStyle())
                        .accessibilityIdentifier("video.setOut")
                }
                HStack {
                    Button { model.move(by: -1) } label: { Text("◀ Earlier").fixedSize().padding(.horizontal, 8) }
                        .buttonStyle(ControlButtonStyle()).disabled(i == 0)
                        .accessibilityLabel("Move earlier")
                    Spacer()
                    Button { model.remove() } label: { Text("Remove").fixedSize().padding(.horizontal, 8) }.buttonStyle(ControlButtonStyle())
                        .accessibilityIdentifier("video.remove")
                    Spacer()
                    Button { model.move(by: 1) } label: { Text("Later ▶").fixedSize().padding(.horizontal, 8) }
                        .buttonStyle(ControlButtonStyle()).disabled(i + 1 >= model.project.items.count)
                        .accessibilityLabel("Move later")
                }
                HStack {
                    Button {
                        model.player.pause()
                        navigation.path.append(.clip(it.key))
                    } label: { Label("Edit the clip", systemImage: "slider.horizontal.3").fixedSize().padding(.horizontal, 12) }
                    .buttonStyle(ControlButtonStyle(tone: .primary))
                    .accessibilityHint("Its grade, sound and steadying, wherever it is used")
                    .accessibilityIdentifier("video.editClip")
                    Spacer()
                    Text(ClipEditorView.summary(library.edit(it.key))).font(.footnote).foregroundStyle(Color.fg2)
                        .lineLimit(2).multilineTextAlignment(.trailing)
                }
            }
        }
    }

    private var storyline: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let p = model.project
                Text("Storyline").font(.headline).foregroundStyle(Color.fg)
                if !p.items.isEmpty {
                    Text("· \(model.summary)").font(.footnote).foregroundStyle(Color.fg2).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer()
                Button { Task { await model.playAll() } } label: { Text("▶ Play").fixedSize().padding(.horizontal, 8) }
                    .buttonStyle(ControlButtonStyle()).disabled(p.items.isEmpty)
                    .accessibilityIdentifier("video.play")
                Button { Task { await model.export() } } label: { Text("Export").fixedSize().padding(.horizontal, 8) }
                    .buttonStyle(ControlButtonStyle()).disabled(p.items.isEmpty || model.exporting != nil)
                    .accessibilityIdentifier("video.export")
            }
            if let e = model.exporting {
                ProgressView(value: e) { Text("Exporting…").font(.footnote) }.tint(Color.pick)
            }
            if model.project.items.isEmpty {
                Text("Add a video: from your clips (the takes the camera developed, and videos brought in before), from Photos or from Files.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(model.project.items.enumerated()), id: \.element.id) { i, it in
                            Button { Task { await model.select(i) } } label: { storyItem(i, it) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("video.item.\(i)")
                        }
                    }
                }
            }
            HStack {
                AddVideoMenu(fromClips: { pickingClips = true }) { keys in model.add(keys) }
                if library.importing > 0 {
                    ProgressView().padding(.leading, 8)
                    Text("Bringing in \(library.importing)").font(.footnote).foregroundStyle(Color.fg2)
                }
            }
        }
    }

    private func storyItem(_ i: Int, _ it: Project.Item) -> some View {
        let edited = !library.edit(it.key).isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(i + 1)").font(.caption.weight(.semibold))
            Text(VideoModel.time(it.duration)).font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
            if edited { Image(systemName: "slider.horizontal.3").font(.caption) }
        }
        .foregroundStyle(Color.fg)
        .padding(8)
        .frame(minWidth: max(72, min(200, it.duration * 12)), alignment: .leading)
        .background(model.selected == i ? Color.pickGround : Color.raised,
                    in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
            .stroke(model.selected == i ? Color.pick : Color.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip \(i + 1), \(VideoModel.time(it.duration))" + (edited ? ", edited" : ""))
    }

    private var exportsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Exports").font(.headline).foregroundStyle(Color.fg)
            if model.exports.isEmpty {
                Text("Nothing exported yet.").font(.footnote).foregroundStyle(Color.fg2)
            }
            ForEach(model.exports, id: \.self) { url in
                HStack {
                    Text(url.lastPathComponent).font(.footnote).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Play") { playing = url }.buttonStyle(ControlButtonStyle(tone: .quiet))
                    Button("Share") { sharing = url }.buttonStyle(ControlButtonStyle(tone: .quiet))
                }
            }
        }
    }
}

/// The phone's clips, to add to a timeline: each with +, in the order added. Adding shows: the + becomes a check
/// for a moment, the row says how many times the clip is in the storyline, and the title counts its clips (the
/// owner once added a clip twice for want of any sign).
struct ClipPicker: View {
    let inStoryline: [String]
    let add: ([String]) -> Void
    @State private var library = VideoLibrary.shared
    @State private var added: [String] = []
    @State private var justAdded: String?
    @Environment(\.dismiss) private var dismiss

    private var keys: [String] { inStoryline + added }
    private func times(_ key: String) -> Int { keys.filter { $0 == key }.count }

    var body: some View {
        NavigationStack {
            List {
                if library.footage.isEmpty {
                    Text(library.scanning ? "Looking for clips…" : "No clips yet: record a take with the camera and develop it in Takes, or bring a video in from Photos or Files.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                }
                ForEach(library.footage) { clip in
                    let n = times(clip.key)
                    HStack(spacing: 12) {
                        ClipThumbnail(clip: clip).frame(width: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(clip.name).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                            Text(VideoModel.time(clip.duration)).font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                            if n > 0 {
                                Text(n == 1 ? "In the storyline" : "In the storyline ×\(n)")
                                    .font(.caption).foregroundStyle(Color.pick)
                                    .accessibilityIdentifier("video.inStoryline")
                            }
                        }
                        Spacer()
                        Button {
                            add([clip.key]); added.append(clip.key)
                            withAnimation { justAdded = clip.key }
                            Task { try? await Task.sleep(for: .seconds(1)); if justAdded == clip.key { withAnimation { justAdded = nil } } }
                        } label: {
                            Image(systemName: justAdded == clip.key ? "checkmark" : "plus")
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: Metrics.control, height: Metrics.control)
                        }
                        .buttonStyle(ControlButtonStyle())
                        .sensoryFeedback(.success, trigger: added.count)
                        .accessibilityLabel("Add \(clip.name) to the storyline")
                        .accessibilityValue(n == 0 ? "" : "in the storyline \(n) \(n == 1 ? "time" : "times")")
                        .accessibilityIdentifier("video.add")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle(keys.isEmpty ? "Your clips" : "Your clips · \(keys.count) in the storyline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await library.rescan() }
        }
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
