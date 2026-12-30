// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Videos brought in from Photos or Files (Documents/Videos), sent to your server (docs/TIMELINES-ON-SERVER.md, step 3,
// and "Immich, and a server without it"; the owner's calls 1–4 there). No web counterpart: the web's footage is the
// server's own.
//
// Each goes as take `imported`, under the day it was made, by the footage uploads Takes' Send uses (Server's
// `ImportedQueue`). Where the server sends footage to Immich (`footage.inImmich`), the whole file's SHA-1 is asked about
// first: a video Immich's own iPhone app backed up is found there and nothing is sent. Sent when the person asks (on any
// network, as Takes' Send), or, for a shared timeline's missing clip, on its own when the network rules allow (Settings
// → Camera, "Send by itself"'s rule: Wi-Fi by default). Free up space removes the phone's copy once the server holds it,
// after which the clip opens from your server's preview, in every timeline that uses it.

import AVFoundation
import Cut
import Foundation
import ImageIO
import Server
import UIKit

@MainActor
@Observable
final class ImportedFootage {
    static let shared = ImportedFootage()

    /// Where each queued video is, by the phone's key.
    private(set) var marks: [String: ImportedWhere] = [:]
    private(set) var problems: [String: String] = [:]
    private(set) var progress: ImportedQueue.Progress?
    private(set) var sending = false
    var notice: String?

    let queue: ImportedQueue
    private let client = ServerClient()
    private var work: Task<Void, Never>?

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        queue = ImportedQueue(roots: { Storage.shared.roots }, stateURL: support.appendingPathComponent("imported-queue.json"))
        Task { await readMarks() }
    }

    /// A video brought in from Photos or Files (VideoLibrary keeps them under Documents/Videos).
    nonisolated static func isImported(_ key: String) -> Bool {
        key.hasPrefix(VideoLibrary.importedFolder + "/") || key.hasPrefix(VideoLibrary.picturesFolder + "/")
    }

    /// The file a queued key names: a video brought in, or a picture laid over a timeline (its path from Documents).
    static func file(_ key: String) -> URL? {
        VideoLibrary.shared.clips[key] ?? Storage.shared.file(key)
    }

    /// The day a picture was taken (its own date), else its file's.
    nonisolated static func pictureDay(of url: URL) -> String {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let taken = exif[kCGImagePropertyExifDateTimeOriginal] as? String, taken.count >= 10 {
            let day = taken.prefix(10).replacingOccurrences(of: ":", with: "-")
            if FootagePath.isDay(day) { return day }
        }
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return FootagePath.day(of: v?.creationDate ?? v?.contentModificationDate ?? Date())
    }

    func readMarks() async {
        marks = await queue.marks()
        var p: [String: String] = [:]
        for e in await queue.entries { if let why = e.problem { p[e.key] = why } }
        problems = p
    }

    func standing(_ key: String) -> ImportedWhere { marks[key] ?? .phone }

    /// Your server holds it: filed there and checked, or in the person's Immich.
    func onServer(_ key: String) -> Bool { [.phoneAndServer, .server].contains(standing(key)) }

    /// Its space on the phone may be freed: the server holds it and the phone still has it.
    func canFree(_ key: String) -> Bool { standing(key) == .phoneAndServer }

    /// Where it is, as one sentence: "Send it to your server.", "Being sent… 40 %", or "On your server."
    func line(for key: String) -> String {
        if let p = progress, p.key == key, p.doing != "sending" {
            return p.doing == "handing to Immich" ? "Being sent… your server is handing it to Immich." : "Being sent… (\(p.doing))"
        }
        switch standing(key) {
        case .phone:
            return problems[key].map { "Not sent yet: \($0)" } ?? "Send it to your server."
        case .sending(let fraction):
            return "Being sent… \(Int((fraction * 100).rounded())) %" + (problems[key].map { ". \($0)" } ?? "")
        case .handingToImmich:
            return problems[key] ?? "Being sent… your server is handing it to Immich."
        case .phoneAndServer, .server:
            return "On your server."
        }
    }

    /// The day it was made, where the phone is: the movie's own creation date (the one Photos shows), else its file's.
    nonisolated static func day(of url: URL) async -> String {
        if let item = try? await AVURLAsset(url: url).load(.creationDate), let date = try? await item.load(.dateValue) {
            return FootagePath.day(of: date)
        }
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return FootagePath.day(of: v?.creationDate ?? v?.contentModificationDate ?? Date())
    }

    /// The day the server files it by; nil where its file isn't here.
    static func day(key: String) async -> String? {
        guard let url = file(key) else { return nil }
        return key.hasPrefix(VideoLibrary.picturesFolder + "/") ? pictureDay(of: url) : await day(of: url)
    }

    // MARK: Sending

    /// One video or picture, for the sheet that asks before it goes; `send` sends it.
    func toSend(_ key: String, name: String, send: @escaping () -> Void) async -> ToSend {
        let size = Self.file(key).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        return ToSend(what: name, bytes: size.map(Int64.init), kinds: [WhereFilesGo.imports], day: await Self.day(key: key), send: send)
    }

    /// Queues the videos at `keys` and sends what waits: at once when the person asked (on any network, as Takes'
    /// Send does), else when the network rules allow.
    func send(_ keys: [String], asked: Bool) async {
        guard YourServer.shared.credentials != nil else {
            if asked { notice = "Pair a server first: Settings → Your server." }
            return
        }
        for key in keys where Self.isImported(key) {
            guard Self.file(key) != nil, await queue.entry(key) == nil, let day = await Self.day(key: key) else { continue }
            // A picture goes as an imported video does (the owner, 2026-12-16), under its own name.
            if key.hasPrefix(VideoLibrary.picturesFolder + "/") {
                let stem = (key as NSString).lastPathComponent
                let contentKey = (stem as NSString).deletingPathExtension
                let name = VideoLibrary.shared.pictureNames[contentKey].map { $0 + "." + (stem as NSString).pathExtension } ?? stem
                await queue.add(key: key, day: day, name: name)
            } else {
                await queue.add(key: key, day: day)
            }
        }
        await readMarks()
        if asked { await run(asked: true) } else { await sendIfAllowed() }
    }

    /// Sends what waits, if the network rules allow it now (Settings → Camera: Wi-Fi; Wi-Fi and the charger; any
    /// network).
    func sendIfAllowed() async {
        guard !sending, YourServer.shared.credentials != nil, Conditions.shared.allow(SendRules.saved),
              await queue.entries.contains(where: { !$0.isOnServer }) else { return }
        await run(asked: false)
    }

    /// Stops sending; the queue keeps its place.
    func stop() { work?.cancel() }

    /// Sends what waits. `asked`: the person asked, so what stops it is said.
    private func run(asked: Bool) async {
        guard !sending, let (server, token) = YourServer.shared.credentials else { return }
        await YourServer.shared.refreshIfStale()
        guard case .ready(let caps) = YourServer.shared.state else {
            Diagnostics.note("send: videos wait, the server is not reached")
            if asked { notice = "Your server can’t be reached now; the video waits and goes when you ask again." }
            return
        }
        guard caps.takesFootage else {
            if asked { notice = "Your server doesn’t take footage: its configuration sets a videos folder ([devices] videos)." }
            return
        }
        // A video deleted since it was queued, and not on the server: nothing to send.
        for e in await queue.entries where !e.isOnServer && Self.file(e.key) == nil {
            await queue.remove(key: e.key)
        }
        sending = true
        Diagnostics.note("send: videos and pictures, " + (asked ? "asked" : "by itself"))
        // While the app is open; a little longer if it leaves the screen.
        let grace = UIApplication.shared.beginBackgroundTask(withName: "Sending videos") { [weak self] in self?.work?.cancel() }
        let queue = queue, client = client
        work = Task {
            do {
                try await queue.run(client: client, server: server, token: token, inImmich: caps.footageInImmich, progress: { p in
                    Task { @MainActor in
                        ImportedFootage.shared.progress = p
                        await ImportedFootage.shared.readMarks()
                    }
                }, diary: { Diagnostics.note("send: " + $0) })
            } catch {
                self.notice = "Your server no longer knows this phone: pair it again in Settings → Your server."
            }
        }
        await work?.value
        UIApplication.shared.endBackgroundTask(grace)
        (work, sending, progress) = (nil, false, nil)
        await readMarks()
        // The room left on the server changed with what was sent.
        await YourServer.shared.refresh(quietly: true)
    }

    // MARK: Free up space

    /// The phone's copy of the video at `key` removed, once your server holds it: its clip is first opened from the
    /// server's preview, every timeline that uses it moves to that, and the phone's edit of it goes to the server's
    /// clip (where the server's has none). Never by itself: a person asks.
    func freeUpSpace(_ key: String) async {
        let library = VideoLibrary.shared
        guard let serverKey = await queue.serverKey(key), let entry = await queue.entry(key), let url = library.clips[key] else {
            notice = "It isn’t on your server yet: send it first."
            return
        }
        guard let (server, token) = YourServer.shared.credentials else {
            notice = "Pair a server first: Settings → Your server."
            return
        }
        guard YourServer.shared.hasVideoLibrary else {
            notice = "Your server must let this iPhone into its library (its Settings → Devices) for the clip to open from its preview."
            return
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
        guard size == entry.size else {
            notice = "The video changed since it was sent: send it again first."
            return
        }
        let clip: ServerClip
        do {
            clip = try await client.clip(server: server, token: token, key: serverKey).clip
        } catch {
            notice = "Your server holds it but hasn’t read it into its video library yet: try again in a moment."
            return
        }
        let local: String
        do {
            local = try await ServerClips.shared.open(clip) { _, _ in }
        } catch {
            notice = "Its preview couldn’t be brought in, so the video stays on this iPhone: \(error)"
            return
        }
        let edit = library.edit(key)
        if !edit.isEmpty, library.edit(local).isEmpty { library.setEdit(local, edit) }
        for var p in library.projects where p.items.contains(where: { $0.key == key }) || p.sounds.contains(where: { $0.key == key }) {
            for i in p.items.indices where p.items[i].key == key { p.items[i].key = local }
            for i in p.sounds.indices where p.sounds[i].key == key { p.sounds[i].key = local }
            library.save(p)
        }
        let freed = await queue.freeUpSpace(key: key)
        library.forget(key)
        await library.rescan()
        await readMarks()
        notice = freed > 0
            ? "\(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) freed on this iPhone. The clip opens from your server’s preview."
            : "The video couldn’t be removed from this iPhone."
    }
}
