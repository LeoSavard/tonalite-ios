// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline (docs/VIDEO-EDITOR.md), translated from Tonalité NLE's web editor (tonality-nle crates/nle/web:
// index.html, app.js; projects as crates/nle/src/project.rs keeps them, Cut's Project). Videos are added from the
// phone's clips, Photos or Files (the owner, 2026-12-13). Each clip's own edit (grade, sound, steadying) is made in the
// clip editor (ClipEditor.swift) and applies here; the grade goes through the photo editor's develop (Export's
// VideoGrade.swift).
//
// The screen, as the owner laid it out (2026-12-16): it never scrolls. The viewer on top, then the time, Play and
// Export, then the tools (add, the chosen clip's own edit, split, separate its sound, remove), then the timeline
// (TimelineTracks.swift): the storyline and, under it, sounds separated from their pictures. The timeline's settings
// are a tap away beside its menu, which holds Rename, the exports and Delete.

import AVFoundation
import AVKit
import Cut
import Export
import PhotosUI
import Server
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class VideoModel {
    var project: Project
    /// The clip or sound chosen on the timeline: its brackets trim it, the tools act on it.
    var selection: Selection?
    var exports: [URL] = []
    var exporting: Double?
    var problem: String?
    let player = AVPlayer()
    let library = VideoLibrary.shared
    /// Where the playhead is on the timeline, seconds, as the player says (a thirtieth of a second at a time).
    private(set) var time: Double = 0
    private(set) var playing = false
    private let exportsFolder: URL
    @ObservationIgnored private var clock: Any?
    @ObservationIgnored private var rebuild: Task<Void, Never>?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var nextSeek: Double?
    /// A trim's edge in the viewer: the clip whole, the playhead left where it was.
    @ObservationIgnored private var previewing = false

    enum Selection: Equatable {
        case item(Int)
        case sound(Int)
    }

    init(project: Project) {
        self.project = project
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        exportsFolder = documents.appendingPathComponent("Exports", isDirectory: true)
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.seeking, !self.previewing, t.seconds.isFinite { self.time = t.seconds }
                self.playing = self.player.timeControlStatus == .playing
            }
        }
    }

    func load() async {
        try? FileManager.default.createDirectory(at: exportsFolder, withIntermediateDirectories: true)
        await library.load()
        if let p = library.project(project.id) { project = p }
        kept = project
        loadExports()
        await show()
    }

    /// Each change kept, undoable: the timeline as it was before it, and what undo took back.
    private(set) var undoStack: [Project] = []
    private(set) var redoStack: [Project] = []
    /// The timeline as last kept, the state an undo goes back to.
    @ObservationIgnored private var kept: Project?

    /// Kept, and the state before it put on the undo stack (a hundred at most); a new change clears redo.
    private func save() {
        if let kept, kept != project {
            undoStack.append(kept)
            if undoStack.count > 100 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        kept = project
        library.save(project)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let before = undoStack.popLast() else { return }
        redoStack.append(project)
        restore(before)
    }

    func redo() {
        guard let after = redoStack.popLast() else { return }
        undoStack.append(project)
        restore(after)
    }

    private func restore(_ p: Project) {
        project = p
        kept = p
        selection = nil
        library.save(p)
        showSoon()
    }

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        project.name = String(trimmed.prefix(80))
        save()
    }

    /// A change to the timeline's settings (TimelineSettingsView), saved; the viewer shows the timeline again in the
    /// new frame and colour.
    func update(_ change: (inout Project) -> Void) {
        let before = project
        change(&project)
        guard project != before else { return }
        save()
        Task { await show() }
    }

    /// What the timeline is: its length, frame, rate, colour and codec.
    var summary: String {
        let p = project
        return "\(Self.time(p.duration)) · \(p.width)×\(p.height) · \(p.fps.formatted()) fps · \(p.encoding.colour.short) · \(p.encoding.video.short)"
    }

    // MARK: The viewer

    /// The whole timeline in the viewer, where the playhead was.
    func show() async {
        guard !project.items.isEmpty else {
            player.replaceCurrentItem(with: nil)
            time = 0
            return
        }
        let at = min(time, project.duration)
        let wasPlaying = playing
        do {
            await library.provideGradeFiles(project)
            // A shared timeline's clip not on this iPhone plays as black and silence for its length.
            let s = try await StorylineComposition.make(project, clips: library.clips, edits: library.edits, turns: library.turns,
                                                        scale: 0.5, gaps: true)
            player.replaceCurrentItem(with: s.playerItem())
            await player.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if wasPlaying { player.play() }
        } catch {
            problem = "\(error)"
        }
    }

    /// The viewer shown again a moment after the last of a run of changes (a trim dragged, a clip moved).
    private func showSoon() {
        rebuild?.cancel()
        rebuild = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await show()
        }
    }

    func togglePlay() {
        if playing {
            player.pause()
        } else {
            if time >= project.duration - 0.05 { scrub(to: 0) }
            player.play()
        }
    }

    /// The playhead moved by the timeline's scrolling: the player paused and sought there, one seek at a time (the
    /// last asked wins).
    func scrub(to t: Double) {
        let t = min(max(0, t), project.duration)
        player.pause()
        time = t
        seek(t)
    }

    // MARK: A trim's edge in the viewer (the owner, 2026-12-16: "the read head should seek at the edge")

    /// The clip of item `i` whole in the viewer while its bracket is dragged, the playhead left where it was.
    func beginTrimPreview(_ i: Int) async {
        guard project.items.indices.contains(i), let d = library.durations[project.items[i].key] else { return }
        previewing = true
        player.pause()
        var whole = project
        whole.items = [project.items[i]]
        (whole.items[0].inS, whole.items[0].outS, whole.items[0].soundApart) = (0, d, false)
        whole.sounds = []
        await library.provideGradeFiles(whole)
        guard previewing, let s = try? await StorylineComposition.make(whole, clips: library.clips, edits: library.edits,
                                                                        turns: library.turns, scale: 0.5) else { return }
        player.replaceCurrentItem(with: s.playerItem())
        previewEdge(project.items[i].inS)
    }

    /// The frame at `seconds` into the clip being trimmed.
    func previewEdge(_ seconds: Double) {
        guard previewing else { return }
        seek(max(0, seconds))
    }

    /// The trim kept: the timeline back in the viewer, where the playhead was.
    func endTrimPreview() {
        previewing = false
        committed()
    }

    /// The player sought, one seek at a time, the last asked winning.
    private func seek(_ t: Double) {
        guard !seeking else { nextSeek = t; return }
        seeking = true
        let tolerance = CMTime(value: 1, timescale: 120)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if let next = self.nextSeek {
                    self.nextSeek = nil
                    self.seek(next)
                }
            }
        }
    }

    // MARK: The cut

    /// Clips added whole at the end, in order, each saying where it came from (`Project.Source`).
    func add(_ keys: [String]) {
        for key in keys {
            guard let d = library.durations[key] else { continue }
            project.add(key: key, duration: d)
            project.items[project.items.count - 1].from = Self.source(of: key)
        }
        if !keys.isEmpty {
            save()
            showSoon()
        }
    }

    /// A storyline clip's in or out, while its bracket is dragged; kept with `committed`.
    func trimItem(_ i: Int, inS: Double? = nil, outS: Double? = nil) {
        guard project.items.indices.contains(i), let d = library.durations[project.items[i].key] else { return }
        project.trim(i, inS: inS, outS: outS, clipDuration: d)
    }

    /// A sound's start or end on the timeline, while its bracket is dragged; kept with `committed`.
    func trimSound(_ j: Int, start: Double? = nil, end: Double? = nil) {
        guard project.sounds.indices.contains(j), let d = library.durations[project.sounds[j].key] else { return }
        project.trimSound(j, start: start, end: end, clipDuration: d)
    }

    func moveItem(_ i: Int, to target: Int) {
        guard project.items.indices.contains(i), i != target else { return }
        project.move(from: i, to: target)
        selection = .item(min(max(0, target), project.items.count - 1))
        committed()
    }

    func moveSound(_ j: Int, to atS: Double) {
        project.moveSound(j, to: atS)
        committed()
    }

    /// The timeline as it came from your server (changed on another device): shown, the selection kept where it
    /// still names something.
    func adoptFromServer(_ p: Project) {
        project = p
        kept = p
        switch selection {
        case .item(let i) where !p.items.indices.contains(i): selection = nil
        case .sound(let j) where !p.sounds.indices.contains(j): selection = nil
        default: break
        }
        showSoon()
    }

    /// A run of changes done: saved, and the viewer shown again.
    func committed() {
        save()
        showSoon()
    }

    /// The chosen clip cut in two at the playhead.
    func split() {
        guard project.split(at: time) else {
            problem = "Put the playhead inside a clip, a frame or more from its ends, to cut it there."
            return
        }
        if let (i, _) = project.locate(time) { selection = .item(i) }
        committed()
    }

    /// The chosen clip's sound separated (under the storyline, the picture silent), or, where it is apart, brought back.
    func separateSound() {
        guard case .item(let i) = selection, project.items.indices.contains(i) else { return }
        if project.items[i].soundApart {
            project.rejoinSound(i)
        } else if let j = project.separateSound(i) {
            selection = .sound(j)
        }
        committed()
    }

    /// The chosen storyline clip's sound is apart.
    var selectionSoundApart: Bool {
        if case .item(let i) = selection { return project.items[safe: i]?.soundApart == true }
        return false
    }

    func removeSelected() {
        switch selection {
        case .item(let i): project.remove(at: i)
        case .sound(let j): project.removeSound(j)
        case nil: return
        }
        selection = nil
        committed()
    }

    /// The clip of the selection, whose own edit (grade, sound, steadying) the clip editor makes.
    var selectedKey: String? {
        switch selection {
        case .item(let i): project.items.indices.contains(i) ? project.items[i].key : nil
        case .sound(let j): project.sounds.indices.contains(j) ? project.sounds[j].key : nil
        case nil: nil
        }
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

    /// Where the clip `key` came from: this iPhone (by the name it was paired with your server under), its name here,
    /// and for a take's film the take and the film's size.
    static func source(of key: String) -> Project.Source? {
        guard !ServerClips.isServer(key) else { return nil }
        let library = VideoLibrary.shared
        guard let clip = library.clip(key) else { return nil }
        let device = YourServer.shared.pairing?.name ?? UIDevice.current.name
        var take: Project.Source.TakeRef?
        if let t = TimelineOnServer.take(of: clip.url) {
            take = .init(day: t.footage.day, take: t.footage.take, size: clip.url.lastPathComponent.contains("-half") ? "half" : "full")
        }
        return Project.Source(device: device, name: clip.name, take: take)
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
    /// A + alone, as the timeline's tools show it.
    var compact = false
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
            if compact {
                Image(systemName: "plus").frame(width: Metrics.control, height: Metrics.control)
            } else {
                Label("Add video", systemImage: "plus").fixedSize().padding(.horizontal, 8)
            }
        }
        .buttonStyle(ControlButtonStyle(tone: .primary))
        .accessibilityLabel("Add video")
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
    @State private var showingExports = false
    @State private var exportingOnServer = false
    @State private var server = YourServer.shared
    @State private var jobs = ServerJobs.shared
    @State private var sync = TimelineSync.shared
    @State private var resolving = false
    @State private var showingMissing = false
    @State private var showingVersions = false
    @State private var library = VideoLibrary.shared
    @State private var navigation = HomeNavigation.shared
    @Environment(\.dismiss) private var dismiss

    init(project: Project, edit: @escaping (URL) -> Void) {
        self.edit = edit
        _model = State(initialValue: VideoModel(project: project))
    }

    var body: some View {
        VStack(spacing: 10) {
            viewer
            transport
            // An export on your server, while it runs and when it ends; else where the timeline stands there.
            if let job = jobs.job(for: .timeline(project: model.project.id)), job.isActive || job.state == .failed {
                Text(job.line).font(.footnote).foregroundStyle(job.state == .failed ? Color.warning : Color.fg2)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("video.serverJob")
            } else if sync.conflicts[model.project.id] != nil {
                Button { resolving = true } label: {
                    Label("Changed on another device too: choose what to keep", systemImage: "arrow.triangle.branch")
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).foregroundStyle(Color.warning)
                .accessibilityIdentifier("video.conflict")
            } else if let line = sync.line(for: model.project.id) {
                Button { showingMissing = true } label: {
                    Text(line).font(.footnote).foregroundStyle(Color.fg2)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(sync.missingClips(in: model.project.id).isEmpty)
                .accessibilityHint("What isn’t on your server yet, and how it gets there")
                .accessibilityIdentifier("video.sync")
            }
            tools
            TimelineTracks(model: model)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(Color.ground)
        .navigationTitle(model.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!model.canUndo)
                    .accessibilityIdentifier("video.undo")
                Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(!model.canRedo)
                    .accessibilityIdentifier("video.redo")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Label("Timeline settings", systemImage: "gearshape") }
                    .accessibilityIdentifier("video.settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") { newName = model.project.name; naming = true }
                        .accessibilityIdentifier("video.rename")
                    Button("Exports", systemImage: "square.and.arrow.up.on.square") { model.loadExports(); showingExports = true }
                        .accessibilityIdentifier("video.exports")
                    if sync.links[model.project.id] != nil {
                        Button("Versions", systemImage: "clock.arrow.circlepath") { showingVersions = true }
                            .accessibilityIdentifier("video.versions")
                    }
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
        .sheet(isPresented: $showingVersions) {
            TimelineVersionsSheet(id: model.project.id)
        }
        .sheet(isPresented: $showingMissing) {
            NavigationStack {
                List(Array(sync.missingClips(in: model.project.id).enumerated()), id: \.offset) { _, m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.name).foregroundStyle(Color.fg)
                        Text(m.how).font(.caption).foregroundStyle(Color.fg2)
                    }
                    .accessibilityElement(children: .combine)
                }
                .scrollContentBackground(.hidden)
                .background(Color.ground)
                .navigationTitle("Not on your server yet")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingMissing = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $resolving) {
            if let conflict = sync.conflicts[model.project.id] {
                ConflictTimelineSheet(id: model.project.id, conflict: conflict)
            }
        }
        // A change made on another device, come in: the page shows it, unless a trim is under way here.
        .onChange(of: library.project(model.project.id)) { _, now in
            guard let now, now != model.project else { return }
            model.adoptFromServer(now)
        }
        .sheet(isPresented: $exportingOnServer) {
            ServerExportSheet(model: model)
        }
        .sheet(isPresented: $showingExports) {
            ExportsSheet(model: model)
        }
        .sheet(isPresented: $pickingClips) {
            ClipPicker(inStoryline: model.project.items.map(\.key)) { keys in model.add(keys) }
        }
        .task { await model.load() }
        .onDisappear { model.player.pause() }
    }

    /// The picture, as large as the screen leaves it: the timeline below plays and scrubs it, so it has no controls of
    /// its own; a tap plays or pauses.
    private var viewer: some View {
        PlayerLayerView(player: model.player)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { if !model.project.items.isEmpty { model.togglePlay() } }
            .accessibilityElement()
            .accessibilityLabel("The timeline's picture")
            .accessibilityHint("Plays or pauses")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("video.viewer")
    }

    /// Where the playhead is, Play, and Export (or how far the export has gone).
    private var transport: some View {
        HStack(spacing: 10) {
            Text("\(VideoModel.time(model.time)) / \(VideoModel.time(model.project.duration))")
                .font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2)
                .accessibilityLabel("Playhead at \(VideoModel.time(model.time)) of \(VideoModel.time(model.project.duration))")
                .accessibilityIdentifier("video.time")
            Spacer(minLength: 0)
            Button { model.togglePlay() } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.project.items.isEmpty)
            .accessibilityLabel(model.playing ? "Pause" : "Play")
            .accessibilityIdentifier("video.play")
            Spacer(minLength: 0)
            if let e = model.exporting {
                ProgressView(value: e).frame(width: 90).tint(Color.pick)
                    .accessibilityLabel("Exporting, \(Int(e * 100)) percent")
            } else {
                if server.exportsTimelines {
                    // On this iPhone, or on your server from its own full-size copies (TimelineOnServer.swift).
                    Menu {
                        Button("On this iPhone", systemImage: "iphone") { Task { await model.export() } }
                            .accessibilityIdentifier("video.export.phone")
                        Button("On your server", systemImage: "server.rack") { exportingOnServer = true }
                            .accessibilityIdentifier("video.export.server")
                    } label: { Text("Export").fixedSize().padding(.horizontal, 8) }
                        .buttonStyle(ControlButtonStyle())
                        .disabled(model.project.items.isEmpty)
                        .accessibilityIdentifier("video.export")
                } else {
                    Button { Task { await model.export() } } label: { Text("Export").fixedSize().padding(.horizontal, 8) }
                        .buttonStyle(ControlButtonStyle())
                        .disabled(model.project.items.isEmpty)
                        .accessibilityIdentifier("video.export")
                }
            }
        }
    }

    /// Above the timeline: add a video, the chosen clip's own edit, and what is done to the chosen clip or sound.
    private var tools: some View {
        HStack(spacing: 8) {
            AddVideoMenu(fromClips: { pickingClips = true }, compact: true) { keys in model.add(keys) }
            Button {
                guard let key = model.selectedKey else { return }
                model.player.pause()
                navigation.path.append(.clip(key))
            } label: {
                Label {
                    Text("Edit clip")
                } icon: {
                    Image(systemName: "film")
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "slider.horizontal.3").font(.system(size: 8, weight: .bold))
                                .padding(1).background(Color.raised, in: Circle()).offset(x: 5, y: 4)
                        }
                }
                .labelStyle(.titleAndIcon)
                .fixedSize().padding(.horizontal, 10)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.selectedKey == nil)
            .accessibilityLabel("Edit the chosen clip")
            .accessibilityHint("Its grade, sound and steadying, wherever it is used")
            .accessibilityIdentifier("video.editClip")
            if library.importing > 0 {
                ProgressView().accessibilityLabel("Bringing in \(library.importing) videos")
            }
            Spacer(minLength: 0)
            Button { model.split() } label: {
                Image(systemName: "scissors").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.project.items.isEmpty)
            .accessibilityLabel("Cut the clip at the playhead")
            .accessibilityIdentifier("video.split")
            Button { model.separateSound() } label: {
                Image(systemName: model.selectionSoundApart ? "waveform.badge.plus" : "waveform.badge.minus")
                    .frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle(pressed: model.selectionSoundApart))
            .disabled({ if case .item = model.selection { return false }; return true }())
            .accessibilityLabel(model.selectionSoundApart ? "Bring the clip's sound back" : "Separate the clip's sound")
            .accessibilityHint(model.selectionSoundApart
                               ? "Under its picture again; its sound apart goes"
                               : "It goes under the storyline, to trim and move on its own")
            .accessibilityIdentifier("video.separate")
            Button(role: .destructive) { model.removeSelected() } label: {
                Image(systemName: "trash").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.selection == nil)
            .accessibilityLabel(model.selection.map { if case .sound = $0 { "Remove the sound" } else { "Remove the clip" } } ?? "Remove")
            .accessibilityIdentifier("video.remove")
        }
    }
}

/// The timeline's exports (the ⋯ menu's Exports): each played or shared.
struct ExportsSheet: View {
    let model: VideoModel
    @State private var sharing: URL?
    @State private var playing: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if model.exports.isEmpty {
                    Text("Nothing exported yet.").foregroundStyle(Color.fg2)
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
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Exports")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: Binding(get: { sharing.map(SharedFile.init) }, set: { sharing = $0?.url })) { file in
                ShareSheet(url: file.url).presentationDetents([.medium, .large])
            }
            .sheet(item: Binding(get: { playing.map(SharedFile.init) }, set: { playing = $0?.url })) { file in
                VideoPlayer(player: AVPlayer(url: file.url)).ignoresSafeArea()
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A player's picture with no controls, aspect fitted.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class Host: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: Host, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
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

/// A timeline changed both here and on another device (TimelineSync's conflict): each setting changed both ways, the
/// other device's or this iPhone's, then kept as the next version on your server.
struct ConflictTimelineSheet: View {
    let id: String
    let conflict: ServerTimelineState.Conflict
    @State private var theirs: Set<String> = []
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    private static let names = ["name": "Name", "size": "Frame size", "rate": "Frame rate", "items": "The storyline", "audio": "The sounds apart"]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(conflict.settings, id: \.path) { s in
                        Picker(Self.names[s.path] ?? s.path, selection: Binding(
                            get: { theirs.contains(s.path) },
                            set: { if $0 { theirs.insert(s.path) } else { theirs.remove(s.path) } })) {
                            Text("This iPhone’s").tag(false)
                            Text("The other device’s").tag(true)
                        }
                        .accessibilityIdentifier("conflict.\(s.path)")
                    }
                } footer: {
                    Text("These were changed here and on another device since this iPhone last saw the timeline. What you choose is kept on your server as the next version; both versions stay in its history.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Changed in two places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Keeping…" : "Keep") {
                        saving = true
                        Task {
                            await TimelineSync.shared.resolve(id, theirs: theirs)
                            dismiss()
                        }
                    }
                    .disabled(saving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The timeline's versions on your server (its history, as the web's timeline page keeps it): each with when, what it
/// held and its name; one made current again (nothing is removed), or named so it is never folded away.
struct TimelineVersionsSheet: View {
    let id: String
    @State private var head: String?
    @State private var versions: [ServerTimelineVersion] = []
    @State private var failure: String?
    @State private var naming: ServerTimelineVersion?
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let failure { Text(failure).foregroundStyle(Color.warning) }
                ForEach(versions.reversed()) { v in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(v.label ?? Self.when(v.created)).foregroundStyle(Color.fg)
                                if v.id == head {
                                    Text("Current").font(.caption).padding(.horizontal, 4)
                                        .background(Color.fg, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(Color.ground)
                                }
                            }
                            Text([v.label == nil ? nil : Self.when(v.created), v.items.map { "\($0) \($0 == 1 ? "clip" : "clips")" },
                                  v.duration.map(VideoModel.time), v.merged == nil ? nil : "merged"].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(Color.fg2)
                        }
                        Spacer()
                        Menu {
                            Button("Make current", systemImage: "arrow.uturn.backward") {
                                Task { await act { try await TimelineSync.shared.restore(id, version: v.id) } }
                            }
                            .disabled(v.id == head)
                            Button(v.label == nil ? "Name…" : "Rename…", systemImage: "tag") { name = v.label ?? ""; naming = v }
                        } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32) }
                        .accessibilityLabel("What to do with this version")
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Name this version", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: $name)
                Button("Save") {
                    if let v = naming { Task { await act { try await TimelineSync.shared.label(id, version: v.id, name) } } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        do {
            let h = try await TimelineSync.shared.versions(id)
            (head, versions, failure) = (h.head, h.versions, nil)
        } catch {
            failure = "\(error)"
        }
    }

    private func act(_ body: () async throws -> Void) async {
        do {
            try await body()
            await load()
        } catch {
            failure = "\(error)"
        }
    }

    static func when(_ iso: String?) -> String {
        guard let iso, let d = ISO8601DateFormatter().date(from: iso) else { return "A version" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}
