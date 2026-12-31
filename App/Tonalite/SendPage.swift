// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Home → Send to server (the owner, 2026-12-30: "add the "send to server" option that the mobile version of the server's
// deployment has. It can read the files on a connected SD card and upon connecting to a new server it pulls that server's
// storage layout information"): Tonalité's Send footage page (tonality-editor, web/src/lib/modules/push/Send.svelte). A card
// or a folder is chosen in Files, the server says what each file is, where it goes and what it has already, and nothing goes
// until Send. Its panoramas' list and its Terminal tool are not here: the first has its own page (ServerPanoramas.swift), the
// second is a computer's. The send itself is FolderSender.swift's, and goes on when this page is left.

import Server
import SwiftUI
import UniformTypeIdentifiers

struct SendPage: View {
    @State private var sender = FolderSender.shared
    @State private var server = YourServer.shared
    @State private var pairing = false
    @State private var browsing = false
    /// The places unfolded, by their label.
    @State private var open: Set<String> = []
    @State private var layoutOpen = false
    @Environment(\.scenePhase) private var scene

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if server.pairing == nil {
                    notPaired
                } else if server.takesPhotos {
                    switch sender.phase {
                    case .idle: choose
                    case .reading: waiting("Reading \(sender.name)")
                    case .planning: waiting("Asking your server what it has")
                    default: planned
                    }
                } else {
                    notReady
                }
            }
            .padding(16)
        }
        .background(Color.ground)
        .navigationTitle("Send to server")
        .navigationBarTitleDisplayMode(.inline)
        .keepsScreenOn("sending a folder", while: sender.phase == .sending)
        .sheet(isPresented: $pairing) { PairSheet(link: nil) }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { sender.choose(url) }
        }
        .task(id: server.pairing?.deviceId) {
            await server.refreshIfStale()
            await server.readWhereFilesGo()
        }
        // A card plugged in while the app was away, or since the page opened.
        .task(id: scene) {
            while !Task.isCancelled, scene == .active {
                if sender.phase == .idle { await sender.lookForKnown() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: The server

    private var notPaired: some View {
        card {
            Text("Send a camera’s card or a folder to your own Tonalité server.").foregroundStyle(Color.fg)
            Text("No server is paired. Nothing is sent until you pair one.").font(.footnote)
            WideButton("Pair with a server", systemImage: "externaldrive.badge.plus") { pairing = true }
                .identified("send.pair")
        }
    }

    /// Paired, and it can't take a folder now: why, and what to do.
    @ViewBuilder private var notReady: some View {
        card {
            switch server.state {
            case .checking, .notPaired:
                HStack(spacing: 8) { ProgressView(); Text("Asking \(host)") }
            case .unreachable(let why):
                Text(why)
                again
            case .removed:
                Text("This iPhone was removed from \(host).")
                WideButton("Pair again", systemImage: "externaldrive.badge.plus") { pairing = true }
            case .ready:
                Text(server.hasLibrary ? "\(host) doesn’t take folders yet. Update it, then check again."
                     : "Allow this iPhone in the server’s Settings → Devices, then check again.")
                again
            }
        }
        .identified("send.notReady")
    }

    private var again: some View {
        WideButton("Check again", systemImage: "arrow.clockwise", quiet: true) { Task { await server.refresh() } }
            .identified("send.check")
    }

    private var host: String { server.pairing?.server.host() ?? "your server" }

    /// Where this server files each kind, in its own words (Server's WhereFilesGo.swift), folded.
    @ViewBuilder private var layout: some View {
        if let places = server.whereFilesGo()?.kinds, !places.isEmpty {
            card(spacing: 0) {
                fold("Where files go on \(host)", isOpen: layoutOpen, id: "send.layout") { layoutOpen.toggle() }
                if layoutOpen {
                    ForEach(places) { k in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.label).font(.caption).foregroundStyle(Color.fg2)
                            Text(k.example).font(.footnote).foregroundStyle(Color.fg).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 10)
                        .accessibilityElement(children: .combine)
                        .identified("storage.\(k.kind)")
                    }
                }
            }
        }
    }

    // MARK: Choosing

    @ViewBuilder private var choose: some View {
        card {
            Hint("Plug in a card reader or a drive, then choose it.",
                 more: "Any folder in Files can be sent too. Your server says where each file goes and what it has already; nothing is sent until you press Send, and nothing there is replaced.",
                 font: .subheadline)
            // The one there now first: a card chosen before needs no Files.
            ForEach(sender.known) { k in
                WideButton(k.name, systemImage: "sdcard") { sender.choose(k.url) }
                    .identified("send.known")
            }
            WideButton("Choose a card or a folder", systemImage: "folder", quiet: !sender.known.isEmpty) { browsing = true }
                .identified("send.choose")
            if let why = sender.problem {
                Text(why).font(.footnote).foregroundStyle(Color.warning).identified("send.problem")
            }
        }
        layout
    }

    private func waiting(_ what: String) -> some View {
        card {
            HStack(spacing: 8) { ProgressView(); Text(what).lineLimit(2) }
            WideButton("Cancel", systemImage: "xmark", quiet: true) { sender.clear() }
                .identified("send.cancelReading")
        }
    }

    // MARK: The plan, and the send

    @ViewBuilder private var planned: some View {
        if let plan = sender.plan {
            card {
                VStack(alignment: .leading, spacing: 4) {
                    Text(sender.name).font(.footnote).lineLimit(1).truncationMode(.middle)
                    Text(sender.phase == .planned ? plan.summary : plan.what ?? plan.summary).font(.body.weight(.medium)).foregroundStyle(Color.fg).identified("send.summary")
                    if let others = plan.others { Text(others).font(.footnote) }
                    if plan.bytes > 0 {
                        Text(Self.size(plan.bytes) + (plan.plan.space.map { " · \(Self.size($0.free)) free there" } ?? ""))
                            .font(.footnote.monospacedDigit())
                    }
                }
                if sender.phase == .planned { choices(plan) }
                progress(plan)
                if !Conditions.shared.onWiFi, !plan.toSend.isEmpty, sender.phase != .done {
                    Text("This iPhone isn’t on Wi-Fi: this may use mobile data.").font(.footnote).foregroundStyle(Color.warning)
                }
                actions(plan)
            }
            Text("Where each file goes").font(.subheadline.weight(.medium)).padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(plan.places) { place($0) }
        }
    }

    /// What the web's page offers beside the plan, where the folder holds any: a phone's library drive.
    @ViewBuilder private func choices(_ plan: FolderPlan) -> some View {
        if plan.offersExports > 0 {
            Toggle("Send the phone’s exports too (\(plan.offersExports))", isOn: Binding(get: { sender.plan?.exports ?? false }, set: { sender.plan?.exports = $0 }))
                .identified("send.exports")
        }
        if plan.panoramas > 0 {
            Toggle("Merge each panorama once it is there", isOn: $sender.mergeOnArrival)
                .identified("send.mergeOnArrival")
        }
    }

    @ViewBuilder private func progress(_ plan: FolderPlan) -> some View {
        switch sender.phase {
        case .sending, .paused, .done:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: sender.phase == .done && sender.failures.isEmpty ? 1 : sender.share).tint(Color.pick)
                Text(said(plan)).font(.footnote.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                    .identified("send.progress")
                if case .paused(let why?) = sender.phase { Text(why).font(.footnote).foregroundStyle(Color.warning) }
                ForEach(sender.failures.prefix(5), id: \.path) { f in
                    Text("\((f.path as NSString).lastPathComponent): \(f.why)").font(.footnote).foregroundStyle(Color.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if sender.failures.count > 5 { Text("and \(sender.failures.count - 5) more").font(.footnote).foregroundStyle(Color.warning) }
            }
        default: EmptyView()
        }
    }

    private func said(_ plan: FolderPlan) -> String {
        let bytes = "\(Self.size(sender.sentBytes)) of \(Self.size(plan.bytes))"
        switch sender.phase {
        case .paused: return "Paused at \(bytes)"
        case .done:
            let failed = sender.failures.count
            return FolderPlan.count(sender.sentCount, "file") + " sent" + (failed > 0 ? " · \(failed) not sent" : "")
        default: return "\(bytes) · \(sender.sentCount) of \(FolderPlan.count(plan.toSend.count, "file"))"
        }
    }

    @ViewBuilder private func actions(_ plan: FolderPlan) -> some View {
        switch sender.phase {
        case .planned:
            if !plan.toSend.isEmpty {
                WideButton("Send \(FolderPlan.count(plan.toSend.count, "file"))", systemImage: "arrow.up.circle") { sender.send() }
                    .identified("send.start")
            }
            WideButton("Choose another", systemImage: "folder", quiet: true) { sender.clear() }
                .identified("send.another")
        case .sending:
            WideButton("Pause", systemImage: "pause", quiet: true) { sender.pause() }
                .identified("send.pause")
        case .paused:
            WideButton("Resume", systemImage: "play") { sender.resume() }
                .identified("send.resume")
            WideButton("Stop", systemImage: "xmark", quiet: true) { sender.clear() }
                .identified("send.stop")
        case .done:
            if !sender.failures.isEmpty {
                WideButton("Try those again", systemImage: "arrow.clockwise") { sender.resume() }
                    .identified("send.again")
            }
            WideButton("Send another", systemImage: "folder", quiet: !sender.failures.isEmpty) { sender.clear() }
                .identified("send.another")
        default: EmptyView()
        }
    }

    /// One place there: how many files and how much, and the files once unfolded.
    private func place(_ p: FolderPlan.Place) -> some View {
        card(spacing: 0) {
            fold(p.label, note: FolderPlan.count(p.files.count, "file") + " · " + Self.size(p.files.reduce(0) { $0 + $1.size }), isOpen: open.contains(p.id), id: "send.place") {
                if open.remove(p.id) == nil { open.insert(p.id) }
            }
            if open.contains(p.id) {
                ForEach(p.files.prefix(200), id: \.path) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(f.name).foregroundStyle(Color.fg).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(standing(f)).font(.caption.monospacedDigit()).lineLimit(1)
                        }
                        if let why = f.why { Text(why).font(.caption).fixedSize(horizontal: false, vertical: true) }
                    }
                    .font(.footnote)
                    .padding(.top, 8)
                    .accessibilityElement(children: .combine)
                }
                if p.files.count > 200 { Text("and \(p.files.count - 200) more").font(.footnote).padding(.top, 8) }
            }
        }
    }

    private func standing(_ f: PushPlan.File) -> String {
        switch sender.standings[f.path] {
        case .reading: return "Checking"
        case .going(let n): return "\(Int((Double(n) / Double(max(1, f.size)) * 100).rounded(.down))) %"
        case .sent: return "Sent"
        case .failed: return "Not sent"
        case .waiting, nil:
            switch f.state {
            case .here: return "Already there"
            case .send: return f.kind == "export" && sender.plan?.exports != true ? "Not chosen" : Self.size(f.size)
            default: return ""
            }
        }
    }

    // MARK: Pieces

    private static func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    private func card(spacing: CGFloat = 12, @ViewBuilder _ inside: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: spacing, content: inside)
            .font(.subheadline)
            .foregroundStyle(Color.fg2)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }

    private func fold(_ title: String, note: String? = nil, isOpen: Bool, id: String, toggle: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { toggle() } } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.fg).multilineTextAlignment(.leading)
                    if let note { Text(note).font(.footnote.monospacedDigit()) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen ? "Open" : "Folded")
        .identified(id)
    }
}
