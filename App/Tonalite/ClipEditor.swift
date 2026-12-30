// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A clip on its own (docs/VIDEO-EDITOR.md, "A clip's own edit"; the owner, 2026-12-13: "a way to go into a video and
// edit it separately from the timeline, audio levels, stabilisation, colour grading, etc. and the changes must be
// applied in the timeline"): its sound's level and its steadying, applied wherever the clip is used, and its grade in the
// library (any frame of it in the photo editor: GradeDesk.swift), which a timeline's piece starts from and then has its own
// (the owner, 2026-12-26). Kept as Cut's ClipEdit by the clip's key. For a clip of your
// server, opened on its preview (ServerVideos.swift), this is the web's clip page
// (tonality-editor, web/src/routes/videos/[key]/+page.svelte): the edit is read from the server and saved back there.
// The clip plays in the timeline's own viewer (the owner, 2026-12-21: "one player for a take and a timeline"): the
// picture without AVKit's controls, a tap plays or pauses it, and under it the timeline's strip of this clip alone,
// one clip tall, with its playhead (TimelineTracks' `take`): dragged it seeks, pinched it scales the time. It plays
// as edited, graded included.

import AVFoundation
import Capture
import Cut
import Export
import Server
import SwiftUI
import os

@MainActor
@Observable
final class ClipModel {
    let key: String
    /// The clip alone as a timeline, shown by the timeline's viewer and strip: its player is the page's.
    let timeline: VideoModel
    var player: AVPlayer { timeline.player }
    let library = VideoLibrary.shared
    /// The level while the slider is held, before it is kept.
    var level: Double = 0
    /// The steadying's measure, 0 to 1, while it runs.
    var measuring: Double?
    private var measure: Task<Void, Never>?

    init(key: String) {
        self.key = key
        timeline = VideoModel(project: Self.alone(key, in: VideoLibrary.shared), take: true)
        level = library.edit(key).volumeDB
        SteadyLog.heartbeat()
        // With the diary on: the player each second, to see a playback stop (the owner's report, 2026-12-16: it
        // stops when the controls hide).
        if SteadyLog.on {
            watch = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [player] t in
                let status = ["paused", "waiting", "playing"][min(player.timeControlStatus.rawValue, 2)]
                let error = player.currentItem?.error.map { " error \($0)" } ?? ""
                SteadyLog.note(String(format: "player %.2f s rate %.2f %@ %@%@", t.seconds, player.rate, status,
                                      player.reasonForWaitingToPlay?.rawValue ?? "", error))
            }
            // Why the rate changed, as AVFoundation says (set by a call, an interruption, the app going away), and a
            // stall or a failure to reach the end.
            let center = NotificationCenter.default
            let reasonKey = AVPlayer.rateDidChangeReasonKey  // the main actor's: read here, not in the observer
            notes = [
                center.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { note in
                    let reason = (note.userInfo?[reasonKey] as? AVPlayer.RateDidChangeReason)?.rawValue ?? "?"
                    SteadyLog.note("player rate changed: \(reason)")
                },
                center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { _ in
                    SteadyLog.note("player stalled")
                },
                center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { note in
                    SteadyLog.note("player failed: \(String(describing: note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]))")
                },
            ]
        }
    }

    @ObservationIgnored private var notes: [NSObjectProtocol] = []

    /// The diary's watch of the player.
    @ObservationIgnored private var watch: Any?

    var clip: Footage? { library.clip(key) }
    var edit: ClipEdit { library.edit(key) }
    var playhead: Double { timeline.time }

    /// The film's picture size, upright (its own turn and the clip's quarter turns).
    private static func upright(_ url: URL, turns: Int) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (size, turn) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let turned = CGRect(origin: .zero, size: size).applying(turn).size
        let upright = CGSize(width: abs(turned.width), height: abs(turned.height))
        return turns % 2 != 0 ? CGSize(width: upright.height, height: upright.width) : upright
    }

    /// A timeline of the clip alone, whole, at its own speed: what the page plays.
    static func alone(_ key: String, in library: VideoLibrary) -> Project {
        let clip = library.clip(key)
        var p = Project.create(name: clip?.name ?? "Clip")
        if let clip { p.add(key: key, duration: clip.duration) }
        return p
    }

    func load() async {
        await library.load()
        // A clip of your server: its edit as the server now holds it.
        if ServerClips.isServer(key) { await ServerClips.shared.refresh(key) } else { await ClipGrades.shared.meet(key) }
        level = edit.volumeDB
        await show()
    }

    /// The whole clip, as edited (its grade, level and steadying), in the viewer, where the playhead was.
    func show() async {
        guard let clip else { return }
        if timeline.project.items.first?.key != key || timeline.project.length != clip.duration {
            timeline.project = Self.alone(key, in: library)
        }
        // In the clip's own shape, upright as turned (a portrait take is shown portrait) and as its grade crops it, its
        // long side a new timeline's (3840), so the viewer's picture is as fine as it was.
        if let whole = await Self.upright(clip.url, turns: library.turns[key] ?? 0), whole.width > 0, whole.height > 0 {
            let size = Grade.size(of: (Double(whole.width), Double(whole.height)), grade: Grade.drawn(piece: nil, clip: edit.grade))
            let long = Double(Project.create(name: "").width), k = long / Double(max(size.width, size.height))
            let w = max(16, Int((size.width * k / 2).rounded()) * 2), h = max(16, Int((size.height * k / 2).rounded()) * 2)
            if timeline.project.width != w || timeline.project.height != h { (timeline.project.width, timeline.project.height) = (w, h) }
        }
        SteadyLog.note("player: the clip shown again (replaceCurrentItem)")
        await timeline.show()
        if let problem = timeline.problem {
            library.problem = problem
            timeline.problem = nil
        }
        // `-steady.play YES` (the test on the phone): the clip plays as soon as it is shown.
        if UserDefaults.standard.bool(forKey: "steady.play"), !timeline.playing {
            SteadyLog.note("playing \(clip.url.lastPathComponent)")
            player.play()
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
        // `-steady.byPicture YES` (the test on the phone): the picture measured even where the take has its motion.
        let byPicture = UserDefaults.standard.bool(forKey: "steady.byPicture")
        SteadyLog.note("start \(url.lastPathComponent), motion beside it: \(SteadyAnalysis.hasMotion(url))\(byPicture ? ", by the picture asked" : "")")
        measure = Task {
            do {
                let steady = try await Task.detached(priority: .userInitiated) {
                    if !byPicture, SteadyAnalysis.hasMotion(url), let byMotion = try? await SteadyAnalysis.fromMotion(url) { return byMotion }
                    return try await SteadyAnalysis.measure(url) { p in
                        SteadyLog.note(String(format: "measuring %.0f %%", p * 100), every: 2)
                        Task { @MainActor in if self.measuring != nil { self.measuring = p } }
                    }
                }.value
                guard !Task.isCancelled, measuring != nil else { SteadyLog.note("dropped"); return }
                measuring = nil
                SteadyLog.note(String(format: "done: %@, enlarged %.1f %%", steady.byMotion ? "by the motion" : "by the picture", (steady.zoom - 1) * 100))
                change { $0.steady = steady }
            } catch {
                measuring = nil
                SteadyLog.note("failed: \(error)")
                library.problem = "The clip could not be steadied: \(error)"
            }
        }
    }

    /// Framed on its people, from where the camera found them while it recorded (Cut's Framing.swift). Off: the
    /// whole picture again; the take itself never changes.
    func setFraming(_ on: Bool, closeness: Double? = nil) {
        guard on else { change { $0.framing = nil }; return }
        guard let url = clip?.url else { return }
        let close = closeness ?? edit.framing?.closeness ?? Framing.closenessDefault
        Task {
            do {
                if let framing = try await Task.detached(priority: .userInitiated, operation: { try await SteadyAnalysis.framing(url, closeness: close) }).value {
                    change { $0.framing = framing }
                } else {
                    library.problem = "The camera found nobody in this take: there is nothing to follow."
                }
            } catch {
                library.problem = "The people could not be followed: \(error)"
            }
        }
    }

    /// The take has where its people were beside its film.
    var hasPeople: Bool { clip.map { SteadyAnalysis.hasPeople($0.url) } ?? false }

    /// The clip is a take of Tonalité's camera, with the phone's motion beside its film.
    var hasMotion: Bool { clip.map { SteadyAnalysis.hasMotion($0.url) } ?? false }

    /// Your server's capabilities, once paired and reached.
    var serverCaps: Capabilities? { if case .ready(let c) = YourServer.shared.state { c } else { nil } }

    /// The take this clip is a film of, when your server has every file of it.
    private var takeOnServer: TakesModel.Take? {
        guard let clip, !clip.imported else { return nil }
        let folder = clip.url.deletingLastPathComponent().standardizedFileURL
        let takes = TakesModel.shared
        guard let take = takes.takes.first(where: { $0.folder.standardizedFileURL == folder }), takes.onServer(take) else { return nil }
        return take
    }

    /// The clip as your server can render it: a film it developed itself of a take it has (docs/SERVER-OFFLOAD.md;
    /// the phone's own developed.mov never goes to the server).
    var onServer: (day: String, take: String, file: String)? {
        guard let clip, serverCaps?.rendersClips == true, let take = takeOnServer,
              TakesModel.isServerFilm(clip.url.lastPathComponent) else { return nil }
        return (take.footage.day, take.footage.take, TakesModel.serverFile(clip.url.lastPathComponent))
    }

    /// The server has the take, but this film is the phone's: develop it there first.
    var needsServerFilm: Bool { onServer == nil && serverCaps?.rendersClips == true && takeOnServer != nil }

    /// Rendered on your server through this edit, into the timelines' Exports (ServerJobs.swift).
    func renderOnServer() async {
        guard let clip, let on = onServer else { return }
        if let why = await ServerJobs.shared.render(clip: key, name: clip.name, day: on.day, take: on.take, file: on.file, edit: edit,
                                                    into: Storage.shared.folder("Exports")) {
            library.problem = why
        }
    }

    /// The clip's grade gone on with in the photo editor, on the frame under the playhead.
    func grade(in editor: (GradeFrame) -> Void) async {
        player.pause()
        if let why = await GradeDesk.shared.open(.clip(key), at: playhead, in: editor) { library.problem = why }
    }
}

struct ClipEditorView: View {
    let key: String
    /// Opens a frame in the photo editor for the clip's grade (Home's `grade`).
    let edit: (GradeFrame) -> Void
    @State private var model: ClipModel
    @State private var library = VideoLibrary.shared
    @State private var jobs = ServerJobs.shared
    @State private var serverClips = ServerClips.shared
    @State private var deleting = false
    /// The closeness being dragged, until the finger lifts.
    @State private var closeness: Double?
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    init(key: String, edit: @escaping (GradeFrame) -> Void) {
        self.key = key
        self.edit = edit
        _model = State(initialValue: ClipModel(key: key))
    }

    /// What a clip's edit does, in a few words.
    static func summary(_ e: ClipEdit) -> String {
        var parts: [String] = []
        if !Grade.isNone(e.grade) { parts.append("graded") }
        if e.muted { parts.append("muted") } else if e.volumeDB != 0 { parts.append(String(format: "%+.1f dB", e.volumeDB)) }
        if let s = e.steady { parts.append(s.byMotion ? "steadied by motion" : "steadied") }
        if e.framing != nil { parts.append("follows the people") }
        return parts.isEmpty ? "As it came" : parts.joined(separator: " · ").capitalizedFirst
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // The timeline's viewer and its strip, this clip alone (the owner, 2026-12-21).
                VStack(spacing: 10) {
                    TimelineViewer(model: model.timeline)
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: 420)
                    TimelineTracks(model: model.timeline)
                }
                Text("Sound and steadying apply wherever this clip is used: "
                     + (library.uses(key).isEmpty ? "no timeline uses it yet." : library.uses(key).map(\.name).joined(separator: ", ") + "."))
                    .font(.footnote).foregroundStyle(Color.fg2)
                    .identified("clip.uses")
                grade
                sound
                steady
                if model.hasPeople || model.edit.framing != nil { framing }
                if ServerClips.isServer(key) { onYourServer } else { server }
            }
            .padding(16)
        }
        .background(Color.ground)
        // Playing keeps the screen on (the owner, 2026-12-19).
        .onReceive(model.player.publisher(for: \.timeControlStatus)) { ScreenAwake.set("clip playing", $0 == .playing) }
        .onDisappear { ScreenAwake.set("clip playing", false) }
        .navigationTitle(model.clip?.name ?? "Clip")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.clip?.imported == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Delete this video", systemImage: "trash", role: .destructive) { deleting = true }
                    } label: { Label("Clip", systemImage: "ellipsis.circle") }
                    .identified("clip.menu")
                        .tint(Color.fg)
                }
            }
            if model.clip?.onServer == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Remove from this iPhone", systemImage: "minus.circle", role: .destructive) { removing = true }
                    } label: { Label("Clip", systemImage: "ellipsis.circle") }
                    .identified("clip.menu")
                        .tint(Color.fg)
                }
            }
        }
        .confirmationDialog("Remove this clip’s preview from this iPhone?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove from this iPhone", role: .destructive) {
                model.player.pause()
                serverClips.remove(key)
                dismiss()
            }
        } message: {
            Text("It is taken out of every timeline here that uses it. The clip and its edit stay on your server.")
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
        .onAppear {
            // Back from the photo editor: what it left is the clip's grade.
            GradeDesk.shared.close()
            // Not while going to it: the page is made once more as it leaves the screen.
            if GradeDesk.shared.target == nil { Task { await model.show() } }
        }
        .onDisappear { model.player.pause() }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(Color.fg)
    }

    private var grade: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Grade")
            HStack {
                Button { Task { await model.grade(in: edit) } } label: { Text("Grade").fixedSize().padding(.horizontal, 12) }
                    .buttonStyle(ControlButtonStyle(tone: .primary))
                    .accessibilityHint("Opens this frame in the photo editor; its settings grade the whole clip")
                    .identified("clip.grade")
                Spacer()
                let graded = !Grade.isNone(model.edit.grade)
                Text(graded ? "Graded" : "Not graded").font(.footnote).foregroundStyle(Color.fg2)
                    .identified("clip.graded")
                if graded {
                    Button("Clear the grade") { model.clearGrade() }.buttonStyle(ControlButtonStyle(tone: .quiet))
                        .identified("clip.clearGrade")
                }
            }
            Text("Any frame grades the whole clip. Timelines keep their own grade.")
                .font(.footnote).foregroundStyle(Color.fg2)
        }
    }

    /// A clip of your server (ServerVideos.swift): where its edit's save stands, and what of its edit there the
    /// phone keeps without showing a control for.
    private var onYourServer: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Your server")
            switch serverClips.saving[key] {
            case .saving:
                Text("Saving to your server…").font(.footnote).foregroundStyle(Color.fg2).identified("clip.server.saving")
            case .failed(let why):
                Text("Not saved on your server yet: \(why)").font(.footnote).foregroundStyle(Color.danger)
                    .identified("clip.server.unsaved")
                Button("Try again") { Task { await serverClips.refresh(key); await model.show() } }
                    .buttonStyle(ControlButtonStyle(tone: .quiet))
                    .identified("clip.server.retry")
            case nil:
                Text("This edit is kept on your server.").font(.footnote).foregroundStyle(Color.fg2).identified("clip.server.saved")
            }
            Text("A preview of your server’s clip: exports from this iPhone use it, not the original.")
                .font(.footnote).foregroundStyle(Color.fg2)
            let kept = serverClips.kept(key)
            if !kept.isEmpty {
                Text("Kept as your server has them:").font(.footnote.weight(.medium)).foregroundStyle(Color.fg2)
                ForEach(kept, id: \.self) { line in
                    Text("• " + line).font(.footnote).foregroundStyle(Color.fg2)
                }
            }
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
                .identified("clip.level")
                .disabled(model.edit.muted)
                Text(String(format: "%+.1f dB", model.level)).font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2)
                    .frame(minWidth: 60, alignment: .trailing)
            }
            Toggle("Mute", isOn: Binding(get: { model.edit.muted }, set: { model.setMuted($0) }))
                .identified("clip.mute")
        }
    }

    /// Render on your server (docs/SERVER-OFFLOAD.md, "In the app"): the film comes back into the timelines' Exports.
    private var server: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Your server")
            if let on = model.onServer, let caps = model.serverCaps {
                let job = jobs.job(for: .render(clip: key))
                let notYet = ServerClipEdit.notYet(model.edit, on: caps)
                if let job, job.isActive {
                    Text(job.line).font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2).identified("clip.server.line")
                    ProgressView(value: job.done)
                } else {
                    HStack {
                        Button {
                            Task { await model.renderOnServer() }
                        } label: { Text("Render on your server").fixedSize().padding(.horizontal, 12) }
                        .buttonStyle(ControlButtonStyle(tone: .primary))
                        .disabled(notYet != nil)
                        .identified("clip.server.render")
                        Spacer()
                    }
                    if let job, job.state == .done {
                        Text("Back from your server, in the timelines’ Exports: \(job.destination.lastPathComponent)")
                            .font(.footnote).foregroundStyle(Color.fg2).identified("clip.server.done")
                    } else if let job, job.state == .failed {
                        Text(job.line).font(.footnote).foregroundStyle(Color.danger).identified("clip.server.failed")
                    }
                }
                Text(notYet ?? "\(on.file) of \(on.take), rendered with this edit; the film comes back into Exports.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            } else if model.needsServerFilm {
                Text("Your server has this take: develop it there first, in Takes, to render it.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            } else {
                Text("Your server can render films it developed from its takes (Settings → Your server).")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
        }
    }

    /// Follow the people: offered where the take has them beside its film (a take of Tonalité's camera).
    private var framing: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Framing")
            Toggle("Follow the people", isOn: Binding(get: { model.edit.framing != nil }, set: { model.setFraming($0) }))
                .identified("clip.framing")
            if let f = model.edit.framing {
                HStack {
                    Text("How close").font(.footnote).foregroundStyle(Color.fg2)
                    Slider(value: Binding(get: { closeness ?? f.closeness }, set: { closeness = $0 }), in: Framing.closenessRange, step: 0.05) { editing in
                        if !editing, let c = closeness { model.setFraming(true, closeness: c); closeness = nil }
                    }
                    .tint(Color.pick)
                    .accessibilityLabel("How close")
                    .identified("clip.framing.close")
                }
                Text(String(format: "The picture follows the people the camera found, enlarged up to %.1f times. Off shows the whole take again.",
                            f.mostEnlarged))
                    .font(.footnote).foregroundStyle(Color.fg2)
                    .identified("clip.framing.how")
            } else {
                Text("The camera noted where the people were. The picture can follow them; the take keeps its whole frame.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
        }
    }

    private var steady: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                heading("Steadying")
                InfoButton(term: "steadying", label: "Steadying")
            }
            Toggle("Steady the picture", isOn: Binding(get: { model.edit.steady != nil || model.measuring != nil },
                                                       set: { model.setSteady($0) }))
                .identified("clip.steady")
            if let m = model.measuring {
                ProgressView(value: m) { Text("Measuring the shake…").font(.footnote) }.tint(Color.pick)
                    .identified("clip.steady.progress")
            } else if let s = model.edit.steady {
                Text(s.byMotion
                     ? String(format: "Steadied by the phone's motion, the picture enlarged by %.0f %%.",
                              (s.zoom - 1) * 100)
                     : String(format: "Steadied by the picture, which is enlarged by %.0f %%.",
                              (s.zoom - 1) * 100))
                    .font(.footnote).foregroundStyle(Color.fg2)
                    .identified("clip.steady.how")
            } else if model.hasMotion {
                Text("Uses the phone's motion, recorded with the take. The picture is enlarged a little.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            } else {
                Text("Measures the shake from the picture, enlarged a little. The camera’s turns stay.")
                    .font(.footnote).foregroundStyle(Color.fg2)
            }
        }
    }
}

/// A diary of a steadying's measure, kept when the app is launched with `-steady.log YES` (the test on the phone,
/// TonaliteCrawl's SteadyOnPhone.swift): what happened, when, and the app's memory then, one line each, in
/// Documents/steady-log.txt. Read on the Mac with `devicectl device copy from`.
private enum SteadyLog {
    nonisolated static let on = UserDefaults.standard.bool(forKey: "steady.log")
    nonisolated private static let queue = DispatchQueue(label: "steady.log")
    nonisolated(unsafe) private static var started = Date()
    nonisolated(unsafe) private static var last = Date.distantPast

    nonisolated(unsafe) private static var beating = false

    /// A line a second with the app's memory, for as long as the app runs (playback has no progress to note).
    nonisolated static func heartbeat() {
        guard on else { return }
        queue.async {
            guard !beating else { return }
            beating = true
            @Sendable func beat() {
                note("alive")
                queue.asyncAfter(deadline: .now() + 1, execute: beat)
            }
            beat()
        }
    }

    /// A line, unless one was written in the last `every` seconds.
    nonisolated static func note(_ what: String, every: Double = 0) {
        guard on else { return }
        queue.async {
            let now = Date()
            guard every == 0 || now.timeIntervalSince(last) >= every else { return }
            last = now
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            let footprint = kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : -1
            let line = String(format: "%8.1f s  footprint %5.0f MB  available %5.0f MB  %@\n", now.timeIntervalSince(started), footprint,
                              Double(os_proc_available_memory()) / 1e6, what)
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("steady-log.txt")
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
