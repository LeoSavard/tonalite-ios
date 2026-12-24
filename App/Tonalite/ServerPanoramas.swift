// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Panoramas on your server (tonality-editor's web/src/lib/modules/push/Panoramas.svelte, "Panoramas here", and the
// sending of its Send.svelte; its docs/DEVICES.md, "Panoramas" and "Three ways"; Server's Panoramas.swift, whose
// words these are): the panoramas this phone holds that are not there yet or not merged here, and those there, each
// with a line a way. One not merged here can be (the owner, 2026-12-24: "The panorama page shows only "send to
// server", it should also show "merge locally" if it has not been done yet"); one merged here goes as its picture with
// what its merge decided, "instead of the original files", so one not merged is merged first. Its frames can go after,
// never a burst's kept frames, "only for panoramas that would get a different result on the computer than the phone":
// those this phone drew smaller than their frames allow. A server before its S-59 is sent every file. The first way is
// this phone's own picture, sent or made there from the same frames and decisions; once it is filed, and the frames
// are there, the server's own merge, that merge on a cylinder (where the server offers it) and the same picture
// larger can each be asked for, said with the memory it takes before it is asked for, and each is another photo
// beside the first. A way made opens in the editor as any photo on the server does (ServerPhotos.swift).
//
// The platform's stand-in: where the web is given a folder from a computer, the phone lists its own Shots.

import Server
import Still
import Stitch
import SwiftUI

struct ServerPanoramas: View {
    /// A merge chosen: its key on the server, and its file name.
    let open: (String, String) -> Void
    /// A merge made here, to open: its DNG.
    let openFile: (URL) -> Void

    /// A panorama on this phone: its folder (`pano-…`) and its frames, whether this phone merged it, and the files
    /// that go to the server of it: its merge, nil until there is one; or every file, to a server that takes no merge.
    struct Local: Identifiable, Sendable {
        /// Files of the folder, and their size.
        struct Files: Sendable {
            let names: [String]
            let bytes: Int64
        }

        let folder: URL
        let frames: Int
        let merged: Bool
        let sent: Files?
        /// Its frames, and how many times larger the server would draw it from them, where this phone drew it smaller
        /// than they allow.
        let larger: (frames: Files, times: Double)?
        var id: String { folder.lastPathComponent }
    }

    /// How many of the server's are shown: each is asked for singly, for the ways on offer.
    private static let shown = 6

    @State private var there: [PanoramaPackage]?
    @State private var older = 0
    /// This phone's panoramas, newest first; and the packages whole on the server, by name.
    @State private var held: [Local] = []
    @State private var whole: Set<String> = []
    @State private var failure: String?
    /// The ways just asked for or stopped, `id/way`, until the server answers.
    @State private var asking: Set<String> = []
    /// The packages going, by name: how far, and the task that sends.
    @State private var sending: [String: PanoramaSendProgress] = [:]
    @State private var senders: [String: Task<Void, Never>] = [:]
    /// Counted up when something was asked or sent: the server is read again.
    @State private var changes = 0
    /// The panorama being merged here, or just merged, on the working screen over this one; and its merge.
    @State private var merging: Local?
    @State private var shotMerge = ShotMerge()

    private let client = ServerClient()

    /// Those listed under On this phone: not on the server, or not merged here.
    private var here: [Local] { held.filter { !whole.contains($0.id) || !$0.merged } }

    var body: some View {
        List {
            if let failure {
                Section { Text(failure).foregroundStyle(Color.warning).accessibilityIdentifier("panoramas.failure") }
            }
            if !here.isEmpty {
                Section {
                    ForEach(here) { localRow($0) }
                } header: {
                    Text("On this phone")
                } footer: {
                    Text(YourServer.shared.takesFinishedPanoramas
                         ? "A panorama goes to your server as the picture this phone merged, with what the merge decided. Its frames stay on this phone."
                         : "A panorama is sent whole: its frames, and what this phone’s merge decided. Your server merges it first into the picture this phone makes of it.")
                }
            }
            if let there {
                if there.isEmpty && here.isEmpty && failure == nil {
                    Section { Text("No panoramas yet. Take one with the camera, and send it from here.").foregroundStyle(Color.fg2) }
                }
                ForEach(there) { p in
                    Section {
                        if p.state == .receiving {
                            Text("Arriving: \(p.missing.count) of its files still to come.").font(.footnote).foregroundStyle(Color.fg2)
                        }
                        ForEach(p.shownWays) { wayRow($0, of: p) }
                        if !p.unsent.isEmpty, YourServer.shared.mergesPanoramas, let l = held.first(where: { $0.id == p.id }),
                           let larger = l.larger { framesRow(l, larger.frames, times: larger.times) }
                    } header: {
                        // The package's identifier is on its header alone, so that each row's button keeps its own.
                        Text(p.id).accessibilityIdentifier("panorama.\(p.id)")
                    } footer: {
                        Text(p.frames > 0 ? "\(p.frames) \(p.frames == 1 ? "frame" : "frames") · \(p.day)" : "\(p.files.count) files · \(p.day)")
                    }
                }
                if older > 0 {
                    Section { Text("\(older) older \(older == 1 ? "panorama is" : "panoramas are") kept on your server too.").font(.footnote).foregroundStyle(Color.fg2) }
                }
            } else if failure == nil {
                Section { ProgressView().accessibilityLabel("Asking your server") }
            }
        }
        .navigationTitle("Panoramas")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: changes) { await follow() }
        .onDisappear {
            // What has arrived stays on the server: sending again carries on from there. Not under the merge's screen.
            if merging == nil { for task in senders.values { task.cancel() } }
        }
        // The screen going dark would stop what is being sent.
        .keepsScreenOn("sending a panorama", while: !senders.isEmpty)
        .fullScreenCover(item: $merging) { _ in
            WorkingScreen(title: ShotMerge.title(.panorama), step: shotMerge.step, fraction: shotMerge.share,
                          failed: shotMerge.step == nil ? shotMerge.problem : nil,
                          note: "The screen stays on until this ends; keep Tonalité open.") {
                if let made = shotMerge.made {
                    WorkingButton("Open the merged photo") {
                        merging = nil
                        openFile(made)
                    }
                    .accessibilityIdentifier("working.edit")
                }
                WorkingButton("Back to the panoramas") { merging = nil }
                    .accessibilityIdentifier("working.back")
            }
        }
    }

    // MARK: A panorama on this phone

    @ViewBuilder private func localRow(_ l: Local) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l.id)
            Text(PanoramaWords.here(frames: l.frames, merged: l.merged, there: whole.contains(l.id),
                                    finished: YourServer.shared.takesFinishedPanoramas))
                .font(.footnote).foregroundStyle(Color.fg2)
            if let going = sending[l.id] {
                sendingRow(l.id, going)
            } else {
                // Side by side where they fit, one under the other in large type.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { localButtons(l) }
                    VStack(alignment: .leading, spacing: 8) { localButtons(l) }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func localButtons(_ l: Local) -> some View {
        if !l.merged {
            Button("Merge on this phone") { merge(l) }
                .buttonStyle(ControlButtonStyle(tone: .primary, chip: true))
                .accessibilityLabel("Merge \(l.id) on this phone")
                .accessibilityIdentifier("panorama.\(l.id).merge")
        }
        if !whole.contains(l.id) {
            if let sent = l.sent {
                Button(PanoramaWords.send(sent.bytes)) { send(l, sent) }
                    .buttonStyle(ControlButtonStyle(tone: l.merged ? .primary : .panel, chip: true))
                    .accessibilityLabel("Send \(l.id) to your server, \(PanoramaWords.bytes(sent.bytes))")
                    .accessibilityIdentifier("panorama.\(l.id).send")
            } else {
                Button("Merge and send") { merge(l, thenSend: true) }
                    .buttonStyle(ControlButtonStyle(tone: .panel, chip: true))
                    .accessibilityLabel("Merge \(l.id) on this phone, then send it to your server")
                    .accessibilityIdentifier("panorama.\(l.id).mergeAndSend")
            }
        }
    }

    /// How far a package's files have gone, with a way to stop.
    @ViewBuilder private func sendingRow(_ id: String, _ going: PanoramaSendProgress) -> some View {
        ProgressView(value: going.share) {
            Text("Sending · \(Int((going.share * 100).rounded(.down))) %").font(.footnote.monospacedDigit())
        }
        .tint(Color.pick)
        Button("Pause") { senders[id]?.cancel() }
            .buttonStyle(ControlButtonStyle(tone: .panel, chip: true))
            .accessibilityLabel("Pause sending \(id)")
            .accessibilityIdentifier("panorama.\(id).pause")
    }

    /// Merges it here, on the working screen over this one, as the camera's screen does (ShotMerge.swift). To be sent
    /// too, that screen goes once it is merged, for the page to show it going; a merge that failed stays on it.
    private func merge(_ l: Local, thenSend: Bool = false) {
        guard shotMerge.step == nil else { return }
        shotMerge.start(folder: l.folder, kind: .panorama) { _ in
            changes += 1
            guard thenSend else { return }
            let folder = l.folder
            if let now = await Task.detached(operation: { Self.local(folder, finished: true) }).value, let sent = now.sent { send(now, sent) }
            merging = nil
        }
        merging = l
    }

    /// Of a panorama the server has finished, which this phone drew smaller than its frames allow: those frames.
    @ViewBuilder private func framesRow(_ l: Local, _ frames: Local.Files, times: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PanoramaWords.whyFrames(times)).font(.footnote).foregroundStyle(Color.fg2)
            if let going = sending[l.id] {
                sendingRow(l.id, going)
            } else {
                Button(PanoramaWords.sendFrames(frames.bytes)) { send(l, frames) }
                    .buttonStyle(ControlButtonStyle(tone: .panel, chip: true))
                    .accessibilityLabel("Send the frames of \(l.id) to your server, \(PanoramaWords.bytes(frames.bytes))")
                    .accessibilityIdentifier("panorama.\(l.id).frames")
            }
        }
        .padding(.vertical, 4)
    }

    private func send(_ l: Local, _ files: Local.Files) {
        guard senders[l.id] == nil, let (server, token) = YourServer.shared.credentials else { return }
        failure = nil
        sending[l.id] = PanoramaSendProgress(file: "", sent: 0, total: 0)
        senders[l.id] = Task {
            do {
                _ = try await client.sendPanorama(folder: l.folder, names: files.names, server: server, token: token) { sending[l.id] = $0 }
            } catch {
                // Paused (the task cancelled, however the request under way says it): what arrived stays there.
                if !Task.isCancelled { failure = "\(l.id): \(error)" }
            }
            sending[l.id] = nil
            senders[l.id] = nil
            changes += 1
        }
    }

    // MARK: A way of a panorama on the server

    @ViewBuilder private func wayRow(_ w: PanoramaWayStanding, of p: PanoramaPackage) -> some View {
        let busy = asking.contains("\(p.id)/\(w.way.rawValue)")
        let about = PanoramaWords.about(w, memoryFree: p.memoryFree)
        VStack(alignment: .leading, spacing: 6) {
            Text(w.way.title)
            if !about.isEmpty { Text(about).font(.footnote).foregroundStyle(Color.fg2) }
            if w.state == .failed, let error = w.error {
                Text(error).font(.footnote).foregroundStyle(Color.danger)
            }
            if w.fits == false, w.state != .merged, !w.underWay {
                Text(PanoramaWords.mayNotFit).font(.footnote).foregroundStyle(Color.warning)
            }
            if w.underWay {
                HStack {
                    Text(PanoramaWords.standing(w)).font(.footnote.monospacedDigit()).foregroundStyle(Color.fg2)
                    Spacer()
                    Button("Stop") { ask(p, w.way, stop: true) }
                        .buttonStyle(ControlButtonStyle(tone: .panel, chip: true))
                        .disabled(busy)
                        .accessibilityLabel("Stop: \(w.way.title), \(p.id)")
                        .accessibilityIdentifier("panorama.\(p.id).\(w.way.rawValue).stop")
                }
            } else if w.state == .merged {
                if let filed = w.result, let key = filed.key {
                    Button("Open") { open(key, (filed.path as NSString).lastPathComponent) }
                        .buttonStyle(ControlButtonStyle(tone: .panel, chip: true))
                        .accessibilityLabel("Open: \(w.way.title), \(p.id)")
                        .accessibilityIdentifier("panorama.\(p.id).\(w.way.rawValue).open")
                } else {
                    Text("Filed on your server\(w.result.map { " at \($0.path)" } ?? "")").font(.footnote).foregroundStyle(Color.fg2)
                }
            } else {
                Button(PanoramaWords.ask(w)) { ask(p, w.way, stop: false) }
                    .buttonStyle(ControlButtonStyle(tone: w.way == .phone ? .primary : .panel, chip: true))
                    .disabled(busy)
                    .accessibilityLabel("\(PanoramaWords.ask(w)): \(w.way.title), \(p.id)")
                    .accessibilityIdentifier("panorama.\(p.id).\(w.way.rawValue).ask")
            }
        }
        .padding(.vertical, 4)
    }

    /// Asks the server for a way of `p`, or to give its merge up.
    private func ask(_ p: PanoramaPackage, _ way: PanoramaWay, stop: Bool) {
        guard let (server, token) = YourServer.shared.credentials else { return }
        let key = "\(p.id)/\(way.rawValue)"
        asking.insert(key)
        failure = nil
        Task {
            do {
                let now: PanoramaPackage
                if stop {
                    now = try await client.stopPanoramaMerge(server: server, token: token, id: p.id, way: way)
                } else {
                    now = try await client.mergePanorama(server: server, token: token, id: p.id, way: way)
                }
                if let i = there?.firstIndex(where: { $0.id == now.id }) { there?[i] = now }
            } catch {
                failure = "\(error)"
            }
            asking.remove(key)
            changes += 1
        }
    }

    // MARK: Reading

    /// Reads this phone's panoramas, then the server's, and those again every moment while a merge is under way there.
    private func follow() async {
        held = await Self.held(finished: YourServer.shared.takesFinishedPanoramas)
        while !Task.isCancelled {
            await read()
            guard let there, there.contains(where: \.underWay) else { return }
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    private func read() async {
        guard let (server, token) = YourServer.shared.credentials else {
            failure = "Pair your server first, in Settings."
            return
        }
        do {
            let all = try await client.panoramas(server: server, token: token)
            older = max(0, all.count - Self.shown)
            // Each shown is asked for singly: its answer says which ways are on offer and what each needs.
            var now: [PanoramaPackage] = []
            for p in all.prefix(Self.shown) {
                now.append((try? await client.panorama(server: server, token: token, id: p.id)) ?? p)
            }
            there = now
            // What is whole there needs no sending; one still arriving can be carried on from here.
            whole = Set(all.filter { $0.state != .receiving }.map(\.id))
        } catch {
            failure = "\(error)"
            if there == nil { there = [] }
        }
    }

    /// The panoramas in this phone's Shots (on the drive too, where one is there), newest first. Read off the screen's
    /// own thread: a folder's record, and what its merge decided.
    nonisolated private static func held(finished: Bool) async -> [Local] {
        await Task.detached(priority: .userInitiated) {
            Storage.shared.folders("Shots")
                .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
                .filter { $0.lastPathComponent.hasPrefix("pano-") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .compactMap { local($0, finished: finished) }
        }.value
    }

    /// The panorama in `folder`, if it holds one of two frames or more; `finished` where the server takes this phone's
    /// own merge, else every file goes.
    nonisolated private static func local(_ folder: URL, finished: Bool) -> Local? {
        guard let panorama = try? Panorama.read(folder), panorama.frames.count > 1 else { return nil }
        func files(_ names: [String]) -> Local.Files {
            let sizes = names.map { name in
                (try? folder.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
            return Local.Files(names: names, bytes: Int64(sizes.reduce(0, +)))
        }
        let picture = Panorama.finished(in: folder)
        let times = picture == nil || !finished ? nil : Merge.Decided.read(folder)?.larger
        return Local(folder: folder, frames: panorama.frames.count, merged: picture != nil,
                     sent: finished ? picture.map(files) : files(panorama.files(in: folder)),
                     larger: times.map { (frames: files(panorama.frames(in: folder)), times: $0) })
    }
}
