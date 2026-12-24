// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Panoramas on your server (tonality-editor's web/src/lib/modules/push/Panoramas.svelte, "Panoramas here", and the
// sending of its Send.svelte; its docs/DEVICES.md, "Panoramas" and "Three ways"; Server's Panoramas.swift, whose
// words these are): the panoramas this phone holds that are not there yet, each sent whole, and those there, each
// with a line a way. The first way is this phone's own picture, made there from the same frames and decisions;
// once it is filed, the server's own merge, that merge with its lines kept straight (where the server offers it) and
// the same picture larger can each be asked for, said with the memory it takes before it is asked for, and each is
// another photo beside the first. A way made opens in the editor as any photo on the server does
// (ServerPhotos.swift).
//
// The platform's stand-in: where the web is given a folder from a computer, the phone lists its own Shots.

import Server
import Still
import SwiftUI

struct ServerPanoramas: View {
    /// A panorama of this phone to send as the screen opens, by its folder's name: the one the camera's screen was
    /// asked to merge on the server (`PhotoModeView`, "Merge on your server"). Sent once, if it is not there already;
    /// the others listed wait to be asked.
    var sendFirst: String? = nil
    /// A merge chosen: its key on the server, and its file name.
    let open: (String, String) -> Void

    /// A panorama on this phone: its folder (`pano-…`), its frames, and the files that go (its record, its frames,
    /// what its merge decided).
    struct Local: Identifiable {
        let folder: URL
        let frames: Int
        let names: [String]
        /// This phone merged it: the server then draws the same picture, and can draw it larger.
        let decided: Bool
        var id: String { folder.lastPathComponent }
    }

    /// How many of the server's are shown: each is asked for singly, for the ways on offer.
    private static let shown = 6

    @State private var there: [PanoramaPackage]?
    @State private var older = 0
    @State private var here: [Local] = []
    @State private var failure: String?
    /// The ways just asked for or stopped, `id/way`, until the server answers.
    @State private var asking: Set<String> = []
    /// The packages going, by name: how far, and the task that sends.
    @State private var sending: [String: PanoramaSendProgress] = [:]
    @State private var senders: [String: Task<Void, Never>] = [:]
    /// Counted up when something was asked or sent: the server is read again.
    @State private var changes = 0
    /// `sendFirst` has been looked for.
    @State private var sentFirst = false

    private let client = ServerClient()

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
                    Text("A panorama is sent whole: its frames, and what this phone’s merge decided. Your server merges it first into the picture this phone makes of it.")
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
            // What has arrived stays on the server: sending again carries on from there.
            for task in senders.values { task.cancel() }
        }
    }

    // MARK: A panorama on this phone

    @ViewBuilder private func localRow(_ l: Local) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l.id)
            Text("\(l.frames) \(l.frames == 1 ? "frame" : "frames")" + (l.decided ? "" : " · not merged on this phone yet: your server merges it by the same method, and has no larger picture to offer of it"))
                .font(.footnote).foregroundStyle(Color.fg2)
            if let going = sending[l.id] {
                ProgressView(value: going.share) {
                    Text("Sending · \(Int((going.share * 100).rounded(.down))) %").font(.footnote.monospacedDigit())
                }
                .tint(Color.pick)
                Button("Pause") { senders[l.id]?.cancel() }
                    .buttonStyle(ControlButtonStyle(tone: .panel, chip: true))
                    .accessibilityLabel("Pause sending \(l.id)")
                    .accessibilityIdentifier("panorama.\(l.id).pause")
            } else {
                Button("Send to your server") { send(l) }
                    .buttonStyle(ControlButtonStyle(tone: .primary, chip: true))
                    .accessibilityLabel("Send \(l.id) to your server")
                    .accessibilityIdentifier("panorama.\(l.id).send")
            }
        }
        .padding(.vertical, 4)
    }

    private func send(_ l: Local) {
        guard senders[l.id] == nil, let (server, token) = YourServer.shared.credentials else { return }
        failure = nil
        sending[l.id] = PanoramaSendProgress(file: "", sent: 0, total: 0)
        senders[l.id] = Task {
            do {
                _ = try await client.sendPanorama(folder: l.folder, names: l.names, server: server, token: token) { sending[l.id] = $0 }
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

    /// Reads the server's panoramas, and again every moment while a merge is under way.
    private func follow() async {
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
            here = Self.local(without: Set(all.filter { $0.state != .receiving }.map(\.id)))
            // The one the camera asked for goes at once; already there, its ways are listed above.
            if !sentFirst {
                sentFirst = true
                if let asked = here.first(where: { $0.id == sendFirst }) { send(asked) }
            }
        } catch {
            failure = "\(error)"
            if there == nil { there = [] }
            here = Self.local(without: [])
        }
    }

    /// The panoramas in this phone's Shots (on the drive too, where one is there), newest first, but for `there`.
    private static func local(without there: Set<String>) -> [Local] {
        Storage.shared.folders("Shots")
            .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.lastPathComponent.hasPrefix("pano-") && !there.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .compactMap { folder in
                guard let panorama = try? Panorama.read(folder), panorama.frames.count > 1 else { return nil }
                let names = panorama.files(in: folder)
                return Local(folder: folder, frames: panorama.frames.count, names: names, decided: names.contains(Panorama.decidedName))
            }
    }
}
