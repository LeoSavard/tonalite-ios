// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// A timeline exported on your server (docs/TIMELINES-ON-SERVER.md, "Export on your server", steps 2 and 4; the owner,
// 2026-12-16). No web counterpart: the web exports the server's own timelines.
//
// Each clip of the timeline is found on the server first:
// - a take's film by its take: the server's film of the same take at the same size (`GET …/clips?day&take`), the
//   phone's own develop never being sent (the server develops its own from the mosaic, Takes' Send having sent it);
// - a video from Photos or Files by its content, the key the server's video library gives it (`ClipKey`);
// - your server's clip opened here by its key.
// What isn't there says why and what to do: send the take, develop it there, or send a video brought in from Photos
// or Files (ImportedFootage.swift). With every clip there, the timeline goes in the server's terms
// (`ServerTimeline`), each clip with its own edit, and the film comes back into the timeline's Exports (ServerJobs).
//
// A timeline saved on the server as it is here (TimelineSync's link, nothing waiting to be sent) is exported there by
// its id instead (tonality-editor docs/VIDEO.md, "Develop before export"): the server names the takes it has but
// hasn't developed (`pending`), develops them itself in the same job, then exports; such a clip doesn't hold the
// export back. Only while no clip of the phone's has an edit made here (a grade, a level, a steadying), which the
// export by id wouldn't have: the server exports each clip with its own edit, and the phone's edits of its own clips
// aren't on the server yet (docs/TIMELINES-ON-SERVER.md, step 6). Otherwise the timeline goes whole, as before.

import Cut
import Foundation
import Server
import SwiftUI

@MainActor
@Observable
final class TimelineOnServer {
    /// A clip of the timeline, as the server has it or not.
    struct Clip: Identifiable, Equatable {
        /// The phone's key.
        let key: String
        let name: String
        var serverKey: String?
        var problem: Problem?
        /// Its take is on the server, not developed there yet: the export by id develops it first.
        var pending = false
        var id: String { key }

        @MainActor var sentence: String {
            if pending { return "Your server develops its take first, then exports." }
            return problem?.sentence ?? "On your server."
        }
    }

    enum Problem: Equatable {
        /// Its take isn't on the server yet: Takes' Send.
        case takeNotSent(take: String)
        /// Its take is there, but not developed there at this size.
        case notDeveloped(take: String, size: DevelopSizeOnServer)
        /// A video from Photos or Files the server hasn't got: sent from here (ImportedFootage), by its phone's key.
        case video(key: String)
        /// The file isn't on this iPhone (removed, or a timeline from elsewhere).
        case notHere
        case failed(String)

        @MainActor var sentence: String {
            switch self {
            case .takeNotSent: "Its take isn’t on your server yet: send it from Takes."
            case .notDeveloped(_, let size): "Your server has its take but hasn’t developed it at \(size.rawValue) size yet."
            case .video(let key):
                ImportedFootage.shared.onServer(key)
                    ? "Sent, but your server hasn’t read it in yet: Look again in a moment."
                    : ImportedFootage.shared.line(for: key)
            case .notHere: "Its file isn’t on this iPhone."
            case .failed(let why): why
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case checking
        case checked
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var clips: [Clip] = []
    /// The server's id of the timeline when it is exported by that id (`savedOnServer`), else nil: sent whole.
    private(set) var savedID: String?
    /// The phone's clips' own edits, by the saved timeline's keys, sent with an export by its id.
    private var savedEdits: [String: ServerClipEdit] = [:]
    private let client = ServerClient()
    private let library = VideoLibrary.shared

    /// Every clip is on the server, or developed there as the export by id begins.
    var ready: Bool { phase == .checked && !clips.isEmpty && clips.allSatisfy { $0.serverKey != nil || $0.pending } }

    /// Each clip of `project` (its items and sounds apart, each once) looked for on the server.
    func check(_ project: Project) async {
        guard let (server, token) = YourServer.shared.credentials else {
            phase = .failed("Pair a server first (Settings → Your server).")
            return
        }
        phase = .checking
        var seen = Set<String>()
        let keys = (project.items.filter { $0.kind == .video }.map(\.key) + project.sounds.map(\.key)).filter { seen.insert($0).inserted }
        clips = keys.map { Clip(key: $0, name: library.clip($0)?.name ?? ($0 as NSString).lastPathComponent) }
        // A take's films listed once per take.
        var takeFilms: [String: [ClipOnServer]] = [:]
        for i in clips.indices {
            let key = clips[i].key
            if ServerClips.isServer(key) {
                clips[i].serverKey = ServerClips.serverKey(key)
                continue
            }
            guard let file = library.clip(key)?.url ?? library.clips[key] else {
                clips[i].problem = .notHere
                continue
            }
            if let take = Self.take(of: file) {
                let takes = TakesModel.shared
                guard takes.onServer(take) else {
                    clips[i].problem = .takeNotSent(take: take.id)
                    continue
                }
                do {
                    if takeFilms[take.id] == nil {
                        takeFilms[take.id] = try await client.takeClips(server: server, token: token, day: take.footage.day, take: take.footage.take).clips
                    }
                    if let found = Self.serverFilm(for: file.lastPathComponent, in: takeFilms[take.id] ?? []) {
                        clips[i].serverKey = found
                    } else {
                        clips[i].problem = .notDeveloped(take: take.id, size: file.lastPathComponent.contains("-half") ? .half : .full)
                    }
                } catch {
                    clips[i].problem = .failed(ServerError.librarySentence(error))
                }
            } else {
                // A video brought in: the server's video library knows it by its content, or not at all.
                do {
                    let k = try await Task.detached(priority: .userInitiated) { try ClipKey.of(file: file) }.value
                    _ = try await client.clip(server: server, token: token, key: k)
                    clips[i].serverKey = k
                } catch ServerError.refused(404, _) {
                    clips[i].problem = .video(key: key)
                } catch {
                    clips[i].problem = .failed(ServerError.librarySentence(error))
                }
            }
        }
        await savedOnServer(project, server: server, token: token)
        phase = .checked
    }

    /// Whether `project` goes by the id it is saved under on the server: linked and nothing waiting to be sent, and
    /// every clip on the server or `pending` there (its take filed, developed as the export begins). The pending clips
    /// then say so instead of holding the export back. The phone's own clips' edits go with it, by the keys the saved
    /// timeline names (the server's answer, 2026-12-16: each replaces the server's edit for that key).
    private func savedOnServer(_ project: Project, server: URL, token: String) async {
        savedID = nil
        savedEdits = [:]
        guard let link = TimelineSync.shared.links[project.id], !link.dirty,
              let read = try? await client.timeline(server: server, token: token, id: link.serverID) else { return }
        let pending = Set(read.pending), missing = Set(read.missing)
        // The keys the saved timeline names, by the phone's.
        let named = clips.map { c in link.keys[c.key] ?? (ServerClips.isServer(c.key) ? ServerClips.serverKey(c.key) : nil) }
        guard named.allSatisfy({ $0 != nil && !missing.contains($0!) }) else { return }
        savedID = link.serverID
        for (i, c) in clips.enumerated() where !ServerClips.isServer(c.key) {
            let edit = library.edit(c.key)
            if !edit.isEmpty, let k = named[i] { savedEdits[k] = ServerClipEdit(edit) }
        }
        for (i, k) in named.enumerated() where clips[i].serverKey == nil && pending.contains(k!) {
            clips[i].pending = true
            clips[i].problem = nil
        }
    }

    /// The take a film of the phone's belongs to: the take whose folder holds it.
    static func take(of file: URL) -> TakesModel.Take? {
        let folder = file.deletingLastPathComponent().standardizedFileURL
        return TakesModel.shared.takes.first { $0.folder.standardizedFileURL == folder }
    }

    /// The server's film of a take standing for the phone's `local` film: the same file where the take sent it (a
    /// film recorded developed, `opengate.mov`) or the phone brought the server's back (`developed-server.mov`), else
    /// the server's own develop at the same size (`developed` or `developed-half`, whatever its codec's extension).
    nonisolated static func serverFilm(for local: String, in films: [ClipOnServer]) -> String? {
        let exact = TakesModel.serverFile(local)
        if let f = films.first(where: { $0.file == exact }) { return f.key }
        let stem = (exact as NSString).deletingPathExtension
        guard stem == "developed" || stem == "developed-half" else { return nil }
        return films.first { (($0.file ?? "") as NSString).deletingPathExtension == stem }?.key
    }

    /// The takes to develop on the server for the clips that need it, each once.
    var toDevelop: [(take: TakesModel.Take, size: DevelopSizeOnServer)] {
        var seen = Set<String>()
        return clips.compactMap { c in
            guard case .notDeveloped(let id, let size)? = c.problem, seen.insert(id + size.rawValue).inserted,
                  let take = TakesModel.shared.takes.first(where: { $0.id == id }) else { return nil }
            return (take, size)
        }
    }

    /// Develops on the server what the export needs; the check runs again when they are back. Nil, or why not.
    func developMissing() async -> String? {
        for (take, size) in toDevelop {
            if let why = await ServerJobs.shared.develop(take: take, size: size) { return why }
        }
        return nil
    }

    /// The timeline exported on the server, each clip with its own edit: by its id where it is saved there as it is
    /// here, else sent whole. Nil, or why it couldn't start.
    func export(_ project: Project, into folder: URL) async -> String? {
        guard ready else { return "Not every clip of the timeline is on your server yet." }
        // A server whose export doesn't place pictures or compose overlays yet (the owner, 2026-12-16: the phone first;
        // its capabilities' `video.transform` and `video.overlays` say when it does).
        if project.items.contains(where: { $0.transform != nil }) && !YourServer.shared.placesPictures {
            return "Your server can’t place clips in the frame yet: export this timeline on this iPhone."
        }
        if !project.overlays.isEmpty && !YourServer.shared.composesOverlays {
            return "Your server can’t lay videos and pictures over the storyline yet: export this timeline on this iPhone."
        }
        if (project.items.contains { $0.speed != 1 } || project.sounds.contains { $0.speed != 1 }) && !YourServer.shared.playsSpeeds {
            return "Your server can’t play a clip at another speed yet: export this timeline on this iPhone."
        }
        let faded = project.items.contains { $0.fadeIn > 0 || $0.fadeOut > 0 } || project.sounds.contains { $0.fadeIn > 0 || $0.fadeOut > 0 }
            || project.overlays.contains { $0.fadeIn > 0 || $0.fadeOut > 0 }
        if faded && !YourServer.shared.drawsFades {
            return "Your server can’t fade clips yet: export this timeline on this iPhone."
        }
        if project.items.contains(where: { $0.kind != .video }) && !YourServer.shared.storylinePictures {
            return "Your server can’t show a picture in the storyline yet: export this timeline on this iPhone."
        }
        if project.overlays.contains(where: { $0.speed != 1 || $0.soundApart }) && !YourServer.shared.laneSpeeds {
            return "Your server can’t play a lane’s clip at another speed, or apart from its sound, yet: export this timeline on this iPhone."
        }
        // It draws a lane's clip with its clip's grade until it knows a lane's own (`laneGrades`).
        if project.overlays.contains(where: { $0.grade != nil && !Grade.same($0.grade, library.edit($0.key).grade) }) && !YourServer.shared.laneGrades {
            return "Your server can’t grade a lane’s clip apart from the library’s yet: export this timeline on this iPhone."
        }
        if project.overlays.contains(where: { $0.lane < 0 }) && !YourServer.shared.lanesBelow {
            return "Your server can’t lay clips under the storyline yet: export this timeline on this iPhone."
        }
        if project.overlays.contains(where: { $0.kind == .title }) && !YourServer.shared.drawsTitles {
            return "Your server can’t draw titles yet: export this timeline on this iPhone."
        }
        if let savedID {
            guard let link = TimelineSync.shared.links[project.id], link.serverID == savedID, !link.dirty else {
                return "The timeline changed since its clips were looked for: Look again."
            }
            return await ServerJobs.shared.exportSavedTimeline(project: project, serverID: savedID, edits: savedEdits, into: folder)
        }
        let keys = Dictionary(uniqueKeysWithValues: clips.compactMap { c in c.serverKey.map { (c.key, $0) } })
        var edits: [String: ServerClipEdit] = [:]
        for c in clips {
            guard let k = c.serverKey else { continue }
            // A clip the timeline uses twice has one edit: the clip's own, as on the phone.
            edits[k] = ServerClipEdit(library.edit(c.key))
        }
        do {
            let body = try ServerTimeline.project(project, keys: keys)
            return await ServerJobs.shared.exportTimeline(project: project, body: body, edits: edits, into: folder)
        } catch {
            return "\(error)"
        }
    }
}

/// Export on your server: the timeline's clips looked for there, what is missing and why, the takes to develop there,
/// and the export once every clip is there.
struct ServerExportSheet: View {
    let model: VideoModel
    @State private var onServer = TimelineOnServer()
    @State private var problem: String?
    @State private var developing = false
    /// The day of the first video to send (`toSend`).
    @State private var day: String?
    @Environment(\.dismiss) private var dismiss

    /// The first of the timeline's videos your server hasn't got and this sheet offers to send.
    private var toSend: String? {
        guard onServer.phase == .checked else { return nil }
        for c in onServer.clips { if case .video(let key)? = c.problem, !ImportedFootage.shared.onServer(key) { return key } }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    switch onServer.phase {
                    case .idle, .checking:
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Looking for the timeline’s clips on your server…").foregroundStyle(Color.fg2)
                        }
                    case .failed(let why):
                        Text(why).foregroundStyle(Color.warning)
                    case .checked:
                        ForEach(onServer.clips) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(c.name, systemImage: c.pending ? "clock" : c.serverKey == nil ? "exclamationmark.circle" : "checkmark.circle")
                                        .foregroundStyle(c.serverKey == nil && !c.pending ? Color.warning : Color.fg)
                                    Text(c.sentence)
                                        .font(.caption).foregroundStyle(Color.fg2)
                                }
                                .accessibilityElement(children: .combine)
                                .identified("serverExport.clip")
                                if case .video(let key)? = c.problem, !ImportedFootage.shared.onServer(key) {
                                    let busy = ImportedFootage.shared.standing(key) != .phone
                                    Button(busy ? "Being sent…" : "Send it to your server") {
                                        Task {
                                            await ImportedFootage.shared.send([key], asked: true)
                                            await onServer.check(model.project)
                                        }
                                    }
                                    .disabled(busy || ImportedFootage.shared.sending)
                                    .font(.caption.weight(.semibold))
                                    .chip()
                                    .identified("serverExport.sendVideo")
                                }
                            }
                        }
                        // Where a video still to send would go, by its own day.
                        if toSend != nil, let day { WhereFilesGoView(kinds: [WhereFilesGo.imports], day: day) }
                    }
                } footer: {
                    Hint("Your server exports from its own full-size copies; the film comes back into Exports.",
                         more: "A take’s film is the server’s develop of it, from the take’s mosaic." + (onServer.savedID != nil ? " It exports the timeline as saved there." : ""))
                }
                if let problem {
                    Text(problem).foregroundStyle(Color.warning)
                }
                if onServer.phase == .checked {
                    Section {
                        if !onServer.toDevelop.isEmpty {
                            Button(developing ? "Developing on your server…" : "Develop \(onServer.toDevelop.count) \(onServer.toDevelop.count == 1 ? "take" : "takes") on your server") {
                                developing = true
                                Task {
                                    problem = await onServer.developMissing()
                                    if problem != nil { developing = false }
                                }
                            }
                            .disabled(developing)
                            .chip()
                            .identified("serverExport.develop")
                        }
                        Button("Look again") { Task { await onServer.check(model.project) } }
                            .chip()
                            .identified("serverExport.check")
                        Button("Export on your server") {
                            Task {
                                let exports = Storage.shared.folder("Exports")
                                if let why = await onServer.export(model.project, into: exports) {
                                    problem = why
                                } else {
                                    dismiss()
                                }
                            }
                        }
                        .disabled(!onServer.ready)
                        .chip(.primary)
                        .identified("serverExport.start")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.ground)
            .navigationTitle("Export on your server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.tint(Color.fg) } }
            .task { await onServer.check(model.project) }
            .task(id: toSend) {
                day = if let toSend { await ImportedFootage.day(key: toSend) } else { nil }
                if let day { await YourServer.shared.readWhereFilesGo(day) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
