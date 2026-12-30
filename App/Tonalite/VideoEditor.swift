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
import Develop
import Export
import Server
import History
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class VideoModel {
    var project: Project
    /// The clip, overlay or sound chosen on the timeline: its brackets trim it, the tools act on it. Choosing one lets
    /// a box's choice go.
    var selection: Selection? {
        didSet { if selection != nil, !chosen.isEmpty { chosen = [] } }
    }
    /// Those a box drawn on the timeline took in (the owner, 2026-12-16: "hold a blank space and drag … selects all
    /// the clips in a lane that it covers"): removed together, and moved together when one of them is held.
    var chosen: Set<Selection> = []
    var exports: [URL] = []
    var exporting: Double?
    var problem: String?
    let player = AVPlayer()
    let library = VideoLibrary.shared
    /// Where the playhead is on the timeline, seconds, as the player says (a thirtieth of a second at a time).
    private(set) var time: Double = 0
    private(set) var playing = false
    /// Exports: on the drive while it is there, else on the phone (Storage.swift).
    private var exportsFolder: URL { Storage.shared.folder("Exports") }
    @ObservationIgnored private var clock: Any?
    /// The player's own word on playing: the clock goes quiet where the timeline ends, so `playing` stayed true there
    /// and Play said Pause (and did nothing) until something else moved (found with full screen, 2026-12-23).
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var rebuild: Task<Void, Never>?
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var nextSeek: Double?
    /// A trim's edge in the viewer: the clip whole, the playhead left where it was.
    @ObservationIgnored private var previewing = false
    /// The timeline the player plays, its item and the composition it was made from: the Level slider's sound is set
    /// on it while dragged (`hear`). Nil while nothing, or a trim's clip, is shown.
    @ObservationIgnored private var shown: (item: AVPlayerItem, composition: StorylineComposition)?
    /// The pieces heard at another gain than `shown` was made with, by id: the Level slider dragged, or let go and
    /// kept without the composition made again. Empty when it is made again.
    @ObservationIgnored private var heard: [String: Float] = [:]

    enum Selection: Hashable {
        case item(Int)
        case sound(Int)
        case overlay(Int)
    }

    /// A take's own timeline (the clip's page, ClipEditor.swift; the owner, 2026-12-21: "one player for a take and a
    /// timeline"): only shown, never kept in the library, its exports not read.
    let take: Bool

    init(project: Project, take: Bool = false) {
        self.project = project
        self.take = take
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.seeking, !self.previewing, t.seconds.isFinite { self.time = t.seconds }
                self.playing = self.player.timeControlStatus == .playing
            }
        }
        status = player.observe(\.timeControlStatus) { [weak self] p, _ in
            let now = p.timeControlStatus == .playing
            Task { @MainActor in self?.playing = now }
        }
    }

    func load() async {
        guard !take else { return await show() }
        try? FileManager.default.createDirectory(at: exportsFolder, withIntermediateDirectories: true)
        await library.load()
        // Back from the photo editor: what it left is the piece's grade. Going to it, the page is made once more as it leaves
        // the screen, and stays as it was left.
        GradeDesk.shared.close()
        guard GradeDesk.shared.target == nil else { return }
        GradeDesk.shared.timeline = nil
        if let p = library.project(project.id) { project = p }
        // Graded while this page was away: one change, which Undo takes back.
        if var before = kept {
            before.updated = project.updated
            if before != project {
                undoStack.append(before)
                redoStack.removeAll()
            }
        }
        if let left { time = left }
        left = nil
        kept = project
        seedUndo()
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
        if !take { GradeDesk.shared.inherit(from: kept, to: project) }
        keep()
    }

    /// Kept in the library, and this copy stamped as the library's now is. The page takes a library's timeline that
    /// differs from its own for a change come in from another device (`adoptFromServer`), and every save differed, by
    /// its stamp: so each change made here was shown twice and let the box's choice go, which a tap alone should
    /// (the stress test's reading, 2026-12-17; Regress.testTheBoxStaysAfterAMove).
    private func keep() {
        guard !take else { kept = project; return }
        library.save(project)
        if let saved = library.project(project.id) { project.updated = saved.updated }
        kept = project
    }

    // MARK: The timeline's history (the photo editor's tree, VideoLibrary's versions)

    /// Version `node` made current: shown, kept, undoable.
    func openVersion(_ node: String) {
        guard let p = library.checkoutVersion(project.id, node: node) else { return }
        project = p
        chooseNothing()
        save()
        showSoon()
    }

    func deleteVersions(after node: String) {
        guard let p = library.deleteVersions(after: node, of: project.id) else { return }
        project = p
        chooseNothing()
        save()
        showSoon()
    }

    /// Undo after the page was left and opened again (the web's 5e3dd4a): back along the current version's parents in
    /// the timeline's history, each step then kept as a change of its own; Redo goes forward again.
    private func seedUndo() {
        guard undoStack.isEmpty else { return }
        let h = library.history(project.id)
        var chain: [Project] = []
        var at = h.node(h.head)?.parent
        while let id = at, let n = h.node(id), chain.count < 100 {
            var p = n.recipe
            (p.id, p.updated) = (project.id, project.updated)
            if p != project, chain.last != p { chain.append(p) }
            at = n.parent
        }
        undoStack = chain.reversed()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        answerCut(.none)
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
        chooseNothing()
        keep()
        showSoon()
    }

    /// Nothing chosen, by a tap or by a box: the timeline has become another (Undo, Redo, a version opened), and what
    /// was chosen is known by its place in lists that have changed. A box's choice kept through Redo has the bin
    /// remove clips nobody chose, and stops the app where a place is past its list's end (the stress test's reading,
    /// 2026-12-17; Regress.testTheBoxAfterRedo).
    private func chooseNothing() {
        selection = nil
        chosen = []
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
        return "\(Self.time(p.length)) · \(p.width)×\(p.height) · \(p.fps.formatted()) fps · \(p.encoding.colour.short) · \(p.encoding.video.short)"
    }

    // MARK: The viewer

    /// The whole timeline in the viewer, where the playhead was.
    func show() async {
        guard project.length > 0 else {
            player.replaceCurrentItem(with: nil)
            shown = nil
            time = 0
            return
        }
        let at = min(time, project.length)
        let wasPlaying = playing
        do {
            await library.provideGradeFiles(project)
            // A shared timeline's clip not on this iPhone plays as black and silence for its length.
            // The items' own transforms from here on, not those dragged.
            live.clear()
            let s = try await StorylineComposition.make(project, clips: library.clips, edits: library.edits, turns: library.turns,
                                                        scale: 0.5, gaps: true, live: live, pictures: library.pictures)
            let item = s.playerItem()
            player.replaceCurrentItem(with: item)
            (shown, heard) = ((item, s), [:])
            // The Level slider still held: heard where it stands.
            if let v = levelDragged { dragLevel(v) }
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
            if time >= project.length - 0.05 { scrub(to: 0) }
            player.play()
        }
    }

    /// The playhead moved by the timeline's scrolling: the player paused and sought there, one seek at a time (the
    /// last asked wins).
    func scrub(to t: Double) {
        let t = min(max(0, t), project.length)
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
        // The clip as it is, its frames at its own seconds.
        (whole.items[0].speed, whole.items[0].fadeIn, whole.items[0].fadeOut) = (1, 0, 0)
        whole.sounds = []
        whole.overlays = []
        await library.provideGradeFiles(whole)
        guard previewing, let s = try? await StorylineComposition.make(whole, clips: library.clips, edits: library.edits,
                                                                        turns: library.turns, scale: 0.5) else { return }
        player.replaceCurrentItem(with: s.playerItem())
        shown = nil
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
            project.items[project.items.count - 1].grade = library.startGrade(key)
        }
        if !keys.isEmpty {
            save()
            showSoon()
        }
    }

    /// A storyline clip's in or out, while its bracket is dragged; kept with `committed`.
    func trimItem(_ i: Int, inS: Double? = nil, outS: Double? = nil) {
        guard let it = project.items[safe: i] else { return }
        // A picture has no clip to run out of.
        guard let d = it.kind == .video ? library.durations[it.key] : 24 * 3600 else { return }
        project.trim(i, inS: inS, outS: outS, clipDuration: d)
    }

    /// Storyline clip `i` laid on `lane` (over the storyline, or under it below 0) from `atS`; chosen there.
    func moveItemToLane(_ i: Int, at atS: Double, lane: Int) {
        guard let k = project.itemToLane(i, at: atS, lane: lane) else { return }
        let id = project.overlays[k].id
        selection = project.overlays.firstIndex { $0.id == id }.map(Selection.overlay)
        committed()
    }

    /// Overlay `k` put into the storyline before clip `place`; chosen there.
    func moveOverlayToStoryline(_ k: Int, at place: Int) {
        guard let i = project.laneToStoryline(k, at: place) else { return }
        selection = .item(i)
        committed()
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

    // MARK: The waiting area (the owner, 2026-12-16)

    /// What was chosen in the import menu and waits to be put on the timeline: held and dragged there, into the
    /// storyline or onto a lane over it (WaitingArea.swift).
    struct Waiting: Identifiable, Equatable {
        let id = UUID()
        let kind: Project.Overlay.Kind
        let key: String
        /// A title's style, as it comes (Title.swift).
        var style: Project.Title.Style?
    }
    private(set) var waiting: [Waiting] = []

    /// A waiting piece being dragged: where the finger is on the screen, and whether it was let go there.
    struct Carry: Equatable {
        let id: UUID
        var point: CGPoint
        var ended = false
    }
    var carrying: Carry?

    func wait(_ keys: [String], kind: Project.Overlay.Kind) {
        waiting += keys.map { Waiting(kind: kind, key: $0) }
    }

    func unwait(_ id: UUID) { waiting.removeAll { $0.id == id } }

    /// A title of `style` waiting, to be dragged onto the timeline.
    func waitTitle(_ style: Project.Title.Style) {
        waiting.append(Waiting(kind: .title, key: "title", style: style))
    }

    func waiting(_ id: UUID) -> Waiting? { waiting.first { $0.id == id } }

    /// A piece just placed is chosen, but not while others wait and nothing was: its tools would open and the timeline move from
    /// under the finger that brings the next one (seen by ScreensCrawl, 2026-12-25: let go in the same place, it went elsewhere).
    private func choosePlaced(_ placed: Selection) {
        if waiting.isEmpty || selection != nil { selection = placed }
    }

    /// A waiting clip put into the storyline at `index`, whole; it leaves the waiting area, chosen. A picture can't be
    /// a storyline clip: it goes over the storyline there instead.
    func placeInStoryline(_ id: UUID, at index: Int) {
        guard let w = waiting(id) else { return }
        if w.kind == .picture {
            // A picture in the storyline, shown for its length (the owner, 2026-12-17).
            let i = min(max(index, 0), project.items.count)
            project.addPicture(key: w.key, at: i)
            project.items[i].from = Self.source(of: w.key)
            unwait(id)
            choosePlaced(.item(i))
            committed()
            return
        }
        guard w.kind == .video else {
            // A title lies over the storyline there.
            let i = min(max(index, 0), project.items.count)
            return placeOver(id, at: i < project.items.count ? project.starts[i] : project.duration, lane: 0)
        }
        guard let d = library.durations[w.key] else { return }
        let i = min(max(index, 0), project.items.count)
        project.add(key: w.key, duration: d, at: i)
        project.items[i].from = Self.source(of: w.key)
        project.items[i].grade = library.startGrade(w.key)
        unwait(id)
        choosePlaced(.item(i))
        committed()
    }

    /// A waiting clip or picture laid over the storyline from `time`, on `lane` (or the nearest free lane above); it
    /// leaves the waiting area, chosen.
    func placeOver(_ id: UUID, at time: Double, lane: Int) {
        guard let w = waiting(id) else { return }
        if w.kind == .title {
            // A title: placed, chosen, and the Transform tool on it, to move it on the picture (the owner, 2026-12-16).
            let k = project.addTitle(w.style ?? .plain, at: time, lane: lane)
            let titleID = project.overlays[k].id
            unwait(id)
            if let n = project.overlays.firstIndex(where: { $0.id == titleID }) { selection = .overlay(n) }
            committed()
            transforming = false
            toggleTransform()
            return
        }
        let length: Double
        switch w.kind {
        case .video:
            guard let d = library.durations[w.key] else { return }
            length = d
        case .picture, .title:
            length = Project.pictureSeconds
        }
        let k = project.addOverlay(w.kind, key: w.key, outS: length, at: time, lane: lane)
        let overlayID = project.overlays[k].id
        project.overlays[k].from = Self.source(of: w.key)
        if w.kind == .video { project.overlays[k].grade = library.startGrade(w.key) }
        unwait(id)
        if let n = project.overlays.firstIndex(where: { $0.id == overlayID }) { choosePlaced(.overlay(n)) }
        committed()
    }

    // MARK: Speed and fades (the owner, 2026-12-17)

    /// The chosen storyline clip's or lane clip's speed.
    func setSpeed(_ speed: Double) {
        switch selection {
        case .item(let i): project.setSpeed(i, speed)
        case .overlay(let k):
            let id = project.overlays[safe: k]?.id
            project.setOverlaySpeed(k, speed)
            // Its lane may have changed, and its index with the lanes closing up.
            if let n = project.overlays.firstIndex(where: { $0.id == id }) { selection = .overlay(n) }
        default: return
        }
        committed()
    }

    /// The chosen clip's, overlay's or sound's fades.
    func setFades(in fadeIn: Double? = nil, out fadeOut: Double? = nil) {
        switch selection {
        case .item(let i): project.setFades(i, in: fadeIn, out: fadeOut)
        case .sound(let j): project.setSoundFades(j, in: fadeIn, out: fadeOut)
        case .overlay(let k): project.setOverlayFades(k, in: fadeIn, out: fadeOut)
        case nil: return
        }
        committed()
    }

    /// The chosen one's speed (a clip's, in the storyline or on a lane; nil for another: a picture has none) and fades.
    var chosenTiming: (speed: Double?, fadeIn: Double, fadeOut: Double)? {
        switch selection {
        case .item(let i): project.items[safe: i].map { ($0.kind == .video ? $0.speed : nil, $0.fadeIn, $0.fadeOut) }
        case .sound(let j): project.sounds[safe: j].map { (nil, $0.fadeIn, $0.fadeOut) }
        case .overlay(let k): project.overlays[safe: k].map { ($0.kind == .video ? $0.speed : nil, $0.fadeIn, $0.fadeOut) }
        case nil: nil
        }
    }

    // MARK: A piece's own level (the owner, 2026-12-21: "make the level per piece"; web cut/editor.svelte.ts, S-27)

    /// Where the Level slider stands while it is dragged, until let go (`keepLevel`).
    private(set) var levelDragged: Double?

    /// The piece `s` names where it has a sound of its own to set the level of: a storyline clip or a lane clip whose
    /// sound isn't apart, or a sound apart (the web's `soundPiece`). None for a picture, a title, or a clip whose
    /// sound plays from its row.
    func soundPiece(_ s: Selection) -> SoundLevel? {
        switch s {
        case .item(let i): project.items[safe: i].flatMap { $0.kind == .video && !$0.soundApart ? $0.level : nil }
        case .sound(let j): project.sounds[safe: j]?.level
        case .overlay(let k): project.overlays[safe: k].flatMap { $0.kind == .video && !$0.soundApart ? $0.level : nil }
        }
    }

    /// The clip a piece is of.
    private func pieceKey(_ s: Selection) -> String? {
        switch s {
        case .item(let i): project.items[safe: i]?.key
        case .sound(let j): project.sounds[safe: j]?.key
        case .overlay(let k): project.overlays[safe: k]?.key
        }
    }

    /// A piece's `id`, which the composition knows its sound by.
    private func pieceID(_ s: Selection) -> String? {
        switch s {
        case .item(let i): project.items[safe: i]?.id
        case .sound(let j): project.sounds[safe: j]?.id
        case .overlay(let k): project.overlays[safe: k]?.id
        }
    }

    /// The pieces with a sound of their own among what is chosen, the Level slider's; the first is the one it shows
    /// (a box's choice in the timeline's order: the storyline, the sounds, the lanes).
    var levelSelections: [Selection] {
        let all = selection.map { [$0] } ?? chosen.sorted { a, b in
            func rank(_ s: Selection) -> (Int, Int) {
                switch s { case .item(let i): (0, i); case .sound(let j): (1, j); case .overlay(let k): (2, k) }
            }
            return rank(a) < rank(b)
        }
        return all.filter { soundPiece($0) != nil }
    }

    /// Where the Level slider stands: the first chosen piece's own level, Off where it is muted; nil where no chosen
    /// piece has a sound of its own.
    var level: Double? {
        guard let first = levelSelections.first, let l = soundPiece(first) else { return nil }
        return levelDragged ?? l.slider
    }

    /// The note beside the slider where the first chosen piece's clip has a level of its own ("File −6 dB").
    var fileLevel: String? {
        guard let first = levelSelections.first, let key = pieceKey(first) else { return nil }
        return SoundLevel.fileNote(library.edits[key])
    }

    /// The timeline as it is heard now: with the chosen pieces at the Level slider's while it is dragged (the level
    /// meter's; the web's `live` timeline).
    @ObservationIgnored private(set) var heardProject: Project?

    /// The Level slider dragged to `v`: shown, and heard at once (the owner, 2026-12-22: "should be heard whilst
    /// sliding", as the web is): the playing item's mix set again with the chosen pieces at their new gains, the
    /// composition, the playhead and the playing left as they are. Kept once let go (`keepLevel`), one step of undo
    /// and one version; nothing kept while it moves.
    func dragLevel(_ v: Double) {
        levelDragged = v
        guard let (sels, next) = moved(to: v) else { return }
        var p = project
        Self.set(sels, next, in: &p)
        heardProject = p
        hear(sels, next)
    }

    /// The Level slider let go (or set at once, by VoiceOver or a double tap): the chosen pieces' levels set from
    /// where they were (`SoundLevel.moved`), kept.
    func keepLevel() {
        guard let v = levelDragged else { return }
        levelDragged = nil
        heardProject = nil
        setLevel(v)
    }

    /// The chosen pieces' levels at `v` (the slider dragged there), from where they are; nil where none has a sound
    /// of its own.
    private func moved(to v: Double) -> (sels: [Selection], next: [SoundLevel])? {
        let sels = levelSelections
        let base = sels.compactMap(soundPiece)
        guard !sels.isEmpty, base.count == sels.count else { return nil }
        return (sels, SoundLevel.moved(base, to: v))
    }

    private static func set(_ sels: [Selection], _ next: [SoundLevel], in p: inout Project) {
        for (s, l) in zip(sels, next) {
            switch s {
            case .item(let i): p.items[i].level = l
            case .sound(let j): p.sounds[j].level = l
            case .overlay(let k): p.overlays[k].level = l
            }
        }
    }

    /// The pieces `sels` heard at the levels `next` in the playing timeline: its item's mix made again from the
    /// composition's levels with theirs (`StorylineComposition.audioMix(heard:)`: a few volume ramps a track, the
    /// fades as they are). False where the timeline isn't what plays (nothing yet, a trim's clip).
    @discardableResult
    private func hear(_ sels: [Selection], _ next: [SoundLevel]) -> Bool {
        guard let shown, player.currentItem === shown.item else { return false }
        var now = heard
        for (s, l) in zip(sels, next) {
            guard let id = pieceID(s), let key = pieceKey(s) else { continue }
            now[id] = (library.edits[key] ?? ClipEdit()).volume(with: l)
        }
        guard now != heard else { return true }
        heard = now
        shown.item.audioMix = shown.composition.audioMix(heard: now)
        return true
    }

    func setLevel(_ v: Double) {
        guard let (sels, next) = moved(to: v) else { return }
        let before = project
        Self.set(sels, next, in: &project)
        guard project != before else { return }
        save()
        // Heard as kept already (the slider was dragged there, or is now): the composition isn't made again, so the
        // playing goes on without a break. Made again where the timeline isn't what plays.
        if !hear(sels, next) { showSoon() }
    }

    // MARK: Overlays (the owner, 2026-12-16: free lanes above the storyline)

    /// Clips or pictures laid over the storyline from the playhead, one after another, each on the lowest free lane;
    /// the last chosen, the Transform tool on it.
    func addOverlays(_ keys: [String], kind: Project.Overlay.Kind) {
        var at = time
        var last: Int?
        for key in keys {
            let length: Double
            switch kind {
            case .video:
                guard let d = library.durations[key] else { continue }
                length = d
            case .picture, .title:
                length = Project.pictureSeconds
            }
            let k = project.addOverlay(kind, key: key, outS: length, at: at)
            project.overlays[k].from = Self.source(of: key)
            at += length
            last = k
        }
        guard let last else { return }
        selection = .overlay(last)
        committed()
        transforming = false
        toggleTransform()
    }

    /// An overlay's start or end on the timeline, while its bracket is dragged; kept with `committed`.
    func trimOverlay(_ k: Int, start: Double? = nil, end: Double? = nil) {
        guard let o = project.overlays[safe: k] else { return }
        project.trimOverlay(k, start: start, end: end, clipDuration: o.kind == .video ? library.durations[o.key] : nil)
    }

    func moveOverlay(_ k: Int, to atS: Double, lane: Int) {
        guard let id = project.overlays[safe: k]?.id else { return }
        project.moveOverlay(k, to: atS, lane: lane)
        // Its index stays; its lane may have closed up.
        if let n = project.overlays.firstIndex(where: { $0.id == id }) { selection = .overlay(n) }
        committed()
    }

    /// Those the box chose moved together: the overlays and sounds by `seconds` (the overlays up or down `lanes`
    /// too), as far as the earliest can go; the storyline's clips keep their order.
    func moveChosen(by seconds: Double, lanes: Int) {
        // All at once (Cut's `moveTogether`): moved one at a time, the lanes closing up after each, two overlays one
        // over the other changed places (found by the timeline's fuzz test, 2026-12-17). Each keeps its index.
        project.moveTogether(overlays: chosen.compactMap { if case .overlay(let k) = $0 { k } else { nil } },
                             sounds: chosen.compactMap { if case .sound(let j) = $0 { j } else { nil } },
                             by: seconds, lanes: lanes)
        committed()
    }

    /// The timeline as it came from your server (changed on another device): shown, the selection kept where it
    /// still names something.
    func adoptFromServer(_ p: Project) {
        // A cut waiting for its bubble's answer is kept as the plain cut it shows, before another device's changes.
        answerCut(.none)
        project = p
        kept = p
        switch selection {
        case .item(let i) where !p.items.indices.contains(i): selection = nil
        case .sound(let j) where !p.sounds.indices.contains(j): selection = nil
        case .overlay(let k) where !p.overlays.indices.contains(k): selection = nil
        default: break
        }
        chosen = []
        showSoon()
    }

    /// A run of changes done: saved, and the viewer shown again.
    func committed() {
        save()
        showSoon()
    }

    /// A faded clip just cut (the owner, 2026-12-18: "Cutting a faded clip should open a dialog bubble that points to
    /// the cut and asks the user if they want to fade left, fade right, both or none"): the timeline before the cut
    /// and where it was cut. While it is set, the cut shows as a plain one and is not yet kept; the bubble's answer
    /// keeps it (`answerCut`), so the cut and its fades are one step of History and one undo.
    struct CutAsked: Equatable {
        let before: Project
        let time: Double
    }
    var cutAsked: CutAsked?

    /// The chosen clip cut in two at the playhead. A clip with a fade (or whose sound apart has one) is cut plainly
    /// at once, and the bubble at the cut asks what its two edges do; one without is cut as it always was.
    func split() {
        answerCut(.none)
        let before = project
        let asks = project.cutOffersFades(at: time)
        guard project.split(at: time) else {
            problem = "Put the playhead inside a clip, a frame or more from its ends, to cut it there."
            return
        }
        if let (i, _) = project.locate(time) { selection = .item(i) }
        guard asks else { return committed() }
        player.pause()
        cutAsked = CutAsked(before: before, time: time)
        showSoon()
    }

    /// The bubble's answer for the cut just made: its edges fade as chosen (Cut's `Project.CutFade`; none where the
    /// bubble was closed with a tap elsewhere), and the cut is kept. Nothing where no cut is waiting.
    func answerCut(_ fade: Project.CutFade) {
        guard let asked = cutAsked else { return }
        cutAsked = nil
        if fade != .none {
            // The same cut made again with its fades, from the timeline before it.
            var p = asked.before
            if p.split(at: asked.time, fade: fade) { project = p }
        }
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

    /// The chosen one has a sound to separate or bring back: a storyline clip, not a picture.
    var selectionHasSound: Bool {
        if case .item(let i) = selection { return project.items[safe: i]?.kind == .video }
        return false
    }

    /// The chosen clip, overlay or sound removed; or all the box chose.
    func removeSelected() {
        if !chosen.isEmpty {
            // From the last of each list, so the indices left stay right.
            for case .item(let i) in chosen.sorted(by: Self.later) { project.remove(at: i) }
            for case .overlay(let k) in chosen.sorted(by: Self.later) where project.overlays.indices.contains(k) { project.overlays.remove(at: k) }
            for case .sound(let j) in chosen.sorted(by: Self.later) { project.removeSound(j) }
            project.compactLanes()
            chosen = []
            committed()
            return
        }
        switch selection {
        case .item(let i): project.remove(at: i)
        case .sound(let j): project.removeSound(j)
        case .overlay(let k): project.removeOverlay(k)
        case nil: return
        }
        selection = nil
        transforming = false
        committed()
    }

    private static func later(_ a: Selection, _ b: Selection) -> Bool {
        func n(_ s: Selection) -> Int { switch s { case .item(let i), .sound(let i), .overlay(let i): i } }
        return n(a) > n(b)
    }

    /// The clip of the selection, whose own edit (grade, sound, steadying) the clip editor makes.
    // MARK: Transform (the owner, 2026-12-16: "moving the position of clips in the image")

    /// The Transform tool: the chosen storyline clip's or overlay's place in the frame, moved, pinched, turned and
    /// cropped on the viewer (TransformOverlay.swift). `cropping`: its edges' handles crop rather than its corners'
    /// scale.
    var transforming = false
    var cropping = false
    /// The transform being dragged, read by the compositor in place of the item's until the timeline is shown again.
    let live = LiveTransforms()
    /// Each clip's or picture's size the right way up (a clip's file's turn and your server's), for the outline.
    private(set) var pictureSizes: [String: CGSize] = [:]
    @ObservationIgnored private var lastRedraw = Date.distantPast
    @ObservationIgnored private var redrawLater = false

    /// What the Transform tool is on: the chosen storyline clip or overlay, while the tool is.
    var transformed: Selection? {
        guard transforming, let s = selection else { return nil }
        switch s {
        case .item(let i): return project.items.indices.contains(i) ? s : nil
        case .overlay(let k): return project.overlays.indices.contains(k) ? s : nil
        case .sound: return nil
        }
    }

    /// The chosen clip or overlay can be transformed.
    var canTransform: Bool {
        switch selection {
        case .item, .overlay: true
        default: false
        }
    }

    /// Where on the timeline a storyline clip or an overlay is.
    func span(_ s: Selection) -> (start: Double, end: Double)? {
        switch s {
        case .item(let i):
            guard project.items.indices.contains(i) else { return nil }
            return (project.starts[i], project.starts[i] + project.items[i].duration)
        case .overlay(let k):
            guard let o = project.overlays[safe: k] else { return nil }
            return (o.atS, o.endS)
        case .sound(let j):
            guard let o = project.sounds[safe: j] else { return nil }
            return (o.atS, o.endS)
        }
    }

    /// The tool on for the chosen clip or overlay, the playhead brought into it and paused there; a second tap turns
    /// it off.
    func toggleTransform() {
        if transforming {
            transforming = false
            cropping = false
            return
        }
        guard let s = selection, canTransform, let span = span(s) else { return }
        player.pause()
        transforming = true
        if time < span.start || time >= span.end - 0.01 { scrub(to: span.start + min(0.04, (span.end - span.start) / 2)) }
        Task { await loadPictureSize(s) }
    }

    /// The key a target's picture size is kept by, and the size read for it.
    func pictureKey(_ s: Selection) -> String? {
        switch s {
        case .item(let i): project.items[safe: i]?.key
        case .overlay(let k): project.overlays[safe: k]?.key
        case .sound: nil
        }
    }

    /// The picture's size the outline is drawn for: a clip's, as its grade crops it, or a picture's, read; a title's, as it is
    /// drawn in the timeline's frame.
    func sourceSize(_ s: Selection) -> CGSize? {
        if case .overlay(let k) = s, let o = project.overlays[safe: k], o.kind == .title {
            return TitleRenderer.size(o.title ?? Project.Title.preset(.plain).title, frame: CGSize(width: project.width, height: project.height))
        }
        guard let key = pictureKey(s), let size = pictureSizes[key] else { return nil }
        let cropped = Grade.size(of: (size.width, size.height), grade: drawnGrade(s))
        return CGSize(width: cropped.width, height: cropped.height)
    }

    /// The grade a clip or a lane's video is drawn with: its own, else its clip's.
    private func drawnGrade(_ s: Selection) -> EditRecipe? {
        let piece: (key: String, grade: EditRecipe?)? = switch s {
        case .item(let i): project.items[safe: i].flatMap { $0.kind == .video ? ($0.key, $0.grade) : nil }
        case .overlay(let k): project.overlays[safe: k].flatMap { $0.kind == .video ? ($0.key, $0.grade) : nil }
        case .sound: nil
        }
        return piece.flatMap { Grade.drawn(piece: $0.grade, clip: library.edit($0.key).grade) }
    }

    /// A title sits at its own size, not fitted to the frame.
    func isNatural(_ s: Selection) -> Bool {
        if case .overlay(let k) = s { return project.overlays[safe: k]?.kind == .title }
        return false
    }

    /// A title's words and look changed (TitleEditor): saved, and the timeline shown again.
    func setTitle(_ t: Project.Title, overlay k: Int) {
        guard project.overlays.indices.contains(k), project.overlays[k].title != t else { return }
        project.overlays[k].title = t
        committed()
    }

    private func loadPictureSize(_ s: Selection) async {
        if isNatural(s) { return }
        guard let key = pictureKey(s), pictureSizes[key] == nil else { return }
        let picture: Bool = switch s {
        case .overlay(let k): project.overlays[safe: k]?.kind == .picture
        case .item(let i): project.items[safe: i]?.kind == .picture
        case .sound: false
        }
        if picture {
            if let url = library.pictures[key], let size = VideoLibrary.pictureSize(url) { pictureSizes[key] = size }
            return
        }
        guard let url = library.clips[key],
              let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (size, turn) = try? await track.load(.naturalSize, .preferredTransform) else { return }
        let turned = CGRect(origin: .zero, size: size).applying(turn).size
        var upright = CGSize(width: abs(turned.width), height: abs(turned.height))
        if (library.turns[key] ?? 0) % 2 != 0 { upright = CGSize(width: upright.height, height: upright.width) }
        pictureSizes[key] = upright
    }

    /// The transform being dragged, for the outline and the readout.
    private(set) var dragging: Project.Transform?

    private func entryID(_ s: Selection) -> String? {
        switch s {
        case .item(let i): project.items[safe: i]?.id
        case .overlay(let k): project.overlays[safe: k]?.id
        case .sound(let j): project.sounds[safe: j]?.id
        }
    }

    func transform(of s: Selection) -> Project.Transform {
        if let dragging, transformed == s { return dragging }
        guard let id = entryID(s) else { return Project.Transform() }
        if let t = live[id] { return t }
        switch s {
        case .item(let i): return project.items[safe: i]?.transform ?? Project.Transform()
        case .overlay(let k): return project.overlays[safe: k]?.transform ?? Project.Transform()
        case .sound: return Project.Transform()
        }
    }

    /// The transform as it is being dragged: the frame drawn again, nothing kept yet.
    func previewTransform(_ t: Project.Transform, for s: Selection) {
        guard let id = entryID(s) else { return }
        dragging = t
        live[id] = t
        redraw()
    }

    /// The transform kept: saved, undoable, and drawn.
    func setTransform(_ t: Project.Transform, for s: Selection) {
        guard let id = entryID(s) else { return }
        live[id] = t
        dragging = nil
        switch s {
        case .item(let i): project.items[i].transform = t.isIdentity ? nil : t
        case .overlay(let k): project.overlays[k].transform = t.isIdentity ? nil : t
        case .sound: return
        }
        save()
        redraw()
    }

    /// An overlay's opacity as its slider moves (`done`: let go, and kept).
    func setOpacity(_ value: Double, overlay k: Int, done: Bool) {
        guard project.overlays.indices.contains(k) else { return }
        let v = min(max(value, 0), 1)
        live.setOpacity(project.overlays[k].id, v)
        project.overlays[k].opacity = v
        if done { save() }
        redraw()
    }

    /// The paused frame composed again with the transforms being dragged, thirty times a second at most: the same
    /// composition given back to the item, which draws its frame again.
    private func redraw() {
        let now = Date()
        guard now.timeIntervalSince(lastRedraw) >= 1.0 / 30 else {
            guard !redrawLater else { return }
            redrawLater = true
            Task {
                try? await Task.sleep(for: .milliseconds(34))
                redrawLater = false
                redraw()
            }
            return
        }
        lastRedraw = now
        guard let item = player.currentItem, let composition = item.videoComposition else { return }
        item.videoComposition = composition.remade()
    }

    /// The chosen overlay, where it is a title: its index.
    var selectedTitle: Int? {
        if case .overlay(let k) = selection, project.overlays[safe: k]?.kind == .title { return k }
        return nil
    }

    // MARK: The grade (the owner, 2026-12-26: a timeline's own, one a piece; Cut's Grade.swift, GradeDesk.swift)

    /// Where the playhead was when a piece's frame went to the photo editor.
    @ObservationIgnored private var left: Double?

    /// The chosen clip, in the storyline or on a lane, by its id: what Grade grades.
    var gradeable: String? {
        switch selection {
        case .item(let i): project.items[safe: i].flatMap { $0.kind == .video ? $0.id : nil }
        case .overlay(let k): project.overlays[safe: k].flatMap { $0.kind == .video ? $0.id : nil }
        case .sound, nil: nil
        }
    }

    private func libraryGrade(of id: String) -> EditRecipe? { project.film(of: id).flatMap { library.edits[$0]?.grade } }

    /// The chosen clip is drawn with a grade.
    var graded: Bool { gradeable.map { Grade.drawn(piece: project.grade(of: $0), clip: libraryGrade(of: $0)) != nil } ?? false }
    /// And with another than the library's.
    var gradedApart: Bool { gradeable.map { id in project.grade(of: id).map { !Grade.same($0, libraryGrade(of: id)) } ?? false } ?? false }

    /// The chosen clip's grade gone on with in the photo editor, on the frame under the playhead, or its nearest.
    func grade(in editor: (GradeFrame) -> Void) async {
        answerCut(.none)
        player.pause()
        guard let id = gradeable, let at = project.filmTime(of: id, at: time) else { return }
        let playhead = time
        problem = await GradeDesk.shared.open(.piece(timeline: project.id, id: id), at: at) { frame in
            left = playhead
            GradeDesk.shared.timeline = self
            // The editor needs the memory the player's film and its graded frames hold.
            player.replaceCurrentItem(with: nil)
            shown = nil
            editor(frame)
        }
    }

    /// The chosen clip given the grade its clip has in the library, or left as it came.
    func setGrade(library asLibrary: Bool) {
        guard let id = gradeable else { return }
        let theirs = libraryGrade(of: id)
        project.setGrade(asLibrary ? theirs ?? EditRecipe() : EditRecipe(), of: id)
        committed()
    }

    var selectedKey: String? {
        switch selection {
        case .item(let i): project.items[safe: i].flatMap { $0.kind == .video ? $0.key : nil }
        case .sound(let j): project.sounds.indices.contains(j) ? project.sounds[j].key : nil
        case .overlay(let k): project.overlays[safe: k].flatMap { $0.kind == .video ? $0.key : nil }
        case nil: nil
        }
    }

    // MARK: Exports

    func loadExports() {
        // The drive's exports and the phone's.
        let files = Storage.shared.folders("Exports").flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        // The phone's exports (.mov) and the renders back from your server (.mp4, ServerJobs.swift).
        exports = files.filter { ["mov", "mp4"].contains($0.pathExtension) }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    /// The export under way on this iPhone, to cancel.
    @ObservationIgnored private var exportTask: Task<Void, Never>?

    /// Export pressed: the export, cancellable (`cancelExport`).
    func startExport() {
        guard exporting == nil, exportTask == nil else { return }
        exportTask = Task {
            await export()
            exportTask = nil
        }
    }

    /// The export under way stopped, its half-made film thrown away (the web's 9ed0231).
    func cancelExport() {
        exportTask?.cancel()
    }

    func export() async {
        // One at a time: Export pressed twice before the first press showed began two exports of the same film,
        // each writing over the other's file (the stress test, 2026-12-17; Regress.testExportPressedTwice).
        guard exporting == nil else { return }
        exporting = 0
        do {
            try project.validate(durations: library.durations)
            await library.provideGradeFiles(project)
            let s = try await StorylineComposition.make(project, clips: library.clips, edits: library.edits, turns: library.turns,
                                                        pictures: library.pictures)
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let name = FootagePathName.cleaned(project.name) + "-" + f.string(from: Date()) + ".mov"
            let out = exportsFolder.appendingPathComponent(name)
            // Progress that comes in after the end is let go: it would leave the page saying it exports still.
            try await s.export(to: out, project: project) { p in Task { @MainActor in if self.exporting != nil { self.exporting = p } } }
            exporting = nil
            loadExports()
        } catch is CancellationError {
            exporting = nil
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
        let device = YourServer.shared.pairing?.name ?? UIDevice.current.name
        if library.pictures[key] != nil {
            return Project.Source(device: device, name: library.pictureNames[key] ?? "A picture", path: library.picturePath(key))
        }
        guard let clip = library.clip(key) else { return nil }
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

struct VideoEditorView: View {
    /// Opens a frame in the photo editor for a piece's grade (Home's `grade`).
    let edit: (GradeFrame) -> Void
    @State private var model: VideoModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting = false
    @State private var settings = false
    @State private var showingExports = false
    @State private var exportingOnServer = false
    @State private var server = YourServer.shared
    @State private var jobs = ServerJobs.shared
    @State private var sync = TimelineSync.shared
    @State private var resolving = false
    @State private var showingMissing = false
    @State private var showingVersions = false
    @State private var editingTitle: Int?
    @State private var library = VideoLibrary.shared
    @State private var navigation = HomeNavigation.shared
    @Environment(\.dismiss) private var dismiss

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The page's room inside its margins, for the picture's share sideways.
    @State private var room: CGSize = .zero

    init(project: Project, edit: @escaping (GradeFrame) -> Void) {
        self.edit = edit
        // Back from grading a piece: the timeline as it was left.
        let left = GradeDesk.shared.timeline.flatMap { $0.project.id == project.id ? $0 : nil }
        _model = State(initialValue: left ?? VideoModel(project: project))
    }

    /// The chosen piece's level, or its empty place.
    private var levelColumn: some View {
        ZStack {
            if model.transformed == nil, let level = model.level { LevelColumn(model: model, value: level) }
        }
        .frame(width: Metrics.control)
        .frame(maxHeight: .infinity)
    }

    var body: some View {
        // Sideways, the picture beside the rest: in one column a phone's height left it none (the owner, 2026-12-19).
        // Either way the picture is as large as its shape can use and the rest has what is left, the timeline down to
        // its least (the owner, 2026-12-23: "always favour the biggest player possible"; `viewer`).
        let sideways = verticalSizeClass == .compact
        (sideways ? AnyLayout(HStackLayout(alignment: .top, spacing: Self.besideGap)) : AnyLayout(VStackLayout(spacing: 10))) {
            viewer(sideways: sideways)
            VStack(spacing: 10) {
            transport
            // An export on your server, while it runs and when it ends; else where the timeline stands there.
            if let job = jobs.job(for: .timeline(project: model.project.id)), job.isActive || job.state == .failed {
                Text(job.line).font(.footnote).foregroundStyle(job.state == .failed ? Color.warning : Color.fg2)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .identified("video.serverJob")
            } else if sync.conflicts[model.project.id] != nil {
                Button { resolving = true } label: {
                    Label("Changed on another device too: choose what to keep", systemImage: "arrow.triangle.branch")
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).foregroundStyle(Color.warning)
                .identified("video.conflict")
            } else if let line = sync.line(for: model.project.id) {
                Button { showingMissing = true } label: {
                    Text(line).font(.footnote).foregroundStyle(Color.fg2)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(sync.missingClips(in: model.project.id).isEmpty)
                .accessibilityHint("What isn’t on your server yet, and how it gets there")
                .identified("video.sync")
            }
            tools
            if let t = model.transformed {
                TransformRow(model: model, target: t)
            } else if let timing = model.chosenTiming {
                TimingRow(model: model, timing: timing)
            }
            if !model.waiting.isEmpty { WaitingArea(model: model) }
            // The level meter beside the timeline, as tall as it, on the side away from the controls' hand: left for
            // the right hand (the owner, 2026-12-23: "left of the timeline, not the video player").
            // Between the two, the chosen piece's Level, upright (the owner, 2026-12-29: "move the slider to the right of the
            // audio meter in the editor. The same as the server. The slider only shows when a clip is tapped"). Its place is
            // kept while nothing with sound is chosen, so that the tracks don't move under the finger as it comes and goes.
            HStack(alignment: .top, spacing: 8) {
                if AppSettings.shared.hand == .right { HStack(alignment: .top, spacing: 4) { LevelMeter(model: model); levelColumn } }
                TimelineTracks(model: model, leastHeight: sideways ? TimelineTracks.leastBeside : TimelineTracks.least)
                if AppSettings.shared.hand == .left { HStack(alignment: .top, spacing: 4) { levelColumn; LevelMeter(model: model) } }
            }
            }
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(Color.ground)
        // Back only by the screen's edge: a drag on the timeline is never taken for it.
        .background(EdgeSwipeOnly().frame(width: 0, height: 0).accessibilityHidden(true))
        // The waiting piece being carried, under the finger.
        .overlay {
            GeometryReader { g in
                if let c = model.carrying, !c.ended, let w = model.waiting(c.id) {
                    WaitingPiece(model: model, piece: w)
                        .fixedSize()
                        .scaleEffect(0.9)
                        .shadow(color: .black.opacity(0.5), radius: 10, y: 6)
                        .position(x: c.point.x - g.frame(in: .global).minX, y: c.point.y - g.frame(in: .global).minY - 30)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .ignoresSafeArea()
        }
        // Playing or exporting keeps the screen on (the owner, 2026-12-19).
        .keepsScreenOn("timeline playing", while: model.playing)
        .keepsScreenOn("timeline export", while: model.exporting != nil)
        .navigationTitle(model.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Label("Timeline settings", systemImage: "gearshape") }
                    .identified("video.settings")
                    .tint(Color.fg)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") { newName = model.project.name; naming = true }
                        .identified("video.rename")
                    Button("Exports", systemImage: "square.and.arrow.up.on.square") { model.loadExports(); showingExports = true }
                        .identified("video.exports")
                    Button("Delete this timeline", systemImage: "trash", role: .destructive) { deleting = true }
                        .identified("video.delete")
                } label: {
                    Label("Timeline", systemImage: "ellipsis.circle")
                }
                .identified("video.project")
                    .tint(Color.fg)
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
            TimelineHistorySheet(model: model)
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
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingMissing = false }.tint(Color.fg) } }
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

        .sheet(item: Binding(get: { editingTitle.map(TitleRef.init) }, set: { editingTitle = $0?.index })) { ref in
            TitleEditor(model: model, index: ref.index)
                .presentationDetents([.medium, .large])
        }
        .task { await model.load() }
        .onDisappear {
            model.player.pause()
            // A cut still waiting for its bubble's answer is kept as the plain cut it shows.
            model.answerCut(.none)
        }
        // The same when the app is left with the bubble open: the cut is on the timeline, so it is kept.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.answerCut(.none) }
        }
    }

    /// Sideways, the least the controls and the timeline beside the picture take: the transport row's width.
    static let besideLeast: CGFloat = 340
    static let besideGap: CGFloat = 12

    /// The picture, as large as its shape can use (TimelineViewer; the owner, 2026-12-23). Upright, it is laid out
    /// before the rest (its layout priority): it takes the page's width, or the height the controls and the timeline at
    /// its least leave if that is less; the timeline below takes the rest. Sideways, it takes the height, or the width
    /// the controls beside it leave at their least (`besideLeast`) if that is less.
    /// One view either way, so turning the phone keeps it (and full screen open on it).
    private func viewer(sideways: Bool) -> some View {
        let aspect = CGFloat(max(model.project.width, 1)) / CGFloat(max(model.project.height, 1))
        let top: CGFloat = sideways ? 8 : 0
        let width = sideways && room.width > 0
            ? max(120, min((room.height - top) * aspect, room.width - Self.besideGap - Self.besideLeast)) : nil
        return TimelineViewer(model: model)
            .frame(width: width)
            .padding(.top, top)
            .layoutPriority(sideways ? 0 : 1)
    }

    /// Where the playhead is, Play, and Export (or how far the export has gone).
    private var transport: some View {
        HStack(spacing: 8) {
            // Undo, redo and the timeline's history, as the photo editor has them (the owner, 2026-12-16).
            Button { model.undo() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle(tone: .quiet))
            .disabled(!model.canUndo)
            .accessibilityLabel("Undo")
            .identified("video.undo")
            Button { model.redo() } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle(tone: .quiet))
            .disabled(!model.canRedo)
            .accessibilityLabel("Redo")
            .identified("video.redo")
            Text("\(VideoModel.time(model.time)) / \(VideoModel.time(model.project.length))")
                .font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                .lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityLabel("Playhead at \(VideoModel.time(model.time)) of \(VideoModel.time(model.project.length))")
                .identified("video.time")
            Spacer(minLength: 0)
            Button { model.togglePlay() } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.project.length == 0)
            .accessibilityLabel(model.playing ? "Pause" : "Play")
            .identified("video.play")
            Spacer(minLength: 0)
            Button { showingVersions = true } label: {
                Image(systemName: "clock.arrow.circlepath").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .accessibilityLabel("History")
            .accessibilityHint("The timeline's versions")
            .identified("video.history")
            if let e = model.exporting {
                ProgressView(value: e).frame(width: 60).tint(Color.pick)
                    .accessibilityLabel("Exporting, \(Int(e * 100)) percent")
                Button { model.cancelExport() } label: {
                    Image(systemName: "xmark").frame(width: Metrics.control, height: Metrics.control)
                }
                .buttonStyle(ControlButtonStyle(tone: .quiet))
                .accessibilityLabel("Cancel the export")
                .accessibilityHint("Stops it; the half-made film is thrown away")
                .identified("video.export.cancel")
            } else {
                if server.exportsTimelines {
                    // On this iPhone, or on your server from its own full-size copies (TimelineOnServer.swift).
                    Menu {
                        Button("On this iPhone", systemImage: "iphone") { model.startExport() }
                            .identified("video.export.phone")
                        Button("On your server", systemImage: "server.rack") { exportingOnServer = true }
                            .identified("video.export.server")
                    } label: { Text("Export").fixedSize().padding(.horizontal, 8) }
                        .buttonStyle(ControlButtonStyle())
                        .disabled(model.project.length == 0)
                        .identified("video.export")
                } else {
                    Button { model.startExport() } label: { Text("Export").fixedSize().padding(.horizontal, 8) }
                        .buttonStyle(ControlButtonStyle())
                        .disabled(model.project.length == 0)
                        .identified("video.export")
                }
            }
        }
    }

    /// Above the timeline: add a video, the chosen clip's own edit, and what is done to the chosen clip or sound.
    private var tools: some View {
        HStack(spacing: 8) {
            ImportMenu(model: model)
            // This piece's own grade (the owner, 2026-12-26), lit where it has one; held, the library's or none.
            Button { Task { await model.grade(in: edit) } } label: { Text("Grade").fixedSize().padding(.horizontal, 10) }
                .buttonStyle(ControlButtonStyle(pressed: model.graded))
                .disabled(model.gradeable == nil)
                .contextMenu {
                    if model.gradedApart { Button("Use the library’s grade", systemImage: "film.stack") { model.setGrade(library: true) } }
                    if model.graded { Button("Clear the grade", systemImage: "circle.slash") { model.setGrade(library: false) } }
                }
                .accessibilityLabel("Grade the chosen clip")
                .accessibilityValue(model.graded ? "Graded" : "Not graded")
                .accessibilityHint("Opens this frame in the photo editor; its settings grade this clip here")
                .accessibilityAddTraits(model.graded ? .isSelected : [])
                .identified("video.grade")
            Button {
                model.player.pause()
                if let k = model.selectedTitle {
                    editingTitle = k
                    return
                }
                guard let key = model.selectedKey else { return }
                navigation.path.append(.clip(key))
            } label: {
                Image(systemName: model.selectedTitle != nil ? "textformat" : "film")
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 8, weight: .bold))
                            .padding(1).background(Color.raised, in: Circle()).offset(x: 5, y: 4)
                    }
                    .frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.selectedKey == nil && model.selectedTitle == nil)
            .accessibilityLabel(model.selectedTitle != nil ? "Edit the title" : "Edit the chosen clip")
            .accessibilityHint(model.selectedTitle != nil ? "Its words, style, size and colour" : "The clip in your library: its sound and steadying, wherever it is used, and its grade there")
            .identified("video.editClip")
            if library.importing > 0 {
                ProgressView().accessibilityLabel("Bringing in \(library.importing) videos")
            }
            Spacer(minLength: 0)
            Button { model.toggleTransform() } label: {
                Image(systemName: "crop.rotate").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle(pressed: model.transformed != nil))
            .disabled(!model.canTransform)
            .accessibilityLabel(model.transformed != nil ? "Stop transforming the clip" : "Transform the clip")
            .accessibilityHint("Move, scale, turn and crop the chosen clip in the frame")
            .identified("video.transform")
            Button { model.split() } label: {
                Image(systemName: "scissors").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.project.items.isEmpty)
            .accessibilityLabel("Cut the clip at the playhead")
            .identified("video.split")
            Button { model.separateSound() } label: {
                Image(systemName: model.selectionSoundApart ? "waveform.badge.plus" : "waveform.badge.minus")
                    .frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle(pressed: model.selectionSoundApart))
            .disabled(!model.selectionHasSound)
            .accessibilityLabel(model.selectionSoundApart ? "Bring the clip's sound back" : "Separate the clip's sound")
            .accessibilityHint(model.selectionSoundApart
                               ? "Under its picture again; its sound apart goes"
                               : "It goes under the storyline, to trim and move on its own")
            .identified("video.separate")
            Button(role: .destructive) { model.removeSelected() } label: {
                Image(systemName: "trash").frame(width: Metrics.control, height: Metrics.control)
            }
            .buttonStyle(ControlButtonStyle())
            .disabled(model.selection == nil && model.chosen.isEmpty)
            .accessibilityLabel(!model.chosen.isEmpty ? "Remove the \(model.chosen.count) chosen"
                                : model.selection.map { switch $0 { case .sound: "Remove the sound"; case .overlay: "Remove the overlay"; case .item: "Remove the clip" } } ?? "Remove")
            .identified("video.remove")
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
                            .identified("export.play")
                        Button("Share") { sharing = url }.buttonStyle(ControlButtonStyle(tone: .quiet))
                            .identified("export.share")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Exports")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Color.fg) } }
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
/// The picture, in the timeline's own shape (the page around it, so a portrait frame reads as portrait: the owner,
/// 2026-12-16): the timeline below plays and scrubs it, so it has no controls of its own; a tap plays or pauses. The
/// same for a timeline and for a take on its own page (the owner, 2026-12-21: "one player for a take and a timeline").
/// In its corner, Full screen (the owner, 2026-12-23; FullScreenPlayer.swift).
struct TimelineViewer: View {
    let model: VideoModel
    @State private var fullScreen = false

    var body: some View {
        PlayerLayerView(player: model.player)
            .aspectRatio(CGFloat(max(model.project.width, 1)) / CGFloat(max(model.project.height, 1)), contentMode: .fit)
            .background(Color.black, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { if model.project.length > 0 { model.togglePlay() } }
            .accessibilityElement()
            .accessibilityLabel(model.take ? "The clip's picture" : "The timeline's picture")
            .accessibilityValue("\(model.playing ? "Playing" : "Paused") at \(VideoModel.time(model.time))")
            .accessibilityHint("Plays or pauses")
            .accessibilityAddTraits(.isButton)
            .identified(model.take ? "clip.viewer" : "video.viewer")
            .overlay {
                if !model.take, let t = model.transformed, !model.playing { TransformOverlay(model: model, target: t) }
            }
            .overlay(alignment: .bottomTrailing) {
                // Not while a clip is being placed on the picture: its handles have the corners.
                if model.project.length > 0, model.take || model.transformed == nil {
                    Button { fullScreen = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.footnote.weight(.semibold))
                            .frame(width: Metrics.control, height: Metrics.control)
                    }
                    .buttonStyle(ControlButtonStyle(tone: .overPhoto))
                    .padding(6)
                    .accessibilityLabel("Full screen")
                    .identified(model.take ? "clip.fullscreen" : "video.fullscreen")
                }
            }
            .fullScreenCover(isPresented: $fullScreen) { FullScreenPlayer(model: model) }
    }
}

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
                    Text(library.scanning ? "Looking for clips…" : "No clips yet: develop a take, or bring in a video from Photos or Files.")
                        .font(.footnote).foregroundStyle(Color.fg2)
                }
                ForEach(library.footage) { clip in
                    let n = times(clip.key)
                    HStack(spacing: 12) {
                        ClipThumbnail(clip: clip).frame(width: 96)
                            .clipShape(RoundedRectangle(cornerRadius: Metrics.badgeRadius, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(clip.name).font(.subheadline).foregroundStyle(Color.fg).lineLimit(1)
                            Text(VideoModel.time(clip.duration)).font(.caption.monospacedDigit()).foregroundStyle(Color.fg2)
                            if n > 0 {
                                Text(n == 1 ? "In the storyline" : "In the storyline ×\(n)")
                                    .font(.caption).foregroundStyle(Color.pick)
                                    .identified("video.inStoryline")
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
                        .identified("video.add")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle(keys.isEmpty ? "Your clips" : "Your clips · \(keys.count) in the storyline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Color.fg) }
            }
            .task { await library.rescan() }
        }
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}


/// Under the tools while a clip, an overlay or a sound is chosen (the owner, 2026-12-17): a storyline clip's speed, and
/// the fades over which it comes in and goes out (its picture from and to black, its sound from and to silence; an
/// overlay's from and to nothing).
struct TimingRow: View {
    let model: VideoModel
    let timing: (speed: Double?, fadeIn: Double, fadeOut: Double)

    var body: some View {
        HStack(spacing: 8) {
            if let speed = timing.speed {
                Menu {
                    Picker("Speed", selection: Binding(get: { speed }, set: { model.setSpeed($0) })) {
                        ForEach(Project.speedChoices, id: \.self) { Text(Self.speed($0)).tag($0) }
                    }
                } label: {
                    Label(Self.speed(speed), systemImage: "gauge.with.dots.needle.67percent")
                        .labelStyle(.titleAndIcon).fixedSize().padding(.horizontal, 10)
                }
                .buttonStyle(ControlButtonStyle(pressed: speed != 1))
                .accessibilityLabel("Speed, \(Self.speed(speed))")
                .identified("timing.speed")
            }
            fade("In", value: timing.fadeIn, icon: "arrow.up.right") { model.setFades(in: $0) }
                .identified("timing.fadeIn")
            fade("Out", value: timing.fadeOut, icon: "arrow.down.right") { model.setFades(out: $0) }
                .identified("timing.fadeOut")
            Spacer(minLength: 0)
        }
    }

    private func fade(_ name: String, value: Double, icon: String, set: @escaping @MainActor @Sendable (Double) -> Void) -> some View {
        Menu {
            Picker("Fade \(name.lowercased())", selection: Binding(get: { value }, set: { set($0) })) {
                ForEach(Project.fadeChoices, id: \.self) { Text($0 == 0 ? "None" : Self.seconds($0)).tag($0) }
            }
        } label: {
            Label(value == 0 ? "Fade \(name.lowercased())" : "\(name) \(Self.seconds(value))", systemImage: icon)
                .labelStyle(.titleAndIcon).fixedSize().padding(.horizontal, 10)
        }
        .buttonStyle(ControlButtonStyle(pressed: value > 0))
        .accessibilityLabel("Fade \(name.lowercased()), " + (value == 0 ? "none" : Self.seconds(value)))
    }

    static func speed(_ s: Double) -> String { Project.speedLabel(s) }

    static func seconds(_ s: Double) -> String { "\(s.formatted(.number.precision(.fractionLength(0...2)))) s" }
}

/// Beside the level meter while a piece with a sound of its own is chosen (the owner, 2026-12-21: "make the level per
/// piece"; web timelines/[id]/+page.svelte's Level slider, S-27): its own level on top of its clip's, Off one step
/// past the least (muted); several chosen move together. Its name, for VoiceOver, says what its column can't: how many, and
/// the level of the clip itself (its page's) where it has one ("File −6 dB"). Heard while dragged; kept, one step of undo,
/// once let go. It was a row under the timing row, which pushed the timeline down as it came (S-76).
struct LevelColumn: View {
    let model: VideoModel
    let value: Double

    var body: some View {
        let n = model.levelSelections.count
        let file = model.fileLevel
        let label = (n > 1 ? "Level · \(n) pieces" : "Level") + (file.map { " · \($0)" } ?? "")
        ToneSlider(label: LocalizedStringKey(label), accessibilityName: "Level",
                   value: Binding(get: { value }, set: { model.dragLevel($0) }),
                   range: SoundLevel.off...SoundLevel.range.upperBound, step: SoundLevel.step, defaultValue: 0,
                   bipolar: true, format: SoundLevel.words,
                   upright: .init(caption: "Level", name: label, figure: SoundLevel.figure), onCommit: { model.keepLevel() })
            .padding(.bottom, 4)
            .accessibilityHint(n > 1 ? "The first chosen piece's level; the other \(n - 1) move by as much from their own"
                               : "This piece's own level, on top of its clip's\(file.map { " (\($0))" } ?? ""); Off mutes it")
    }
}
