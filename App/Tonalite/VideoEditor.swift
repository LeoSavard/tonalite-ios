// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// The video editor (docs/VIDEO-EDITOR.md), translated from Tonalité NLE's web editor (tonality-nle crates/nle/web:
// index.html, app.js; projects as crates/nle/src/project.rs keeps them, Cut's Project): a project at a time, the
// viewer, the cut's in and out set from the player, the storyline with Play and Export, the exports, and the footage,
// which on the phone is what it developed of its takes. The phone adds the grade (the owner, 2026-12-13): Grade sends
// the frame under the playhead to the photo editor, and the clip takes that still's edit as its grade, frame by frame
// through the photo editor's develop (Export's VideoGrade.swift).

import AVFoundation
import AVKit
import Cut
import Decode
import Develop
import Export
import History
import Render
import SwiftUI

/// A movie on the phone the storyline can use.
struct Footage: Identifiable, Equatable {
    /// Its path under Documents: the project's key for it.
    let key: String
    let url: URL
    let name: String
    let duration: Double
    var id: String { key }
}

@MainActor
@Observable
final class VideoModel {
    var projects: [Project] = []
    var project = Project.create(name: "First edit")
    var footage: [Footage] = []
    var scanning = false
    var selected: Int?
    /// What the viewer says, as the web's `#now`.
    var now = "Pick a clip below."
    var exports: [URL] = []
    var exporting: Double?
    var problem: String?
    let player = AVPlayer()

    private let store: ProjectStore
    private let documents: URL
    private let exportsFolder: URL
    private let stills: URL

    init() {
        documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        store = ProjectStore(folder: documents.appendingPathComponent("Projects", isDirectory: true))
        exportsFolder = documents.appendingPathComponent("Exports", isDirectory: true)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        stills = support.appendingPathComponent("Grade stills", isDirectory: true)
    }

    var clips: [String: URL] { Dictionary(footage.map { ($0.key, $0.url) }, uniquingKeysWith: { a, _ in a }) }
    var durations: [String: Double] { Dictionary(footage.map { ($0.key, $0.duration) }, uniquingKeysWith: { a, _ in a }) }

    // MARK: Projects

    func load() async {
        let (exportsFolder, stills) = (exportsFolder, stills)
        // The grader's kernels compile once, off the main thread (on the simulator this takes seconds).
        await Task.detached(priority: .userInitiated) {
            try? FileManager.default.createDirectory(at: exportsFolder, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: stills, withIntermediateDirectories: true)
            if GradeCompositor.grader == nil, let gpu = try? GPU() { GradeCompositor.grader = try? FrameGrader(gpu: gpu) }
        }.value
        projects = store.list()
        if projects.isEmpty, let first = try? store.save(Project.create(name: "First edit")) { projects = [first] }
        if let current = projects.first(where: { $0.id == project.id }) ?? projects.first { project = current }
        await rescan()
        refreshGrades()
        loadExports()
    }

    func open(_ id: String) {
        guard let p = projects.first(where: { $0.id == id }) else { return }
        project = p
        selected = nil
        now = "Pick a clip below."
        refreshGrades()
    }

    func create(_ name: String) {
        guard let p = try? store.save(Project.create(name: name)) else { return }
        projects.insert(p, at: 0)
        open(p.id)
    }

    private func save() {
        guard let saved = try? store.save(project) else { return problem = "The project could not be saved." }
        project.updated = saved.updated
        if let i = projects.firstIndex(where: { $0.id == saved.id }) { projects[i] = project }
    }

    /// Each graded clip takes its still's edit as it now is (made in the photo editor since).
    func refreshGrades() {
        guard let edits = try? EditStore.standard() else { return }
        var changed = false
        for i in project.items.indices {
            guard let key = project.items[i].gradeFrom, let edit = try? edits.load(key) else { continue }
            let grade: EditRecipe? = edit.current == EditRecipe() ? nil : edit.current
            if project.items[i].grade != grade {
                project.items[i].grade = grade
                changed = true
            }
        }
        if changed { save() }
    }

    // MARK: Footage

    /// What the phone developed of its takes, the newest first.
    func rescan() async {
        scanning = true
        defer { scanning = false }
        let root = Takes.shared.root, base = documents
        let names = Set(Takes.filmNames)
        let found: [(String, URL)] = await Task.detached(priority: .utility) {
            let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
            var out: [(String, URL, Date)] = []
            while let url = walk?.nextObject() as? URL {
                guard names.contains(url.lastPathComponent) else { continue }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let key = String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
                out.append((key, url, date))
            }
            return out.sorted { $0.2 > $1.2 }.map { ($0.0, $0.1) }
        }.value
        var list: [Footage] = []
        for (key, url) in found {
            guard let d = try? await AVURLAsset(url: url).load(.duration).seconds, d > 0 else { continue }
            list.append(Footage(key: key, url: url, name: Self.name(key: key), duration: d))
        }
        footage = list
    }

    /// A clip's name: its take, and when its run began (`run-20261213-105028-camera` → 13 Dec, 10:50:28).
    static func name(key: String) -> String {
        let parts = key.split(separator: "/").map(String.init)
        guard parts.count >= 3 else { return parts.last ?? key }
        let take = parts[parts.count - 2], run = parts[parts.count - 3]
        let digits = run.dropFirst(4).prefix(15)
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyyMMdd-HHmmss"
        guard run.hasPrefix("run-"), let date = parse.date(from: String(digits)) else { return "\(take) · \(run)" }
        return "\(take) · " + date.formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
    }

    // MARK: The viewer

    /// Plays a clip of the footage, whole and ungraded.
    func preview(_ clip: Footage) {
        selected = nil
        player.replaceCurrentItem(with: AVPlayerItem(url: clip.url))
        now = "\(clip.name) · \(Self.time(clip.duration))"
    }

    /// A clip of the storyline in the viewer: the whole clip, graded, at its in point, so that its in and out can be
    /// set from the player.
    func select(_ i: Int) async {
        guard project.items.indices.contains(i), let d = durations[project.items[i].key] else { return }
        selected = i
        var whole = project
        whole.items = [project.items[i]]
        whole.items[0].inS = 0
        whole.items[0].outS = d
        now = "Storyline \(i + 1): \(footage.first { $0.key == project.items[i].key }?.name ?? "") · set its in and out from the player"
        await show(whole, at: project.items[i].inS)
    }

    private func show(_ p: Project, at time: Double) async {
        do {
            let s = try await StorylineComposition.make(p, clips: clips, scale: 0.5)
            let item = AVPlayerItem(asset: s.composition)
            item.videoComposition = s.videoComposition
            player.replaceCurrentItem(with: item)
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
        guard let i = selected, let d = durations[project.items[i].key] else { return }
        project.trim(i, inS: playhead, clipDuration: d)
        save()
    }

    func setOut() {
        guard let i = selected, let d = durations[project.items[i].key] else { return }
        project.trim(i, outS: playhead, clipDuration: d)
        save()
    }

    func add(_ clip: Footage) {
        project.add(key: clip.key, duration: clip.duration)
        save()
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
        now = "Pick a clip below."
        save()
    }

    // MARK: The grade

    /// The frame under the playhead, ungraded, as a 10-bit HLG still for the photo editor; the clip's grade follows
    /// that still's edit from now on. Returns the still, for the editor to open.
    func gradeStill() async -> URL? {
        guard let i = selected, let url = clips[project.items[i].key] else { return nil }
        let time = CMTime(seconds: playhead, preferredTimescale: 600)
        let still = stills.appendingPathComponent("\(project.id)-\(i)-\(Int(playhead * 1000)).heic")
        do {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.dynamicRangePolicy = .matchSource
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let (frame, _) = try await generator.image(at: time)
            let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!
            try CIContext().writeHEIF10Representation(of: CIImage(cgImage: frame), to: still, colorSpace: hlg)
            guard let shared = RecentStore.shared.sharedDirectory else { return nil }
            let received = try ReceivedFiles.receive(still, into: shared)
            project.items[i].gradeFrom = received.key
            save()
            return still
        } catch {
            problem = "The frame could not be kept: \(error)"
            return nil
        }
    }

    func clearGrade() {
        guard let i = selected else { return }
        project.items[i].grade = nil
        project.items[i].gradeFrom = nil
        save()
    }

    // MARK: Exports

    func loadExports() {
        let files = (try? FileManager.default.contentsOfDirectory(at: exportsFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        exports = files.filter { $0.pathExtension == "mov" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    func export() async {
        do {
            try project.validate(durations: durations)
            let s = try await StorylineComposition.make(project, clips: clips)
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let name = FootagePathName.cleaned(project.name) + "-" + f.string(from: Date()) + ".mov"
            let out = exportsFolder.appendingPathComponent(name)
            exporting = 0
            try await s.export(to: out) { p in Task { @MainActor in self.exporting = p } }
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

/// A file's name made safe: letters, digits, `.`, `_` and `-` (as the server's footage names).
enum FootagePathName {
    static func cleaned(_ s: String) -> String {
        let out = String(s.unicodeScalars.map { u in
            u.isASCII && (CharacterSet.alphanumerics.contains(u) || "._-".unicodeScalars.contains(u)) ? Character(u) : "-"
        })
        return out.isEmpty ? "edit" : out
    }
}

struct VideoEditorView: View {
    /// Opens a still in the photo editor (Home's `openFile`).
    let edit: (URL) -> Void
    @State private var model = VideoModel()
    @State private var naming = false
    @State private var newName = "New edit"
    @State private var sharing: URL?
    @State private var playing: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                viewer
                if model.selected != nil { cut }
                storyline
                exportsSection
                footageSection
            }
            .padding(16)
        }
        .background(Color.ground)
        .navigationTitle(model.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Project", selection: Binding(get: { model.project.id }, set: { model.open($0) })) {
                        ForEach(model.projects, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Button("New", systemImage: "plus") { naming = true }
                        .accessibilityIdentifier("video.newProject")
                } label: {
                    Label("Project", systemImage: "folder")
                }
                .accessibilityIdentifier("video.project")
            }
        }
        .alert("Name of the new project", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") { model.create(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Can’t do that", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.problem ?? "") }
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

    /// The selected clip's in and out, its place, and its grade.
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
                        Task { if let still = await model.gradeStill() { edit(still) } }
                    } label: { Text("Grade").fixedSize().padding(.horizontal, 12) }
                    .buttonStyle(ControlButtonStyle(tone: .primary))
                    .accessibilityHint("Opens the frame under the playhead in the photo editor; the clip takes its edit")
                    .accessibilityIdentifier("video.grade")
                    Spacer()
                    Text(it.grade == nil ? (it.gradeFrom == nil ? "Not graded" : "Graded as it came") : "Graded")
                        .font(.footnote).foregroundStyle(Color.fg2)
                    if it.gradeFrom != nil {
                        Button("Clear the grade") { model.clearGrade() }.buttonStyle(ControlButtonStyle(tone: .quiet))
                    }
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
                    Text("· \(VideoModel.time(p.duration)) · \(p.fps.formatted()) fps HLG").font(.footnote).foregroundStyle(Color.fg2)
                }
                Spacer()
                Button { Task { await model.playAll() } } label: { Text("▶ Play").fixedSize().padding(.horizontal, 8) }
                    .buttonStyle(ControlButtonStyle()).disabled(p.items.isEmpty)
                    .accessibilityIdentifier("video.play")
                Button { Task { await model.export() } } label: { Text("Export").fixedSize().padding(.horizontal, 8) }
                    .buttonStyle(ControlButtonStyle(tone: .primary)).disabled(p.items.isEmpty || model.exporting != nil)
                    .accessibilityIdentifier("video.export")
            }
            if let e = model.exporting {
                ProgressView(value: e) { Text("Exporting…").font(.footnote) }.tint(Color.pick)
            }
            if model.project.items.isEmpty {
                Text("Tap + on a clip to add it here.").font(.footnote).foregroundStyle(Color.fg2)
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
        }
    }

    private func storyItem(_ i: Int, _ it: Project.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(i + 1)").font(.caption.weight(.semibold))
            Text(VideoModel.time(it.duration)).font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
            if it.grade != nil { Image(systemName: "camera.filters").font(.caption) }
        }
        .foregroundStyle(Color.fg)
        .padding(8)
        .frame(minWidth: max(72, min(200, it.duration * 12)), alignment: .leading)
        .background(model.selected == i ? Color.pickGround : Color.raised,
                    in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
            .stroke(model.selected == i ? Color.pick : Color.line))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip \(i + 1), \(VideoModel.time(it.duration))" + (it.grade != nil ? ", graded" : ""))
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

    private var footageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Footage").font(.headline).foregroundStyle(Color.fg)
                Spacer()
                Button { Task { await model.rescan() } } label: { Text("Rescan").fixedSize().padding(.horizontal, 8) }
                    .buttonStyle(ControlButtonStyle())
                    .disabled(model.scanning)
            }
            if model.footage.isEmpty {
                Text(model.scanning ? "Scanning the footage…" : "No footage yet: record a take with the camera, then develop it in Takes.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
            ForEach(model.footage) { clip in
                HStack {
                    Button { model.preview(clip) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(clip.name).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                            Text(VideoModel.time(clip.duration)).font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    Button { model.add(clip) } label: {
                        Image(systemName: "plus").frame(width: Metrics.control, height: Metrics.control)
                    }
                    .buttonStyle(ControlButtonStyle())
                    .accessibilityLabel("Add \(clip.name) to the storyline")
                    .accessibilityIdentifier("video.add")
                }
                .padding(8)
                .background(Color.raised, in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous))
            }
        }
    }
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
