// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Takes: what the camera recorded (Documents/Takes), the develop on the phone (Capture's DevelopView, from Tonalité
// NLE's OpenGateLab), and sending to your server (Server's FootageQueue), with where each take is: Phone; Sending,
// 40 %; Phone and server; Server (tonality-nle's APP.md, "Where each file is"). A take goes to the server's videos
// folder by the path tonality-editor defines (crates/api/src/footage.rs).
//
// Nothing is sent until a server is paired and the person asks: Send, or Settings → Camera's "Send by itself", which
// follows its rule (Wi-Fi by default; Wi-Fi and the charger; any network). A send the person asked for goes on when
// the app leaves the screen, as a continued processing task with its progress in the system's own view; one the app
// started by itself runs while the app is open. Either way the queue keeps its place, and the server says how much of
// each file it has. Free up space frees the phone's copies of a take once the server has checked them, never by itself.

import AVKit
import BackgroundTasks
import Capture
import Network
import Observation
import Photos
import RawIngest
import Server
import SwiftUI
import UIKit

/// When takes go to the server by themselves (Settings → Camera). Off until the person turns it on.
struct SendRules: Codable, Equatable {
    enum When: String, Codable, CaseIterable, Identifiable {
        case wifi, wifiAndCharger, anyNetwork
        var id: String { rawValue }
        var label: String {
            switch self {
            case .wifi: "on Wi-Fi"
            case .wifiAndCharger: "on Wi-Fi, on the charger"
            case .anyNetwork: "on any network, mobile data too"
            }
        }
    }

    var automatic = false
    var when = When.wifi

    private static let key = "takes.send"
    static var saved: SendRules {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SendRules.self, from: $0) } ?? SendRules() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

/// The network and the charger, as the rules read them.
@MainActor @Observable
final class Conditions {
    static let shared = Conditions()
    private(set) var onWiFi = false
    private(set) var online = false
    private let monitor = NWPathMonitor()

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        monitor.pathUpdateHandler = { path in
            let wifi = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive
            let online = path.status == .satisfied
            Task { @MainActor in
                let became = wifi && !Conditions.shared.onWiFi
                (Conditions.shared.onWiFi, Conditions.shared.online) = (wifi, online)
                if became {
                    await TakesModel.shared.sendIfAllowed()
                    // A shared timeline's videos from Photos or Files waiting to go (ImportedFootage.swift).
                    await ImportedFootage.shared.sendIfAllowed()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.leosavard.tonalite.network"))
    }

    var charging: Bool { [.charging, .full].contains(UIDevice.current.batteryState) }

    func allow(_ rules: SendRules) -> Bool {
        switch rules.when {
        case .wifi: onWiFi
        case .wifiAndCharger: onWiFi && charging
        case .anyNetwork: online
        }
    }
}

/// The takes on the phone, and the queue that sends them.
@MainActor @Observable
final class TakesModel {
    static let shared = TakesModel()

    struct Take: Identifiable, Equatable {
        let folder: URL
        let footage: FootageTake
        /// The take's files on the phone, in bytes.
        let bytes: Int64
        /// What the phone developed of it (developed.mov, and the rest of `MosaicDevelop.filmNames`).
        let films: [URL]
        /// What your server developed of it and sent back (`TakesModel.isServerFilm`; ServerJobs.swift).
        let serverFilms: [URL]
        /// Why the last develop on the phone failed (its develop-failed.json), if it did.
        let developFailed: String?
        /// When it was recorded.
        let recorded: Date
        /// Its mosaic is on the phone and not developed yet.
        let toDevelop: Bool
        var id: String { footage.day + "/" + footage.take }
        /// The take as the server files it: its run and its own folder.
        var name: String { footage.take }
        /// Its own folder (take-01), and the camera session it is from.
        var title: String { folder.lastPathComponent }
        var run: String { folder.deletingLastPathComponent().lastPathComponent }
    }

    private(set) var takes: [Take] = []
    private(set) var marks: [String: [String: FootageWhere]] = [:]
    private(set) var problems: [String: String] = [:]
    private(set) var sending = false
    private(set) var progress: FootageQueue.Progress?
    var notice: String?

    let queue = FootageQueue(roots: { Storage.shared.folders("Takes") }, stateURL: Takes.queueState)
    private var work: Task<Void, Never>?

    /// Reads the takes again, newest first, and where each one is.
    func refresh() async {
        // The drive's takes and the phone's (Storage.swift).
        let roots = Takes.shared.roots
        takes = await Task.detached(priority: .userInitiated) { roots.flatMap(Self.scan) }.value
        await readMarks()
    }

    fileprivate func readMarks() async {
        var m: [String: [String: FootageWhere]] = [:]
        for t in takes { m[t.id] = await queue.marks(take: t.footage.take, day: t.footage.day) }
        marks = m
        var p: [String: String] = [:]
        for e in await queue.entries { if let why = e.problem { p[e.take.day + "/" + e.take.take] = why } }
        problems = p
    }

    /// Every folder holding a mosaic.json under `root`: a take.
    nonisolated private static func scan(_ root: URL) -> [Take] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var out: [Take] = []
        for case let url as URL in walk where url.lastPathComponent == MosaicLayout.fileName {
            let folder = url.deletingLastPathComponent()
            guard let footage = FootageTake(folder: folder, root: root) else { continue }
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            let bytes = names.reduce(Int64(0)) { sum, name in
                sum + ((try? fm.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.int64Value ?? 0)
            }
            let films = MosaicDevelop.filmNames.map { folder.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
            let serverFilms = names.filter(Self.isServerFilm).sorted().map { folder.appendingPathComponent($0) }
            let failed = (try? Data(contentsOf: folder.appendingPathComponent("develop-failed.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .map { ($0["error"] as? String) ?? "the develop failed" }
            let recorded = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            out.append(Take(folder: folder, footage: footage, bytes: bytes, films: films, serverFilms: serverFilms, developFailed: failed,
                            recorded: recorded, toDevelop: MosaicDevelop.needsDeveloping(folder)))
        }
        return out.sorted { $0.folder.path > $1.folder.path }
    }

    func files(_ take: Take) -> [String: FootageWhere] { marks[take.id] ?? [:] }

    /// Where the take is, as one line.
    func standing(_ take: Take) -> String {
        let files = files(take)
        guard !files.isEmpty else { return "Phone" }
        if files.values.contains(.server) { return "Server" }
        if files.values.allSatisfy({ $0 == .phoneAndServer }) { return "Phone and server" }
        let sent = files.values.reduce(0.0) { sum, f in
            switch f {
            case .phone: sum
            case .sending(let fraction): sum + fraction
            case .phoneAndServer, .server: sum + 1
            }
        }
        return sent > 0 ? "Sending, \(Int((sent / Double(files.count) * 100).rounded())) %" : "Phone"
    }

    /// A film your server developed of a take and sent back (docs/SERVER-OFFLOAD.md): kept as the server names it
    /// with `-server` before the extension (`developed-server.mov`, `developed-half-server.mp4`), so a server's HEVC
    /// `developed.mov` never replaces the phone's own.
    nonisolated static func isServerFilm(_ name: String) -> Bool {
        let n = name as NSString
        return n.deletingPathExtension.hasSuffix("-server") && ["mov", "mp4"].contains(n.pathExtension.lowercased())
    }

    /// The server's own name for one of its films kept here (`isServerFilm`): what a render names.
    nonisolated static func serverFile(_ local: String) -> String {
        let n = local as NSString
        let stem = n.deletingPathExtension
        return "\(stem.hasSuffix("-server") ? String(stem.dropLast(7)) : stem).\(n.pathExtension)"
    }

    /// Where a film the server names `file` is kept in the take's folder.
    nonisolated static func localName(forServerFile file: String) -> String {
        let n = file as NSString
        return "\(n.deletingPathExtension)-server.\(n.pathExtension.isEmpty ? "mp4" : n.pathExtension)"
    }

    /// The server has every file of the take: it can develop it, and render its films.
    func onServer(_ take: Take) -> Bool {
        let files = files(take)
        return !files.isEmpty && files.values.allSatisfy { $0 == .phoneAndServer || $0 == .server }
    }

    /// The take is on the server, checked: its space on the phone may be freed.
    func canFree(_ take: Take) -> Bool {
        let files = files(take)
        return !files.isEmpty && files.values.allSatisfy { $0 == .phoneAndServer || $0 == .server }
            && files.contains { $0.key != MosaicLayout.fileName && $0.value == .phoneAndServer }
    }

    /// What is still to send, in bytes, roughly: the takes' files not on the server.
    func toSend(_ chosen: [Take]) -> Int64 {
        chosen.filter { !files($0).values.allSatisfy { $0 == .phoneAndServer || $0 == .server } || files($0).isEmpty }
            .reduce(0) { $0 + $1.bytes - $1.films.reduce(0) { $0 + Self.size($1) } }
    }

    /// The room left for footage on your server, as its capabilities last said; nil where it doesn't say.
    var roomOnServer: Int64? {
        if case .ready(let c) = YourServer.shared.state { c.footageLeft } else { nil }
    }

    /// Why `chosen` can't go now for want of room on the server (the server would answer 507 to the first file
    /// past the allowance; this says so before anything is sent), else nil.
    func noRoom(for chosen: [Take]) -> String? {
        guard case .ready(let c) = YourServer.shared.state, let space = c.footage?.space else { return nil }
        let needed = toSend(chosen)
        guard needed > space.left else { return nil }
        let f = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        // The allowance ([devices] videos_quota) is one setting in the server's configuration file, for every
        // phone's footage; Settings → Devices only shows it. Without one the limit is the disk's room.
        return (chosen.count == 1 ? "This take needs \(f(needed))" : "These takes need \(f(needed))")
            + ", and your server has \(f(space.left)) left for footage. "
            + (space.quota > 0 ? "Free some room there, or ask the server’s owner to raise its allowance for phone footage." : "Free some room on the server’s disk.")
    }

    nonisolated private static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private var paired: (server: URL, token: String)? {
        guard let pairing = YourServer.shared.pairing, let token = Keychain.token(for: pairing.deviceId) else { return nil }
        return (pairing.server, token)
    }

    /// Sends by itself, if the person turned it on, the server takes footage and the rule allows it now.
    func sendIfAllowed() async {
        let rules = SendRules.saved
        guard rules.automatic, !sending, paired != nil, Conditions.shared.allow(rules) else { return }
        if case .ready(let c) = YourServer.shared.state, !c.takesFootage { return }
        await refresh()
        guard !takes.isEmpty else { return }
        await send(asked: false)
    }

    /// Queues `chosen` (every take, if nil) and sends what waits. Asked by the person, it goes on in the background
    /// as a continued processing task where the system allows one; else while the app is open.
    func send(_ chosen: [Take]? = nil, asked: Bool = true) async {
        guard !sending else { return }
        guard paired != nil else {
            notice = "Pair a server first: Settings → Your server."
            return
        }
        if let why = noRoom(for: chosen ?? takes) {
            if asked { notice = why }
            return
        }
        for t in chosen ?? takes { await queue.add(t.folder) }
        await readMarks()
        sending = true
        if asked, startContinued(title: "Sending \(chosen.map { $0.count == 1 ? $0[0].name : "\($0.count) takes" } ?? "your takes")") {
            return
        }
        // While the app is open; a little longer if it leaves the screen.
        let grace = UIApplication.shared.beginBackgroundTask(withName: "Sending takes") { [weak self] in self?.work?.cancel() }
        work = Task { await self.runQueue(task: nil) }
        await work?.value
        UIApplication.shared.endBackgroundTask(grace)
    }

    /// Stops sending; the queue keeps its place.
    func stop() { work?.cancel() }

    /// A continued processing task for the send: true when submitted (`runQueue` then runs in it).
    private func startContinued(title: String) -> Bool {
        let id = "\(Bundle.main.bundleIdentifier ?? "com.leosavard.tonalite").send.\(UUID().uuidString.prefix(8))"
        // The handler is this main-actor type's closure: iOS must call it on the main queue (`using: .main`). With
        // `nil` it ran on a background queue and Swift 6's isolation check stopped the app the moment a task began
        // (TestFlight 0.2.4, 2026-12-23: a crash on pressing Merge after a panorama; EXC_BREAKPOINT in
        // dispatch_assert_queue under BGTaskScheduler._runTask). The work itself still runs in its own Task.
        let turn = Turn()
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            guard turn.take() else { return task.setTaskCompleted(success: true) }
            let box = ContinuedTask(task)
            Task { @MainActor in
                let model = TakesModel.shared
                model.work = Task { await model.runQueue(task: box) }
                box.task.expirationHandler = { Task { @MainActor in TakesModel.shared.work?.cancel() } }
                await model.work?.value
                box.task.setTaskCompleted(success: !model.takes.contains { model.problems[$0.id] != nil })
            }
        }
        guard registered else { return false }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "Starting")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            // One that never begins (ShotMerge.swift): sent while the app is open.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                guard turn.take() else { return }
                let model = TakesModel.shared
                model.work = Task { await model.runQueue(task: nil) }
            }
            return true
        } catch {
            Takes.shared.say("sending: no continued processing task (\(error)); sending while the app is open")
            return false
        }
    }

    private func runQueue(task: ContinuedTask?) async {
        defer { sending = false; progress = nil; work = nil }
        guard let paired else { return }
        // The system's view of the send: bytes, over every take still to go.
        let total = max(toSend(takes), 1)
        task?.task.progress.totalUnitCount = total
        let counted = Counted()
        do {
            try await queue.run(client: ServerClient(), server: paired.server, token: paired.token) { p in
                let done = counted.update(p)
                if let task {
                    task.task.progress.completedUnitCount = min(done, total)
                    task.task.updateTitle(task.task.title, subtitle: "\(p.doing.capitalized) \(p.take)")
                }
                Task { @MainActor in
                    TakesModel.shared.progress = p
                    await TakesModel.shared.readMarks()
                }
            }
        } catch {
            notice = "Your server no longer knows this phone: pair it again in Settings → Your server."
        }
        await readMarks()
        // The room left on the server changed with what was sent (or what it refused).
        await YourServer.shared.refresh()
    }

    /// Frees the phone's copies of what the server has checked; the take stays listed, its movie on the server.
    func freeUpSpace(_ take: Take) async {
        let freed = await queue.freeUpSpace(take: take.footage.take, day: take.footage.day,
                                            keep: Set([MosaicLayout.fileName] + MosaicDevelop.filmNames))
        notice = freed > 0 ? "\(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) freed on this iPhone." : nil
        await refresh()
        DevelopQueue.shared.refresh(in: Takes.shared.root, also: Takes.shared.others)
    }

    /// Deletes the take's folder from the phone, and its place in the queue; what the server has stays there.
    func delete(_ take: Take) async {
        do {
            try FileManager.default.removeItem(at: take.folder)
        } catch {
            notice = "Couldn’t delete \(take.name): \(error.localizedDescription)"
        }
        TakePictures.shared.forget(take)
        await queue.remove(take: take.footage.take, day: take.footage.day)
        await refresh()
        DevelopQueue.shared.refresh(in: Takes.shared.root, also: Takes.shared.others)
    }

    /// A developed movie into the Photos library, as a video of its own.
    func saveToPhotos(_ film: URL) async {
        #if DEBUG
        // A stress run (Storage.swift's `StandInLibrary`) presses anything: it never writes into Photos.
        if StandInLibrary.on { return notice = "Not saved to Photos: this is a stand-in library." }
        #endif
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            notice = "Tonalité may not add to your library: Settings → Privacy → Photos."
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: film, options: nil)
            }
            notice = "Saved to Photos."
        } catch {
            notice = "Couldn’t save to Photos: \(error.localizedDescription)"
        }
    }

    // MARK: Developing

    /// The takes asked for while another was being developed, each developed after it in turn (`developNext`).
    private(set) var waiting: [URL] = []

    /// Develops one take now, as Develop does them all; after the one under way, if there is one.
    func develop(_ take: Take) {
        let queue = DevelopQueue.shared
        guard !queue.running else {
            if !isDeveloping(take), !waiting.contains(take.folder) { waiting.append(take.folder) }
            return
        }
        let s = CameraSettings.store.record
        queue.start([take.folder], in: Takes.shared.root, format: s.movie, develop: s.develop, deleteMosaic: s.deleteMosaicAfterDevelop) {
            Task { await TakesModel.shared.refresh() }
        }
    }

    /// The develop under way ended (TonaliteApp's `onRunning`): the next take asked for, unless the person stopped it or
    /// it waits for the app to come back.
    func developNext() {
        let queue = DevelopQueue.shared
        if queue.stopped { waiting = [] }
        guard !queue.running, queue.paused.isEmpty else { return }
        while !waiting.isEmpty {
            let folder = waiting.removeFirst()
            if let take = takes.first(where: { $0.folder == folder }), MosaicDevelop.needsDeveloping(folder) { return develop(take) }
        }
    }

    /// Stops the develop under way, and what waited for it: its finished seconds are kept, and it goes on from them.
    func pauseDevelop() {
        waiting = []
        DevelopQueue.shared.cancel()
    }

    func isDeveloping(_ take: Take) -> Bool {
        DevelopQueue.shared.running && DevelopQueue.shared.current?.standardizedFileURL == take.folder.standardizedFileURL
    }

    /// Whether your server can develop this take now: it develops takes, and has every file of this one.
    func serverCanDevelop(_ take: Take) -> Bool {
        if case .ready(let c) = YourServer.shared.state { return c.developsTakes && onServer(take) }
        return false
    }

    func developOnServer(_ take: Take, force: Bool = false) async {
        let size: DevelopSizeOnServer = CameraSettings.store.record.develop.size == .half ? .half : .full
        if let why = await ServerJobs.shared.develop(take: take, size: size, force: force) { notice = why }
    }

    /// Develops this take where Settings → Camera says: here; on your server, or here when it hasn't the take. True when
    /// the person is to be asked which.
    func developWhereChosen(_ take: Take) -> Bool {
        // Its space freed here: only the server has the mosaic.
        guard take.toDevelop else { Task { await developOnServer(take) }; return false }
        switch AppSettings.shared.developWhere {
        case .phone: develop(take)
        case .server:
            if serverCanDevelop(take) { Task { await developOnServer(take) } }
            else { develop(take); notice = "Your server hasn’t this take yet: developed on this iPhone." }
        case .ask:
            if serverCanDevelop(take) { return true }
            develop(take)
        }
        return false
    }
}

/// The system's continued processing task, handed from its handler's queue to the main actor; only the main actor
/// uses it after.
private final class ContinuedTask: @unchecked Sendable {
    let task: BGContinuedProcessingTask
    init(_ task: BGContinuedProcessingTask) { self.task = task }
}

/// The bytes sent so far, across files, from the queue's progress.
private final class Counted: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String: Int64] = [:]

    func update(_ p: FootageQueue.Progress) -> Int64 {
        lock.withLock {
            if p.doing == "sending" { sent[p.take + "/" + p.file] = p.sent }
            return sent.values.reduce(0, +)
        }
    }
}

// MARK: - The screens

struct TakesView: View {
    @State private var model = TakesModel.shared
    @Bindable private var server = YourServer.shared
    @ObservedObject private var develop = DevelopQueue.shared
    @ObservedObject private var settings = CameraSettings.store
    @State private var deleting: TakesModel.Take?
    @State private var mobileData: Int64?
    @State private var watching = false

    var body: some View {
        List {
            Group {
                Section {
                    NavigationLink {
                        DevelopView(folder: Takes.shared.root, format: settings.record.movie, develop: settings.record.develop,
                                    deleteMosaic: settings.record.deleteMosaicAfterDevelop)
                            .scrollContentBackground(.hidden)
                            .background(Color.ground)
                            .navigationTitle("Develop")
                    } label: {
                        Text(develop.takes.isEmpty ? "Develop" : "Develop (\(develop.takes.count) to develop)")
                    }
                    .identified("takes.develop")
                    if develop.running {
                        Text(develop.line).font(.footnote.monospacedDigit())
                        ProgressView(value: develop.fraction)
                        // A long develop watched on the low-energy screen (WorkingScreen.swift; the owner, 2026-12-19).
                        Button("Watch on a dark screen") { watching = true }
                            .buttonStyle(ControlButtonStyle(chip: true, row: true))
                            .identified("takes.develop.watch")
                    }
                } footer: {
                    Text("Develop makes each take's movie on the phone, beside its mosaic: Settings → Camera says how.")
                }
                ServerSection(sendAll: sendAll)
                Section {
                    if model.takes.isEmpty {
                        Hint("No takes yet: record one with the camera button.",
                             more: "Takes are kept here and in the Files app: On My iPhone, Tonalité, Takes.", font: .body)
                    }
                    ForEach(model.takes) { take in
                        NavigationLink { TakeView(take: take) } label: { TakeRow(take: take) }
                            .swipeActions {
                                Button("Delete", role: .destructive) { deleting = take }
                            }
                    }
                } header: {
                    Text("Takes")
                }
            }
            .listRowBackground(Color.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Color.ground)
        .navigationTitle("Takes")
        .fullScreenCover(isPresented: $watching) {
            WorkingScreen(title: "Developing", step: develop.running ? (develop.line.isEmpty ? "Developing" : develop.line) : nil,
                          fraction: develop.running ? develop.fraction : nil,
                          note: "The screen stays on while the develop runs; keep Tonalité open.") {
                WorkingButton("Back to Takes") { watching = false }
                    .identified("working.back")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            develop.refresh(in: Takes.shared.root, also: Takes.shared.others)
            await model.refresh()
        }
        .refreshable { await model.refresh() }
        .deleteDialog($deleting)
        .mobileDataDialog($mobileData) { Task { await model.send() } }
        .notices(model)
    }

    private func sendAll() {
        if let why = model.noRoom(for: model.takes) { model.notice = why; return }
        if !Conditions.shared.onWiFi { mobileData = model.toSend(model.takes); return }
        Task { await model.send() }
    }
}

/// Your server, in Takes: whether it takes footage, and Send.
private struct ServerSection: View {
    let sendAll: () -> Void
    @State private var model = TakesModel.shared
    @Bindable private var server = YourServer.shared

    var body: some View {
        Section {
            switch server.state {
            case .notPaired:
                Text("Pair your server in Settings → Your server to send takes. Nothing goes before you ask.")
                    .foregroundStyle(Color.fg2)
            case .checking:
                Text("Asking your server what it takes…").foregroundStyle(Color.fg2)
            case .ready(let c) where c.takesFootage:
                if model.sending {
                    if let p = model.progress, !p.file.isEmpty {
                        Text("\(p.doing.capitalized) \(p.file) of \(p.take)").font(.footnote)
                        if p.size > 0 { ProgressView(value: Double(p.sent), total: Double(p.size)) }
                    } else {
                        Text("Sending…").font(.footnote)
                    }
                    Button("Stop sending") { model.stop() }
                        .buttonStyle(ControlButtonStyle(chip: true, row: true))
                        .identified("takes.stop")
                } else {
                    Button("Send all to your server") { sendAll() }
                        .disabled(model.takes.isEmpty)
                        .buttonStyle(ControlButtonStyle(tone: .primary, chip: true, row: true))
                        .identified("takes.send")
                }
                if let left = c.footageLeft {
                    LabeledContent("Room for footage there", value: ByteCountFormatter.string(fromByteCount: left, countStyle: .file))
                        .font(.footnote).foregroundStyle(Color.fg2)
                        .identified("takes.room")
                }
            case .ready:
                Text("Your server doesn’t take footage: turn on its videos folder ([devices] videos).")
                    .foregroundStyle(Color.fg2)
            case .unreachable(let why):
                Text("Your server can’t be reached: \(why)").foregroundStyle(Color.fg2)
            case .removed:
                Text("Your server no longer knows this phone: pair it again in Settings → Your server.").foregroundStyle(Color.fg2)
            }
        } header: {
            Text("Your server")
        } footer: {
            if case .ready(let c) = server.state, c.takesFootage {
                Hint(SendRules.saved.automatic
                     ? "Takes go by themselves \(SendRules.saved.when.label) (Settings → Camera)."
                     : "Takes go when you send them, and outside the app while iOS allows.",
                     more: "Each goes into the server’s videos folder, by day, checked file by file against the phone’s. A send that stops goes on from where it was."
                     + (c.footage?.space.map { $0.quota > 0 ? " The room is the server’s allowance for phone footage, less what the phones’ takes hold." : " The room is the server’s disk, less what it keeps in reserve." } ?? ""))
            }
        }
        .task(id: server.pairing?.deviceId) { if server.pairing != nil { await server.refresh() } }
    }
}

private struct TakeRow: View {
    let take: TakesModel.Take
    @State private var model = TakesModel.shared
    @ObservedObject private var develop = DevelopQueue.shared

    var body: some View {
        let toDevelop = develop.takes.contains { $0.standardizedFileURL == take.folder.standardizedFileURL }
        HStack(spacing: 12) {
            // What it shows: as every other clip in the app is told apart.
            picture
            VStack(alignment: .leading, spacing: 2) {
                Text(VideoLibrary.name(run: take.run, take: take.title)).font(.subheadline).foregroundStyle(Color.fg)
                Text([ByteCountFormatter.string(fromByteCount: take.bytes, countStyle: .file), model.standing(take),
                      toDevelop ? "to develop" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Color.fg2)
                if let why = model.problems[take.id] {
                    Text(why).font(.caption).foregroundStyle(Color.danger)
                }
                if take.films.isEmpty, take.developFailed != nil {
                    Text("The last develop failed").font(.caption).foregroundStyle(Color.danger)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .identified("take.\(take.name)")
    }

    @ViewBuilder private var picture: some View {
        Group {
            if let film = take.films.first, let clip = VideoLibrary.shared.footage.first(where: { $0.url.standardizedFileURL == film.standardizedFileURL }) {
                ClipThumbnail(clip: clip)
            } else {
                TakePicture(take: take)
            }
        }
        .frame(width: 80, height: 45)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.photoRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A take's page opened from the library by its id (HomePage.take): the take as it was then, so that deleting it here
/// closes the page rather than emptying it.
struct TakePage: View {
    @State private var take: TakesModel.Take?

    init(id: String) { _take = State(initialValue: TakesModel.shared.takes.first { $0.id == id }) }

    var body: some View {
        if let take { TakeView(take: take) }
        else { Text("This take isn’t here: it may have been deleted.").foregroundStyle(Color.fg2).padding(24) }
    }
}

/// One take: its files and where each is, what the phone developed, and what can be done with it.
struct TakeView: View {
    let take: TakesModel.Take
    @State private var model = TakesModel.shared
    @Bindable private var server = YourServer.shared
    @ObservedObject private var develop = DevelopQueue.shared
    @State private var deleting: TakesModel.Take?
    @State private var freeing = false
    @State private var mobileData: Int64?
    @State private var jobs = ServerJobs.shared
    @State private var askingWhere = false
    @Environment(\.dismiss) private var dismiss

    /// As it is now: the model reads the take again after each change.
    private var current: TakesModel.Take { model.takes.first { $0.id == take.id } ?? take }

    var body: some View {
        let take = current
        let files = model.files(take)
        List {
            Group {
                Section {
                    LabeledContent("Recorded in", value: take.run)
                    LabeledContent("Day", value: take.footage.day)
                    LabeledContent("On this iPhone", value: ByteCountFormatter.string(fromByteCount: take.bytes, countStyle: .file))
                    LabeledContent("Where", value: model.standing(take))
                    if let why = model.problems[take.id] { Text(why).font(.footnote).foregroundStyle(Color.danger) }
                }
                Section("Developed") {
                    if take.films.isEmpty {
                        if MosaicDevelop.needsDeveloping(take.folder) {
                            if develop.running {
                                Text(develop.line).font(.footnote.monospacedDigit())
                                ProgressView(value: develop.fraction)
                            } else {
                                if let why = take.developFailed {
                                    Text("The last develop failed: \(why)").font(.footnote).foregroundStyle(Color.danger)
                                        .identified("take.develop.failed")
                                }
                                Button(take.developFailed == nil ? "Develop this take" : "Develop again") { askingWhere = model.developWhereChosen(take) }
                                    .buttonStyle(ControlButtonStyle(tone: .primary, chip: true, row: true))
                                    .identified("take.develop")
                            }
                        } else {
                            Text("Not developed on this iPhone.").foregroundStyle(Color.fg2)
                        }
                    }
                    ForEach(take.films, id: \.self) { film in filmRow(film) }
                    ForEach(take.serverFilms, id: \.self) { film in filmRow(film, from: "your server") }
                    serverDevelop(take)
                }
                Section {
                    ForEach(take.footage.files, id: \.self) { name in
                        LabeledContent(name, value: label(files[name]))
                    }
                } header: {
                    Text("Files")
                } footer: {
                    Text("Your server gets the mosaic and what was recorded with it, not the developed movie.")
                }
                Section {
                    if case .ready(let c) = server.state, c.takesFootage, !model.sending, model.standing(take) != "Phone and server", model.standing(take) != "Server" {
                        let noRoom = model.noRoom(for: [take])
                        Button("Send to your server") {
                            if Conditions.shared.onWiFi { Task { await model.send([take]) } } else { mobileData = model.toSend([take]) }
                        }
                        .disabled(noRoom != nil)
                        .buttonStyle(ControlButtonStyle(chip: true, row: true))
                        .identified("take.send")
                        if let noRoom {
                            Text(noRoom).font(.footnote).foregroundStyle(Color.warning)
                                .identified("take.noRoom")
                        }
                    }
                    if model.canFree(take) {
                        Button("Free up space") { freeing = true }
                            .buttonStyle(ControlButtonStyle(chip: true, row: true))
                            .identified("take.free")
                    }
                    Button("Delete from this iPhone", role: .destructive) { deleting = take }
                        .foregroundStyle(Color.danger)
                        .identified("take.delete")
                } footer: {
                    Text(model.canFree(take)
                         ? "Free up space removes the files your server has; what was developed stays."
                         : "Free up space comes once your server has the take, checked file by file.")
                }
            }
            .listRowBackground(Color.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Color.ground)
        .navigationTitle(VideoLibrary.name(run: take.run, take: take.title))
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.readMarks() }
        .confirmationDialog("Free up space on this iPhone?", isPresented: $freeing, titleVisibility: .visible) {
            Button("Free up space", role: .destructive) { Task { await model.freeUpSpace(take) } }
        } message: {
            Text("The mosaic and what was recorded beside it go from the phone; your server keeps them. The take can then no longer be developed on the phone.")
        }
        .deleteDialog($deleting) { dismiss() }
        .mobileDataDialog($mobileData) { Task { await model.send([take]) } }
        .confirmationDialog("Develop this take where?", isPresented: $askingWhere, titleVisibility: .visible) {
            Button("On this iPhone") { model.develop(current) }
            Button("On your server") { Task { await model.developOnServer(current) } }
        } message: {
            Text("Settings → Camera remembers a choice.")
        }
        .notices(model)
    }

    private func filmRow(_ film: URL, from where_: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(film.lastPathComponent + (where_.map { ", from \($0)" } ?? "")).font(.subheadline)
            HStack(spacing: 8) {
                NavigationLink { FilmView(film: film) } label: { Text("Play").fixedSize() }
                    .buttonStyle(ControlButtonStyle(tone: .panel))
                    .identified("take.play")
                ShareLink(item: film) { Text("Share").fixedSize() }
                    .buttonStyle(ControlButtonStyle(tone: .panel))
                Button { Task { await model.saveToPhotos(film) } } label: { Text("Save to Photos").fixedSize() }
                    .buttonStyle(ControlButtonStyle(tone: .panel))
            }
        }
        .identified("take.film.\(film.lastPathComponent)")
    }

    /// Develop on your server (docs/SERVER-OFFLOAD.md): the job's progress, then its film beside the mosaic.
    @ViewBuilder private func serverDevelop(_ take: TakesModel.Take) -> some View {
        if model.serverCanDevelop(take) {
            let job = jobs.job(for: .develop(take: take.id))
            if let job, job.isActive {
                Text(job.line).font(.footnote.monospacedDigit()).identified("take.server.line")
                ProgressView(value: job.done)
            } else {
                if let job, job.state == .failed {
                    Text(job.line).font(.footnote).foregroundStyle(Color.danger).identified("take.server.failed")
                }
                Button(take.serverFilms.isEmpty ? "Develop on your server" : "Develop on your server again") {
                    Task { await model.developOnServer(take, force: !take.serverFilms.isEmpty) }
                }
                .buttonStyle(ControlButtonStyle(chip: true, row: true))
                .identified("take.server.develop")
            }
        }
    }

    private func label(_ where_: FootageWhere?) -> String {
        switch where_ {
        case nil, .phone?: "Phone"
        case .sending(let f)?: "Sending, \(Int((f * 100).rounded())) %"
        case .phoneAndServer?: "Phone and server"
        case .server?: "Server"
        }
    }
}

/// A developed movie, played.
private struct FilmView: View {
    let film: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .background(Color.black)
            .navigationTitle(film.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                let p = AVPlayer(url: film)
                p.play()
                player = p
            }
            .onDisappear { player?.pause() }
    }
}

extension View {
    fileprivate func deleteDialog(_ deleting: Binding<TakesModel.Take?>, then: @escaping () -> Void = {}) -> some View {
        confirmationDialog(deleting.wrappedValue.map { "Delete \($0.name) from this iPhone?" } ?? "",
                           isPresented: Binding(get: { deleting.wrappedValue != nil }, set: { if !$0 { deleting.wrappedValue = nil } }),
                           titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let take = deleting.wrappedValue { Task { await TakesModel.shared.delete(take); then() } }
                deleting.wrappedValue = nil
            }
        } message: {
            Text("Its mosaic, what was developed and everything beside it go. A copy already on your server stays there.")
        }
    }

    fileprivate func mobileDataDialog(_ bytes: Binding<Int64?>, send: @escaping () -> Void) -> some View {
        confirmationDialog("This iPhone isn’t on Wi-Fi", isPresented: Binding(get: { bytes.wrappedValue != nil }, set: { if !$0 { bytes.wrappedValue = nil } }),
                           titleVisibility: .visible) {
            Button("Send anyway") { send() }
        } message: {
            Text("About \(ByteCountFormatter.string(fromByteCount: bytes.wrappedValue ?? 0, countStyle: .file)) to send, which may use mobile data.")
        }
    }

    func notices(_ model: TakesModel) -> some View {
        alert("Takes", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
    }
}
